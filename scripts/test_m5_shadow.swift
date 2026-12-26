import Foundation
// Standalone process, synthetic events only. No StateStore or deployment data.
var m=ExpressionMemory()
let owner="com.openai.codex"
var checks=0
func check(_ ok:Bool,_ label:String){guard ok else{print("FAIL",label);exit(1)};checks+=1}
func submit(_ before:String,_ after:String?,_ app:String=owner)->ExpressionEvent{
    let e=ExpressionEvent(date:Date(),reason:"pending",watched:false,changed:false,learned:false,hint:false,matched:false,reversed:false,habit:nil)
    m.remember(e)
    let r=m.observe(id:e.id,app:app,raw:before,before:before,after:after,reason:"test")!
    check(m.observe(id:e.id,app:app,raw:before,before:before,after:after,reason:"dup")==nil,"one shot")
    return r
}
let samples=["已经整理完毕。","文档整理完毕。","资料已经齐全。","项目方案已经确认。"]
for t in samples.prefix(3) {
    let r=submit(t,String(t.dropLast()))
    check(r.learned && r.hit==nil,"no training leakage")
}
let t=samples.last!
check(submit(t,String(t.dropLast())).hit==true,"later unseen match")
check(submit(t,String(t.dropLast())).hit==nil,"duplicate not scored")
check(submit("项目测试已经通过。","项目测试已经通过","com.apple.Safari").habit==nil,"unknown bundle")
for u in [nil,"",t,"不要"+t,"三万元"+t,"他今天准备付款。"] {
    let r=submit(t,u)
    check(!r.learned && r.habit==nil && r.hit==nil,"non-evidence")
}
let r=submit("先检查权限。再测试录音。","【1】 先检查权限。\n【2】 再测试录音。")
check(!r.learned && r.provisional==true,"unreviewed quarantine")
check(m.events.allSatisfy{!$0.hint && !$0.matched},"no prompt")
check(m.report()["hits"] as? Int==1,"observed hit")
m.observeOnly=false
check(m.report()["observeOnly"] as? Bool==true,"never enable via preferences")
let payload=String(decoding:try JSONEncoder().encode(m),as:UTF8.self)
check(!payload.contains("项目方案") && !payload.contains("测试录音") && !payload.contains("今天准备"),"no field text")
let restored=try JSONDecoder().decode(ExpressionMemory.self,from:Data(payload.utf8))
check(restored.report()["hits"] as? Int==1,"reloaded")
let prior=m.events.last!.date.addingTimeInterval(8*86400)
check(m.report(now:prior)["total"] as? Int==0,"expired")
for i in 0..<20 { _=m.learn(.conventional(.omitPeriod),app:owner,source:"重复回归样例"+String(i)) }
check(submit(t,String(t.dropLast())).habit==nil,"dedup beyond evidence ring")
print("PASS shadow",checks)
