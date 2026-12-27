import Foundation
import Security
import Network
import LocalAuthentication

protocol SyncVault {
    func save(_ session:Login?)throws
    func load()throws->Login?
}
struct AccountKeychain:SyncVault {
    let name:String
    func save(_ session:Login?)throws{
        if let session {try Credentials.write(try JSONEncoder().encode(session).base64EncodedString(),account:name)}
        else {try Credentials.removeNewTransactionItem(name)}
    }
    func load()throws->Login?{
        let context=LAContext();context.interactionNotAllowed=true
        let query:[String:Any]=[kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:Credentials.service,kSecAttrAccount as String:name,
            kSecReturnData as String:true,kSecMatchLimit as String:kSecMatchLimitOne,
            kSecUseAuthenticationContext as String:context]
        var item:CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary,&item)==errSecSuccess,
              let encoded=item as? Data,let data=Data(base64Encoded:encoded) else{return nil}
        return try JSONDecoder().decode(Login.self,from:data)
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
    private var busy=false, applying=false, dirty=false
    var canSwitchVersion:Bool { !busy && pending==nil && recovery==nil }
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
        var choices=[String:Bool]()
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
        let saved=try decoder.decode(SyncOwner.self,from:data)
        guard saved.project==project else{throw ZiError("此本机资料已关联其他项目。")}
        cached=(data,saved)
        return saved
    }
    static func configured(_ store:StateStore)->AccountSync? {
        guard let config=Project.configured,store.database != nil else{return nil}
        return AccountSync(store:store,project:config.ref,api:SyncAPI(transport:SupabaseTransport(project:config),device:SyncAPI.mac),
                           vault:AccountKeychain(name:"profile-v1-"+config.ref))
    }
    init(store:StateStore,project:String,api:SyncAPI,vault:SyncVault){
        self.store=store;self.project=project;self.api=api;self.vault=vault
    }
    func pauseLearningForLocalReset()throws {
        guard !busy else{throw ZiError("请等待同步完成。")}
        guard var saved=try owner(),!saved.signedOut else{return}
        review=nil
        saved.scope.style=false
        saved.base.habits=[]
        if !saved.scope.words {saved.paused=true}
        try persist(saved)
    }
    func activate(){
        store.onSyncChange={ [weak self] in self?.localChange() }
        guard let owned=try? owner(),!owned.signedOut else{return}
        if let restored=try? vault.load(),restored.user.id==owned.user{
            session=restored;dirty=true;wake()
        }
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
        guard scheduled==nil,!busy,idle(),session != nil,review==nil,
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
        path.pathUpdateHandler={ [weak self] state in
            guard state.status == .satisfied else{return}
            Task { @MainActor in
                guard let self,self.online != nil,Date().timeIntervalSince(self.lastAttempt)>3 else{return}
                self.online?.cancel();self.online=nil;self.wake()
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
        if let current=session {
            info["owner"]=current.user.id.uuidString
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
            store.state.syncLedger=try encoder.encode(next)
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
            try login(candidate,via:kind)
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
        if op=="methods" {return}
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


    private func login(_ result:Login,via method:LoginMethod = .email)throws{
        let own=try owner()
        guard own==nil || own?.user==result.user.id else{
            throw ZiError("本机已有其他账户的资料。请登录原账户，未读取或上传其数据。")
        }
        try vault.save(result)
        if var own,own.signedOut {
            guard let data=store.state.inactiveProfile else{throw ProfileMerge.invalid}
            own.signedOut=false;own.paused=true
            try persist(own,profile:decoder.decode(LocalProfile.self,from:data),swap:true)
        }
        if let own, !own.signedOut && !own.paused {
            var stopped=own;stopped.paused=true;try persist(stopped)
        }
        currentMethod=method;linked=nil;session=result;stage="login";notice="登录成功，请先确认同步范围。"
    }
    private func authenticated()async throws->Login {
        guard var current=session else{throw SyncFailure.retryLogin}
        if current.expires_at<Date().timeIntervalSince1970+90 {
            current=try await api.refresh(current)
            try vault.save(current);session=current
        }
        return current
    }
    private func logout()throws{
        stop()
        if var saved=try owner(),!saved.signedOut{
            let guest=try store.state.inactiveProfile.map{try decoder.decode(LocalProfile.self,from:$0)}
                ?? LocalProfile(DiskState())
            saved.paused=true;saved.signedOut=true
            try persist(saved,profile:guest,swap:true)
        }
        let old=session
        session=nil;currentMethod=nil;linked=nil;peers=[];review=nil;stage="login";dirty=false
        notice="已退出，原账户档案保留在本机。"
        try vault.save(nil)
        if let old {
            let channel=api.transport
            Task { _=try? await channel.request("auth/v1/logout?scope=local",[:],old.access_token) }
        }
    }
    private func source()throws->Data {try encoder.encode(LocalProfile(store.state,seed:emptyMemory))}
    private func plan(_ reply:SyncReply,scope:SyncScope,choices:[String:Bool]=[:])throws->Review {
        guard let remote=reply.profile,reply.user==session?.user.id else{throw ProfileMerge.invalid}
        let own=try owner() ?? SyncOwner(user:reply.user,project:project)
        guard !own.signedOut,own.user==reply.user,reply.revision>=own.revision else{throw ProfileMerge.invalid}
        let local=LocalProfile(store.state,seed:emptyMemory)
        let merge=try ProfileMerge(local:local,owner:own,remote:remote,scope:scope,choices:choices)
        let activeWords=Set(remote.words.lazy.filter{!$0.deleted}.map(\.id))
        let sharedWords=scope.words ? local.words.filter{!$0.deleted && activeWords.contains(merge.owner.termIDs[$0.id] ?? $0.id)}.count:0
        // Both inputs are unique by receipt ID and mergeStyle rejects conflicting payloads.
        let sharedEdits=scope.style ? (local.memory.audit.receipts?.count ?? 0)+remote.edits.count-merge.output.edits.count:0
        return Review(source:try encoder.encode(local),scope:scope,reply:reply,duplicates:(sharedWords,sharedEdits),merge:merge,choices:choices)
    }
    private func commit(_ proposed:Review,login:Login)async throws{
        guard proposed.merge.conflicts.isEmpty,proposed.reply.user==login.user.id,
              idle(),try proposed.source==source() else{review=nil;throw SyncFailure.stale}
        var next=proposed.merge.owner
        if next.last==nil || next.scope != (try? owner())?.scope {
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
                let ack=try await api.exchange(login,scope:changed,expected:revision,patch:patch)
                guard ack.revision==revision+1 else{throw SyncFailure.stale}
                revision=ack.revision
            }
        }
        guard idle(),try proposed.source==source() else{dirty=true;review=nil;throw SyncFailure.stale}
        next.revision=revision;next.last=Date();next.paused=false
        let notify=store.memory.audit.first==nil && proposed.merge.profile.memory.audit.first != nil
        try persist(next,profile:proposed.merge.profile)
        dirty=false;review=nil
        notice=notify ? "已累计 30 次修改，首次审查已生成。":"所选数据已同步。"
    }
    func perform(_ action:String,_ args:[String:Any])async {
        guard !busy else{return}
        guard idle() else{problem="请在口述与修改观察结束后再操作。";return}
        stop();busy=true;notice="";problem=""
        defer{
            busy=false
            if dirty && ["methods","bind","unlink"].contains(action) {wake()}
            if action != "auto" || !problem.isEmpty || !notice.isEmpty || review != nil {changed()}
        }
        do {
            if action=="social" || ["methods","bind","unlink"].contains(action) {
                // A failed browser exchange must not expire the existing session.
                do {
                    if action=="social" {try await socialLogin(args)}
                    else {try await identities(action,args,try await authenticated())}
                } catch SyncFailure.retryLogin {
                    problem="身份未验证，未切换账户。请刷新登录方式或重新登录。"
                } catch let e as ZiError {problem=e.message}
                  catch {problem="操作未完成，请检查网络并刷新登录方式。资料保留在本机。"}
                return
            }
            if action=="logout" {try logout();return}
            if action=="cancel" {review=nil;pending=nil;recovery=nil;stage="login";return}
            if action=="disable",var saved=try owner(),session != nil {
                guard !saved.signedOut else{throw ProfileMerge.invalid}
                switch args["id"] as? String {
                case "style": saved.scope.style=false
                case "words": saved.scope.words=false
                default:throw ProfileMerge.invalid
                }
                saved.paused = saved.paused || !saved.scope.any
                try persist(saved);review=nil;notice="已停止该项同步，已有副本保留。";return
            }
            if action=="pause",var saved=try owner(),session != nil {
                saved.paused=true;try persist(saved);review=nil;notice="已暂停同步，资料仍保留。";return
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
                if let auth {guard idle() else{throw SyncFailure.stale};pending=nil;try login(auth)}
                else {stage="verify";notice="请保持 ZiVoice 运行，在这台 Mac 打开邮件中的链接。"}
                return
            }
            let current=try await authenticated()
            if action=="choose",var pending=review,let conflict=pending.merge.conflicts.first,
               let remote=args["remote"] as? Bool {
                guard try pending.source==source(),args["id"] as? String==conflict.key else{throw SyncFailure.stale}
                pending.choices[conflict.key]=remote
                review=try plan(pending.reply,scope:pending.scope,choices:pending.choices);return
            }
            if action=="apply",let pending=review {try await commit(pending,login:current);return}
            if action=="remove" || action=="devices" {
                let target=UUID(uuidString:args["id"] as? String ?? "")
                guard action=="devices" || (target != nil && peers.contains{$0.id==target && !$0.current}) else{throw ProfileMerge.invalid}
                peers=try await api.exchange(current,scope:SyncScope(),target:action=="remove" ? target:nil).devices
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
            let before=try source()
            lastAttempt=Date()
            var reply=try await api.exchange(current,scope:scope,expected:action=="auto" ? saved?.revision:nil)
            guard idle(),try before==source() else{dirty=true;throw SyncFailure.stale}
            peers=reply.devices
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
                reply=SyncReply(user:reply.user,revision:reply.revision,devices:reply.devices,unchanged:false,profile:prior)
            }
            let proposal=try plan(reply,scope:scope)
            if action=="preview" || !proposal.merge.conflicts.isEmpty {review=proposal;return}
            try await commit(proposal,login:current)
        } catch SyncFailure.retryLogin {
            session=nil;currentMethod=nil;linked=nil;peers=[];review=nil;problem="登录已过期或设备已移除，请重新登录。"
            if var saved=try? owner(){saved.paused=true;try? persist(saved)}
            try? vault.save(nil)
        } catch SyncFailure.stale {
            review=nil;problem="数据或录入状态已变化，请重新核对后同步。"
        } catch let error as ZiError {problem=error.message}
        catch {
            problem="暂时无法同步，资料已在本机保留。请检查网络后重试。"
            if session != nil && ["sync","auto"].contains(action) {dirty=true;reconnect()}
        }
    }
}
