import AppKit
import WebKit

@MainActor func translationChecks(owner: ApplicationController) async throws -> [String] {
    var passed:[String]=[]
    func check(_ ok:Bool,_ name:String)throws {
        guard ok else {throw ZiError("翻译检查失败：" + name)}
        passed.append("translation-"+name)
    }
    let en=TranslationRoute.en, zh=TranslationRoute.zh
    var pref=Preferences()
    let legacyData=try JSONEncoder().encode(pref)
    let legacy=try JSONDecoder().decode(Preferences.self,from:legacyData)
    try check(legacy.effectiveTranslationMode=="auto" && legacy.translationMode == nil,"legacy-default-english")
    pref.targetLanguages=[zh,en];try check(pref.effectiveTranslationMode=="fixed","legacy-multiple-targets")
    pref.targetLanguages=["Français"];pref.translationTarget="Français"
    try check(pref.effectiveTranslationMode=="fixed","legacy-single-non-english")
    pref.translationMode="unexpected";try check(!pref.validTranslationSettings,"reject-unknown-mode")
    pref=Preferences()
    for provider in ["apple","qwen3","whisper","remote"] {
        pref.asr.provider=provider
        try check(pref.recognitionLocale(for:"translation")==(["qwen3","whisper"].contains(provider) ? "auto":pref.locale) &&
           pref.recognitionLocale(for:"dictation")==pref.locale,"asr-"+provider)
    }
    let cases:[(String,String?)]=[
        ("公开输入测试。",en),("地点、时间和金额。",en),("HELLO WORLD",zh),("今天天气怎么样？",en),("How is the weather today?",zh),("你好，ChatGPT",en),("Meet me at 3.",zh),
        ("明天开会 at 3 pm",en),("帮我 review 一下这个方案。",en),("Please send the 合同 to Alex tomorrow.",zh),
        ("example.com/welcome",nil),("你好GPT",en),("NO THANKS",zh),("你好ChatGPT",en),("Review 方案",nil),("NASA",nil),("2026-12-16 15:30",nil),("https://example.org/hello",nil),
        ("hello@example.com",nil),("Bonjour tout le monde",nil),("今天天気はどうですか",nil),("OK",nil),
        ("Hello",zh),("I need to 打车",zh),("请保留金额 1008.06 元，不要转账。",en),
        ("Could we move tomorrow’s meeting to three in the afternoon? I’d like a little more time to go over the numbers.",zh)
    ]
    for (i,item) in cases.enumerated() {
        let route=try TranslationRoute.resolve(item.0,preferences:pref)
        try check(route?.target==item.1,"source-\(i)")
    }
    pref.translationMode="fixed"
    for target in TranslationRoute.languages {
        pref.targetLanguages=[target];pref.translationTarget=target
        let a=try TranslationRoute.resolve("Hello",preferences:pref)
        let b=try TranslationRoute.resolve("帮我 review 一下方案",preferences:pref)
        try check(a?.target==target && b?.target==target && b?.unchanged==false,"fixed-"+target)
    }
    let config=URLSessionConfiguration.ephemeral;config.protocolClasses=[FixtureProtocol.self]
    let store=try StateStore(directory:owner.store.directory.appendingPathComponent("translation-fixtures"))
    let ui=try ApplicationController(store:store,services:ModelServices(configuration:config),credentialReader:{_ in nil})
    ui.buildWindow();ui.buildFloating();ui.window.orderOut(nil)
    let panel=ui.translationPanel, board=NSPasteboard(name:.init("zivoice-translation-"+UUID().uuidString))
    let systemCount=NSPasteboard.general.changeCount
    defer {
        ui.cancelRun();ui.deliveryRecovery?.close();ui.failureRecovery?.close();ui.window.close();ui.floating.close()
        if let item=ui.statusItem {NSStatusBar.system.removeStatusItem(item)}
        board.releaseGlobally();FixtureProtocol.route="success";FixtureProtocol.translationMessages=[]
    }
    func waitFor(_ test:()->Bool) async throws {
        for _ in 0..<250 {if test(){return};try await Task.sleep(nanoseconds:10_000_000)}
        throw ZiError("等待翻译检查状态超时")
    }
    for _ in 0..<150 {
        if (try? await ui.web.evaluateJavaScript("document.querySelector('#boot')?.hidden")) as? Bool == true {break}
        try await Task.sleep(nanoseconds:20_000_000)
    }
    let mode=try await ui.web.evaluateJavaScript("settingsOpen('设置');document.querySelector('#translationMode').value") as? String
    try check(mode=="auto","web-auto-by-default")
    _=try await ui.web.evaluateJavaScript("""
    for(const [id,value] of [['translationMode','fixed'],['translationTarget','日本語']]){
      const el=document.getElementById(id);el.value=value;el.dispatchEvent(new Event('change'))
    }
    """)
    try await waitFor {store.state.preferences.translationTarget=="日本語"}
    let persisted=try StateStore(directory:store.directory)
    try check(persisted.state.preferences.translationMode=="fixed" && persisted.state.preferences.targetLanguages.contains("日本語"),"bridge-save-reload")
    pref=Preferences();pref.text=ServiceConfig(provider:"remote",endpoint:"https://public-fixture.invalid/v1",model:"fixture",allowRemote:true)
    store.state.preferences=pref
    let url=store.directory.appendingPathComponent("unused.wav")
    func fresh(_ text:String) -> VoiceRecord {
        var r=VoiceRecord();r.mode="translation";r.rawText=text
        r.asrRun=ModelRun(provider:"fixture",endpoint:"local",configuredModel:"fixture",requestedModel:"fixture",status:"success")
        ui.current=r;ui.target=nil
        return r
    }
    func process(_ record:VoiceRecord) async {
        await ui.process(record:record,url:url,preferences:pref,ticket:ui.generation)
    }
    func saved(_ r:VoiceRecord) throws -> VoiceRecord {
        guard let value=store.state.records.first(where:{$0.id==r.id}) else {throw ZiError("翻译记录缺失")}
        return value
    }
    let root=panel.window.contentView!
    func button(_ id:String) throws -> NSButton {
        guard let b=root.subviews.compactMap({$0 as? NSButton}).first(where:{$0.accessibilityIdentifier()==id}) else {throw ZiError("未找到按钮 "+id)}
        return b
    }
    func snapshot(_ name:String) throws {
        guard let folder=ProcessInfo.processInfo.environment["ZIVOICE_UI_SNAPSHOT_DIR"] else {return}
        root.layoutSubtreeIfNeeded()
        guard let bitmap=root.bitmapImageRepForCachingDisplay(in:root.bounds) else {throw ZiError("浮窗快照不可用")}
        root.cacheDisplay(in:root.bounds,to:bitmap)
        try bitmap.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:folder).appendingPathComponent("translation-"+name+".png"))
    }
    FixtureProtocol.route="translation"
    let front=NSWorkspace.shared.frontmostApplication?.processIdentifier
    for (text,target) in [("公开输入测试。",en),("地点、时间和金额。",en),("HELLO WORLD",zh),("今天天气怎么样？",en),("How is the weather today?",zh)] {
        let count=FixtureProtocol.paths.count,r=fresh(text)
        await process(r)
        let result=try saved(r)
        try check(result.status=="completed" && result.translation?.target==target && result.finalText != text &&
                  FixtureProtocol.paths.count==count+1 && FixtureProtocol.translationMessages.first?["content"]?.contains(target==zh ? "翻译成简体中文" : "into "+target)==true &&
                  FixtureProtocol.translationMessages.last?["content"]==text,"one-model-call-"+target)
        try check(panel.window.isVisible && !ui.window.isVisible && NSWorkspace.shared.frontmostApplication?.processIdentifier==front,"nonactivating-"+target)
    }
    try snapshot("result")
    let height=panel.window.frame.height
    try button("zv-translation-source").performClick(nil)
    try check(panel.window.frame.height>height && height<275,"source-expansion")
    try snapshot("expanded")
    let original=try saved(ui.current!)
    let modeItem=NSMenuItem(title:"固定译为英语",action:nil,keyEquivalent:"")
    modeItem.representedObject=en
    let beforeSwitch=FixtureProtocol.paths.count
    _=try await ui.web.evaluateJavaScript("settingsOpen('模型与服务');document.querySelector('#asrProvider').value='remote';document.querySelector('#asrProvider').dispatchEvent(new Event('change'))")
    panel.selectMode(modeItem)
    try await waitFor {root.subviews.compactMap{$0 as? NSTextField}.contains{$0.stringValue.contains("设置正在更改")}}
    try check(store.state.preferences.effectiveTranslationMode=="auto","menu-protects-unsaved-settings")
    _=try await ui.web.evaluateJavaScript("close('#settingsModal')")
    panel.selectMode(modeItem)
    try await waitFor {store.state.preferences.effectiveTranslationMode=="fixed"}
    let afterSwitch=try saved(original)
    try check(afterSwitch.translation==original.translation && FixtureProtocol.paths.count==beforeSwitch,"menu-next-only-no-resend")
    modeItem.title="中英自动互译";modeItem.representedObject=""
    panel.selectMode(modeItem)
    try await waitFor {store.state.preferences.effectiveTranslationMode=="auto"}
    try check(store.state.preferences.translationTarget==en,"back-to-auto-keeps-fixed-target")
    var deleted=original;deleted.deleted=true;try store.upsert(deleted)
    try button("zv-translation-copy").performClick(nil)
    try check(panel.window.isVisible && root.subviews.compactMap({$0 as? NSTextField}).contains(where:{$0.stringValue.contains("恢复")}),"deleted-record-rejected")
    try store.upsert(original)
    var uncertain=original;uncertain.delivery="unconfirmed";try store.upsert(uncertain)
    ui.presentDelivery(TextDeliveryResult(status:"unconfirmed",method:"native_paste",reason:"readback_not_confirmed"),record:uncertain)
    try check(!panel.window.isVisible && ui.deliveryRecovery?.window?.isVisible==true,"unconfirmed-needs-explicit-view")
    let viewResult=ui.deliveryRecovery?.window?.contentView?.subviews.compactMap{$0 as? NSStackView}.first?.arrangedSubviews.compactMap{$0 as? NSButton}.first
    viewResult?.performClick(nil)
    try check(panel.window.isVisible && root.subviews.compactMap({$0 as? NSTextField}).contains(where:{$0.stringValue.contains("请先检查原输入框")}),"unconfirmed-view-warning")
    ui.deliveryRecovery?.close()
    ui.presentDelivery(TextDeliveryResult(status:"inserted",method:"fixture",reason:"matched"),record:original)
    try check(!panel.window.isVisible,"no-success-popup")
    var count=FixtureProtocol.paths.count
    pref.translationMode="fixed";let same=fresh("How is the weather today?");await process(same)
    let kept=try saved(same)
    try check(kept.translation?.unchanged==true && kept.finalText==same.rawText && FixtureProtocol.paths.count==count,"unchanged-no-request")
    pref.translationMode="auto"
    for cancel in [true,false] {
        let item=fresh("Review 方案")
        let job=Task { @MainActor in await process(item) }
        try await waitFor {panel.window.isVisible && root.accessibilityIdentifier()=="zv-translation-choice"}
        try check(FixtureProtocol.paths.count==count,"no-request-before-choice-\(cancel)")
        if cancel {try snapshot("choice");try check(panel.requestEscape(),"choice-escape-handled")} else {try button("zv-translation-zh").performClick(nil)}
        await job.value
        let result=try saved(item)
        if cancel {try check(result.status=="cancelled" && ui.phase=="idle" && FixtureProtocol.paths.count==count,"cancel-choice")}
        else {try check(result.translation?.manual==true && result.deliveryRun?.reason=="manual_translation" && result.translation?.target==zh && FixtureProtocol.paths.count==count+1,"choice-preview-only")}
    }
    let next=fresh("明天开会。");await process(next)
    let routed=try saved(next)
    try check(routed.translation?.manual==false && routed.translation?.target==en,"manual-does-not-persist")
    count=FixtureProtocol.paths.count
    let cancelled=fresh("12345")
    let pending=Task { @MainActor in await process(cancelled) }
    try await waitFor {root.accessibilityIdentifier()=="zv-translation-choice" && panel.window.isVisible}
    ui.cancelRun(source:"fixture");await pending.value
    try check(!panel.window.isVisible && ui.phase=="idle" && FixtureProtocol.paths.count==count,"external-cancel-resumes-once")
    FixtureProtocol.route="success"
    let wrong=fresh("明天见");await process(wrong)
    let wrongLanguage=try saved(wrong)
    try check(wrongLanguage.status=="failed" && wrongLanguage.deliveryRun==nil && !panel.window.isVisible,"wrong-language-not-delivered")
    ui.failureRecovery?.close()
    let mixed="Please send the 合同 to Alex tomorrow."
    guard let auto=try TranslationRoute.resolve(mixed,preferences:pref) else {throw ZiError("混合语言方向缺失")}
    do {
        try auto.validateAutomaticResult(mixed,original:mixed)
        throw ZiError("未拦截原文回显")
    } catch let error as ZiError {
        try check(error.message.contains("预期语言"),"mixed-source-echo-rejected")
    }
    FixtureProtocol.route="timeout"
    let slow=fresh("明天见");await process(slow)
    let timeout=try saved(slow)
    try check(timeout.status=="failed" && timeout.deliveryRun==nil && !panel.window.isVisible,"timeout-not-delivered")
    ui.failureRecovery?.close()
    FixtureProtocol.route="no-finish"
    let partial=fresh("明天见");await process(partial)
    let incomplete=try saved(partial)
    try check(incomplete.status=="failed" && incomplete.deliveryRun==nil && !panel.window.isVisible,"missing-finish-not-delivered")
    ui.failureRecovery?.close()
    FixtureProtocol.route="truncated"
    let failed=fresh("明天下午开会");await process(failed)
    let rejected=try saved(failed)
    try check(rejected.status=="failed" && rejected.deliveryRun==nil && !panel.window.isVisible,"truncated-output-rejected")
    ui.failureRecovery?.close()
    var long=original;long.finalText=String(repeating:"明天下午三点开会，预算为 1008.06 元。\n",count:60)
    long.asrSourceText=String(repeating:"The meeting is at 3 p.m. tomorrow.\n",count:40)
    var fail=true
    panel.show(long,preferences:pref,copyAction:{ raw in
        if fail {fail=false;throw ZiError("复制失败，请重试。")}
        try HistoryCopy.writeTranslation(long,original:raw,to:board)
    },changeMode:{_,_ in})
    try button("zv-translation-source").performClick(nil)
    try snapshot("long")
    let scrolls=root.subviews.compactMap{$0 as? NSScrollView}
    try check(scrolls.count==2 && scrolls.allSatisfy{!$0.isHidden && $0.documentView!.frame.height>$0.frame.height},"both-scroll")
    let copy=try button("zv-translation-copy")
    copy.performClick(nil)
    try check(copy.isEnabled && panel.window.isVisible && board.string(forType:.string)==nil,"copy-failure-retry")
    try button("zv-translation-copy-source").performClick(nil)
    try check(board.string(forType:.string)==long.asrSourceText && panel.window.isVisible,"full-original-private-board")
    copy.performClick(nil)
    try check(copy.title=="已复制" && board.string(forType:.string)==long.finalText,"full-result-private-board")
    try check(panel.requestEscape(),"result-escape-handled")
    panel.show(original,preferences:pref,copyAction:{_ in},changeMode:{_,_ in})
    try await Task.sleep(nanoseconds:720_000_000)
    try check(panel.window.isVisible && copy.isEnabled,"no-stale-close")
    copy.performClick(nil)
    try await waitFor {!panel.window.isVisible}
    try check(NSPasteboard.general.changeCount==systemCount,"no-system-clipboard-writes")
    return passed
}
