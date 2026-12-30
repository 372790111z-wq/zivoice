import Foundation

// Offline behavioral suite. No permissions, live data, microphone or pasteboard.
// Run as main.swift with LocalStyle, ExpressionMemory, LearningAudit (excluding
// the StateStore extension), SpokenPreferences, ExpressionLanguage and OpenExpressions.
var countOpen=0
func verifyOpen(_ value:Bool,_ label:String) {
    guard value else {print("FAIL",label);exit(1)}
    countOpen+=1
}
let nowOpen=Date()
let futureOpen=nowOpen.addingTimeInterval(46*86400)
func phraseID(_ m:OpenExpressions,_ phrase:String)->String {
    m.report().first{($0["title"] as? String)?.contains("「"+phrase+"」")==true}?["id"] as? String ?? ""
}
func hearOpen(_ m:inout OpenExpressions,_ raw:String,_ scene:StyleScenario? = .chat,used:String?=nil) {
    m.hear(raw:raw,input:.init(scene:scene,phrases:OpenExpressions.extract(raw),used:used))
}
func loadAgain(_ m:OpenExpressions)throws->OpenExpressions {
    try JSONDecoder().decode(OpenExpressions.self,from:JSONEncoder().encode(m))
}
var open=OpenExpressions()
let spokenSamples=["咱们先把需求捋一捋","咱们先把流程捋一捋","咱们先把任务捋一捋"]
hearOpen(&open,spokenSamples[0])
let encoded=String(decoding:try JSONEncoder().encode(open),as:UTF8.self)
verifyOpen(!encoded.contains("捋一捋") && open.report().isEmpty,"unseen term is only indexed")
open=try loadAgain(open)
hearOpen(&open,spokenSamples[0]+"。")
verifyOpen(open.report().isEmpty,"no repeated sentence")
hearOpen(&open,spokenSamples[1])
let custom=phraseID(open,"捋一捋")
verifyOpen(!custom.isEmpty && !phraseID(open,"咱们先把").isEmpty,"new expressions at both ends")
verifyOpen(!open.control(id:custom,action:"approve"),"approval needs more evidence")
hearOpen(&open,spokenSamples[2])
let original="咱们先把安排捋一捋", final="咱们先把安排梳理一下。"
verifyOpen(open.match(raw:original,text:final,scene:.chat)==nil,"never automatic")
verifyOpen(open.control(id:custom,action:"approve"),"approve open phrase")
open=try loadAgain(open)
verifyOpen(open.match(raw:original,text:final,scene:.chat)?.text==original+"。","restore spoken phrase only")
verifyOpen(open.match(raw:final,text:final,scene:.chat)==nil,"avoid insertion")
verifyOpen(open.match(raw:original,text:final,scene:.mail)==nil,"isolate scene")
verifyOpen(open.match(raw:original,text:"咱们先把材料梳理一下。",scene:.chat)==nil,"body changed")
for sensitive in ["不要","支付","取消","三万元","明天","密码","如果","用户说","授权","批准","“引述”","王小明","请打开","合同","1234"] {
    verifyOpen(open.match(raw:sensitive+original,text:sensitive+final,scene:.chat)==nil,"sensitive "+sensitive)
}
hearOpen(&open,original,.chat,used:custom)
verifyOpen(open.report().first?["uses"] as? Int==1,"actual use")
verifyOpen(open.control(id:custom,action:"pause") && open.match(raw:original,text:final,scene:.chat)==nil,"pause")
verifyOpen(open.control(id:custom,action:"approve"),"resume")
verifyOpen(open.edit(raw:original,before:original+"。",after:final,scene:.chat,used:custom),"real reversal")
verifyOpen(!open.control(id:custom,action:"approve"),"stop on contradictory evidence")
verifyOpen(open.control(id:custom,action:"forget"),"forget")
verifyOpen(phraseID(open,"捋一捋").isEmpty,"forgotten")
let pairs:[(String,String,String,String)] = [
 ("整理","梳理","","需求文档"),
 ("实施","落地","这套方案需要",""),
 ("看一下","过一遍","回头我们","材料"),
 ("首先，","","","我们讨论流程"),
 ("整理","梳理","咱们先","工作材料")
]
for (from,to,left,right) in pairs {
    var m=OpenExpressions()
    let initial=left+from+right+"。",updated=left+to+right+"。"
    verifyOpen(m.edit(raw:initial,before:initial,after:updated,scene:.developer),"observed "+from)
    let item=m.report()[0],id=item["id"] as! String
    verifyOpen(item["editCount"] as? Int==1 && !m.control(id:id,action:"approve"),"distinct edits required")
    m=try loadAgain(m)
    m.edit(raw:initial,before:initial,after:updated,scene:.developer)
    verifyOpen(!m.control(id:id,action:"approve"),"edit dedup")
    let a=initial.replacingOccurrences(of:"文档",with:"资料").replacingOccurrences(of:"方案",with:"流程").replacingOccurrences(of:"材料",with:"计划").replacingOccurrences(of:"讨论流程",with:"讨论任务")
    let b=updated.replacingOccurrences(of:"文档",with:"资料").replacingOccurrences(of:"方案",with:"流程").replacingOccurrences(of:"材料",with:"计划").replacingOccurrences(of:"讨论流程",with:"讨论任务")
    m.edit(raw:a,before:a,after:b,scene:.developer)
    verifyOpen(m.match(raw:initial,text:initial,scene:.developer)==nil,"approval required")
    verifyOpen(m.control(id:id,action:"approve"),"approved "+from)
    verifyOpen(m.match(raw:initial,text:initial,scene:.developer)?.text==updated,"applied "+from)
    verifyOpen(m.match(raw:initial,text:initial,scene:.document)==nil,"edit scene")
    verifyOpen(m.match(raw:"预算"+initial,text:"预算"+initial,scene:.developer)==nil,"avoid protected")
    verifyOpen(m.control(id:id,action:"forget") && m.report().isEmpty,"forget decision")
}
var uncategorized=OpenExpressions()
for s in spokenSamples { hearOpen(&uncategorized,s,nil) }
verifyOpen(!uncategorized.report().isEmpty && uncategorized.report().allSatisfy{$0["kind"] as? String=="phrase" && $0["ready"] as? Bool==false},"unclassified discovery only")
verifyOpen(uncategorized.report(now:futureOpen).isEmpty,"evidence expires")
for (a,b) in [("整理重要资料","删除重要资料"),("这次预算不变","这次预算改变"),("确认原始资料","确认资料"),("张伟确认材料","张明确认材料"),("明天处理文档","今天处理文档"),("我们先整理材料","他们先整理材料"),("转账三万元","转账四万元"),("我来检查文档","你来检查文档"),("整理计划","")]{
    var unsafe=OpenExpressions()
    verifyOpen(!unsafe.edit(raw:a,before:a,after:b,scene:.mail) && unsafe.report().isEmpty,"reject "+a)
}
let savedOpen=String(decoding:try JSONEncoder().encode(open),as:UTF8.self)
verifyOpen(!savedOpen.contains("需求") && !savedOpen.contains("流程") && !savedOpen.contains("任务"),"no full text")
print("PASS open expressions",countOpen)
