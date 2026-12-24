import AppKit
import WebKit

/// Independent acceptance fixtures use a throw-away profile and synthetic fields.
/// They never inspect a real editor or the user's application data.
@MainActor private final class StyleField: DictionaryFieldReader {
    private var sequence: [String?]
    init(_ sequence: [String?]) { self.sequence = sequence }
    func dictionaryFieldValue() -> String? {
        sequence.isEmpty ? nil : sequence.removeFirst()
    }
}

@MainActor func localStyleChecks(owner: ApplicationController) async throws -> [String] {
    var passed: [String] = []
    func check(_ ok: Bool, _ name: String) throws {
        guard ok else { throw ZiError("个性化验收失败 " + name) }
        passed.append("style-" + name)
    }
    for (level, status, model, changed, expected) in [
        ("natural","model_direct","success",false,true), ("written","model_direct","success",false,true),
        ("natural","success","success",false,true), ("light","model_direct","success",false,false),
        ("natural","failed","success",false,false), ("natural","model_direct","failed",false,false),
        ("natural","success","success",true,false)
    ] {
        try check(LocalStyleEngine.canObserve(level:level,modelStatus:model,refinement:status,corrected:changed) == expected, "route-"+level+status+model+String(changed))
    }
    let identifiers = ["dev.zcode.app","com.t3tools.t3code","com.tencent.workbuddy.mac","com.google.antigravity"]
    for id in identifiers {
        try check(StyleScenario.resolve(bundleIdentifier:id.uppercased()) == .developer &&
            StyleScenario.resolve(bundleIdentifier:id+".fake") == nil, "developer-exact-"+id)
    }
    let long = String(repeating:"项目内容已经同步。",count:16)
    let choices: [(String,String,StyleDirection)] = [
        ("我想请你整理文档。","请你整理文档。",.brief),
        ("请你整理文档。","我想请你整理文档。",.expanded),
        ("请看一下文档。","请看看文档。",.look),
        ("帮我看看文档。","帮我看一下文档。",.takeLook),
        ("GitHub 的修改已提交。","GitHub 的修改已提交",.omitPeriod),
        ("这块再看一遍。","这块再看一遍",.omitPeriod),
        (long,String(long.dropLast()),.omitPeriod),
        ("预算是500元。文档已提交。","预算是500元。文档已提交",.omitPeriod)]
    var learned = LocalStyleProfile()
    for (before,after,direction) in choices {
        let signal = LocalStyleEngine.observe(before:before,after:after,rawText:before)
        try check(LocalStyleEngine.canWatch(raw:before,delivered:before) &&
            signal?.direction == direction,"bounded-observation-"+direction.rawValue)
        for _ in 0..<3 { learned.record(scenario:.developer,dimension:direction.dimension,direction:direction) }
        try check(learned.activeDirection(scenario:.developer,dimension:direction.dimension)==direction &&
            learned.activeDirection(scenario:.mail,dimension:direction.dimension)==nil,"isolated-"+direction.rawValue)
    }
    let snapshot = try JSONEncoder().encode(learned)
    let decoded = try JSONDecoder().decode(LocalStyleProfile.self,from:snapshot)
    try check(decoded == learned && !String(decoding:snapshot,as:UTF8.self).contains("文档"),"safe-roundtrip")
    for x in ["请你不要取消。","支付一块钱。","请你明天提交。","请检查 GitHub 2.0。","请移除 https://example.invalid","请帮我执行命令。","他说今天不去。","请逐字输出。","我觉得可以吧。","文档需要改吗？","请 not 删除。"] {
        try check(LocalStyleEngine.hints(for:x,profile:learned,scenario:.developer).isEmpty,"no-sensitive-hint")
    }
    for (x,y) in [("预算500元。文档已提交。","预算600元。文档已提交"),
                  ("请帮我看看文档。","请帮我看一下文档"),
                  ("我想请你检查。","请他检查。"),
                  ("他说。文档已提交。","他说。文档已提交"),
                  ("请你检查 A 文件。","请你检查 B 文件。"),
                  ("文档已提交。","文档已提交。")] {
        try check(LocalStyleEngine.observe(before:x,after:y,rawText:x)==nil,"reject-ambiguous")
    }
    let guarded = "明天上午十点提交预算500元。"
    try check(LocalStyleEngine.canWatch(raw:guarded,delivered:guarded) &&
              !LocalStyleEngine.canWatch(raw:" ",delivered:guarded) &&
              !LocalStyleEngine.canWatch(raw:guarded,delivered:String(repeating:"好",count:1201)),"bounded-watch")
    for (x,y,d) in [(guarded,String(guarded.dropLast()),StyleDirection.omitPeriod),
                    ("明天不提交文档","明天不提交文档。",.keepPeriod),
                    ("请帮我检查三个文件。","请检查三个文件。",.concise),
                    ("我想请你检查两个目录。","请你检查两个目录。",.brief)] {
        try check(LocalStyleEngine.observe(before:x,after:y,rawText:x)?.direction == d,"locked-change-"+d.rawValue)
        try check(LocalStyleEngine.observe(before:x,after:y,rawText:"不要"+x) == nil,"source-drift-"+d.rawValue)
        try check(LocalStyleEngine.observe(before:x,after:y,rawText:nil) == nil,"missing-source-"+d.rawValue)
        try check(LocalStyleEngine.hints(for:x,profile:learned,scenario:.developer).isEmpty,"observation-only-"+d.rawValue)
    }
    for y in ["明天上午十点提交预算501元","今天上午十点提交预算500元","明天上午十点不提交预算500元",
              "明天上午十一点提交预算500元","明天上午十点提交预算500美元","请"+guarded,guarded+"好"] {
        try check(LocalStyleEngine.observe(before:guarded,after:y,rawText:guarded)==nil,"reject-changed-facts")
    }
    for x in ["他说明天提交文档。","明天是否提交文档。","如果明天就提交。","明天可能提交文档。",
              "第一条明天提交文档。","请按原样保留这一个字。","命令明天执行。","明天几点发出。"] {
        try check(LocalStyleEngine.observe(before:x,after:String(x.dropLast()),rawText:x)==nil,"no-complex-period")
    }
    var early = LocalStyleProfile()
    for _ in 0..<2 { early.record(scenario:.chat,dimension:.trailingPeriod,direction:.omitPeriod) }
    try check(LocalStyleEngine.hints(for:"文档已更新。",profile:early,scenario:.chat).isEmpty,"fresh-profile-no-early-hint")
    try check(ModelServices.b3Input("内容", style:[]) == "<transcript>\n内容\n</transcript>","no-default-hint")
    let wrapped = "消息已发出。  \n大家可以查看。"
    try check(LocalStyleEngine.observe(before:wrapped,after:"消息已发出。大家可以查看。")?.direction == .singleLine,"hard-break")
    try check(LocalStyleEngine.observe(before:wrapped,after:"消息已发出。\n大家可以查看。") == nil &&
              LocalStyleEngine.observe(before:wrapped,after:"消息已撤回。大家可以查看。") == nil &&
              LocalStyleEngine.observe(before:wrapped,after:"消息已发出。大家可以查看。",rawText:"不要发送") == nil,"hard-break-no-spurious-edit")
    let pairs: [(String,String,StyleDimension,StyleDirection,StyleDirection)] = [
        ("请帮我整理会议纪要。","请整理会议纪要。",.requestTone,.concise,.polite),
        ("文档已经整理好了。","文档已经整理好了",.trailingPeriod,.omitPeriod,.keepPeriod),
        ("方案已更新。大家可以查看。","方案已更新。\n大家可以查看。",.sentenceLineBreak,.breakLine,.singleLine)
    ]
    for (before,after,dim,a,b) in pairs {
        var profile = LocalStyleProfile()
        for (from,to,dir) in [(before,after,a),(after,before,b)] {
            let name = dir.rawValue
            try check(LocalStyleEngine.observe(before:from,after:to) == StyleSignal(dimension:dim,direction:dir), "unique-"+name)
            for _ in 0..<2 { profile.record(scenario:.chat,dimension:dim,direction:dir) }
            try check(!LocalStyleEngine.hints(for:from,profile:profile,scenario:.chat).contains(dir),"no-early-hint-"+name)
            try check(LocalStyleEngine.apply(text:from,profile:profile,scenario:.chat).text == from,"threshold-"+name)
            profile.record(scenario:.chat,dimension:dim,direction:dir)
            try check(LocalStyleEngine.apply(text:from,profile:profile,scenario:.chat).text == to &&
                !LocalStyleEngine.apply(text:to,profile:profile,scenario:.chat).changed &&
                !LocalStyleEngine.apply(text:from,profile:profile,scenario:.mail).changed,"apply-and-isolate-"+name)
            let hints = LocalStyleEngine.hints(for:from,profile:profile,scenario:.chat)
            try check(hints == [dir] && LocalStyleEngine.hints(for:from,profile:profile,scenario:.mail).isEmpty &&
                      ModelServices.b3Input("固定样本",style:hints).contains("示例输出") && !ModelServices.b3Input("固定样本",style:hints).contains(from),
                      "fixed-hints-"+name)
            let protected = ["请帮我检查代码。","请帮我确认五百元。","请检查下周安排。","请整理资料，若有问题再联系。","请帮我检查 https://example.invalid","请帮我逐字抄写。","请帮我整理，别改原文。","请帮我看看，不对，重说。","第一，整理。第二，检查。","请帮我整理“致辞”。"]
            try check(protected.allSatisfy { LocalStyleEngine.hints(for:$0,profile:profile,scenario:.chat).isEmpty }, "no-protected-hints-"+name)
            try check(protected.allSatisfy { raw in
                !LocalStyleEngine.apply(text:from,profile:profile,scenario:.chat,rawText:raw).changed &&
                LocalStyleEngine.observe(before:from,after:to,rawText:raw) == nil
            }, "raw-protected-"+name)
            if dir == .polite {
                let unsafe = ["请王经理确认。","请小李发给我。","请张总过目。","请购单已提交。","请自觉排队。","请款单已提交。","请允许我说明。","请把我移出群聊。","请问怎么走？","请查收附件。"]
                try check(unsafe.allSatisfy { !LocalStyleEngine.apply(text:$0,profile:profile,scenario:.chat).changed }, "no-subject-rewrite")
            }
        }
        let evaluation = profile.evaluation(scenario:.chat,dimension:dim)
        try check(evaluation.windowCount == 5 && evaluation.totalCorrections == 6 && evaluation.activeDirection == b,"reversal-"+dim.rawValue)
    }
    var tied = LocalStyleProfile()
    for d in [StyleDirection.polite,.polite,.concise,.concise] { tied.record(scenario:.mail,dimension:.requestTone,direction:d) }
    try check(tied.evaluation(scenario:.mail,dimension:.requestTone).progress == 0 && tied.activeDirection(scenario:.mail,dimension:.requestTone) == nil,"tie")
    let ids:[String:StyleScenario] = ["com.tencent.xinWeChat":.chat,"com.electron.lark":.chat,"com.apple.mail":.mail,"com.apple.iWork.Pages":.document,"com.openai.chat":.assistant,"com.openai.codex":.developer,"com.microsoft.VSCode":.developer]
    try check(ids.allSatisfy { StyleScenario.resolve(bundleIdentifier:$0.key) == $0.value } &&
        ["unknown","com.apple.Safari","com.google.Chrome","com.apple.mail.fake"].allSatisfy {StyleScenario.resolve(bundleIdentifier:$0)==nil},"bundle-mapping")
    let from = pairs[0].0, to = pairs[0].1
    try check(LocalStyleEngine.observe(before:from,after:String(to.dropLast())) == nil &&
              LocalStyleEngine.observe(before:from,after:"请删除会议纪要。") == nil,"mixed-or-factual")
    try check(DictionaryObservation(prior:from,baseline:from,inserted:from) == nil &&
              DictionaryObservation(prior:from,baseline:from+from,inserted:from) == nil,"reject-existing-or-ambiguous")
    func observed(_ values:[String?],cancel:Bool=false) async -> Int {
        let field = StyleField(values)
        let observer = DictionaryEditObserver(pause:{ _ in await Task.yield() })
        var count = 0
        observer.startBackgroundVerified(target:field,inserted:from,priorValue:"甲乙") { a,b,current in
            if a == from && b == to && current() { count += 1 }
        }
        if cancel { observer.stop() }
        try? await Task.sleep(nanoseconds:60_000_000)
        observer.stop()
        return count
    }
    let base = "甲"+from+"乙", edit = "甲"+to+"乙"
    let edits:[String?] = [base,edit,edit,edit,edit,edit]
    try check(await observed(edits)==1,"stable-insertion-once")
    try check(await observed(edits,cancel:true)==0,"stop-observation")
    try check(await observed([base,edit,nil,edit,edit,edit,edit,edit])==0,"focus-lost")
    try check(await observed([base,edit,edit,edit,edit,nil])==0,"final-field-recheck")
    try check(await observed([base,"新"+edit,edit,edit,edit,edit,edit])==0,"outside-range")
    try check(await observed(["甲其他乙"]+edits)==0,"no-late-anchor")
    try check(await observed(["甲乙"]+edits)==1,"delayed-confirmation")
    let failed = try StateStore(directory:owner.store.directory.appendingPathComponent("style-failed-save"))
    try failed.recordStyleObservation(scenario:.chat,dimension:.requestTone,direction:.polite)
    let original = failed.effectiveStyleProfile
    let fm = FileManager.default
    try fm.moveItem(at:failed.file,to:failed.directory.appendingPathComponent("prior-state.json"))
    try fm.createDirectory(at:failed.file,withIntermediateDirectories:false)
    for reset in [false,true] {
        var rejected = false
        do {
            if reset { try failed.resetStyleProfile() }
            else { try failed.recordStyleObservation(scenario:.mail,dimension:.requestTone,direction:.polite) }
        } catch { rejected = true }
        try check(rejected && failed.effectiveStyleProfile == original, reset ? "rollback-reset":"rollback-record")
    }
    let web = owner.web!
    @discardableResult func js(_ code: String) async throws -> Bool {
        try await web.evaluateJavaScript(code) as? Bool == true
    }
    func waitFor(_ code: String, _ name: String) async throws {
        for _ in 0..<120 {
            if try await js(code) { try check(true,name); return }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        throw ZiError("个性化界面未达到预期 " + name)
    }
    func capture(_ name: String) async throws {
        guard let folder = ProcessInfo.processInfo.environment["ZIVOICE_UI_SNAPSHOT_DIR"] else { return }
        try await Task.sleep(nanoseconds:100_000_000)
        let shot = try await web.takeSnapshot(configuration:nil)
        guard let raw = shot.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data:raw),
              let png = bitmap.representation(using:.png, properties:[:]) else { throw ZiError("个性化截图失败") }
        try png.write(to:URL(fileURLWithPath:folder).appendingPathComponent("style-\(name).png"))
    }
    try check(try await js("""
    (()=>{
      const now = new Date();
      const row = (delivery, status='completed') => ({delivery,status,createdAt:now.toISOString()});
      const rows=['inserted','displayed','dispatched','unconfirmed','card','new-state'].map(s=>row(s));
      rows.push({...row('inserted'),deliveryRun:{status:'inserted'}},row('card','failed'),
        {...row('card'),deleted:true},{...row('card'),createdAt:'invalid'});
      const s=homeInsights(rows,now);
      return s.sessions===7 && Object.values(s.delivery).every(n=>n===1) &&
        deliverySummary(s).includes('已发送粘贴 1 次') && deliverySummary(s).includes('旧版输入标记 1 次') &&
        deliveryBucket({...row('inserted'),deliveryRun:{status:'displayed'}})==='unknown' &&
        deliveryDescription({...row('inserted'),deliveryRun:{status:'displayed'}})==='状态未知'
    })()
    """),"home-delivery-buckets")
    let home = "[data-annotation-id=zv-style-home]"
    let report = "[data-annotation-id=zv-style-report]"
    let learning = "[data-annotation-id=zv-style-learning]"
    let size = owner.window.contentView!.frame.size
    defer { owner.window.setContentSize(size) }
    owner.phase = "idle"
    owner.broadcast()
    try await js("navigate('home'); true")
    try await waitFor("document.querySelectorAll('\(home)').length===1 && document.querySelector('\(home)').getBoundingClientRect().width>0", "home-card-visible")
    try await js("settingsOpen('个性化');true")
    try await waitFor("document.querySelectorAll('\(learning)').length===1 && document.querySelectorAll('\(report)').length===1 && !document.querySelector('#settingsBody').innerText.includes('尚未接入风格')", "both-settings-sections")
    let store = owner.store
    func reload() throws -> DiskState { try StateStore(directory:store.directory).state }
    func receive(_ s:StyleScenario, _ a:String, _ b:String, valid:Bool=true) {
        owner.receiveStyleEdit(scenario:s,rawText:a,before:a,after:b,fieldIsCurrent:{valid})
    }
    let savedPreferences = store.state.preferences
    store.state.preferences.useDictionary = false
    store.state.preferences.learnDictionary = false
    try store.save()
    let legacy = try reload()
    try check(!legacy.preferences.styleLearningEnabled && legacy.styleProfile == nil,"legacy-opt-in")
    receive(.chat,from,to)
    try check(store.state.styleProfile == nil,"disabled-rejects")
    let records = store.state.records.map(\.id), terms = store.state.terms.map(\.id)
    owner.broadcast()
    try await js("navigate('home');document.querySelector('.style-report-link').click();true")
    try await waitFor("!document.querySelector('#settingsModal').hidden && !document.querySelector('#learnStyle').checked && document.querySelector('.style-report-value strong').innerText==='—'","open-empty-from-card")
    try await js("document.querySelector('#learnStyle').click();true")
    try await waitFor("!settingsSaving && state.preferences.learnStyle===true && state.styleReport.enabled","instant-opt-in")
    try check(try reload().preferences.styleLearningEnabled && !store.state.preferences.useDictionary,"persisted-independent")
    receive(.chat,from,to,valid:false)
    owner.phase = "recording"
    receive(.chat,from,to)
    owner.phase = "idle"
    try check(store.state.styleProfile == nil,"skip-busy-stale-field")
    for _ in 0..<3 { receive(.chat,from,to) }
    receive(.mail,pairs[1].0,pairs[1].1)
    let stored = try reload().styleProfile
    let summary = LocalStyleEngine.report(profile:store.effectiveStyleProfile,enabled:true)
    try check(stored == store.effectiveStyleProfile && summary.activePreferenceCount == 1 && summary.totalCorrections == 4 && summary.recordedScenarioCount == 2 && summary.overallProgressText == "13.3%","weighted-report-reload")
    let encoded = String(decoding:try JSONEncoder().encode(stored),as:UTF8.self)
    try check(!encoded.contains("会议纪要") && !encoded.contains("文档") && !encoded.contains("bundleIdentifier") && !encoded.contains("rawText"), "no-learning-text")
    try await waitFor("document.querySelector('.style-home-num').textContent==='13.3%' && document.querySelector('.style-report-value strong').textContent==='13.3%' && document.querySelectorAll('[data-style-scenario]').length===5 && document.querySelector('[data-style-scenario=chat]').innerText.includes('20.0%') && document.querySelector('[data-style-scenario=mail]').innerText.includes('6.7%')", "two-live-reports")
    for width in [1080,760] {
        owner.window.setContentSize(NSSize(width:width,height:width == 1080 ? 750:580))
        try await Task.sleep(nanoseconds:100_000_000)
        try await js("navigate('home');document.body.classList.toggle('dark',\(width==760));true")
        try check(try await js("document.documentElement.scrollWidth<=innerWidth+1 && document.querySelector('\(home)').getBoundingClientRect().right<=innerWidth+1 && document.querySelectorAll('#modeButtons button').length===4"), "home-fits-\(width)")
        try await js("document.querySelector('#homeStyleCard').scrollIntoView({block:'center'});true")
        try check(try await js("[...document.querySelectorAll('.style-cat-name')].every(e=>e.scrollWidth<=e.clientWidth+1)"),"category-labels-\(width)")
        try await capture("home-\(width)")
        try await js("document.querySelector('.style-report-link').click();true")
        try check(try await js("document.querySelector('#settingsScroll').scrollWidth<=document.querySelector('#settingsScroll').clientWidth+1 && document.querySelector('\(report)').getBoundingClientRect().width>0 && !!document.querySelector('#useDictionary') && !!document.querySelector('#audioRetention')"), "report-fits-\(width)")
        try await capture("report-\(width)")
    }
    try await js("document.querySelector('#learnStyle').click();true")
    try await waitFor("!settingsSaving && !state.preferences.learnStyle && !state.styleReport.enabled && document.querySelector('#styleReport').innerText.includes('暂停') && !document.querySelector('#styleReport').innerText.includes('已生效') && state.styleReport.activePreferenceCount===0","paused")
    receive(.chat,to,from)
    let disabled = try reload()
    try check(!disabled.preferences.styleLearningEnabled && disabled.styleProfile == stored,"pause-retains")
    try await js("document.querySelector('#styleResetAsk').click();document.querySelector('#styleResetCancel').click();true")
    try check(try reload().styleProfile == stored && store.effectiveStyleProfile == stored,"cancel-reset")
    try await js("document.querySelector('#styleResetAsk').click();document.querySelector('#styleResetConfirm').click();true")
    try await waitFor("!styleResetPending && state.styleReport.totalCorrections===0 && document.querySelector('.style-home-num').textContent==='—' && document.querySelector('.style-report-value strong').textContent==='—'", "confirm-reset")
    let cleared = try reload()
    try check(cleared.styleProfile?.scenarios.isEmpty == true && cleared.terms.map(\.id) == terms && cleared.records.map(\.id) == records,"reset-only-style")
    store.state.preferences = savedPreferences
    try store.save()
    owner.broadcast()
    try await js("navigate('home');true")
    return passed
}
