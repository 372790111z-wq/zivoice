import Foundation
func require(_ yes:Bool,_ msg:String) {
    if !yes {print("FAIL",msg);exit(1)}
}
final class TestVault:SyncVault {
    var value:Login?
    var delay=false
    func save(_ session:Login?) throws {value=session}
    func load()throws->Login?{if delay {Thread.sleep(forTimeInterval:0.4)};return value}
}
final class TestCloud:AccountTransport {
    var user=UUID(),profile=SyncProfile(),rev=0,writes=0
    var offline=false, stale=false, loseReceipt=false
    var lastPatch=Set<String>()
    var lastData=""
    var identities=["email":UUID()]
    var linking:String?
    var authRequests=0
    let peer=UUID()
    var devicesSeen=Set<UUID>()
    var name="Other",removed=false
    func request(_ route:String,_ body:[String:Any],_ bearer:String?) async throws->Data{
        if offline {throw SyncFailure.offline}
        let encode=JSONEncoder()
        if route.contains("logout"){return Data()}
        if route.contains("signup") || route.contains("recover") {
            require(route.contains("redirect_to=") && (body["code_challenge"] as? String)?.count==43,"PKCE")
            return Data("{}".utf8)
        }
        if route=="auth/v1/settings" {
            return try JSONSerialization.data(withJSONObject:["external":["google":true,"github":true,"email":true]])
        }
        if route=="auth/v1/user",body.isEmpty {
            let rows=identities.map{["identity_id":$0.value.uuidString,"user_id":user.uuidString,"provider":$0.key]}
            return try JSONSerialization.data(withJSONObject:["id":user.uuidString,"email":"test@example.com","email_confirmed_at":"yes","identities":rows])
        }
        if route.hasPrefix("auth/v1/user/identities/authorize?") {
            require(bearer=="unit","link with current session")
            let kind=route.contains("provider=github") ? "github":"google"
            linking=kind;authRequests+=1
            let url=kind=="github" ? "https://github.com/login/oauth/authorize":"https://accounts.google.com/o/oauth2/v2/auth"
            return try JSONSerialization.data(withJSONObject:["url":url])
        }
        if route.contains("grant_type=pkce"){
            if let kind=linking {identities[kind]=UUID();linking=nil}
            require((body["code_verifier"] as? String)?.count==72,"verifier")
        }
        if route.contains("auth/"){
            return try encode.encode(Login(user:.init(id:user,email:"test@example.com"),access_token:"unit",refresh_token:"unit-refresh",expires_at:Date().timeIntervalSince1970+600))
        }
        let current=(body["installation_id"] as? String).flatMap(UUID.init(uuidString:)) ?? user
        devicesSeen.insert(current)
        var devices=[SyncDevice(id:current,name:"Mac M5",current:true,seen:0)]
        if route.hasSuffix("_v3") {
            require(body["installation_id"] != nil && body["report"] != nil,"v2 report")
            if body["op"] as? String=="rename" {name=body["new_name"] as! String}
            if body["op"] as? String=="remove" {removed=true}
            if !removed {devices.append(SyncDevice(id:peer,name:name,current:false,seen:0))}
        } else {require(route=="rest/v1/rpc/zv_exchange_v1","endpoint")}
        require(bearer=="unit","session")
        let fields=body["scopes"] as! [String]
        if body["op"] as? String=="read",(body["expected"] as? Int)==rev {
            return try encode.encode(SyncReply(user:user,revision:rev,devices:devices,unchanged:true,profile:nil))
        }
        let op=body["op"] as! String
        if op=="write"{
            if stale || (body["expected"] as? Int) != rev {throw SyncFailure.stale}
            let patch=body["patch"] as! [String:Any]
            lastPatch=Set(patch.keys)
            let payload=try JSONSerialization.data(withJSONObject:patch)
            lastData=String(decoding:payload,as:UTF8.self)
            let data=try JSONSerialization.data(withJSONObject: ["words":[],"habits":[],"edits":[]] as [String:Any],options:[])
            var object=try JSONSerialization.jsonObject(with:data) as! [String:Any]
            object.merge(patch){_,v in v}
            let parsed=try JSONDecoder().decode(SyncProfile.self,from:JSONSerialization.data(withJSONObject:object))
            if fields.contains("style"){profile.habits=parsed.habits;profile.edits+=parsed.edits}
            if fields.contains("words"){profile.words=parsed.words}
            writes+=1;rev+=1
            if loseReceipt {loseReceipt=false;throw SyncFailure.offline}
        }
        var out=profile
        if !fields.contains("style"){out.edits=[];out.habits=[]}
        if !fields.contains("words"){out.words=[]}
        return try encode.encode(SyncReply(user:user,revision:rev,devices:devices,unchanged:false,profile:op=="read" ? out:nil))
    }
}
@MainActor func exercise()async throws{
    let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer{try? FileManager.default.removeItem(at:root)}
    let cloud=TestCloud()
    func client(_ name:String,_ n:Int,_ hub:TestCloud?=nil)throws->AccountSync{
        let dir=root.appendingPathComponent(name)
        let store=try StateStore(directory:dir,database:LocalDatabase(dir))
        var memory=ExpressionMemory()
        let events=(0..<n).map{_ in ExpressionEvent(date:Date(),reason:"禁止上传的原文",watched:true,changed:true,learned:false,hint:false,matched:false,reversed:false,closed:true)}
        memory.events=events;memory.migrateAudit()
        _=memory.learn(.conventional(.brief),app:"com.openai.codex",source:"禁止上传的原文")
        store.state.m5ShadowV1=memory
        try store.addTerm("GitHub")
        try store.addTerm(name)
        let c=AccountSync(store:store,project:String(repeating:"z",count:20),api:SyncAPI(transport:hub ?? cloud,device:name,installation:hub==nil ? nil:UUID()),vault:TestVault())
        c.activate(background:false);return c
    }
    let a=try client("Mac M5",18),b=try client("Mac M6",12)
    let args:[String:Any]=["email":"test@example.com","password":"test-only"]
    let both:[String:Any]=["style":true,"words":true]

    do {
        let hub=TestCloud()
        hub.identities["github"]=UUID()
        let m=try client("Alpha",18,hub),n=try client("Beta",12,hub),o=try client("Gamma",0,hub)
        let auth:[String:Any]=["owner":hub.user.uuidString]
        let sign=args.merging(["automatic":true]){_,v in v}
        let callback=URL(string:PendingMail.redirect+"?code=test")!
        m.authorize={_ in callback}
        hub.loseReceipt=true
        await m.perform("social",["automatic":true,"id":"github"])
        require(hub.writes==1 && hub.profile.edits.count==18 && m.snapshot["pending"] as? Bool==true,"lost auto acknowledgement")
        await m.perform("auto",[:])
        require(hub.writes==1 && m.snapshot["active"] as? Bool==true,"retry auto")
        var shared=n.store.memory
        shared.acceptReceipts(Array(hub.profile.edits.prefix(4)))
        try n.store.commitMemory(shared)
        await n.perform("login",sign)
        await o.perform("login",sign)
        for c in [m,n,o] {await c.perform("sync",auth)}
        require(hub.devicesSeen.count==3,"distinct installations")
        let fixed=hub.writes
        for c in [n,m,o] {
            await c.perform("sync",auth)
            require(c.store.memory.audit.lifetime.changed==30 && c.store.state.terms.count==4,"multi count")
        }
        require(fixed==hub.writes,"three machines do not bounce")
        await o.perform("logout",[:]);await o.perform("login",sign)
        require(hub.writes==fixed && o.snapshot["active"] as? Bool==true,"repeat login")
        let mine=m.store.state.terms[0].id,theirs=n.store.state.terms[0].id
        try m.store.updateTerm(id:mine,text:"GitHub A")
        try n.store.updateTerm(id:theirs,text:"GitHub B")
        try n.store.addTerm("SQLite")
        await m.perform("sync",auth);await n.perform("sync",auth)
        require((n.snapshot["issues"] as? [Any])?.count==1 && hub.profile.words.contains{$0.text=="SQLite"},"unrelated words continue")
        let key=hub.profile.words.first{$0.text=="GitHub A"}!.id
        var edit:[String:Any]=["owner":hub.user.uuidString,"id":key,"pick":"edit","name":"GitHub","aliases":[String](),"generation":n.snapshot["generation"]!]
        let disk=try JSONDecoder().decode(SyncOwner.self,from:n.store.state.syncLedger!)
        require(disk.paused && !disk.base.words.contains{$0.id==key} && n.snapshot["active"] as? Bool==true,"legacy downgrade guard")
        await n.perform("defer",edit)
        await n.perform("auto",[:])
        require((n.snapshot["issues"] as? [Any])?.count==1,"pending survives")
        try m.store.updateTerm(id:mine,text:"GitHub C");await m.perform("sync",auth)
        edit["generation"]=n.snapshot["generation"]!
        await n.perform("resolve",edit)
        require(hub.profile.words.contains{$0.text=="GitHub C"},"concurrent update protected")
        await n.perform("sync",auth)
        edit["generation"]=n.snapshot["generation"]!
        await n.perform("resolve",edit)
        require((n.snapshot["resolved"] as? [Any])?.count==1 && hub.profile.words.contains{$0.text=="GitHub"},"manual selection")
        await n.perform("backup",auth)
        let backups=n.snapshot["backups"] as! [[String:Any]]
        require(Set(backups.compactMap{$0["kind"] as? String}).isSuperset(of:["first","conflict","manual"]),"local copies")
        var restore:[String:Any]=["owner":hub.user.uuidString,"id":backups.first{$0["kind"] as? String=="manual"}!["id"]!,"confirmed":true]
        await n.perform("inspectBackup",restore)
        try n.store.addTerm("LocalAfter")
        await n.perform("restore",restore)
        require(n.store.state.terms.contains{$0.text=="LocalAfter"},"stale restore refused")
        let prior=n.store.state.terms,remote=hub.profile
        await n.perform("inspectBackup",restore);await n.perform("restore",restore)
        require(n.store.state.terms.count==prior.count-1 && n.snapshot["active"] as? Bool==false && remote==hub.profile,"local restore")
        let after=n.snapshot["backups"] as! [[String:Any]]
        restore["id"]=after.first{$0["kind"] as? String=="restore"}?["id"]
        await n.perform("inspectBackup",restore);await n.perform("restore",restore)
        require(n.store.state.terms==prior && hub.profile==remote,"undo local restore")
        await n.perform("logout",[:]);await n.perform("login",sign)
        require(n.snapshot["active"] as? Bool==false && hub.profile==remote,"pause survives relogin")
        await n.perform("resume",auth)
        require(hub.profile.words.contains{$0.text=="LocalAfter"} && hub.profile.edits.count==30,"resume without duplicates")
        for c in [m,o] {await c.perform("sync",auth)}
        let delayed=TestVault()
        delayed.value=(n.vault as! TestVault).value;delayed.delay=true
        let blocked=AccountSync(store:n.store,project:n.project,api:n.api,vault:delayed)
        let start=Date()
        blocked.activate()
        require(-start.timeIntervalSinceNow<0.2 && blocked.snapshot["restoring"] as? Bool==true && blocked.snapshot["owner"]==nil,"keychain off startup path")
        await blocked.perform("cancel",[:])
        try await Task.sleep(nanoseconds:550_000_000)
        require(blocked.snapshot["restoring"]==nil && blocked.snapshot["owner"]==nil,"late keychain result discarded")
        blocked.activate()
        try await Task.sleep(nanoseconds:550_000_000)
        require(blocked.snapshot["owner"] as? String==hub.user.uuidString,"background restore")
        blocked.idle={false}
        n.activate(background:false)
        print("PASS nonblocking launch, delayed sign-in cancellation and background resume")
        let deleted=n.store.state.terms.first{$0.text=="SQLite"}!
        try n.store.setTermDeleted(id:deleted.id,deleted:true)
        try n.store.addTerm("SQLite")
        await n.perform("sync",auth)
        for c in [m,o] {
            await c.perform("sync",auth)
            require(c.snapshot["error"] as? String=="" && c.store.state.terms.filter{!$0.deleted && $0.text=="SQLite"}.count==1 && c.store.state.terms.contains{$0.id==deleted.id && $0.deleted},"recreate")
            hub.profile.words.reverse();hub.rev+=1
        }
        var testPolicy=SyncRetry()
        require(testPolicy.accept(online:true),"first retry")
        for _ in 0..<30 {require(!testPolicy.accept(online:true),"no timeout loop")}
        require(!testPolicy.accept(online:false) && testPolicy.accept(online:true),"recover after reconnect")
        print("PASS downgrade guard, distinct devices, reversed tombstone order, bounded retry and reconnection")
        let target=hub.peer.uuidString
        var action:[String:Any]=["owner":hub.user.uuidString,"id":target,"name":"Studio"]
        await n.perform("rename",action);require(hub.name=="Studio","rename")
        await n.perform("remove",action);require(!hub.removed,"confirmation needed")
        action["confirmed"]=true;action["id"]=n.api.installation!.uuidString
        await n.perform("remove",action);require(!hub.removed,"self removal")
        action["id"]=target;action["owner"]=UUID().uuidString
        await n.perform("remove",action);require(!hub.removed,"foreign owner")
        action["owner"]=hub.user.uuidString
        await n.perform("remove",action);require(hub.removed,"remove peer")
        print("PASS v2 three clients, 18+16-4, auto retry, stale edit, deferred conflict, backup/restore/undo, pause, rename/remove")
    }

    // First upload reached the server, but the response was lost. Reopen the
    // database and try the same address with a different user identifier.
    do {
        let lost=TestCloud(), vault=TestVault()
        let folder=root.appendingPathComponent("interrupted")
        func start()throws->AccountSync {
            let store=try StateStore(directory:folder,database:LocalDatabase(folder))
            let c=AccountSync(store:store,project:String(repeating:"z",count:20),api:SyncAPI(transport:lost,device:"test"),vault:vault)
            c.activate(background:false)
            return c
        }
        let first=try start()
        try first.store.addTerm("KeepThisTerm")
        var memory=ExpressionMemory()
        memory.acceptReceipts(Array(a.store.memory.audit.receipts!.prefix(1)))
        try first.store.commitMemory(memory)
        await first.perform("login",args)
        await first.perform("preview",both)
        require(first.store.state.syncLedger==nil && lost.writes==0,"preview must not reserve a profile")
        lost.loseReceipt=true
        await first.perform("apply",[:])
        require(lost.writes==1 && lost.profile.edits.count==1 && first.snapshot["active"] as? Bool==false,"lost acknowledgment")
        let resumed=try start()
        require(resumed.snapshot["bound"] as? Bool==true && resumed.snapshot["active"] as? Bool==false,"first write reserved before response")
        await resumed.perform("logout",[:])
        let uid=lost.user;lost.user=UUID()
        await resumed.perform("login",args)
        require(resumed.snapshot["owner"]==nil && resumed.store.state.terms.isEmpty && resumed.store.memory.audit.lifetime.changed==0,"unknown write never changes owner")
        lost.user=uid
        await resumed.perform("login",args);await resumed.perform("preview",both);await resumed.perform("apply",[:])
        require(resumed.snapshot["active"] as? Bool==true && lost.writes==1 && resumed.store.memory.audit.lifetime.changed==1 && resumed.store.state.terms.count==1,"safe retry after lost acknowledgment")
        print("PASS interrupted first upload, restart, different UID, original owner retry")
    }
    let mail=try client("Mail",1)
    let callback=URL(string:PendingMail.redirect+"?code=test")!
    await mail.perform("signup",args)
    require(!mail.canSwitchVersion,"pending mail holds restart")
    await mail.acceptLink(URL(string:"com.zivoice.desktop://other/complete?code=test")!)
    await mail.acceptLink(URL(string:PendingMail.redirect+"?code=1&code=2")!)
    require(mail.snapshot["stage"] as? String=="verify","reject foreign and ambiguous URL")
    await mail.acceptLink(callback)
    require(mail.snapshot["stage"] as? String=="login" && mail.snapshot["email"] as? String=="","verification is not login")
    await mail.perform("recover",args)
    await mail.perform("cancel",[:])
    require(mail.canSwitchVersion,"cancellation releases restart")
    await mail.acceptLink(callback)
    require(mail.snapshot["stage"] as? String=="login","cancelled recovery")
    await mail.perform("recover",args)
    await mail.acceptLink(callback)
    require(mail.snapshot["stage"] as? String=="reset","recovery")
    await mail.perform("reset",args)
    require(mail.snapshot["stage"] as? String=="login","reset")
    print("PASS simulated PKCE callback, cancellation and reset")
    await a.perform("login",args)
    await a.perform("preview",both)
    require(cloud.writes==0,"no upload before confirmation")
    await a.perform("cancel",[:]);await a.perform("apply",[:]);require(cloud.writes==0,"cancel")
    await a.perform("preview",["words":true]);await a.perform("apply",[:])
    require(cloud.lastPatch==["words"] && cloud.writes==1,"words only")
    await a.perform("preview",both);await a.perform("apply",[:])
    require(cloud.profile.edits.count==18 && cloud.profile.habits.count==1,"first merge")
    require(!cloud.lastData.contains("禁止上传") && !cloud.lastData.contains("com.openai") && !cloud.lastData.contains("salt") && !cloud.lastData.contains("records"),"data minimization")
    var shared=b.store.memory
    shared.acceptReceipts(Array(cloud.profile.edits.prefix(4)))
    try b.store.commitMemory(shared)
    require(b.store.memory.audit.lifetime.changed==16,"four shared edits")
    await b.perform("login",args);await b.perform("preview",both)
    let counts=b.snapshot["review"] as? [String:Any]
    require(counts?["duplicateEdits"] as? Int==4 && counts?["duplicateWords"] as? Int==1,"matching receipts and terms")
    require(counts?["editsTotal"] as? Int==30,"18 and 16 with four shared")
    await b.perform("apply",[:])
    require(cloud.profile.edits.count==30 && cloud.profile.words.count==3,"overlap")
    await a.perform("sync",[:])
    let writes=cloud.writes
    for _ in 0..<3{await b.perform("sync",[:]);await a.perform("sync",[:])}
    require(a.store.memory.audit.lifetime.changed==30 && b.store.memory.audit.first?.changed==30,"audit exactly once")
    require(a.store.memory.habits.first?.evidence.count==2 && cloud.writes==writes,"idempotent")
    let key=cloud.user.uuidString
    let savedReceipts=a.store.memory.audit.receipts
    let savedTerms=a.store.state.terms
    let savedLedger=a.store.state.syncLedger
    let syncedProfile=cloud.profile
    a.authorize={_ in callback}
    await a.perform("methods",["owner":key])
    for method in ["google","github"] {
        let bind:[String:Any]=["id":method,"owner":key,"confirmed":true]
        await a.perform("bind",bind)
        require(a.snapshot["error"] as? String=="" && cloud.identities[method] != nil,"add method to same UID")
        await a.perform("bind",bind)
        require(a.snapshot["error"] as? String != "","second bind refused")
        require(a.store.state.syncLedger==savedLedger && a.store.memory.audit.receipts==savedReceipts,"bind preserved receipts and sync state")
    }
    require(cloud.authRequests==2 && cloud.writes==writes,"no extra authorization or upload")
    for method in ["github","google","email","google"] {
        await a.perform("logout",[:])
        if method=="github" {try a.store.addTerm("GuestOnly")}
        require(a.store.state.terms.map(\.text)==["GuestOnly"],"guest data isolated")
        let uid=cloud.user
        cloud.user=UUID()
        await a.perform("social",["id":"github"])
        require(a.snapshot["owner"]==nil && a.store.state.terms.map(\.text)==["GuestOnly"],"same email different UID rejected")
        cloud.user=uid
        if method=="email" {await a.perform("login",args)}
        else {await a.perform("social",["id":method])}
        require(a.snapshot["owner"] as? String==key && a.snapshot["active"] as? Bool==false,"restored original UID, no upload")
        require(a.store.memory.audit.receipts==savedReceipts && a.store.state.terms==savedTerms,"restored same receipts and terms")
        await a.perform("preview",both)
        let check=a.snapshot["review"] as? [String:Any]
        require(check?["duplicateEdits"] as? Int==30 && check?["editsTotal"] as? Int==30,"account replay preview")
        await a.perform("apply",[:])
        require(a.snapshot["active"] as? Bool==true && a.store.memory.audit.lifetime.changed==30,"account replay active")
        require(cloud.profile==syncedProfile && cloud.writes==writes,"stable remote data")
    }
    print("PASS email + Google + GitHub alternating, same-email foreign UID, 30 stable receipts, guest isolation")
    try a.store.updateTerm(id:a.store.state.terms[0].id,text:"Git Hub")
    try b.store.updateTerm(id:b.store.state.terms[0].id,text:"Github Inc")
    await a.perform("sync",[:]);await b.perform("sync",[:])
    require((b.snapshot["issues"] as? [Any])?.count==1 && b.store.state.terms[0].text=="Github Inc","conflict")
    await b.perform("resolve",["owner":key,"generation":b.snapshot["generation"]!,"id":cloud.profile.words[0].id,"pick":"remote"])
    require(b.store.state.terms[0].text=="Git Hub","resolve")
    cloud.offline=true
    try a.store.addTerm("SQLite")
    await a.perform("sync",[:]);require(!cloud.profile.words.contains{$0.text=="SQLite"},"offline")
    cloud.offline=false;cloud.stale=true
    await a.perform("sync",[:]);require(a.store.state.terms.contains{$0.text=="SQLite"},"stale write retained")
    cloud.stale=false;await a.perform("sync",[:])
    require(cloud.profile.words.contains{$0.text=="SQLite"},"retry")
    await b.perform("pause",[:]);await b.perform("sync",[:]);require(!b.store.state.terms.contains{$0.text=="SQLite"},"pause")
    await b.perform("logout",[:]);require(b.store.state.terms.isEmpty,"signout isolation")
    let first=cloud.user;cloud.user=UUID()
    await b.perform("login",args);require(b.snapshot["email"] as? String=="","wrong account")
    cloud.user=first;await b.perform("login",args)
    require(b.store.memory.audit.lifetime.changed==30 && b.snapshot["active"] as? Bool==false,"restore paused")
    await b.perform("preview",both);try b.store.addTerm("WebKit");await b.perform("apply",[:])
    require(b.store.state.terms.contains{$0.text=="WebKit"} && !cloud.profile.words.contains{$0.text=="WebKit"},"stale preview")
    await a.perform("disable",["id":"words"])
    try a.store.addTerm("PrivateTerm")
    await a.perform("sync",[:])
    require(!cloud.profile.words.contains{$0.text=="PrivateTerm"},"disable applies immediately")
    let current=cloud.profile
    cloud.profile.words.append(Term(text:"\n"))
    await b.perform("preview",both)
    require(b.snapshot["review"]==nil,"invalid term rejected")
    cloud.profile=current
    require(Project(ref:String(repeating:"z",count:20),key:"sb_secret_example")==nil,"server-only key")
    let zero=try client("NewMac",0)
    zero.store.state.m5ShadowV1=nil
    await zero.perform("login",args);await zero.perform("preview",both)
    require(zero.snapshot["review"] != nil,"first use with no existing learning profile")
    await zero.perform("apply",[:])
    require(zero.store.memory.audit.lifetime.changed==30,"empty profile merge")
    var latest=zero.store.memory
    latest.acceptReceipts([EditReceipt(ExpressionEvent(date:Date(),reason:"",watched:true,changed:true,learned:false,hint:false,matched:false,reversed:false,closed:true))!])
    try zero.store.commitMemory(latest)
    await zero.perform("auto",[:])
    require(cloud.profile.edits.count==31 && cloud.lastPatch==["edits","habits"],"incremental sync only")
    let eventPatch=try JSONSerialization.jsonObject(with:Data(cloud.lastData.utf8)) as! [String:Any]
    require((eventPatch["edits"] as? [Any])?.count==1,"one new receipt")
    print("PASS two clients, privacy, consent, conflict, duplicate, 30 threshold, pause, offline, stale, signout, rebind")
}
Task{@MainActor in do{try await exercise();exit(0)}catch{print("FAIL",type(of:error));exit(1)}}
RunLoop.main.run()
