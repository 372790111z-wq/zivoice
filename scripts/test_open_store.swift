import AppKit

// Build with native/*.swift except main.swift. Only an isolated synthetic profile.
@MainActor func exerciseStore() throws {
    let root=FileManager.default.temporaryDirectory.appendingPathComponent("ZiVoice-test-open-"+UUID().uuidString)
    func read()throws->StateStore {try StateStore(directory:root,database:LocalDatabase(root))}
    var s=try read()
    var n=0
    func verify(_ test:Bool,_ message:String)throws {
        if !test {throw ZiError("FAIL open store "+message)}
        n+=1
    }
    s.state.preferences.learnStyle=true
    let app="com.openai.codex"
    func utter(_ raw:String,_ edited:String?=nil,used:String?=nil,mode:String="dictation",active:Bool=true)throws {
        var r=VoiceRecord()
        r.mode=mode;r.rawText=raw;r.finalText=raw;r.status="completed"
        let e=ExpressionEvent(date:Date(),reason:"test",watched:false,changed:false,learned:false,hint:false,matched:false,reversed:false,habit:nil)
        let input=OpenExpressions.Input(scene:.developer,phrases:OpenExpressions.extract(raw),used:used)
        try s.upsert(r,observation:e,collectSpeech:active,discovery:input)
        if let edited {
            let result=try s.finishObservation(id:e.id,app:app,raw:raw,before:raw,after:edited,reason:"test")
            try verify(result?.row.changed==true,"verified change")
            let again=try s.finishObservation(id:e.id,app:app,raw:raw,before:raw,after:edited,reason:"test")
            try verify(again==nil,"replayed callback rejected")
        }
    }
    try utter("咱们先把材料捋一捋",mode:"translation")
    try utter("咱们先把材料捋一捋",active:false)
    try verify(s.memory.discovered==nil,"no command or retry collection")
    try utter("咱们先把需求捋一捋")
    s=try read()
    try utter("咱们先把流程捋一捋")
    try utter("咱们先把安排捋一捋")
    try verify(s.memory.discovered?.report().contains{$0["after"] as? String=="捋一捋" && $0["ready"] as? Bool==true}==true,"spoken survives restart")
    try utter("这套方案需要实施。","这套方案需要落地。")
    s=try read()
    func edit()->[String:Any] {s.memory.discovered?.report().first{$0["after"] as? String=="落地" && $0["kind"] as? String=="edit"} ?? [:]}
    try verify(edit()["editCount"] as? Int==1,"first edit persisted without legacy habit")
    let id=edit()["id"] as? String ?? "missing"
    var denied=false
    do {try s.controlSpoken(id:id,action:"approve")}catch{denied=true}
    try verify(denied,"insufficient evidence")
    try utter("整套流程需要实施。","整套流程需要落地。")
    try verify(edit()["ready"] as? Bool==true,"second edit ready")
    try verify(s.memory.audit.lifetime.changed==2,"correct audit denominator")
    try s.controlSpoken(id:id,action:"approve")
    s=try read()
    let sample="新的安排需要实施。"
    let choice=s.memory.discovered?.match(raw:sample,text:sample,scene:.developer)
    try verify(choice?.text=="新的安排需要落地。" && choice?.id==id,"actual match after restart")
    try verify(s.memory.discovered?.match(raw:sample,text:sample,scene:.mail)==nil,"not applied in email")
    try utter(sample,used:choice?.id)
    s=try read()
    try verify(edit()["uses"] as? Int==1,"used once")
    let report=s.memory.report()
    try verify(JSONSerialization.isValidJSONObject(report),"web bridge report")
    try verify((report["spoken"] as? [[String:Any]])?.contains{$0["id"] as? String==id}==true,"entry visible")
    let merge=try ProfileMerge(local:LocalProfile(s.state),owner:SyncOwner(user:UUID(),project:""),remote:SyncProfile(),scope:SyncScope(style:true))
    let exported=String(decoding:try JSONEncoder().encode(merge.output),as:UTF8.self)
    try verify(!exported.contains(id) && !exported.contains("落地") && !exported.contains("实施") && !exported.contains("捋一捋") && !exported.contains("discovered"),"local only")
    try verify(merge.profile.memory.discovered?.report().isEmpty==false,"local preserved on merge")
    try s.controlSpoken(id:id,action:"pause")
    s.state.preferences.learnStyle=false
    let count=s.memory.spokenCount
    try utter("验证停用后的结果")
    try verify(s.memory.spokenCount==count,"global pause")
    denied=false
    do {try s.controlSpoken(id:id,action:"approve")}catch{denied=true}
    try verify(denied,"no re-enable during global pause")
    try s.controlSpoken(id:id,action:"forget")
    s=try read()
    try verify(edit().isEmpty,"forget after restart")
    try s.resetStyleProfile()
    s=try read()
    try verify(s.memory.discovered==nil && s.memory.spokenCount==nil && !s.state.records.isEmpty,"reset retains history")
    print("PASS local store",n)
}
Task { @MainActor in
    do {try exerciseStore();exit(0)}
    catch {print(error);exit(1)}
}
dispatchMain()
