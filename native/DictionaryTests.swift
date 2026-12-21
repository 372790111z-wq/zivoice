import Foundation
import AppKit
import WebKit

func dictionaryChecks() throws -> [String] {
    var passed:[String]=[]
    func check(_ value:Bool,_ name:String) throws { if !value { throw ZiError("词典检查失败："+name) };passed.append("dictionary-"+name) }
    let old=Data("{\"id\":\"legacy\",\"text\":\"ZiVoice\",\"deleted\":false}".utf8)
    let term=try JSONDecoder().decode(Term.self,from:old)
    try check(term.source == nil && term.aliases == nil,"legacy-terms-remain-manual-compatible")
    let terms=[Term(text:"智擎启悟",aliases:["智琴起舞"])]
    let source="打开智琴起舞，预算是一千零八元零六分，下午四点，请不要转账。"
    let changed=DictionaryPolicy.corrected(source,terms:terms)
    try check(changed.text == "打开智擎启悟，预算是一千零八元零六分，下午四点，请不要转账。" && changed.edits.count == 1,"explicit-alias-only-keeps-money-time-negation")
    try check(DictionaryPolicy.corrected(source,terms:[Term(text:"智擎启悟")]).text == source,"no-unapproved-homophone-rewrite")
    try check(DictionaryPolicy.corrected("“智琴起舞”",terms:terms).edits.isEmpty,"literal-quote-preserved")
    try check(DictionaryPolicy.corrected(source,terms:terms+[Term(text:"智勤启舞",aliases:["智琴起舞"])]).edits.isEmpty,"conflicting-alias-is-not-guessed")
    try check(DictionaryPolicy.corrected("MyCoddex Coddex",terms:[Term(text:"Codex",aliases:["Coddex"])]).text == "MyCoddex Codex","latin-whole-token-only")
    try check(DictionaryPolicy.corrected(source,terms:[Term(text:"智擎启悟",deleted:true,aliases:["智琴起舞"])]).text == source,"deleted-term-not-applied")
    for (a,b) in [("不要转账","需要转账"),("四点","五点"),("123元","132元"),("十七加二十五","十七减二十五"),("no","yes")] {
        try check(DictionaryPolicy.correction(before:a,after:b) == nil,"protected-change-"+a)
    }
    try check(DictionaryPolicy.correction(before:"Codex",after:"") == nil && DictionaryPolicy.correction(before:"Codex",after:"Codex hello") == nil,"clearing-and-append-not-learned")
    try check(DictionaryPolicy.correction(before:"打开Coddex。",after:"打开Codex。") == DictionaryCorrection(original:"Coddex",replacement:"Codex"),"local-edit-extraction")
    try check(DictionaryPolicy.correction(before:"智琴起舞",after:"智擎启悟") == DictionaryCorrection(original:"智琴起舞",replacement:"智擎启悟"),"chinese-correction-retains-common-prefix")
    try check(!DictionaryPolicy.automaticallyLearnable(DictionaryCorrection(original:"智琴起舞",replacement:"智擎启悟")),"near-sounding-not-auto-learned")
    try check(DictionaryPolicy.automaticallyLearnable(DictionaryCorrection(original:"智能启悟",replacement:"智能起舞")),"same-pronunciation-is-auto-candidate")
    try check(DictionaryPolicy.hotwords((0..<100).map{Term(text:"Project\($0)")}).count == 64,"asr-prompt-term-limit")
    try check(DictionaryPolicy.hotwords((0..<100).map{_ in Term(text:String(repeating:"词",count:40))}).joined().count == 800,"asr-prompt-size-limit")
    try check(DictionaryObservation(baseline:"Codex Codex",inserted:"Codex") == nil,"duplicate-insertion-not-trackable")
    let observation=DictionaryObservation(baseline:"首行\nCoddex\n尾行",inserted:"Coddex")
    try check(observation?.text(in:"首行\nCodex\n尾行") == "Codex" && observation?.text(in:"其他内容Codex\n尾行") == nil,"learning-is-limited-to-delivered-span")
    try check(observation?.text(in:"") == nil && DictionaryObservation(baseline:"anything",inserted:"") == nil,"empty-and-lost-context-stop-learning")
    try check(!DictionaryPolicy.safeWord("明天下午") && !DictionaryPolicy.safeWord("请勿退款"),"relative-time-and-actions-not-learned")
    for when in ["周日","明年","今晚","明晚","今天","二十元","2小时","3分钟"] {
        try check(!DictionaryPolicy.explicitPair(when,"DemoHub",manual:true),"date-and-quantity-not-a-name")
    }
    // Synthetic product names only. Ambiguous aliases need local evidence.
    let phrase="给它擦一下"
    let entry=Term(text:"DemoHub",source:"manual",aliases:[phrase])
    func spell(_ text:String) -> String { DictionaryPolicy.corrected(text,terms:[entry]).text }
    try check(spell("把代码提交到"+phrase+"。")=="把代码提交到DemoHub。","spoken-manual-destination")
    try check(spell(phrase+"上的仓库")=="DemoHub上的仓库","technical-suffix")
    for input in [phrase,"你看"+phrase+"，镜片就干净了","你用"+phrase+"。","把镜头盖打开"+phrase+"。",phrase+"仓库里的窗户就干净了","毛巾湿了，"+phrase+"。","不要上传到"+phrase,"他说上传到"+phrase,"“打开"+phrase+"”","打开"+phrase+"需要支付五元","请在上午打开"+phrase,"打开"+phrase+"就干净了","打开"+phrase+"2","打开"+phrase+"，价格5元"] {
        try check(spell(input)==input,"ambiguous-literal-or-sensitive")
    }
    try check(!DictionaryPolicy.safeWord(phrase) && !DictionaryPolicy.explicitPair(phrase,"DemoHub",manual:false),"learning-remains-strict")
    try check(DictionaryPolicy.explicitPair("模组四","Module4",manual:true) && !DictionaryPolicy.explicitPair("模组四","Module5",manual:true),"preserve-version")
    try check(DictionaryPolicy.corrected("打开模组四",terms:[Term(text:"Module4",source:"manual",aliases:["模组四"])]).text=="打开Module4","manual-version-match")
    try check(DictionaryPolicy.corrected("打开"+phrase,terms:[Term(text:"DemoHub",source:"auto",aliases:[phrase])]).edits.isEmpty,"automatic-source-cannot-bypass")
    return passed
}

@MainActor func dictionaryAppearanceChecks(_ owner:ApplicationController) async throws -> [String] {
    var passed:[String]=[]
    let size=owner.window.contentView?.frame.size ?? NSSize(width:1080,height:750)
    defer { owner.window.setContentSize(size) }
    _ = try await owner.web.evaluateJavaScript("close('#settingsModal');navigate('dictionary');document.body.classList.add('dark')")
    let dark=try await owner.web.evaluateJavaScript("(()=>{const c=document.querySelector('.word-card');return c&&getComputedStyle(c).backgroundColor===getComputedStyle(document.body).backgroundColor&&getComputedStyle(c.querySelector('.word-title')).color===getComputedStyle(document.body).color})()") as? Bool ?? false
    guard dark else { throw ZiError("词典深色主题没有沿用已定义颜色。") };passed.append("dictionary-native-dark-theme-uses-real-surface-and-ink")
    if let folder=ProcessInfo.processInfo.environment["ZIVOICE_UI_SNAPSHOT_DIR"] {
        let shot=try await owner.web.takeSnapshot(configuration:nil)
        if let tiff=shot.tiffRepresentation,let bitmap=NSBitmapImageRep(data:tiff),let png=bitmap.representation(using:.png,properties:[:]) { try png.write(to:URL(fileURLWithPath:folder).appendingPathComponent("dictionary-dark-native.png")) }
    }
    owner.window.setContentSize(NSSize(width:680,height:720))
    try await Task.sleep(nanoseconds:50_000_000)
    let fits=try await owner.web.evaluateJavaScript("document.documentElement.scrollWidth<=document.documentElement.clientWidth+1&&[...document.querySelectorAll('.word-card')].every(x=>x.getBoundingClientRect().right<=innerWidth)") as? Bool ?? false
    guard fits else { throw ZiError("窄窗口词典发生横向溢出。") };passed.append("dictionary-narrow-native-window-keeps-cards-in-viewport")
    _ = try await owner.web.evaluateJavaScript("document.body.classList.toggle('dark',state.preferences.theme==='dark');settingsOpen('模型与服务')")
    return passed
}

@MainActor private final class DictionaryFieldFixture: DictionaryFieldReader {
    var values:[String?]
    var reads=0
    init(_ values:[String?]) {self.values=values}
    func dictionaryFieldValue() -> String? {reads+=1;return values.isEmpty ? nil : values.removeFirst()}
}

@MainActor func dictionaryDeliveryObserverChecks() async throws -> [String] {
    var passed:[String]=[]
    func check(_ value:Bool,_ name:String) throws {guard value else {throw ZiError("词典交付检查失败："+name)};passed.append("dictionary-observer-"+name)}
    let anchor=DictionaryObservation(baseline:"Coddex|Coddex",inserted:"Coddex",range:NSRange(location:7,length:6))!
    let quick=DictionaryFieldFixture(Array(repeating:"Coddex|Codex",count:4));var edits:[DictionaryCorrection]=[];var waits:[UInt64]=[]
    let observer=DictionaryEditObserver(pause:{waits.append($0);await Task.yield()})
    observer.start(target:quick,inserted:"Coddex",observation:anchor){edits.append($0)}
    await observer.waitForCompletion()
    try check(edits == [DictionaryCorrection(original:"Coddex",replacement:"Codex")] && quick.reads == 4,"edit-before-first-poll-retained-with-duplicate-context")
    try check(waits.first == 300_000_000 && waits.dropFirst().allSatisfy{$0==500_000_000},"existing-observation-timing-preserved")
    let moved=DictionaryFieldFixture(["Coddex|Codex",nil,"Coddex|Codex"]);edits=[]
    observer.start(target:moved,inserted:"Coddex",observation:anchor){edits.append($0)};await observer.waitForCompletion()
    try check(edits.isEmpty && moved.reads==2,"focus-loss-stops-without-following-or-learning")
    let outside=DictionaryFieldFixture(["Codex|Coddex"]);edits=[]
    observer.start(target:outside,inserted:"Coddex",observation:anchor){edits.append($0)};await observer.waitForCompletion()
    try check(edits.isEmpty && outside.reads==1,"editing-other-occurrence-stops-observation")
    let numeric=DictionaryObservation(baseline:"123元",inserted:"123元",range:NSRange(location:0,length:4))!
    let amounts=DictionaryFieldFixture(Array(repeating:"132元",count:4));edits=[]
    observer.start(target:amounts,inserted:"123元",observation:numeric){edits.append($0)};await observer.waitForCompletion()
    try check(edits.isEmpty,"numeric-correction-not-learned-even-with-confirmed-span")
    let cancelled=DictionaryFieldFixture(Array(repeating:"Coddex|Codex",count:4));edits=[]
    observer.start(target:cancelled,inserted:"Coddex",observation:anchor){edits.append($0)};observer.stop();await observer.waitForCompletion()
    try check(edits.isEmpty && cancelled.reads==0,"next-capture-cancels-before-reading")
    let baselineField=DictionaryFieldFixture(["prefix|Codeex|suffix"]+Array(repeating:"prefix|Codex|suffix",count:4))
    var observed:[String]=[];var stillCurrent:(@MainActor () -> Bool)?
    observer.startBackground(target:baselineField,inserted:"Codeex") {before,after,valid in observed=[before,after];stillCurrent=valid}
    await observer.waitForCompletion()
    try check(observed == ["Codeex","Codex"] && baselineField.reads == 5,"independent-background-baseline-finds-stable-small-edit")
    try check(stillCurrent?() == false,"late-focus-loss-invalidates-before-model-commit")
    let ambiguous=DictionaryFieldFixture(Array(repeating:"Codeex Codeex",count:10));observed=[]
    observer.startBackground(target:ambiguous,inserted:"Codeex") {before,after,_ in observed=[before,after]}
    await observer.waitForCompletion()
    try check(observed.isEmpty && ambiguous.reads == 10,"ambiguous-baseline-skips-learning-without-delivery-feedback")
    let unreadable=DictionaryFieldFixture([nil]);observed=[]
    observer.startBackground(target:unreadable,inserted:"Codeex") {before,after,_ in observed=[before,after]}
    await observer.waitForCompletion()
    try check(observed.isEmpty && unreadable.reads == 1,"unreadable-field-silently-stops-learning")
    let replacedContext=DictionaryFieldFixture(["prefix|Codeex|suffix","changed|Codex|suffix"]);observed=[]
    observer.startBackground(target:replacedContext,inserted:"Codeex") {before,after,_ in observed=[before,after]}
    await observer.waitForCompletion()
    try check(observed.isEmpty && replacedContext.reads == 2,"outside-context-edit-stops-independent-observer")
    return passed
}
