import Foundation
let root=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
var store=try StateStore(directory:root)
var tests=0
func test(_ ok:Bool,_ name:String){if !ok {print("FAIL",name);exit(1)};tests+=1}
let now=Date()
func make(_ i:Int)->ExpressionEvent{
    ExpressionEvent(date:now.addingTimeInterval(Double(i-31)*86400),reason:"pending",watched:false,changed:false,learned:false,hint:false,matched:false,reversed:false,habit:nil)
}
func close(_ e:ExpressionEvent,_ text:String?,_ before:String="请整理报告。") throws -> Bool? {
    let result=try store.finishObservation(id:e.id,app:"com.openai.codex",raw:before,before:before,after:text,reason:"test")
    return result?.notify
}
func stage(_ e:ExpressionEvent)throws{try store.upsert(VoiceRecord(),observation:e)}
let paused=make(-5)
try stage(paused)
let off=try close(paused,"请整理报告")
test(off==nil,"paused")
store.state.preferences.learnStyle=true
for value in [nil,""," ","请整理报告。"] {
    let e=make(-1)
    try stage(e)
    _=try close(e,value)
}
test(store.memory.audit.lifetime.changed==0,"no change")
for i in 1...29 {
    let e=make(i)
    try stage(e)
    let sent=try close(e,"请整理报告")
    test(sent==false,"not yet")
    let dup=try close(e,"请整理报告")
    test(dup==nil,"duplicate callback")
}
try store.save()
store=try StateStore(directory:root)
test(store.memory.events.count<10 && store.memory.audit.lifetime.changed==29,"cross-week restart")
test(store.memory.audit.lifetime.learned==1,"repeated source cannot boost learning")
let trigger=make(30)
try stage(trigger)
let blocked=root.appendingPathComponent("detached")
try FileManager.default.moveItem(at:root,to:root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent+"-bak"))
do { _=try close(trigger,"请整理报告");test(false,"write failure") } catch { test(store.memory.audit.first==nil,"rollback") }
try FileManager.default.moveItem(at:root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent+"-bak"),to:root)
let fired=try close(trigger,"请整理报告")
test(fired==true,"30 exactly once")
store=try StateStore(directory:root)
let repeatCall=try close(trigger,"请整理报告")
test(repeatCall==nil,"restart replay")
let after=make(31)
try stage(after)
let again=try close(after,"请整理报告")
test(again==false,"31 no repeat")
try store.save()
store=try StateStore(directory:root)
let audit=store.memory.audit
test(audit.first?.changed==30 && audit.lifetime.changed==31 && audit.first?.skipped==29,"snapshot stays frozen")
test(audit.first?.assessment.contains("暂不能")==true,"unknown denominator")
let data=try JSONEncoder().encode(audit)
test(!String(decoding:data,as:UTF8.self).contains("报告"),"no transcript")
var legacy=make(1)
legacy.closed=true;legacy.changed=true;legacy.watched=true
test(LearningAudit(legacy:[legacy,legacy,make(2)]).lifetime.changed==1,"migrate duplicate")
var copy=store.memory
for _ in 0..<1205 {copy.remember(make(100))}
test(copy.events.count==1200 && copy.audit.first==audit.first,"bounded window")
var valid=legacy
valid.learned=true;valid.habit="one";valid.forecast="two";valid.hit=false;valid.reversed=true
let sample=LearningAudit(legacy:[valid])
test(sample.lifetime.predicted==1 && sample.lifetime.conflicts==1 && sample.lifetime.hits==0,"conflicts")
try store.resetStyleProfile()
store=try StateStore(directory:root)
test(store.memory.audit.first==nil && store.memory.audit.lifetime.changed==0 && store.state.records.count>0,"reset")
print("PASS audit",tests)
