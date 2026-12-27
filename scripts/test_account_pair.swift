// Run as main.swift with the app module. RPC traffic is JSON over a pipe to an ephemeral PGlite instance.
import Foundation
func check(_ condition:Bool,_ name:String)throws{if !condition {throw ZiError("failed "+name)}}
final class FakeVault:SyncVault{
 var value:Login?
 func save(_ v:Login?)throws{value=v}
 func load()throws->Login?{value}
}
final class PipeRPC:AccountTransport {
 let lock=NSLock()
 let process=Process(),send=Pipe(),receive=Pipe()
 init() throws{
  process.executableURL=URL(fileURLWithPath:"/usr/bin/env");process.arguments=["node","dbtest/pipe.mjs"]
  process.standardOutput=receive;process.standardInput=send;try process.run()
 }
 func request(_ route:String,_ args:[String:Any],_ token:String?)async throws->Data{
  try transact(route,args,token)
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
 try await act(a,"pairVerify","0")
 try await act(a,"pairPreview",fail:true)
 try check(a.snapshot["partner"]==nil,"dual required")
 func verify(_ split:Bool)async throws{
  try await act(a,"pairStart","google",["first":"github","split":split])
  try await act(a,"pairVerify","0")
  try await act(a,"pairVerify","1")
  try await act(a,"pairPreview")
  let serial=String(data:try JSONSerialization.data(withJSONObject:a.snapshot),encoding:.utf8)!
  try check(!serial.contains("never-transfer") && !serial.contains("access_token") && !serial.contains("ticket"),"bridge privacy")
 }
 try await act(a,"pairStart","google",["first":"github"])
 try await act(a,"pairCancel")
 try check(a.snapshot["pairFlow"]==nil,"local cancel")
 try await verify(false)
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
 print("PASS Swift SQLite + SQL two-device dual proof, conflicts, repeated sync, alternating login, split, retained backup")
}
Task{@MainActor in do{try await run();exit(0)}catch{print("FAIL",error);exit(1)}}
dispatchMain()
