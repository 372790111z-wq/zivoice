import AppKit

// Compile as main.swift instead of native/main.swift. No live app, clipboard,
// keyboard, ASR or model. The simulated classifier only accepts one named pair.
@MainActor final class SyntheticEditor:DictionaryFieldReader {
    var value:String?
    var keys:UInt32=0
    func dictionaryFieldValue()->String? { value }
}

@MainActor func checkLearning() async throws {
    let root=FileManager.default.temporaryDirectory.appendingPathComponent("ZiVoice-test-"+UUID().uuidString)
    func load()throws->StateStore { try StateStore(directory:root,database:LocalDatabase(root)) }
    var store=try load()
    var checks=0
    func expect(_ yes:Bool,_ label:String) throws {
        guard yes else{throw ZiError("FAIL "+label)}
        checks+=1
    }
    let target=SyntheticEditor()
    let watcher=ExpressionWatch(keys:{target.keys})
    let coordinator=DictionaryLearningCoordinator()
    let before="请打开Coddex。", after="请打开Codex。"
    func sleep(_ ms:UInt64)async throws {try await Task.sleep(nanoseconds:ms*1_000_000)}
    var edits=[DictionaryCorrection]()
    var feedback=[String?]()
    func begin(_ prior:String="")async throws {
        target.value=prior+before
        watcher.start(target:target,prior:prior,text:before,correction:{ text,proof in
            coordinator.start(before:before,after:text,valid:{proof.valid()},judge:{ sample in
                try await sleep(60)
                guard sample.edit.original=="Coddex" && sample.edit.replacement=="Codex" else {return nil}
                return sample.edit
            },commit:{ edits.append($0) })
        }) { value,_ in feedback.append(value) }
        try await sleep(120)
    }
    func edit(_ value:String?,user:Bool=true){
        target.value=value
        if user {target.keys &+= 1}
        watcher.changed()
    }
    func enter(){
        target.keys &+= 1;watcher.plainReturn();target.value=""
    }
    try await begin()
    edit(after); try await sleep(280); enter(); try await sleep(220)
    try expect(edits.count==1 && feedback.last==after,"quick return delivered once to each consumer")
    let word=try store.learnAutomaticTerm(edits[0])
    try expect(word != nil,"term stored")
    let duplicate=try store.learnAutomaticTerm(edits[0])
    try expect(duplicate==nil,"duplicate ignored")
    store=try load()
    try expect(DictionaryPolicy.corrected(before,terms:store.state.terms).text==after,"next recognition corrected")
    try store.setTermDeleted(id:word!,deleted:true)
    let resurrected=try store.learnAutomaticTerm(edits[0])
    try expect(resurrected==nil,"undo respected")
    for test in ["clear","undo","fast","outside","focus","nonuser","lateEdit","cancel","otherKey"] {
        try await begin(test=="outside" ? "草稿":"")
        edit(after,user:test != "nonuser")
        try await sleep(test=="fast" ? 52:210)
        switch test {
        case "clear": edit("")
        case "undo": edit(before);try await sleep(100);enter()
        case "focus": watcher.loseContext()
        case "lateEdit": enter();try await sleep(48);edit("下一条")
        case "cancel": watcher.stop();coordinator.stop()
        case "otherKey":target.keys &+= 1;enter()
        default:enter()
        }
        try await sleep(200)
        try expect(edits.count==1,"reject "+test)
    }
    try await begin()
    edit(after);try await sleep(1780)
    try expect(edits.count==2,"stable word without return")
    for (a,b) in [("请用甲方工具。","请用工具。"),("测试新版产品","测试产品"),("请打开Codex","请打开"),("预算三万元","预算万元"),("打开应用","")] {
        try expect(DictionaryLearningSample(before:a,after:b)==nil,"deletion is not a word")
    }

    store.state.preferences.learnStyle=true
    func insert(_ text:String,mode:String="dictation",collect:Bool=true) throws {
        var r=VoiceRecord()
        r.rawText=text;r.mode=mode;r.status="completed";r.finalText="请帮我准备报告。"
        let event=ExpressionEvent(date:Date(),reason:"test",watched:false,changed:false,learned:false,hint:false,matched:false,reversed:false,habit:nil)
        try store.upsert(r,observation:event,collectSpeech:collect)
    }
    try insert("请帮我整理材料",mode:"translation")
    try insert("请帮我核对文档",collect:false)
    try expect(store.memory.spoken==nil,"no non-dictations or historical retries")
    try insert("请帮我整理草稿")
    try insert("请帮我检查资料")
    try insert("请帮我整理草稿。")
    try expect(store.memory.spoken?.report().first?["count"] as? Int == 2,"dedup raw only")
    var rejected=false
    do{try store.controlSpoken(id:"polite",action:"approve")}catch{rejected=true}
    try expect(rejected,"cannot enable early")
    try insert("请帮我核对文档")
    let sample="请检查样稿。"
    func result()->String?{store.memory.spoken?.apply(raw:sample,text:sample)}
    try expect(result()==sample && store.memory.audit.lifetime.changed==0,"no implicit rewrite or manual edit count")
    try store.controlSpoken(id:"polite",action:"approve")
    store=try load()
    try expect(result()=="请帮我检查样稿。","confirmation survives restart")
    try store.controlSpoken(id:"polite",action:"pause")
    try expect(result()==sample,"pause")
    store.state.preferences.learnStyle=false
    try insert("请帮我整理报告")
    try expect(store.memory.spokenCount==4,"learning disabled")
    try store.controlSpoken(id:"polite",action:"forget")
    try expect(store.memory.spoken?.report().isEmpty==true,"forget")
    try store.resetStyleProfile()
    store=try load()
    try expect(store.memory.spoken==nil && store.memory.spokenCount==nil,"reset")
    print("PASS integration",checks)
    print("PASS dictionary",try dictionaryChecks().count,try await dictionaryDeliveryObserverChecks().count,try await dictionaryLearningJudgeChecks().count)
}
Task { @MainActor in
    do {try await checkLearning();exit(0)}
    catch {print(error);exit(1)}
}
dispatchMain()
