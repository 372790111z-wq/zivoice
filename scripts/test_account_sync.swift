import Foundation
func require(_ yes:Bool,_ msg:String) {
    if !yes {print("FAIL",msg);exit(1)}
}
final class TestVault:SyncVault {
    var value:Login?
    func save(_ session:Login?) throws {value=session}
    func load()throws->Login?{value}
}
final class TestCloud:AccountTransport {
    var user=UUID(),profile=SyncProfile(),rev=0,writes=0
    var offline=false, stale=false
    var lastPatch=Set<String>()
    var lastData=""
    func request(_ route:String,_ body:[String:Any],_ bearer:String?) async throws->Data{
        if offline {throw SyncFailure.offline}
        let encode=JSONEncoder()
        if route.contains("logout"){return Data()}
        if route.contains("signup") || route.contains("recover") {
            require(route.contains("redirect_to=") && (body["code_challenge"] as? String)?.count==43,"PKCE")
            return Data("{}".utf8)
        }
        if route.contains("grant_type=pkce"){
            require((body["code_verifier"] as? String)?.count==72,"verifier")
        }
        if route.contains("auth/"){
            return try encode.encode(Login(user:.init(id:user,email:"test@example.com"),access_token:"unit",refresh_token:"unit-refresh",expires_at:Date().timeIntervalSince1970+600))
        }
        require(route=="rest/v1/rpc/zv_exchange_v1","endpoint")
        require(bearer=="unit","session")
        let fields=body["scopes"] as! [String]
        if body["op"] as? String=="read",(body["expected"] as? Int)==rev {
            return try encode.encode(SyncReply(user:user,revision:rev,devices:[SyncDevice(id:UUID(),name:"Mac M5",current:true,seen:0)],unchanged:true,profile:nil))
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
        }
        var out=profile
        if !fields.contains("style"){out.edits=[];out.habits=[]}
        if !fields.contains("words"){out.words=[]}
        return try encode.encode(SyncReply(user:user,revision:rev,devices:[SyncDevice(id:UUID(),name:"Mac M5",current:true,seen:0)],unchanged:false,profile:op=="read" ? out:nil))
    }
}
@MainActor func exercise()async throws{
    let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer{try? FileManager.default.removeItem(at:root)}
    let cloud=TestCloud()
    func client(_ name:String,_ n:Int)throws->AccountSync{
        let dir=root.appendingPathComponent(name)
        let store=try StateStore(directory:dir,database:LocalDatabase(dir))
        var memory=ExpressionMemory()
        let events=(0..<n).map{_ in ExpressionEvent(date:Date(),reason:"禁止上传的原文",watched:true,changed:true,learned:false,hint:false,matched:false,reversed:false,closed:true)}
        memory.events=events;memory.migrateAudit()
        _=memory.learn(.conventional(.brief),app:"com.openai.codex",source:"禁止上传的原文")
        store.state.m5ShadowV1=memory
        try store.addTerm("GitHub")
        try store.addTerm(name)
        let c=AccountSync(store:store,project:"test",api:SyncAPI(transport:cloud,device:name),vault:TestVault())
        c.activate();return c
    }
    let a=try client("Mac M5",18),b=try client("Mac M6",12)
    let args:[String:Any]=["email":"test@example.com","password":"test-only"]
    let both:[String:Any]=["style":true,"words":true]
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
    try a.store.updateTerm(id:a.store.state.terms[0].id,text:"Git Hub")
    try b.store.updateTerm(id:b.store.state.terms[0].id,text:"Github Inc")
    await a.perform("sync",[:]);await b.perform("sync",[:])
    let review=b.snapshot["review"] as? [String:Any]
    require(review?["conflicts"] as? Int==1 && b.store.state.terms[0].text=="Github Inc","conflict")
    await b.perform("choose",["id":cloud.profile.words[0].id,"remote":true])
    await b.perform("apply",[:]);require(b.store.state.terms[0].text=="Git Hub","resolve")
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
