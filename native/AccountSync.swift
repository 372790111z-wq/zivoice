import Foundation
import Security
import Network
import LocalAuthentication

protocol SyncVault {
    func save(_ session:Login?)throws
    func load()throws->Login?
}
enum VaultReadFailure:Error {case userPermission}
protocol UpgradeVault: SyncVault {
    var upgradeMode: UpgradeMode { get }
    @MainActor func ask(seconds: Int, valid: () -> Bool) async -> Bool?
    func confirmSavedLogin() throws -> Login?
}
struct AccountKeychain: UpgradeVault {
    let name:String
    func save(_ session:Login?)throws{
        if let session {try Credentials.write(try JSONEncoder().encode(session).base64EncodedString(),account:name)}
        else {try Credentials.removeNewTransactionItem(name)}
    }
    func load()throws->Login?{
        // The file-backed macOS login keychain can ask SecurityAgent even
        // when the LAContext disallows prompts. Never request UI on launch.
        var allowed=DarwinBoolean(false)
        guard SecKeychainGetUserInteractionAllowed(&allowed)==errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false)==errSecSuccess else{return nil}
        defer { _=SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
        let context=LAContext();context.interactionNotAllowed=true
        let query:[String:Any]=[kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:Credentials.service,kSecAttrAccount as String:name,
            kSecReturnData as String:true,kSecMatchLimit as String:kSecMatchLimitOne,
            kSecUseAuthenticationContext as String:context]
        var item:CFTypeRef?
        let status=SecItemCopyMatching(query as CFDictionary,&item)
        if status==errSecAuthFailed || status==errSecInteractionNotAllowed {throw VaultReadFailure.userPermission}
        guard status==errSecSuccess,
              let encoded=item as? Data,let data=Data(base64Encoded:encoded) else{return nil}
        return try JSONDecoder().decode(Login.self,from:data)
    }
}

extension AccountKeychain {
    var upgradeMode: UpgradeMode { ZiVoicePaths.upgradeMode }
    @MainActor func ask(seconds: Int, valid: () -> Bool) async -> Bool? {
        await UpgradeNotice(seconds: seconds).present(seconds: seconds, valid: valid)
    }
    // Only invoked for the explicitly authorised foreground system prompt during this handoff.
    func confirmSavedLogin()throws->Login? {
        guard let value=try Credentials.readForUpdate(name),let data=Data(base64Encoded:value) else{return nil}
        return try JSONDecoder().decode(Login.self,from:data)
    }
}

struct UpgradeLogin {
    static func persist(_ login:Login?,in vault:SyncVault,quiet:Bool=ZiVoicePaths.confirmUpgradeLogin)throws {
        guard quiet else{return try vault.save(login)}
        var allowed=DarwinBoolean(false)
        guard SecKeychainGetUserInteractionAllowed(&allowed)==errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false)==errSecSuccess else{throw VaultReadFailure.userPermission}
        defer{_=SecKeychainSetUserInteractionAllowed(allowed.boolValue)}
        try vault.save(login)
    }
    static func restore(_ source:SyncVault,confirm:(() async throws -> Login?)?) async ->Login? {
        for delay:UInt64 in [0,250,750,1500,2500] {
            if delay>0{try? await Task.sleep(nanoseconds:delay*1_000_000)}
            guard !Task.isCancelled else{return nil}
            do {if let value=try source.load(){return value}}
            catch VaultReadFailure.userPermission {
                // Never retry an interactive read, even if the user cancels or access fails.
                if let confirm,delay==2500 {return try? await confirm()}
            } catch {return nil}
        }
        return nil
    }
}

struct SyncRetry {
    private var eligible=true
    mutating func accept(online:Bool)->Bool {
        if !online {eligible=true;return false}
        guard eligible else{return false}
        eligible=false;return true
    }
}

@MainActor final class AccountSync {
    let store:StateStore
    let project:String
    let api:SyncAPI
    let vault:SyncVault
    var idle:()->Bool={true}
    var changed:()->Void={}
    private var session:Login?
    private var peers=[SyncDevice]()
    private var scheduled:Task<Void,Never>?
    private var online:NWPathMonitor?
    private var retryPolicy=SyncRetry()
    private var busy=false, applying=false, dirty=false
    var canSwitchVersion:Bool { !busy && pending==nil && recovery==nil && pair==nil && pendingRestore==nil }
    var restoredForUpgrade:Bool {
        guard store.state.syncLedger != nil else{return true}
        guard let o=try? owner() else{return false}
        return o.signedOut || (o.loginInvalidated==true && o.paused && session==nil) || (pendingRestore==nil && session?.user.id==o.user)
    }
    var confirmOwner:(() async throws ->Void)?
    private var partnerMethods=[String]()
    private func readPartner(_ login:Login)async throws {
        partnerMethods=[]
        guard let partner=try owner()?.partner else{return}
        struct Methods:Decodable {let user,partner:UUID;let providers:[String]}
        let m:Methods=try await api.binding(login,"methods")
        guard login.user.id==m.user,m.partner==partner else{throw SyncFailure.stale}
        partnerMethods=m.providers.filter{LoginMethod(rawValue:$0) != nil}
    }
    private var notice="", problem="", lastAttempt=Date.distantPast
    private var stage="login"
    private var pending:PendingMail?
    private var recovery:Login?
    func acceptLink(_ url:URL)async {
        guard session==nil,!busy,let request=pending,let code=request.code(url) else{return}
        busy=true
        defer{busy=false;changed()}
        do {
            let result=try await api.redeem(request,code:code)
            pending=nil;problem=""
            if request.recovery {
                recovery=result;stage="reset";notice="验证完成，请设置新密码。"
            } else {
                // Verification need not switch the active local workspace.
                stage="login";notice="邮箱已确认，请用注册邮箱和密码登录。"
                _=try? await api.transport.request("auth/v1/logout?scope=local",[:],result.access_token)
            }
        }catch{problem="邮件链接未生效，请使用当前设备上最新的验证邮件。"}
    }
    private struct Review {
        var source:Data
        var scope:SyncScope
        var reply:SyncReply
        var duplicates:(words:Int,edits:Int)
        var merge:ProfileMerge
        var choices=[String:Term]()
    }
    private var pair:PairDraft?
    private var pairExpiry:Task<Void,Never>?
    private var pairResult:String?
    private func finishPair(){
        pairExpiry?.cancel();pairExpiry=nil
        // A reused primary belongs to the running app, even when its tokens rotate.
        let logins=[pair?.binding==nil ? pair?.primary:nil,pair?.secondary].compactMap{$0}
        pair=nil
        for login in logins {Task{[weak self] in await self?.releaseTemporary(login)}}
    }
    private func pairAction(_ op:String,_ args:[String:Any],_ login:Login)async throws{
        let uid=login.user.id
        guard args["owner"] as? String==uid.uuidString,review==nil else{throw SyncFailure.stale}
        if op=="pairDone"{guard pair==nil else{throw SyncFailure.stale};pairResult=nil;return}
        if op=="pairStart" {
            guard pair==nil,let own=try owner(),own.user==uid,!own.signedOut,
                  let first=LoginMethod(rawValue:args["first"] as? String ?? ""),
                  let second=LoginMethod(rawValue:args["id"] as? String ?? ""),
                  own.partner != nil || (second != .email && first != second) else{throw SyncFailure.stale}
            let who=try await api.identityList(login)
            guard who.id==uid,who.entry(first) != nil,own.partner != nil || who.entry(second)==nil else{throw ZiError("请在管理登录方式中核对两个账户。")}
            let split=own.partner != nil
            guard split == (args["split"] as? Bool ?? false) else{throw SyncFailure.stale}
            guard own.scope==PairSelection.scope,!own.paused else{throw ZiError("请先开启词典和学习同步，核对两边的最新资料。")}
            try await synchronize(login,own.scope,incremental:false)
            guard let saved=try owner(),saved.partner==own.partner,saved.pairEpoch==own.pairEpoch,
                  saved.issues?.isEmpty != false,!dirty,idle() else{throw ZiError("请先处理本机同步差异，再合并或恢复。")}
            pairResult=nil
            var draft=PairDraft(split:split,first:first,second:second)
            if api.installation != nil {
                struct Start:Decodable{let user,nonce:UUID;let local:Bool}
                let start:Start=try await api.binding(login,"start",["method":second.rawValue])
                guard start.user==uid else{throw SyncFailure.stale}
                if start.local {
                    guard let confirmOwner else{throw ZiError("本机身份确认暂不可用。原登录未变。")}
                    try await confirmOwner()
                }
                guard idle(),session?.user.id==uid,!draft.expired,!dirty else{throw SyncFailure.stale}
                draft.binding=start.nonce;draft.primary=login
            }
            pair=draft;notice=""
            let token=draft.id
            pairExpiry=Task{[weak self] in
                try? await Task.sleep(nanoseconds:420_000_000_000)
                guard !Task.isCancelled,let self,self.pair?.id==token,!self.busy else{return}
                self.finishPair();self.problem="验证已过期，未提交任何变动。请重新验证。";self.changed();self.wake()
            }
            return
        }
        guard var d=pair,d.id.uuidString==args["flow"] as? String else{throw SyncFailure.stale}
        if op=="pairCancel"{finishPair();return}
        guard !d.expired,let own=try owner(),own.user==uid,!own.signedOut,own.scope==PairSelection.scope,!own.paused,
              (own.partner != nil)==d.split else{throw SyncFailure.stale}
        let id=args["id"] as? String ?? ""
        if op=="pairVerify" {
            guard ["0","1"].contains(id),d.preview==nil,(id=="0" ? d.primary:d.secondary)==nil else{throw SyncFailure.stale}
            let method=id=="0" ? d.first:d.second
            let auth:Login
            if method == .email {
                guard let v=try await api.auth("login",email:id=="0" ? login.user.email:(args["email"] as? String ?? ""),password:args["password"] as? String ?? "",mail:nil) else{throw SyncFailure.retryLogin}
                auth=v
            }else{auth=try await checkedBrowserLogin(method)}
            do {
                let confirmed=try await api.identityList(auth)
                if !d.split,id=="1",d.binding != nil,confirmed.id==uid,
                   confirmed.entry(method) != nil {
                    let after=try await api.identityList(login)
                    guard after.id==uid,after.entry(method)?.identity_id==confirmed.entry(method)?.identity_id,
                          let prior=linked,Set(prior.identities).isSubset(of:Set(after.identities)) else{throw SyncFailure.stale}
                    linked=after;finishPair();await releaseTemporary(auth)
                    notice="该登录方式已关联当前账户，无需合并。";return
                }
                guard confirmed.id==auth.user.id,confirmed.entry(method) != nil,
                      (id=="0" ? confirmed.id==uid : confirmed.id != uid && (own.partner==nil || own.partner==confirmed.id)),
                      auth.access_token != login.access_token,!d.expired,idle(),pair?.id==d.id else{
                    throw ZiError("验证返回的账户不匹配。请重新选择对应的登录身份。")
                }
                if id=="0"{d.primary=auth}else{d.secondary=auth}
                pair=d
            }catch{await releaseTemporary(auth);throw error}
            return
        }
        guard let verified=d.primary,let right=d.secondary,verified.user.id==uid,uid != right.user.id else{throw SyncFailure.stale}
        let left=d.binding==nil ? verified:login
        let purpose=d.split ? "split":"merge"
        var request:[String:Any]=["purpose":purpose,"peer":right.user.id.uuidString]
        if let epoch=own.pairEpoch {request["expected_pair"]=epoch.uuidString}
        if op=="pairPreview" {
            guard d.preview==nil,!dirty else{throw SyncFailure.stale}
            let local=try source()
            struct Proof:Decodable{let ticket:UUID}
            do{
                let proof:Proof=try await api.pairRPC(right,"prove",["purpose":purpose,"peer":uid.uuidString])
                if let nonce=d.binding {
                    struct Attached:Decodable {let user,peer:UUID;let newIdentity:Bool}
                    let a:Attached=try await api.binding(left,"attach",["request_id":nonce.uuidString,"proof":proof.ticket.uuidString])
                    guard a.user==uid,a.peer==right.user.id else{throw SyncFailure.stale}
                    d.newIdentity=a.newIdentity
                }
                request["proof"]=proof.ticket.uuidString
                let p:PairPreview=try await api.pairRPC(left,"preview",request)
                guard p.user==uid,p.peer==right.user.id,p.units.count==3,
                    (p.current != nil)==d.split,p.revision==own.revision,
                    !d.expired,try source()==local,!dirty,idle() else{throw SyncFailure.stale}
                if d.split {_=try PairSelection.unpack(p.left);_=try PairSelection.unpack(p.right)}
                else{d.selection=try PairSelection(p.left,p.right,[:])}
                // Only a provider identity created in this exact authorization can
                // skip preview. An empty pre-existing account still needs consent.
                d.newIdentity=d.newIdentity && !d.split && p.right==SyncProfile() &&
                    p.units[1]==0 && d.selection?.diff.isEmpty==true && d.selection?.output.words==p.left.words
                d.preview=p;d.proof=proof.ticket;d.local=local;pair=d
            }catch{finishPair();throw error}
            return
        }
        guard let p=d.preview,let ticket=d.proof,let local=d.local else{throw SyncFailure.stale}
        if op=="pairChoose" {
            guard let pick=args["second"] as? Bool,d.selection?.diff.contains(where:{$0.key==id})==true else{throw SyncFailure.stale}
            d.choices[id]=pick
            d.selection=try PairSelection(p.left,p.right,d.choices)
            pair=d;return
        }
        guard op=="pairCommit",args["confirmed"] as? Bool==true,try source()==local,!dirty,idle() else{throw SyncFailure.stale}
        request["proof"]=ticket.uuidString
        let final:SyncProfile
        if d.split {final=p.left}
        else{
            guard let selection=d.selection,selection.diff.allSatisfy({d.choices[$0.key] != nil}) else{throw ZiError("请先处理全部冲突。")}
            final=selection.output
            guard var payload=try JSONSerialization.jsonObject(with:encoder.encode(final)) as? [String:Any] else{throw ProfileMerge.invalid}
            // Require explicit accounting for IDs folded into other IDs or excluded by a choice.
            payload["foldedWords"]=Set((p.left.words+p.right.words).map(\.id)).subtracting(final.words.map(\.id)).sorted()
            payload["foldedHabits"]=Set((p.left.habits+p.right.habits).map(\.id)).subtracting(final.habits.map(\.id)).sorted()
            request["result_profile"]=payload
        }
        _=try PairSelection.unpack(final)
        try saveCopy(d.split ? "beforeSplit":"beforePair",uid)
        let ack:PairStatus
        do{ack=try await api.pairRPC(left,"commit",request)}
        catch SyncFailure.stale {throw SyncFailure.stale}
        catch{
            finishPair();dirty=true
            throw ZiError("未收到提交确认。已保存本机备份，请先同步核对账户状态，不要重复提交。")
        }
        finishPair();dirty=true
        guard ack.user==uid,let epoch=ack.epoch,let revision=ack.revision,try source()==local,idle() else{
            throw ZiError("云端已提交，本机有变化。请同步核对，现有资料已备份。")
        }
        try installPair(final,own,epoch,d.split ? nil:right.user.id,d.split ? nil:uid,revision,split:d.split)
        partnerMethods=d.split ? []:[d.second.rawValue]
        pairResult=d.split ? "split":"merge"
    }

    private func installPair(_ remote:SyncProfile,_ own:SyncOwner,_ epoch:UUID,_ partner:UUID?,_ principal:UUID?,_ revision:Int,split:Bool)throws{
        var local=try PairSelection.unpack(remote)
        if !split {
            var memory=store.state.m5ShadowV1 ?? emptyMemory
            memory.habits=local.memory.habits
            memory.acceptReceipts(remote.edits)
            local.memory=memory;local.style=store.state.styleProfile
        }
        var next=SyncOwner(user:own.user,project:project)
        next.pairEpoch=epoch;next.partner=partner;next.principal=principal
        next.scope=own.scope;next.base=remote;next.base.edits=[]
        next.acknowledgedEdits=remote.edits.count;next.revision=revision
        next.last=Date();next.paused=split;next.manualPause=split
        try persist(next,profile:local)
        retryPolicy=SyncRetry();dirty=false;review=nil;clearCopies();peers=[];syncGeneration=UUID()
        notice=split ? "已恢复原账户，当前设备暂停同步。合并期间的资料已单独备份。":"账户已合并，两个登录方式共用一份资料。"
    }
    private func handleTransition(_ saved:SyncOwner?,_ reply:SyncReply,_ scope:SyncScope)throws->Bool{
        guard saved?.pairEpoch != reply.epoch else{return false}
        guard let saved,let epoch=reply.epoch,let remote=reply.profile else{throw SyncFailure.stale}
        guard scope==PairSelection.scope else{throw ZiError("账户归属发生变化，请同时选择词典和学习资料后核对。")}
        try saveCopy("transition",saved.user)
        // An independent account on a new machine may already have a past split.
        // Keep local guest data and pass through the normal three-way merge.
        if saved.partner==nil && (reply.partner==nil || saved.last==nil) {
            var next=saved
            next.pairEpoch=epoch;next.partner=reply.partner;next.principal=reply.principal
            try persist(next)
            return false
        }
        if saved.partner != nil {
            try installPair(remote,saved,epoch,reply.partner,reply.principal,reply.revision,split:true)
            notice="账户资料已变化。已备份本机旧资料并暂停同步，请核对后恢复同步。"
        }else{
            // Reconcile edits made offline against the last acknowledged base. Never push the old base.
            var next=saved
            next.pairEpoch=epoch;next.partner=reply.partner;next.principal=reply.principal
            next.revision=reply.revision;next.needsInitialMerge=true
            next.base=SyncProfile();next.termIDs=[:];next.acknowledgedEdits=nil
            let previous=LocalProfile(store.state,seed:emptyMemory)
            var delta=previous
            if saved.last != nil {
                let base=Dictionary(saved.base.words.map{($0.id,$0)},uniquingKeysWith:{a,_ in a})
                delta.words.removeAll{w in base[saved.termIDs[w.id] ?? w.id].map{ProfileMerge.same($0,w)} ?? false}
                delta.memory.habits.removeAll{h in saved.base.habits.contains{prior in prior.rule==h.rule && prior.disabled==h.disabled && Set(ProfileMerge.portable(h).evidence.map(\.fingerprint)).isSubset(of:Set(prior.evidence.map(\.fingerprint))) }}
            }
            let merged=try ProfileMerge(local:delta,owner:next,remote:remote,scope:scope)
            next=merged.owner
            // This is a local reconciliation only. Resume compares against the
            // actual server snapshot until the server acknowledges our delta.
            next.base=remote;next.base.edits=[]
            next.needsInitialMerge=true;next.acknowledgedEdits=nil
            next.paused=true;next.manualPause=true
            try persist(next,profile:merged.profile)
            dirty=false;review=nil;clearCopies();syncGeneration=UUID()
            notice="已在本机核对合并资料，离线修改已备份。请确认后恢复同步。"
        }
        return true
    }

    private var review:Review?
    private let encoder:JSONEncoder = {let e=JSONEncoder();e.outputFormatting = [.sortedKeys];return e}()
    private let decoder=JSONDecoder()
    // A missing learning profile otherwise generates a different salt on every
    // read and looks like a new edit between preview and confirmation.
    private let emptyMemory=ExpressionMemory()
    private var cached:(Data,SyncOwner)?
    private func owner()throws->SyncOwner?{
        guard let data=store.state.syncLedger else{return nil}
        if let cached,cached.0==data{return cached.1}
        var saved=try decoder.decode(SyncOwner.self,from:data)
        saved.openForV2()
        guard saved.project==project else{throw ZiError("此本机资料已关联其他项目。")}
        cached=(data,saved)
        return saved
    }
    static func configured(_ store:StateStore)->AccountSync? {
        guard let config=Project.configured,store.database != nil else{return nil}
        // A per-host random identifier is not copied with ordinary app preferences.
        let key=("sync.installation."+config.ref) as CFString
        let domain=kCFPreferencesCurrentApplication, user=kCFPreferencesCurrentUser, host=kCFPreferencesCurrentHost
        let existing=(CFPreferencesCopyValue(key,domain,user,host) as? String).flatMap(UUID.init(uuidString:))
        let install=existing ?? UUID()
        if existing==nil {CFPreferencesSetValue(key,install.uuidString as CFString,domain,user,host)}
        return AccountSync(store:store,project:config.ref,api:SyncAPI(transport:SupabaseTransport(project:config),device:SyncAPI.mac,installation:install),
                           vault:AccountKeychain(name:"profile-v1-"+config.ref))
    }
    init(store:StateStore,project:String,api:SyncAPI,vault:SyncVault){
        self.store=store;self.project=project;self.api=api;self.vault=vault
    }
    func pauseLearningForLocalReset()throws {
        guard !busy else{throw ZiError("请等待同步完成。")}
        if pair != nil {finishPair()}
        guard var saved=try owner(),!saved.signedOut else{return}
        review=nil
        saved.scope.style=false
        saved.base.habits=[]
        if !saved.scope.words {saved.paused=true;saved.manualPause=true}
        try persist(saved)
    }
    private var pendingRestore:UUID?
    private(set) var askedForUpgradeLogin = false
    private(set) var loginBlock: UpgradeBlock?
    private func mayConfirm(_ token: UUID, _ uid: UUID) -> Bool {
        guard pendingRestore == token, session == nil, let current = try? owner() else { return false }
        return !current.signedOut && current.loginInvalidated != true && current.user == uid
    }
    private func requestUpgradeLogin(_ token: UUID, _ uid: UUID, _ source: UpgradeVault,
                                     _ mode: UpgradeMode) async -> Login? {
        guard mode.canAsk, !askedForUpgradeLogin, mayConfirm(token, uid) else { return nil }
        askedForUpgradeLogin = true
        fputs("ZiVoiceWaiting loginPermission\n", stderr)
        let seconds = mode == .managed ? 90 : 20
        let choice = await source.ask(seconds: seconds) {
            self.mayConfirm(token, uid)
        }
        guard mayConfirm(token, uid) else { return nil }
        guard choice == true else {
            loginBlock = choice == nil ? .expired : .declined
            return nil
        }
        let login = await Task.detached(priority: .userInitiated) { try? source.confirmSavedLogin() }.value
        guard mayConfirm(token, uid) else { return nil }
        if login == nil { loginBlock = .permission }
        return login
    }
    func activate(background:Bool=true){
        store.onSyncChange={ [weak self] in self?.localChange() }
        guard let owned=try? owner(),!owned.signedOut else{return}
        // Explicit revocation is distinct from a temporarily inaccessible login keychain.
        guard owned.loginInvalidated != true else{return}
        // The account must never be on the shortcut or model startup path.
        let token=UUID()
        pendingRestore=token
        let uid=owned.user
        if !background {finishRestore(try? vault.load(),uid,token);return}
        let source=vault
        let mode = (source as? UpgradeVault)?.upgradeMode ?? .off
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if self?.askedForUpgradeLogin == true {
                try? await Task.sleep(nanoseconds: UInt64(mode.loginSeconds - 8) * 1_000_000_000)
            }
            guard let self,self.pendingRestore==token else{return}
            if self.askedForUpgradeLogin { self.loginBlock = .expired }
            self.finishRestore(nil,uid,token)
            self.changed()
        }
        Task { [weak self] in
            let restored=await Task.detached(priority:.utility){ [weak self] () -> Login? in
                await UpgradeLogin.restore(source) { [weak self] in
                    guard let keychain = source as? UpgradeVault else { return nil }
                    return await self?.requestUpgradeLogin(token, uid, keychain, mode)
                }
            }.value
            guard let self,self.pendingRestore==token else{return}
            self.finishRestore(restored,uid,token)
            self.changed()
        }
    }
    private func finishRestore(_ restored:Login?,_ uid:UUID,_ token:UUID){
        guard pendingRestore==token else{return}
        pendingRestore=nil
        guard session==nil,let current=try? owner(),current.user==uid,!current.signedOut,current.loginInvalidated != true else{return}
        guard let restored,restored.user.id==uid else{
            notice="未能自动恢复登录。资料仍在本机，请用原账户登录以继续同步。"
            return
        }
        session=restored;dirty=true;wake()
        if ZiVoicePaths.confirmUpgradeLogin {fputs("ZiVoiceLogin restoredSameOwner\n",stderr)}
    }
    deinit {scheduled?.cancel();online?.cancel()}
    private func stop(){
        scheduled?.cancel();scheduled=nil;online?.cancel();online=nil
    }
    func localChange(){
        guard !applying,session != nil,store.state.syncLedger != nil else{return}
        dirty=true;review=nil;wake()
    }
    func wake(){
        guard pair==nil,scheduled==nil,!busy,idle(),session != nil,review==nil,
              let own=try? owner(),!own.paused,!own.signedOut,own.scope.any,
              dirty || Date().timeIntervalSince(lastAttempt)>300 else{return}
        scheduled=Task { [weak self] in
            try? await Task.sleep(nanoseconds:3_000_000_000)
            guard let self,!Task.isCancelled else{return}
            self.scheduled=nil
            guard self.idle(),self.review==nil else{return}
            await self.perform("auto",[:])
        }
    }
    private func reconnect(){
        guard online==nil else{return}
        let path=NWPathMonitor();online=path
        path.pathUpdateHandler={ [weak self,weak path] state in
            Task { @MainActor in
                guard let self,let path,self.online===path,
                      self.retryPolicy.accept(online:state.status == .satisfied) else{return}
                path.cancel();self.online=nil;self.wake()
            }
        }
        path.start(queue:DispatchQueue.global(qos:.utility))
    }
    var snapshot:[String:Any] {
        let saved=try? owner()
        var info:[String:Any]=["available":true,"busy":busy,"stage":stage,"notice":notice,"error":problem,
            "email":session?.user.email ?? "","device":api.device,"devices":jsonObject(peers),
            "active":saved?.paused==false && session != nil,"words":saved?.scope.words ?? true,
            "style":saved?.scope.style ?? true,"pending":dirty,"last":saved?.last?.timeIntervalSince1970 ?? 0,
            "bound":saved != nil,"wordsCount":store.state.terms.filter{!$0.deleted}.count,
            "editsCount":store.memory.audit.lifetime.changed]
        if pendingRestore != nil {info["restoring"]=true}
        if let current=session {
            info["owner"]=current.user.id.uuidString
            if let own=saved,!own.signedOut,own.user==current.user.id {
                if let issues=own.issues {info["issues"]=jsonObject(issues)}
                if let resolved=own.resolved {info["resolved"]=jsonObject(resolved)}
                info["generation"]=syncGeneration.uuidString
                info["backups"]=copies
                info["totals"]=own.totals ?? []
                info["restored"]=own.restored==true
                if let selectedCopy{info["selectedCopy"]=selectedCopy}
            }
            if let saved, saved.user==current.user.id {
                if let partner=saved.partner {info["partner"]=partner.uuidString;info["partnerMethods"]=partnerMethods}
                if let principal=saved.principal {info["principal"]=principal.uuidString}
            }
            if let pair {info["pairFlow"]=pair.snapshot}
            if let pairResult {info["pairResult"]=pairResult}
            if let currentMethod {info["currentMethod"]=currentMethod.rawValue}
            if let linked,linked.id==current.user.id {
                info["methods"]=linked.rows
                info["verifiedEmail"]=linked.email_confirmed_at != nil
            }
        }
        if let review,let other=review.reply.profile {
            var plan:[String:Any]=["words":review.scope.words,"style":review.scope.style,
                "remoteWords":other.words.filter{!$0.deleted}.count,"remoteEdits":other.edits.count,
                "duplicateWords":review.duplicates.words,"duplicateEdits":review.duplicates.edits,
                "wordsTotal":review.merge.profile.words.filter{!$0.deleted}.count,
                "editsTotal":review.merge.profile.memory.audit.lifetime.changed]
            if let conflict=review.merge.conflicts.first {
                plan["local"]=jsonObject(conflict.local);plan["remote"]=jsonObject(conflict.remote)
                plan["conflicts"]=review.merge.conflicts.count
            }
            info["review"]=plan
        }
        return info
    }
    private func persist(_ next:SyncOwner,profile:LocalProfile?=nil,swap:Bool=false)throws{
        applying=true;defer{applying=false}
        let previous=store.state
        do {
            if swap {store.state.inactiveProfile=try encoder.encode(LocalProfile(previous))}
            profile?.apply(to:&store.state)
            store.state.syncLedger=try encoder.encode(next.onDisk())
            try store.saveProfile()
        }catch{store.state=previous;throw error}
    }
    var authorize:((URL) async throws -> URL)?
    private var currentMethod:LoginMethod?
    private var linked:IdentityList?
    private func checkedBrowserLogin(_ kind:LoginMethod,link:Login?=nil)async throws -> Login {
        guard kind != .email,let authorize else {throw ZiError("当前环境无法打开授权页。")}
        guard try await api.isEnabled(kind) else{throw ZiError("\(kind.title) 登录尚未配置。仍可使用邮箱和本机功能。")}
        let proof=PendingMail(email:"",recovery:false)
        let start=try await api.authorization(kind,project:project,proof:proof,link:link)
        guard idle() else{throw SyncFailure.stale}
        let callback=try await authorize(start)
        return try await api.completeAuthorization(callback,proof:proof)
    }
    private func releaseTemporary(_ login:Login)async {
        guard login.access_token != session?.access_token,login.refresh_token != session?.refresh_token else{return}
        _=try? await api.transport.request("auth/v1/logout?scope=local",[:],login.access_token)
    }
    private func socialLogin(_ args:[String:Any])async throws {
        guard session==nil,pending==nil,recovery==nil,let kind=LoginMethod(rawValue:args["id"] as? String ?? ""),
              kind != .email else{throw ZiError("请先结束正在进行的验证。")}
        let candidate=try await checkedBrowserLogin(kind)
        do {
            let check=try await api.identityList(candidate)
            guard check.entry(kind) != nil else{throw ZiError("登录方式核对失败，请使用原账户登录。")}
            guard idle(),session==nil else{throw SyncFailure.stale}
            try await login(candidate,via:kind)
            linked=check
        } catch {
            await releaseTemporary(candidate)
            throw error
        }
    }
    private func identities(_ op:String,_ args:[String:Any],_ login:Login)async throws {
        let uid=login.user.id
        guard (args["owner"] as? String)==uid.uuidString,review==nil else{throw SyncFailure.stale}
        let displayed=linked
        linked=nil
        let user=try await api.identityList(login)
        linked=user
        if op=="methods" {try await readPartner(login);return}
        if (try owner())?.partner != nil {throw ZiError("请先在备份恢复中拆分账户，再单独修改登录方式。")}
        guard let displayed,displayed.id==uid,displayed.email==user.email,
              Set(displayed.identities)==Set(user.identities) else {
            throw ZiError("登录方式已变化，请核对最新列表后重试。")
        }
        guard args["confirmed"] as? Bool==true,let method=LoginMethod(rawValue:args["id"] as? String ?? ""),
              idle() else{throw SyncFailure.stale}
        switch op {
        case "bind":
            guard !user.identities.contains(where:{$0.provider==method.rawValue}) else {
                throw ZiError("这个方式已绑定，请刷新登录方式。")
            }
            if method == .email {
                guard user.email_confirmed_at != nil,user.email==login.user.email,
                      let password=args["password"] as? String else{throw ZiError("请先核对当前账户的已验证邮箱。")}
                try await api.updatePassword(password,login:login)
                let after=try await api.identityList(login)
                linked=after
                guard after.entry(.email) != nil,after.email==user.email else {
                    throw ZiError("邮箱登录尚未核实，请刷新登录方式。")
                }
                notice="已为当前账户设置邮箱密码。"
                return
            }
            if api.installation != nil {
                let first=currentMethod.flatMap{user.entry($0) != nil ? $0:nil} ??
                    LoginMethod.allCases.first(where:{user.entry($0) != nil})
                guard let first else{throw SyncFailure.stale}
                do{
                    var flow:[String:Any]=["owner":uid.uuidString,"id":method.rawValue,"first":first.rawValue]
                    try await pairAction("pairStart",flow,login)
                    guard let id=pair?.id else{throw SyncFailure.stale}
                    flow["flow"]=id.uuidString;flow["id"]="1"
                    try await pairAction("pairVerify",flow,login)
                    guard pair != nil else{return}
                    let active=try await authenticated()
                    try await pairAction("pairPreview",flow,active)
                    if pair?.newIdentity==true {
                        flow["confirmed"]=true
                        try await pairAction("pairCommit",flow,active)
                        pairResult=nil
                        notice="已绑定 \(method.title)，原登录和资料已保留。"
                    }else{notice=""}
                }catch{finishPair();throw error}
                return
            }
            linked=nil
            let result=try await checkedBrowserLogin(method,link:login)
            // Linking may issue a second session. Never replace the original
            // account or its sync ledger with the returned browser session.
            await releaseTemporary(result)
            guard result.user.id==uid else{throw ZiError("授权返回了其他账户，已停止操作。请刷新登录方式。")}
            let after=try await api.identityList(login)
            guard after.entry(method) != nil,Set(user.identities).isSubset(of:Set(after.identities)) else {throw ZiError("尚未核实绑定结果，请刷新登录方式。")}
            linked=after
            notice="已绑定 \(method.title)，学习记录和词典保持不变。"
        case "unlink":
            guard let remove=user.entry(method),
                  let keep=LoginMethod(rawValue:args["keep"] as? String ?? ""),keep != method,
                  let retained=user.entry(keep),user.rows.count>=2 else {
                throw ZiError("请保留并验证另一种登录方式。")
            }
            let fresh:Login
            if keep == .email {
                guard let value=try await api.auth("login",email:user.email,password:args["password"] as? String ?? "",mail:nil)
                else {throw ZiError("邮箱验证失败。")}
                fresh=value
            } else {fresh=try await checkedBrowserLogin(keep)}
            do {
                guard fresh.user.id==uid else{throw ZiError("验证的账户不一致，未解除绑定。")}
                let current=try await api.identityList(fresh)
                guard current.email==user.email,Set(current.identities)==Set(user.identities),
                      current.entry(keep)?.identity_id==retained.identity_id,
                      current.entry(method)?.identity_id==remove.identity_id,
                      session?.user.id==uid,idle() else{throw SyncFailure.stale}
                linked=nil
                try await api.remove(remove,login:fresh)
            } catch {
                await releaseTemporary(fresh)
                throw error
            }
            await releaseTemporary(fresh)
            linked=nil
            let after=try await api.identityList(login)
            guard after.entry(keep)?.identity_id==retained.identity_id,!after.identities.contains(where:{$0.provider==method.rawValue}) else {
                throw ZiError("解绑结果尚未核实，请刷新登录方式。")
            }
            linked=after
            if currentMethod==method {currentMethod=nil}
            notice="已解除 \(method.title) 绑定。原有资料已保留。"
        default: throw ProfileMerge.invalid
        }
    }


    private func login(_ result:Login,via method:LoginMethod = .email)async throws{
        var own=try owner()
        if var old=own,old.signedOut,old.partner==result.user.id {
            let status:PairStatus=try await api.pairRPC(result,"status")
            guard status.user==result.user.id,status.partner==old.user,status.epoch==old.pairEpoch,
                  status.epoch != nil,idle() else{throw SyncFailure.stale}
            old.partner=old.user;old.user=result.user.id;own=old
        }
        guard own==nil || own?.user==result.user.id else{
            throw ZiError("本机已有其他账户的资料。请登录原账户，未读取或上传其数据。")
        }
        try vault.save(result)
        if var restored=own,restored.loginInvalidated==true {
            restored.loginInvalidated=nil
            try persist(restored)
            own=restored
        }
        clearCopies();syncGeneration=UUID()
        if var own,own.signedOut {
            guard let data=store.state.inactiveProfile else{throw ProfileMerge.invalid}
            own.signedOut=false;own.paused=true
            try persist(own,profile:decoder.decode(LocalProfile.self,from:data),swap:true)
        }
        if let own, !own.signedOut && !own.paused {
            var stopped=own;stopped.manualPause=false;stopped.paused=true;try persist(stopped)
        }
        currentMethod=method;linked=nil;session=result;stage="login";notice="登录成功，请先确认同步范围。"
    }
    private func authenticated()async throws->Login {
        guard var current=session else{throw SyncFailure.retryLogin}
        if current.expires_at<Date().timeIntervalSince1970+90 {
            current=try await api.refresh(current)
            // A grant to read the saved login does not grant a second prompt on token rotation.
            try UpgradeLogin.persist(current,in:vault);session=current
        }
        return current
    }
    private func logout()throws{
        stop()
        if var saved=try owner(),!saved.signedOut{
            let guest=try store.state.inactiveProfile.map{try decoder.decode(LocalProfile.self,from:$0)}
                ?? LocalProfile(DiskState())
            saved.manualPause=saved.manualPause ?? saved.paused;saved.paused=true;saved.signedOut=true
            try persist(saved,profile:guest,swap:true)
        }
        clearCopies();syncGeneration=UUID()
        let old=session
        finishPair();partnerMethods=[];pairResult=nil;session=nil;currentMethod=nil;linked=nil;peers=[];review=nil;stage="login";dirty=false
        notice="已退出，原账户档案保留在本机。"
        try vault.save(nil)
        if let old {
            let channel=api.transport
            Task { _=try? await channel.request("auth/v1/logout?scope=local",[:],old.access_token) }
        }
    }
    private func source()throws->Data {try encoder.encode(LocalProfile(store.state,seed:emptyMemory))}
    private func plan(_ reply:SyncReply,scope:SyncScope,choices:[String:Term]=[:])throws->Review {
        guard let remote=reply.profile,reply.user==session?.user.id,reply.epoch == (try owner())?.pairEpoch else{throw ProfileMerge.invalid}
        let own=try owner() ?? SyncOwner(user:reply.user,project:project)
        guard !own.signedOut,own.user==reply.user,reply.revision>=own.revision else{throw ProfileMerge.invalid}
        let local=LocalProfile(store.state,seed:emptyMemory)
        var stamped=local,edits=choices
        if scope.words,let id=reply.devices.first(where:{$0.current})?.id,api.installation != nil {
            for i in stamped.words.indices where stamped.words[i].origin==nil && stamped.words[i].modified != nil {stamped.words[i].origin=id}
            for (k,t) in choices where t.origin==nil && t.modified != nil {edits[k]?.origin=id}
        }
        let merge=try ProfileMerge(local:stamped,owner:own,remote:remote,scope:scope,choices:edits)
        let activeWords=Set(remote.words.lazy.filter{!$0.deleted}.map(\.id))
        let sharedWords=scope.words ? local.words.filter{!$0.deleted && activeWords.contains(merge.owner.termIDs[$0.id] ?? $0.id)}.count:0
        // Both inputs are unique by receipt ID and mergeStyle rejects conflicting payloads.
        let sharedEdits=scope.style ? (local.memory.audit.receipts?.count ?? 0)+remote.edits.count-merge.output.edits.count:0
        return Review(source:try encoder.encode(local),scope:scope,reply:reply,duplicates:(sharedWords,sharedEdits),merge:merge,choices:choices)
    }
    private func commit(_ proposed:Review,login:Login)async throws{
        guard proposed.reply.user==login.user.id,
              idle(),try proposed.source==source() else{review=nil;throw SyncFailure.stale}
        var next=proposed.merge.owner
        if next.totals==nil,let remote=proposed.reply.profile{
            let m=proposed.merge.profile
            next.totals=[store.memory.audit.receipts?.count ?? 0,remote.edits.count,proposed.duplicates.edits,m.memory.audit.lifetime.changed,
                store.state.terms.filter{!$0.deleted}.count,remote.words.filter{!$0.deleted}.count,proposed.duplicates.words,m.words.filter{!$0.deleted}.count]
        }
        if next.needsInitialMerge != true && (next.last==nil || next.scope != (try? owner())?.scope) {
            try store.retainOriginal(proposed.source,key:"premerge-"+next.user.uuidString+"-"+String(next.revision)+"-\(next.scope.words)-\(next.scope.style)")
        }
        var revision=proposed.reply.revision
        if proposed.merge.output != proposed.reply.profile {
            guard let old=proposed.reply.profile else{throw ProfileMerge.invalid}
            var patch=proposed.merge.output
            let known=Set(old.edits.map(\.id))
            patch.edits.removeAll{known.contains($0.id)}
            let changed=SyncScope(words:proposed.scope.words && patch.words != old.words,
                                  style:proposed.scope.style && (!patch.edits.isEmpty || patch.habits != old.habits))
            if changed.any {
                // A timeout does not prove a server write failed. Reserve the local
                // owner before sending the first confirmed write, without adopting
                // any remote data or advancing the revision until acknowledgment.
                if try owner()==nil {
                    var reservation=SyncOwner(user:login.user.id,project:project)
                    reservation.scope=proposed.scope
                    reservation.paused=true
                    try persist(reservation)
                    review=nil
                }
                let ack=try await client(next,profile:proposed.merge.profile).exchange(login,scope:changed,expected:revision,patch:patch)
                peers=ack.devices
                guard ack.revision==revision+1 else{throw SyncFailure.stale}
                revision=ack.revision
            }
        }
        guard idle(),try proposed.source==source() else{dirty=true;review=nil;throw SyncFailure.stale}
        next.revision=revision;next.last=Date();next.paused=false;next.manualPause=false
        next.needsInitialMerge=nil;next.restored=nil
        let notify=store.memory.audit.first==nil && proposed.merge.profile.memory.audit.first != nil
        try persist(next,profile:proposed.merge.profile)
        dirty=false;retryPolicy=SyncRetry();review=nil;syncGeneration=UUID()
        if let n=next.issues?.count,n>0 {notice="其余资料已合并，\(n) 个冲突待处理。";return}
        notice=notify ? "已累计 30 次修改，首次审查已生成。":"所选数据已同步。"
    }
    func perform(_ action:String,_ args:[String:Any])async {
        guard !busy else{return}
        guard idle() else{problem="请在口述与修改观察结束后再操作。";return}
        if pendingRestore != nil {
            guard ["social","login","signup","recover","logout","cancel"].contains(action) else{return}
            pendingRestore=nil
        }
        stop();if action != "auto"{retryPolicy=SyncRetry()};busy=true;notice="";problem=""
        defer{
            busy=false
            if pair?.expired==true {
                finishPair();problem="验证已过期，请重新验证。"
            }
            if dirty && (action.hasPrefix("pair") || ["methods","bind","unlink","backup","backups","inspectBackup","rename","devices","defer","disable"].contains(action)) {wake()}
            if action != "auto" || !problem.isEmpty || !notice.isEmpty || review != nil {changed()}
        }
        do {
            if action.hasPrefix("pair"){
                do{
                    if action=="pairCancel" || action=="pairDone" {
                        guard let session else{throw SyncFailure.stale}
                        try await pairAction(action,args,session)
                    }else{try await pairAction(action,args,try await authenticated())}
                }
                catch SyncFailure.stale {finishPair();problem="资料或验证状态已变化。请重新验证并查看最新预览。"}
                catch SyncFailure.retryLogin {finishPair();problem="验证未完成或已过期，请重新验证两个账户。"}
                catch let e as ZiError {problem=e.message}
                catch {problem="无法核对账户。请检查网络后重试。"}
                return
            }
            if pair != nil {
                if action=="logout"{finishPair()}
                else{if action != "auto"{problem="请先完成或退出账户合并。"};return}
            }
            if action=="social" || ["methods","bind","unlink"].contains(action) {
                // A failed browser exchange must not expire the existing session.
                do {
                    if action=="social" {try await socialLogin(args)}
                    else {try await identities(action,args,try await authenticated())}
                } catch SyncFailure.retryLogin {
                    problem="身份未验证，未切换账户。请刷新登录方式或重新登录。"
                } catch let e as ZiError {problem=e.message}
                  catch {problem="操作未完成，请检查网络并刷新登录方式。资料保留在本机。"}
                if action=="social",problem.isEmpty,args["automatic"] as? Bool==true {try await beginLoginSync()}
                return
            }
            if action=="logout" {try logout();return}
            if action=="cancel" {review=nil;pending=nil;recovery=nil;stage="login";return}
            let protectedActions=["begin","backup","backups","inspectBackup","restore","resolve","defer","rename","resume","enable"]
            if protectedActions.contains(action) || (action=="remove" && api.installation != nil) {
                guard let active=session,args["owner"] as? String==active.user.id.uuidString else{throw SyncFailure.stale}
                let id=args["id"] as? String ?? ""
                if action=="begin" {
                    guard try owner()==nil else{throw SyncFailure.stale}
                    try await beginLoginSync();return
                }
                if ["backup","backups","inspectBackup","restore"].contains(action){
                    guard action != "restore" || args["confirmed"] as? Bool==true else{throw ProfileMerge.invalid}
                    try copyAction(action,id,active.user.id);return
                }
                guard var own=try owner(),!own.signedOut,own.user==active.user.id else{throw ProfileMerge.invalid}
                if action=="defer" {
                    guard args["generation"] as? String==syncGeneration.uuidString,
                      let i=own.issues?.firstIndex(where:{$0.key==id}) else{throw SyncFailure.stale}
                    let x=own.issues!.remove(at:i);var delayed=x;delayed.deferred=true;own.issues!.append(delayed)
                    try persist(own);notice="已暂存，其他资料继续同步。";return
                }
                let current=try await authenticated()
                if action=="resolve" {try await resolve(args,current);return}
                if action=="enable" || action=="resume" {
                    guard own.paused || action=="enable" else{throw ProfileMerge.invalid}
                    let wasPaused=own.paused && own.scope.any
                    if action=="enable" {
                        try saveCopy("scope",current.user.id)
                        if id=="style"{own.scope.style=true}else if id=="words"{own.scope.words=true}else{throw ProfileMerge.invalid}
                        own.needsInitialMerge=true
                        if wasPaused {try persist(own);notice="已更新范围，同步仍暂停。";return}
                    }
                    guard own.scope.any else{throw ProfileMerge.invalid}
                    own.manualPause=false;own.paused=false;dirty=true
                    try persist(own)
                    try await synchronize(current,own.scope,incremental:false);return
                }
                if action=="remove" || action=="rename" {
                    guard let uuid=UUID(uuidString:id),let peer=peers.first(where:{$0.id==uuid}) else{throw SyncFailure.stale}
                    var name:String?
                    if action=="rename" {
                        guard let text=(args["name"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines),
                            (1...30).contains(text.count),text.rangeOfCharacter(from:.controlCharacters)==nil else{throw ZiError("设备名称须为 1–30 字。")}
                        name=text
                    }else{guard !peer.current,args["confirmed"] as? Bool==true else{throw ProfileMerge.invalid}}
                    peers=try await client(own).exchange(current,scope:SyncScope(),target:uuid,rename:name).devices
                    notice=name==nil ? "设备已移除，资料仍保留。":"设备名称已更新。";return
                }
            }
            if api.installation != nil && ["pause","disable","sync","devices"].contains(action) {guard let active=session,args["owner"] as? String==active.user.id.uuidString else{throw SyncFailure.stale}}
            if action=="disable",var saved=try owner(),session != nil {
                guard !saved.signedOut else{throw ProfileMerge.invalid}
                switch args["id"] as? String {
                case "style": saved.scope.style=false
                case "words": saved.scope.words=false
                default:throw ProfileMerge.invalid
                }
                saved.paused = saved.paused || !saved.scope.any;if saved.paused{saved.manualPause=true}
                try persist(saved);review=nil;await reportScope(saved);notice="已停止该项同步，已有副本保留。";return
            }
            if action=="pause",var saved=try owner(),session != nil {
                saved.paused=true;saved.manualPause=true;try persist(saved);review=nil;await reportScope(saved);notice="已暂停同步，资料仍保留。";return
            }
            if session==nil {
                let email=(args["email"] as? String ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                let password=args["password"] as? String ?? ""
                if action=="reset" {
                    guard let tmp=recovery,tmp.expires_at>Date().timeIntervalSince1970 else{throw ZiError("重置链接已过期，请重新申请。")}
                    try await api.updatePassword(password,login:tmp)
                    recovery=nil;stage="login";notice="密码已更新，请重新登录。"
                    _=try? await api.transport.request("auth/v1/logout?scope=local",[:],tmp.access_token)
                    return
                }
                let request=action=="login" ? nil : PendingMail(email:email,recovery:action=="recover")
                let auth=try await api.auth(action,email:email,password:password,mail:request)
                pending=request;recovery=nil
                if let auth {guard idle() else{throw SyncFailure.stale};pending=nil;try await login(auth);if args["automatic"] as? Bool==true {try await beginLoginSync()}}
                else {stage="verify";notice="请保持 ZiVoice 运行，在这台 Mac 打开邮件中的链接。"}
                return
            }
            let current=try await authenticated()
            if action=="choose",var pending=review,let conflict=pending.merge.conflicts.first,
               let remote=args["remote"] as? Bool {
                guard try pending.source==source(),args["id"] as? String==conflict.key else{throw SyncFailure.stale}
                pending.choices[conflict.key]=remote ? conflict.remote:conflict.local
                review=try plan(pending.reply,scope:pending.scope,choices:pending.choices);return
            }
            if action=="apply",let pending=review {try await commit(pending,login:current);return}
            if action=="remove" || action=="devices" {
                let target=UUID(uuidString:args["id"] as? String ?? "")
                guard action=="devices" || (target != nil && peers.contains{$0.id==target && !$0.current}) else{throw ProfileMerge.invalid}
                peers=try await client(try owner()).exchange(current,scope:SyncScope(),target:action=="remove" ? target:nil).devices
                return
            }
            let saved=try owner()
            var scope=saved?.scope ?? SyncScope()
            if action=="preview" {
                review=nil
                scope=SyncScope(words:args["words"] as? Bool==true,style:args["style"] as? Bool==true)
            } else {
                guard ["sync","auto"].contains(action),saved?.paused==false,review==nil else{throw ProfileMerge.invalid}
            }
            guard scope.any else{throw ZiError("请至少选择一类数据。")}
            try await synchronize(current,scope,incremental:action=="auto",preview:action=="preview")
        } catch SyncFailure.retryLogin {
            clearCopies();finishPair();partnerMethods=[];pairResult=nil;session=nil;currentMethod=nil;linked=nil;peers=[];review=nil;problem="登录已过期或设备已移除，请重新登录。"
            if var saved=try? owner(){saved.manualPause=saved.manualPause ?? saved.paused;saved.paused=true;saved.loginInvalidated=true;try? persist(saved)}
            try? UpgradeLogin.persist(nil,in:vault)
        } catch SyncFailure.stale {
            review=nil;problem="资料或录入状态已变化，请刷新后重新核对。"
            if action=="resolve"{dirty=true;syncGeneration=UUID();reconnect()}
        } catch let error as ZiError {problem=error.message}
        catch {
            problem="暂时无法同步，资料已在本机保留。请检查网络后重试。"
            if session != nil && ["begin","sync","auto","social","login","enable","resume","resolve"].contains(action) {dirty=true;reconnect()}
        }
    }

    private struct CopyV2:Codable {
        let profile:LocalProfile
        let issues:[WordConflict]?
        let resolved:[WordConflict]?
    }
    private var copies=[[String:Any]]()
    private var selectedCopy:[String:Any]?
    private var restoreGuard:Data?
    private var syncGeneration=UUID()
    private func clearCopies(){copies=[];selectedCopy=nil;restoreGuard=nil}
    private func prefix(_ uid:UUID)->String {"local-v2-"+project+"-"+uid.uuidString+"-"}
    private func saveCopy(_ reason:String,_ user:UUID)throws {
        let own=try owner()
        guard own==nil || (own?.user==user && own?.signedOut==false) else{throw ProfileMerge.invalid}
        let data=LocalProfile(store.state,seed:emptyMemory)
        let key=prefix(user)+[String(Int(Date().timeIntervalSince1970)),reason,String(data.memory.audit.lifetime.changed),
                     String(data.words.filter{!$0.deleted}.count),UUID().uuidString].joined(separator:":")
        let saved=CopyV2(profile:data,issues:own?.issues,resolved:own?.resolved)
        try store.retainOriginal(try encoder.encode(saved),key:key)
        clearCopies()
    }
    private func listCopies(_ user:UUID)throws {
        let key=prefix(user),legacy="premerge-"+user.uuidString+"-"
        let rows=try store.withBackups{db in try db.savedKeys(key)+db.savedKeys(legacy)}
        copies=rows.compactMap{ id->[String:Any]? in
            if id.hasPrefix(legacy){return ["id":id,"kind":"legacy"]}
            let fields=id.dropFirst(key.count).components(separatedBy:":")
            guard fields.count==5,let date=Double(fields[0]),let changes=Int(fields[2]),let words=Int(fields[3]) else{return nil}
            return ["id":id,"kind":fields[1],"date":date,"changes":changes,"words":words]
        }
    }
    private func copyAction(_ action:String,_ id:String,_ user:UUID)throws {
        guard var own=try owner(),own.user==user,!own.signedOut else{throw ProfileMerge.invalid}
        if action=="backup" {try saveCopy("manual",user);notice="已创建本机备份。"}
        if action=="backups" || action=="backup" {selectedCopy=nil;restoreGuard=nil;try listCopies(user);return}
        guard copies.contains(where:{$0["id"] as? String==id}),id.hasPrefix(prefix(user)) || id.hasPrefix("premerge-"+user.uuidString+"-") else{throw SyncFailure.stale}
        let bytes=try store.withBackups{try $0.savedData(id)}
        let item=id.hasPrefix(prefix(user)) ? try decoder.decode(CopyV2.self,from:bytes) :
            CopyV2(profile:try decoder.decode(LocalProfile.self,from:bytes),issues:nil,resolved:nil)
        let words=item.profile.words.filter{!$0.deleted}
        if action=="inspectBackup" {
            let current=store.state.terms.filter{!$0.deleted}
            let differences=Set(current.map(\.text)).symmetricDifference(words.map(\.text))
            selectedCopy=["id":id,"words":words.count,"changes":item.profile.memory.audit.lifetime.changed,
                "issues":item.issues?.count ?? 0,"difference":differences.count]
            restoreGuard=try source()
            return
        }
        guard action=="restore",selectedCopy?["id"] as? String==id,try source()==restoreGuard else{throw SyncFailure.stale}
        try saveCopy("restore",user)
        own.paused=true;own.manualPause=true;own.restored=true
        own.issues=item.issues;own.resolved=item.resolved
        own.base=SyncProfile();own.acknowledgedEdits=nil;own.needsInitialMerge=true
        let restoredIDs=Set(item.profile.words.map(\.id))
        own.termIDs=own.termIDs.filter{key,_ in restoredIDs.contains(key)}
        try persist(own,profile:item.profile)
        review=nil;dirty=false;syncGeneration=UUID()
        notice="已恢复到本机，恢复前资料已备份。同步已暂停，云端未变。"
        try listCopies(user)
    }
    private func reportScope(_ own:SyncOwner)async {
        guard api.installation != nil,let current=session,current.expires_at>Date().timeIntervalSince1970+90 else{return}
        if let response=try? await client(own).exchange(current,scope:SyncScope()){peers=response.devices}
    }
    private func beginLoginSync()async throws{
        guard let login=session else{throw SyncFailure.retryLogin}
        var saved=try owner() ?? SyncOwner(user:login.user.id,project:project)
        if try owner()==nil {
            saved.scope=SyncScope(words:true,style:true)
            saved.needsInitialMerge=true
            saved.manualPause=false
        }
        guard saved.manualPause==false,saved.scope.any else{
            notice="已保留本机原有的暂停设置。";return
        }
        if saved.last==nil && (try? owner())==nil {try saveCopy("first",login.user.id)}
        saved.paused=false
        try persist(saved)
        dirty=true
        guard idle() else{notice="空闲后会自动同步。";return}
        try await synchronize(login,saved.scope,incremental:false)
    }
    private func client(_ saved:SyncOwner?,profile:LocalProfile?=nil)->SyncAPI {
        var c=api
        c.pairEpoch=saved?.pairEpoch
        if c.installation != nil,let own=saved {
            let scope=own.scope
            let words=profile?.words ?? store.state.terms
            c.report=DeviceReport(words:scope.words,style:scope.style,paused:own.paused,
                items:scope.words ? words.lazy.filter{!$0.deleted}.count:nil,
                changes:scope.style ? (profile?.memory.audit ?? store.memory.audit).lifetime.changed:nil,
                issues:scope.words ? (own.issues?.count ?? 0):nil)
        }
        return c
    }
    private func resolve(_ args:[String:Any],_ login:Login)async throws{
        guard let saved=try owner(),!saved.paused,saved.scope.words,
              args["generation"] as? String==syncGeneration.uuidString,
              let id=args["id"] as? String,let issue=saved.issues?.first(where:{$0.key==id}),
              store.state.terms.contains(issue.local) else{throw SyncFailure.stale}
        let before=try source()
        let reply=try await client(saved).exchange(login,scope:saved.scope)
        guard idle(),try before==source(),reply.profile?.words.contains(issue.remote)==true else{throw SyncFailure.stale}
        var chosen:Term
        switch args["pick"] as? String {
        case "local":chosen=issue.local
        case "remote":chosen=issue.remote
        case "edit":
            guard let text=args["name"] as? String,let aliases=args["aliases"] as? [String],Set(aliases).count==aliases.count,
                  (2...40).contains(text.count),aliases.count<=8 else{throw ZiError("请填写 2–40 字的词条，误识别最多 8 行。")}
            chosen=Term(id:issue.local.id,text:text,source:"manual",aliases:aliases,modified:Date())
            try ProfileMerge.check(chosen)
        default:throw ProfileMerge.invalid
        }
        let proposal=try plan(reply,scope:saved.scope,choices:[id:chosen])
        guard proposal.merge.owner.resolved?.first?.key==id else{throw SyncFailure.stale}
        try saveCopy("conflict",login.user.id)
        try await commit(proposal,login:login)
    }


    private func synchronize(_ current:Login,_ scope:SyncScope,incremental:Bool,preview:Bool=false,retry:Bool=true)async throws {
        let saved=try owner()
        do {
            let before=try source()
            lastAttempt=Date()
            var reply=try await client(saved).exchange(current,scope:scope,expected:incremental && saved?.needsInitialMerge != true && !(dirty && scope.words && saved?.issues?.isEmpty==false) ? saved?.revision:nil)
            guard idle(),try before==source() else{dirty=true;throw SyncFailure.stale}
            peers=reply.devices
            if try handleTransition(saved,reply,scope){return}
            if reply.unchanged {
                guard dirty,let saved else{return}
                // Revision check proves the selected base is still current.
                // Receipts are appended locally and never truncated on expiry.
                var prior=SyncProfile()
                if scope.words {prior.words=saved.base.words}
                if scope.style {
                    let all=store.memory.audit.receipts ?? []
                    guard let n=saved.acknowledgedEdits,(0...all.count).contains(n) else{throw SyncFailure.stale}
                    prior.habits=saved.base.habits
                    prior.edits=Array(all.prefix(n))
                }
                reply=SyncReply(user:reply.user,revision:reply.revision,devices:reply.devices,unchanged:false,profile:prior,epoch:saved.pairEpoch,partner:saved.partner,principal:saved.principal)
            }
            let proposal=try plan(reply,scope:scope)
            if preview {review=proposal;return}
            try await commit(proposal,login:current)
        }catch SyncFailure.stale {
            dirty=true
            guard retry,!preview,idle() else{throw SyncFailure.stale}
            try await synchronize(current,scope,incremental:false,retry:false)
        }
    }
}

// Only called after the user initiates binding or recovery. System UI handles
// credentials. Cancellation must not open a second prompt or start browser login.
enum BindOwnerConfirmation {
    static func verify()async throws {
        let context=LAContext()
        context.localizedCancelTitle="取消"
        context.localizedFallbackTitle="使用 Mac 密码"
        defer{context.invalidate()}
        let reason="确认在这台 Mac 上关联或恢复 ZiVoice 的登录方式"
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,error:nil),
           context.biometryType == .touchID {
            do {
                if try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,localizedReason:reason){return}
                throw ZiError("本机确认未完成，原登录未变。")
            }catch let e as LAError where e.code == .userFallback || e.code == .biometryLockout {
                // Explicit fallback or OS lockout only.
            }catch{throw ZiError("本机确认未完成，原登录未变。")}
        }
        let password=LAContext()
        defer{password.invalidate()}
        guard password.canEvaluatePolicy(.deviceOwnerAuthentication,error:nil),
              (try? await password.evaluatePolicy(.deviceOwnerAuthentication,localizedReason:reason))==true
            else{throw ZiError("本机确认未完成，原登录未变。")}
    }
}
