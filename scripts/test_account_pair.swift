// Run as main.swift with the app module. RPC traffic is JSON over a pipe to an ephemeral PGlite instance.
import Foundation
import Security
func check(_ condition:Bool,_ name:String)throws{if !condition {throw ZiError("failed "+name)}}
final class FakeVault:SyncVault{
 var needsPermission=false
 var misses=0
 var value:Login?
 var expectQuiet=false,failSave=false
 func save(_ v:Login?)throws{
  if expectQuiet {
   var allowed=DarwinBoolean(true)
   try check(SecKeychainGetUserInteractionAllowed(&allowed)==errSecSuccess && !allowed.boolValue,"silent write guard")
  }
  if failSave {throw VaultReadFailure.userPermission}
  value=v
 }
 func load()throws->Login?{if needsPermission {throw VaultReadFailure.userPermission};if misses>0{misses-=1;return nil};return value}
}
final class PipeRPC:AccountTransport {
 var invalidateNext=false
 let lock=NSLock()
 let process=Process(),send=Pipe(),receive=Pipe()
 init() throws{
  process.executableURL=URL(fileURLWithPath:"/usr/bin/env");process.arguments=["node","dbtest/pipe.mjs"]
  process.standardOutput=receive;process.standardInput=send;try process.run()
 }
 func request(_ route:String,_ args:[String:Any],_ token:String?)async throws->Data{
  if invalidateNext {invalidateNext=false;throw SyncFailure.retryLogin}
  return try transact(route,args,token)
 }
 private func transact(_ route:String,_ args:[String:Any],_ token:String?)throws->Data{
  lock.lock();defer{lock.unlock()}
  var line=try JSONSerialization.data(withJSONObject:[route,args,token ?? ""])
  line.append(10)
  try send.fileHandleForWriting.write(contentsOf:line)
  var bytes=Data()
  repeat{
   let block=receive.fileHandleForReading.availableData
   guard !block.isEmpty else{throw ZiError("pipe closed")}
   bytes.append(block)
  }while bytes.last != 10
  if let error=(try JSONSerialization.jsonObject(with:bytes) as? [String:Any])?["fault"] as? String {throw ZiError(error)}
  return bytes
 }
}
@MainActor func run()async throws{
 let left=SyncProfile(habits:[ExpressionHabit(rule:.layout(boundary:.sentence,presentation:.line))])
 let right=SyncProfile(habits:[ExpressionHabit(rule:.layout(boundary:.sentence,presentation:.paragraph)),ExpressionHabit(rule:.layout(boundary:.sentence,presentation:.bullets))])
 let one=try PairSelection(left,right,[:])
 try check(one.diff.count==1 && one.output.habits.count==1,"one choice per dimension")
 let two=try PairSelection(left,right,[one.diff[0].key:true])
 try check(two.output.habits.count==2 && !two.output.habits.contains{$0.rule==left.habits[0].rule},"right group retained")
 let net=try PipeRPC()
 defer{net.send.fileHandleForWriting.closeFile()}
 let root=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
 defer{try? FileManager.default.removeItem(at:root)}
 func client(_ name:String,_ github:Bool)throws->AccountSync{
  let dir=root.appendingPathComponent(name)
  let store=try StateStore(directory:dir,database:LocalDatabase(dir))
  try store.addTerm(github ? "ZiVoice":"Zivoice")
  try store.addTerm(github ? "Alpha":"Beta")
  try store.addTerm("Shared")
  var mem=ExpressionMemory()
  mem.events=(0..<(github ? 3:4)).map{_ in ExpressionEvent(date:Date(),reason:"never-transfer",watched:true,changed:true,learned:false,hint:false,matched:false,reversed:false,closed:true)}
  mem.migrateAudit()
  _=mem.learn(.conventional(github ? .brief:.expanded),app:"com.openai.codex",source:"never-transfer")
  store.state.m5ShadowV1=mem
  let sync=AccountSync(store:store,project:String(repeating:"z",count:20),api:SyncAPI(transport:net,device:"Mac",installation:UUID()),vault:FakeVault())
  sync.authorize={url in URL(string:PendingMail.redirect+"?code="+(url.absoluteString.contains("github") ? "github":"google"))!}
  sync.activate(background:false)
  return sync
 }
 let a=try client("a",true),b=try client("b",false)
 func act(_ c:AccountSync,_ op:String,_ id:String="",_ extra:[String:Any]=[:],fail:Bool=false)async throws{
  var args=extra;args["id"]=id;args["owner"]=c.snapshot["owner"]
  args["flow"]=(c.snapshot["pairFlow"] as? [String:Any])?["id"]
  await c.perform(op,args)
  let err=c.snapshot["error"] as? String ?? ""
  try check(err.isEmpty != fail,op+" "+err)
 }
 try await act(a,"social","github",["automatic":true])
 try await act(b,"social","google",["automatic":true])
 try await act(a,"pairStart","google",["first":"github"])
 try await act(a,"pairPreview",fail:true)
 try check(a.snapshot["partner"]==nil,"dual required")
 func verify(_ split:Bool)async throws{
  try await act(a,"pairStart","google",["first":"github","split":split])
  try await act(a,"pairVerify","1")
  try await act(a,"pairPreview")
  let serial=String(data:try JSONSerialization.data(withJSONObject:a.snapshot),encoding:.utf8)!
  try check(!serial.contains("never-transfer") && !serial.contains("access_token") && !serial.contains("ticket"),"bridge privacy")
 }
 try await act(a,"pairStart","google",["first":"github"])
 try await act(a,"pairCancel")
 try check(a.snapshot["pairFlow"]==nil,"local cancel")
 let initial=try a.vault.load()!
 var prompts=0,visits=0
 a.confirmOwner={prompts+=1;throw ZiError("cancel")}
 a.authorize={url in
   visits+=1
   try check(url.absoluteString.contains("provider=google"),"only Google")
   return URL(string:PendingMail.redirect+"?code=google")!
 }
 try await act(a,"methods")
 let confirmed:[String:Any]=["confirmed":true]
 try await act(a,"bind","google",confirmed)
 try check(a.snapshot["pairFlow"] != nil && prompts==0 && visits==1,"one Google login, no prompt")
 try await act(a,"pairCancel")
 _=try await net.request("fixture/age",[:],initial.access_token)
 try await act(a,"bind","google",confirmed,fail:true)
 try check(prompts==1 && visits==1 && a.snapshot["pairFlow"]==nil,"cancel before browser")
 a.confirmOwner={prompts+=1}
 try await act(a,"bind","google",confirmed)
 try check(prompts==2 && visits==2,"one local confirmation, one additional provider")
 let kept=try a.vault.load()
 try check(kept?.access_token==initial.access_token && !a.canSwitchVersion,"primary still retained")
 a.authorize={url in URL(string:PendingMail.redirect+"?code="+(url.absoluteString.contains("github") ? "github":"google"))!}
 print("PASS fresh and aged sign-in, one OAuth, cancel before third party, no primary logout")

 guard let flow=a.snapshot["pairFlow"] as? [String:Any],let issues=flow["issues"] as? [[String:String]] else{throw ZiError("preview")}
 try check(issues.count==2,"dictionary and habit conflicts \(issues.count)")
 try await act(a,"pairCommit","",["confirmed":true],fail:true)
 for item in issues {try await act(a,"pairChoose",item["key"]!,["second":true])}
 try await act(a,"pairCommit","",["confirmed":true])
 try check(a.store.memory.audit.lifetime.changed==7 && a.store.state.terms.count==4,"union")
 try check(a.store.state.terms.contains{$0.text=="Zivoice"} && a.store.memory.habits.contains{$0.rule == .conventional(.expanded)},"choices")
 try await act(a,"pairDone")
 try await act(a,"sync")
 try b.store.addTerm("OfflineOnly")
 var offline=b.store.memory
 try check(offline.learn(.resultFirst,app:"com.openai.codex",source:"never-transfer-offline") != nil,"offline learning fixture")
 b.store.state.m5ShadowV1=offline
 try await act(b,"sync")
 try check(b.store.memory.audit.lifetime.changed==7 && b.store.state.terms.count==5,"second device")
 try await act(b,"resume")
 try await act(a,"sync")
 try check(a.store.state.terms.contains{$0.text=="OfflineOnly"} && a.store.memory.habits.contains{$0.rule == .resultFirst},"offline upload and readback")
 try await act(a,"logout")
 try await act(a,"social","google",["automatic":true])
 try check(a.store.memory.audit.lifetime.changed==7,"alternate login")
 try await act(a,"logout");try await act(a,"social","github",["automatic":true])
 try await verify(true)
 try await act(a,"pairCommit","",["confirmed":true])
 try check(a.store.memory.audit.lifetime.changed==3 && a.store.state.terms.count==3 && a.snapshot["active"] as? Bool==false,"original restored")
 try await act(a,"pairDone");try await act(a,"backups")
 try check((a.snapshot["backups"] as? [[String:Any]] ?? []).contains{$0["kind"] as? String=="beforeSplit"},"snapshot retained")
 let guest=try client("new",true)
 try guest.store.addTerm("FreshLocal")
 try await act(guest,"social","github",["automatic":true])
 try check(guest.store.state.terms.contains{$0.text=="FreshLocal"} && guest.store.memory.audit.lifetime.changed==6,"first login after split")
 try await act(guest,"pairStart","google",["first":"github"])
 try guest.pauseLearningForLocalReset()
 try check(guest.snapshot["pairFlow"]==nil,"reset cancels draft")
 let other=try client("fresh",true)
 try await act(other,"social","github",["automatic":true])
 let original=try other.vault.load()
 try await act(other,"methods")
 other.authorize={_ in URL(string:PendingMail.redirect+"?code=fresh")!}
 try await act(other,"bind","google",confirmed)
 try check(other.snapshot["pairFlow"]==nil && other.snapshot["partner"] != nil && other.snapshot["pairResult"]==nil,"new identity, no merge prompt")
 try await act(other,"methods")
 try check(other.snapshot["partnerMethods"] as? [String]==["google"],"registered provider")
 let cold=AccountSync(store:other.store,project:other.project,api:other.api,vault:other.vault)
 cold.activate(background:false)
 let recovered=try cold.vault.load()
 try check(cold.restoredForUpgrade && recovered?.access_token==original?.access_token && cold.snapshot["owner"] as? String==original?.user.id.uuidString,"restore primary")
 let locked=FakeVault();locked.needsPermission=true
 var keychainPrompts=0
 let silent=await UpgradeLogin.restore(other.vault){keychainPrompts+=1;return nil}
 try check(silent?.user.id==original?.user.id && keychainPrompts==0,"silent success avoids UI")
 async let unattendedRead=UpgradeLogin.restore(locked,confirm:nil)
 let cancelled=await UpgradeLogin.restore(locked){keychainPrompts+=1;throw VaultReadFailure.userPermission}
 let unattendedResult=await unattendedRead
 try check(cancelled==nil && unattendedResult==nil && keychainPrompts==1,"unattended or cancelled")
 let confirmedRead=await UpgradeLogin.restore(locked){keychainPrompts+=1;return original}
 try check(confirmedRead?.user.id==original?.user.id && keychainPrompts==2 && !ZiVoicePaths.confirmUpgradeLogin,"one approved attempt")
 print("PASS no prompt on success, silent refusal, one confirmation, cancellation without retry")
 let refreshed=FakeVault()
 refreshed.expectQuiet=true
 var before=DarwinBoolean(false),afterQuiet=DarwinBoolean(false)
 try check(SecKeychainGetUserInteractionAllowed(&before)==errSecSuccess,"initial UI flag")
 try UpgradeLogin.persist(original,in:refreshed,quiet:true)
 refreshed.failSave=true
 do {try UpgradeLogin.persist(nil,in:refreshed,quiet:true);throw ZiError("expected refusal")}catch VaultReadFailure.userPermission {}
 try check(SecKeychainGetUserInteractionAllowed(&afterQuiet)==errSecSuccess && before.boolValue==afterQuiet.boolValue && refreshed.value?.user.id==original?.user.id,"restore UI flag, preserve original")
 print("PASS refresh and invalidation suppress extra UI, restore on error")
 let delayed=FakeVault();delayed.value=original;delayed.misses=1
 let pending=AccountSync(store:other.store,project:other.project,api:other.api,vault:delayed)
 pending.idle={false}
 pending.activate()
 try check(!pending.restoredForUpgrade,"no premature readiness")
 try await Task.sleep(nanoseconds:600_000_000)
 try check(pending.restoredForUpgrade && pending.snapshot["owner"] as? String==original?.user.id.uuidString,"retry after temporary lock")
 let wrong=FakeVault();wrong.value=try b.vault.load()
 let denied=AccountSync(store:other.store,project:other.project,api:other.api,vault:wrong)
 denied.activate(background:false)
 try check(!denied.restoredForUpgrade && denied.snapshot["owner"]==nil,"wrong login rejected")
 print("PASS new and blank provider, linked method readback, keychain delayed retry, mismatched login refused")
 let expired=try client("revoked",true)
 try await act(expired,"social","github",["automatic":true])
 net.invalidateNext=true
 try await act(expired,"sync",fail:true)
 let erased=try expired.vault.load()
 try check(erased==nil && expired.canSwitchVersion && expired.snapshot["owner"]==nil,"invalidated before update")
 let unattended=AccountSync(store:expired.store,project:expired.project,api:expired.api,vault:expired.vault)
 unattended.activate(background:false)
 try check(unattended.restoredForUpgrade && unattended.snapshot["owner"]==nil,"revoked upgrade must not hang")
 unattended.authorize=expired.authorize
 try await act(unattended,"social","github",["automatic":true])
 let missing=AccountSync(store:expired.store,project:expired.project,api:expired.api,vault:FakeVault())
 missing.activate(background:false)
 try check(!missing.restoredForUpgrade,"re-login again requires actual restoration")
 print("PASS revoked before update, no stale session, missing credential after new login refused")
 let same=try client("same",false)
 try await act(same,"social","google",["automatic":true])
 // The provider is added to the same UID by the server during OAuth.
 try await act(same,"methods")
 let prior=try same.vault.load()
 same.authorize={_ in URL(string:PendingMail.redirect+"?code=same")!}
 try await act(same,"bind","github",confirmed)
 let after=try same.vault.load()
 try check(after?.access_token==prior?.access_token && same.snapshot["pairFlow"]==nil && same.snapshot["partner"]==nil,"same UID keeps login")
 print("PASS automatic same UID readback without duplicate merge")
 print("PASS Swift SQLite + SQL two-device dual proof, conflicts, repeated sync, alternating login, split, retained backup")
}
Task{@MainActor in do{try await run();exit(0)}catch{print("FAIL",error);exit(1)}}
dispatchMain()
