// Run as main.swift against the app module, with no UI, network, keychain or live user files.
import Foundation
func check(_ ok:Bool,_ message:String){
    guard ok else {print("FAIL",message);exit(1)}
}
final class MemoryVault:SyncVault {
    var current:Login?
    func save(_ s:Login?)throws{current=s}
    func load()throws->Login?{current}
}
final class FakeAuth:AccountTransport {
    let uid=UUID()
    var other=false,enabled=true,spoof=false,ignore=false
    var ids:[String:UUID]=[:]
    var failAfterDelete=false
    var exchanges=0,deletes=0,links=0
    var destination="https://github.com/login/oauth/authorize?state=demo"
    var onExchange:(()->Void)?
    func request(_ path:String,_ data:[String:Any],_ bearer:String?)async throws->Data{
        func json(_ o:Any)throws->Data {try JSONSerialization.data(withJSONObject:o)}
        let address="example@example.com"
        if path=="auth/v1/settings" {return try json(["external":["apple":enabled,"google":enabled,"github":enabled]])}
        if path=="auth/v1/user" {
            if failAfterDelete && deletes==2 {throw SyncFailure.offline}
            check(bearer != nil,"missing session")
            if data["password"] != nil && !ignore{ids["email"]=UUID()}
            let list=ids.map{["user_id":uid.uuidString,"provider":$0.key,"identity_id":$0.value.uuidString,"identity_data":["email":address]] as [String:Any]}
            return try json(["id":(spoof ? UUID():uid).uuidString,"email":address,"email_confirmed_at":"verified","identities":list])
        }
        if path.hasPrefix("auth/v1/user/identities/authorize?"){
            check(bearer != nil && path.contains("code_challenge_method=s256") && path.contains("skip_http_redirect=true"),"link proof")
            links+=1
            return try json(["url":destination])
        }
        if path.hasPrefix("auth/v1/user/identities/") {
            check(bearer != nil,"delete authorization")
            let target=String(path.split(separator:"/").last!)
            guard let key=ids.first(where:{$0.value.uuidString.lowercased()==target})?.key else {throw ProfileMerge.invalid}
            ids.removeValue(forKey:key);deletes+=1
            return Data()
        }
        if path=="auth/v1/logout?scope=local"{return Data()}
        if path.contains("grant_type=pkce") || path.contains("grant_type=password"){
            if path.contains("pkce"){
                check((data["code_verifier"] as? String)?.count==72 && data["auth_code"] as? String=="sample","proof")
                onExchange?();onExchange=nil
            }
            exchanges+=1
            return try JSONEncoder().encode(Login(user:.init(id:other ? UUID():uid,email:address),access_token:"unit\(exchanges)",refresh_token:"ref\(exchanges)",expires_at:Date().timeIntervalSince1970+600))
        }
        check(false,"no profile exchange or unexpected request during authentication");throw ProfileMerge.invalid
    }
}
@MainActor func run()async throws {
    let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer{try? FileManager.default.removeItem(at:root)}
    let f=FakeAuth(),vault=MemoryVault()
    let store=try StateStore(directory:root,database:LocalDatabase(root))
    try store.addTerm("ZiVoice")
    var memory=ExpressionMemory()
    memory.events=[ExpressionEvent(date:Date(),reason:"",watched:true,changed:true,learned:false,hint:false,matched:false,reversed:false,closed:true)]
    memory.migrateAudit();try store.commitMemory(memory)
    let receipts=store.memory.audit.receipts
    let app=AccountSync(store:store,project:String(repeating:"z",count:20),api:SyncAPI(transport:f,device:"test"),vault:vault)
    app.activate()
    var starts=0
    let callback=PendingMail.redirect+"?code=sample"
    var redirect=callback
    app.authorize={url in
        starts+=1
        check(url.absoluteString.hasPrefix("https://"+app.project+".supabase.co/auth/v1/authorize?") || LoginMethod.github.permits(url),"unexpected browser")
        check(!url.absoluteString.contains("code_verifier") && !url.absoluteString.contains("unit"),"no credentials in URL")
        return URL(string:redirect)!
    }
    let uid=f.uid.uuidString
    func error()->Bool{(app.snapshot["error"] as? String)?.isEmpty==false}
    func doOp(_ op:String,_ key:String="",_ keep:String="",_ owner:String?=nil)async {
        await app.perform(op,["id":key,"owner":owner ?? uid,"confirmed":true,"keep":keep,"password":"simulated"])
    }
    await doOp("social","apple")
    check(error() && starts==0 && f.exchanges==0 && LoginMethod(rawValue:"apple")==nil,"unsupported even if enabled upstream")
    f.enabled=false;await doOp("social","google")
    check(starts==0 && error(),"disabled before UI")
    f.enabled=true
    var attempt=AuthorizationAttempt()
    let timedOut=attempt.start()
    check(attempt.consume(timedOut),"timeout wins")
    let next=attempt.start()
    check(!attempt.consume(timedOut) && attempt.consume(next) && !attempt.consume(next),"late callback rejected")
    let proof=PendingMail(email:"",recovery:false)
    do {
        _=try await app.api.completeAuthorization(URL(string:callback)!,proof:proof,now:proof.created.addingTimeInterval(300))
        check(false,"expired proof accepted")
    }catch is ZiError{}
    let original=app.authorize
    app.authorize={_ in throw CancellationError()}
    await doOp("social","google")
    check(error() && vault.current==nil && app.canSwitchVersion && f.exchanges==0,"cancelled browser")
    app.authorize=original
    print("PASS timeout, late or duplicate callback, browser cancellation")
    for url in [callback+"&code=b",callback+"#fragment","https://example.org/complete?code=sample",callback+"&error=cancel",PendingMail.redirect+"?error_code=identity_already_exists",PendingMail.redirect+"?code="]{
        redirect=url;await doOp("social","github");check(error() && vault.current==nil && f.exchanges==0,"reject invalid callback")
    }
    redirect=callback
    f.ids=["google":UUID()];f.spoof=true;await doOp("social","google");check(error() && vault.current==nil,"UID mismatch")
    f.ids=["google":UUID()];f.spoof=false;await doOp("social","github");check(error() && vault.current==nil,"missing provider")
    for key in ["github","google"] {
        f.ids=[key:UUID()]
        await doOp("social",key);check(!error() && app.snapshot["currentMethod"] as? String==key && vault.current?.user.id==f.uid,"social "+key)
        if key != "google"{await doOp("logout")}
    }
    print("PASS disabled, callbacks, UID mismatch, missing provider and two simulated logins")
    let token=vault.current?.access_token
    await doOp("bind","apple");check(error() && f.links==0,"unsupported bind")
    await doOp("unlink","google","apple");check(error() && f.deletes==0,"last method")
    await doOp("bind","github","",UUID().uuidString);check(error() && f.links==0,"stale owner")
    await doOp("bind","google");check(error() && f.links==0,"duplicate bind")
    f.ignore=true;await doOp("bind","email");check(error(),"password write without readback")
    f.ignore=false;await doOp("bind","email");check(!error(),"add email")
    f.ids["google"]=UUID();await doOp("bind","github");check(error() && f.links==0,"changed since displayed")
    let dest=f.destination
    f.destination="https://example.org/login/oauth/authorize"
    let before=starts;await doOp("bind","github");check(error() && starts==before,"provider destination")
    f.destination=dest;await doOp("methods")
    f.other=true;await doOp("bind","github");check(error() && vault.current?.access_token==token,"different account on return")
    f.other=false;await doOp("methods")
    f.onExchange={f.ids["github"]=UUID()}
    await doOp("bind","github");check(!error() && vault.current?.access_token==token,"same account")
    f.other=true;await doOp("unlink","github","email");check(error() && f.deletes==0,"another UID reauth")
    f.other=false;f.onExchange={f.ids["google"]=UUID()}
    await doOp("unlink","github","google");check(error() && f.deletes==0,"method changed during verification")
    await doOp("methods");await doOp("unlink","github","email");check(!error() && f.deletes==1,"email verification")
    f.failAfterDelete=true
    await doOp("unlink","email","google")
    check(error() && f.deletes==2 && app.snapshot["methods"]==nil,"unknown delete result stays unknown")
    f.failAfterDelete=false
    await doOp("methods")
    check(!error() && (app.snapshot["methods"] as? [[String:String]])?.count==1 && f.deletes==2,"reconcile without repeating deletion")
    print("PASS unlink, missing readback and reconciliation")

    await doOp("unlink","google","email");check(error() && f.deletes==2,"retain last method")
    check(store.memory.audit.receipts==receipts && store.state.terms.map(\.text)==["ZiVoice"],"preserve local profile")
    check(vault.current?.access_token==token && store.state.syncLedger==nil,"no automatic sync")
    let snapshot=try JSONSerialization.data(withJSONObject:app.snapshot)
    check(!String(decoding:snapshot,as:UTF8.self).contains(token!),"no session in UI")
    print("PASS bind, verify, stale identity, foreign account, last login, no sync or profile writes")
}
Task{@MainActor in do{try await run();exit(0)}catch{print("FAIL",type(of:error));exit(1)}}
RunLoop.main.run()
