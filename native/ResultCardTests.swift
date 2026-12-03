import AppKit
import WebKit

@MainActor func resultCardTests(owner: ApplicationController) async throws -> [String] {
    var passed: [String] = []
    func check(_ condition: Bool, _ name: String) throws {
        guard condition else { throw ZiError("断言失败：" + name) }; passed.append(name)
    }
    let saved = owner.store.state
    defer { owner.resultCard?.close(); owner.resultCard = nil; owner.compactResult?.close();owner.compactResult=nil;owner.deliveryRecovery?.close();owner.deliveryRecovery=nil;owner.dictionaryNotice?.close();owner.dictionaryNotice=nil; owner.store.state = saved; try? owner.store.save();owner.broadcast() }
    let draft = "unsaved-result-card-fixture"
    _ = try await owner.web.evaluateJavaScript("window.resultCardDraftBefore=document.querySelector('#textModel').value;window.resultCardEditingBefore=editing;document.querySelector('#textModel').value='\(draft)';document.querySelector('#textModel').dispatchEvent(new Event('input',{bubbles:true}));")
    let mainVisible = owner.window.isVisible
    let foreground = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let outcome = TextDeliveryResult(status:"card", method:"none", reason:"answer_card")
    var record = VoiceRecord(); record.mode = "ask"; record.status = "completed"
    record.rawText = "十七加二十五等于多少？"; record.finalText = "42"
    record.delivery = "card"; record.deliveryRun = outcome
    try owner.store.upsert(record)
    owner.presentDelivery(outcome, record: record)
    try await Task.sleep(nanoseconds: 30_000_000)
    try check(owner.resultCard?.window?.isVisible == true && owner.window.isVisible == mainVisible &&
              NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground,
              "answer-card-shows-without-ordering-main-window-or-changing-foreground")
    let draftKept = try await owner.web.evaluateJavaScript("!document.querySelector('#settingsModal').hidden && document.querySelector('#textModel').value==='\(draft)' && document.querySelector('#resultModal').hidden && editing") as? Bool ?? false
    try check(draftKept && owner.store.state.preferences.text.model == saved.preferences.text.model,
              "detached-card-keeps-unsaved-settings-draft-without-saving-or-stacking-web-modal")
    owner.resultCard?.close()
    try check(owner.window.isVisible == mainVisible, "closing-result-card-does-not-open-main-window")
    record.mode = "command"; record.deliveryRun = TextDeliveryResult(status:"card", method:"none", reason:"not_editable")
    record.finalText = "1. 明天下午四点\n2. 一千零八元零六分\n3. 请不要转账"
    try owner.store.upsert(record)
    owner.presentDelivery(record.deliveryRun!, record: record)
    func views(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap { views($0) } }
    guard let root = owner.resultCard?.window?.contentView else { throw ZiError("结果面板未创建") }
    let all = views(root)
    let texts = all.compactMap { $0 as? NSTextView }
    try check(owner.resultCard?.window?.isVisible == true && texts.contains(where: { $0.string == record.finalText }) &&
              texts.allSatisfy({ !$0.isEditable && $0.isSelectable }) &&
              all.compactMap { $0 as? NSTextField }.contains(where: { $0.stringValue.contains("不是可编辑输入框") }),
              "blocked-rewrite-shows-complete-selectable-result-and-explicit-not-inserted-reason")
    guard let copy = all.compactMap({ $0 as? NSButton }).first(where: { $0.title == "复制结果" }) else { throw ZiError("复制按钮缺失") }
    owner.store.state.records[owner.store.state.records.firstIndex(where: { $0.id == record.id })!].deleted = true
    copy.performClick(nil)
    try check(all.compactMap { $0 as? NSTextField }.contains(where: { $0.stringValue.contains("请先恢复") }),
              "result-copy-reloads-current-record-and-rejects-later-deletion-before-clipboard-write")
    owner.resultCard?.close()
    owner.presentDelivery(TextDeliveryResult(status:"inserted", method:"fixture", reason:"readback_matched"), record: record)
    try check(owner.resultCard?.window?.isVisible == false, "successful-rewrite-does-not-open-an-extra-result-card")
    record.mode = "dictation"
    owner.presentDelivery(TextDeliveryResult(status:"unconfirmed", method:"fixture", reason:"unexpected_value_change"), record: record)
    try check(owner.resultCard?.window?.isVisible == false && owner.deliveryRecovery?.window?.isVisible == true, "unconfirmed-dictation-offers-view-entry-without-opening-result-or-main")
    record.deleted=false;record.delivery="card";record.mode="dictation";record.startSource="shortcut"
    record.finalText="预算是一千零八元零六分。\n请不要转账。"
    try owner.store.upsert(record)
    owner.presentDelivery(TextDeliveryResult(status:"card",method:"none",reason:"no_target"),record:record)
    guard let compact=owner.compactResult?.window,let compactRoot=compact.contentView else { throw ZiError("独立复制浮层缺失") }
    let compactViews=views(compactRoot)
    compactRoot.layoutSubtreeIfNeeded()
    guard let closeButton=compactViews.compactMap({$0 as? NSButton}).first(where:{$0.title == "×"}) else { throw ZiError("关闭按钮缺失") }
    try check(closeButton.convert(closeButton.bounds,to:compactRoot).maxX >= compactRoot.bounds.width-22,"compact-close-button-is-at-top-right-not-next-to-title")
    try check(compact.frame.width == 360 && compact.frame.height <= 140,"compact-short-result-is-360-wide-without-empty-body-space")
    guard let compactHeading=compactViews.compactMap({$0 as? NSTextField}).first(where:{$0.stringValue == "复制最后的转录"}),let group=compactHeading.superview else { throw ZiError("居中标题缺失") }
    try check(abs(group.convert(group.bounds,to:compactRoot).midX-compactRoot.bounds.midX) < 1,"compact-info-and-heading-group-is-centered")
    if let folder=ProcessInfo.processInfo.environment["ZIVOICE_UI_SNAPSHOT_DIR"],let bitmap=compactRoot.bitmapImageRepForCachingDisplay(in:compactRoot.bounds) {
        try FileManager.default.createDirectory(at:URL(fileURLWithPath:folder),withIntermediateDirectories:true)
        compactRoot.cacheDisplay(in:compactRoot.bounds,to:bitmap)
        if let png=bitmap.representation(using:.png,properties:[:]) { try png.write(to:URL(fileURLWithPath:folder).appendingPathComponent("compact-result-native.png")) }
    }
    try check(compact.isVisible && owner.window.isVisible == mainVisible && NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground && compactViews.compactMap({$0 as? NSTextView}).contains(where:{$0.string == record.finalText && $0.isSelectable}),"dictation-no-input-compact-panel-keeps-complete-result-and-foreground")
    guard let compactCopy=compactViews.compactMap({$0 as? NSButton}).first(where:{$0.title == "复制"}) else { throw ZiError("浮层复制按钮缺失") }
    owner.store.state.records[owner.store.state.records.firstIndex(where:{$0.id == record.id})!].deleted=true
    compactCopy.performClick(nil)
    try check(compact.isVisible && compactCopy.title == "复制" && compactViews.compactMap({$0 as? NSTextField}).contains(where:{$0.stringValue.contains("请先恢复")}),"compact-copy-reloads-record-and-never-reports-false-success")
    // Real native named pasteboard: no access to the user's general clipboard.
    let copyBoard=NSPasteboard(name:NSPasteboard.Name("zivoice-compact-"+UUID().uuidString))
    defer { copyBoard.releaseGlobally() }
    record.deleted=false
    let shortRecord=record
    var copyWrites=0
    owner.compactResult?.configure(title:"复制最后的转录",body:shortRecord.finalText,closeOnSuccess:true) { try HistoryCopy.write(shortRecord,to:copyBoard);copyWrites += 1 }
    owner.compactResult?.present();compactCopy.performClick(nil)
    try check(compact.isVisible && compactCopy.title == "已复制" && compactCopy.isEnabled && copyBoard.string(forType:.string) == shortRecord.finalText,"compact-success-shows-copied-feedback-before-close")
    if let folder=ProcessInfo.processInfo.environment["ZIVOICE_UI_SNAPSHOT_DIR"],let bitmap=compactRoot.bitmapImageRepForCachingDisplay(in:compactRoot.bounds) {
        compactRoot.cacheDisplay(in:compactRoot.bounds,to:bitmap)
        if let png=bitmap.representation(using:.png,properties:[:]) { try png.write(to:URL(fileURLWithPath:folder).appendingPathComponent("compact-copied-native.png")) }
    }
    compactCopy.performClick(nil)
    try check(copyWrites == 1,"copy-feedback-ignores-repeat-click-without-rewriting-clipboard")
    try await Task.sleep(nanoseconds:250_000_000)
    try check(compact.isVisible,"compact-copied-feedback-remains-visible-before-deadline")
    try await Task.sleep(nanoseconds:450_000_000)
    try check(!compact.isVisible,"compact-copied-feedback-closes-after-delay")
    var longRecord=shortRecord;longRecord.finalText=String(repeating:"完整长文：预算一千零八元零六分，请不要转账。\n",count:40)
    let longFixture=longRecord
    owner.compactResult?.configure(title:"复制最后的转录",body:longFixture.finalText,closeOnSuccess:true) { try HistoryCopy.write(longFixture,to:copyBoard) }
    owner.compactResult?.present();compactRoot.layoutSubtreeIfNeeded()
    try check(compact.frame.width == 360 && compact.frame.height <= 240 && compactViews.compactMap({$0 as? NSScrollView}).contains(where:{$0.hasVerticalScroller}) && compactCopy.convert(compactCopy.bounds,to:compactRoot).minY >= 0,"compact-long-result-scrolls-with-visible-copy-action")
    if let folder=ProcessInfo.processInfo.environment["ZIVOICE_UI_SNAPSHOT_DIR"],let bitmap=compactRoot.bitmapImageRepForCachingDisplay(in:compactRoot.bounds) {
        compactRoot.cacheDisplay(in:compactRoot.bounds,to:bitmap)
        if let png=bitmap.representation(using:.png,properties:[:]) { try png.write(to:URL(fileURLWithPath:folder).appendingPathComponent("compact-result-long-native.png")) }
    }
    compactCopy.performClick(nil)
    try check(compact.isVisible && compactCopy.title == "已复制" && copyBoard.string(forType:.string) == longFixture.finalText,"compact-long-copy-is-not-truncated-with-visible-feedback")
    // A new result arrives before the previous success timer fires.
    owner.compactResult?.configure(title:"复制最后的转录",body:"下一条结果",closeOnSuccess:true) {}
    owner.compactResult?.present()
    try await Task.sleep(nanoseconds:700_000_000)
    try check(compact.isVisible && compactCopy.title == "复制" && compactCopy.isEnabled,"old-copy-timer-cannot-close-new-result")
    compactCopy.performClick(nil);compact.orderOut(nil)
    owner.compactResult?.configure(title:"复制最后的转录",body:"关闭后新结果",closeOnSuccess:true) {}
    owner.compactResult?.present()
    try await Task.sleep(nanoseconds:700_000_000)
    try check(compact.isVisible && compactCopy.title == "复制","manual-dismiss-invalidates-copy-timer")
    owner.compactResult?.configure(title:"复制最后的转录",body:"新的结果",closeOnSuccess:true) { throw ZiError("复制失败，请重试。") }
    owner.compactResult?.present();compactCopy.performClick(nil)
    try check(compact.isVisible && compactCopy.title == "复制" && compactViews.compactMap({$0 as? NSTextView}).contains(where:{$0.string == "新的结果"}),"compact-new-result-resets-success-and-failure-keeps-content")
    owner.compactResult?.close()
    owner.presentDelivery(TextDeliveryResult(status:"unconfirmed",method:"fixture",reason:"unreadable"),record:record)
    try check(!compact.isVisible,"unconfirmed-never-opens-misleading-copy-fallback")
    guard let recovery=owner.deliveryRecovery?.window,let recoveryRoot=recovery.contentView,
          let viewResult=views(recoveryRoot).compactMap({$0 as? NSButton}).first(where:{$0.title == "查看结果"}) else {throw ZiError("未能核验时缺少查看入口")}
    try check(recovery.isVisible && !recovery.canBecomeKey && !recovery.canBecomeMain && owner.window.isVisible == mainVisible && NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground,"recovery-entry-never-takes-editor-focus-or-opens-home")
    if let folder=ProcessInfo.processInfo.environment["ZIVOICE_UI_SNAPSHOT_DIR"],let bitmap=recoveryRoot.bitmapImageRepForCachingDisplay(in:recoveryRoot.bounds) {
        recoveryRoot.cacheDisplay(in:recoveryRoot.bounds,to:bitmap)
        if let png=bitmap.representation(using:.png,properties:[:]) {try png.write(to:URL(fileURLWithPath:folder).appendingPathComponent("delivery-recovery-native.png"))}
    }
    record.finalText="最新公开结果";record.deleted=false;try owner.store.upsert(record)
    let clipboardBefore=NSPasteboard.general.changeCount
    viewResult.performClick(nil)
    try check(!recovery.isVisible && compact.isVisible && compactViews.compactMap({$0 as? NSTextView}).contains(where:{$0.string==record.finalText}) && NSPasteboard.general.changeCount==clipboardBefore,"view-entry-reloads-latest-result-without-copying-or-reinserting")
    try check(compactViews.compactMap({$0 as? NSTextField}).contains(where:{$0.stringValue=="请先检查原输入框"}),"unknown-delivery-copy-view-keeps-duplicate-paste-caution")
    compact.orderOut(nil)
    owner.presentDelivery(TextDeliveryResult(status:"displayed",method:"native_paste",reason:"complete_result_visible_original_change_unverified"),record:record)
    try check(!recovery.isVisible && !compact.isVisible && owner.resultCard?.window?.isVisible != true,"displayed-result-ends-without-warning-or-recovery-popup")
    let shown = try await owner.web.evaluateJavaScript("deliveryDescription({delivery:'displayed',deliveryRun:{status:'displayed'}})") as? String
    let unknown = try await owner.web.evaluateJavaScript("deliveryDescription({delivery:'unconfirmed'})") as? String
    try check(shown == "文字已显示 · 原内容变化未核验" && unknown == "已尝试输入 · 未能核验","history-distinguishes-visible-text-from-strict-proof-and-unknown")
    let oldHistory = try await owner.web.evaluateJavaScript("deliveryDescription({delivery:'inserted'})") as? String
    try check(oldHistory == "旧版输入标记 · 未记录回读","legacy-history-is-not-upgraded-to-new-proof")
    owner.presentDelivery(TextDeliveryResult(status:"unconfirmed",method:"fixture",reason:"unreadable"),record:record)
    record.deleted=true;try owner.store.upsert(record);viewResult.performClick(nil)
    try check(!recovery.isVisible && !compact.isVisible,"deleted-result-is-not-resurrected-by-old-view-entry")
    record.deleted=false;try owner.store.upsert(record)
    let automatic=DictionaryCorrection(original:"智能启悟",replacement:"智能起舞")
    owner.store.state.preferences.useDictionary=true;owner.store.state.preferences.learnDictionary=false
    owner.commitDictionaryEdit(automatic)
    try check(!owner.store.state.terms.contains(where:{$0.text == automatic.replacement}),"disabled-learning-does-not-persist-correction")
    owner.store.state.preferences.learnDictionary=true;owner.commitDictionaryEdit(automatic)
    guard let learned=owner.store.state.terms.first(where:{$0.text == automatic.replacement}),let noticeRoot=owner.dictionaryNotice?.window?.contentView else { throw ZiError("自动添加未生成真实词条和面板") }
    try check(learned.source == "auto" && learned.aliases == [automatic.original] && owner.window.isVisible == mainVisible && NSWorkspace.shared.frontmostApplication?.processIdentifier == foreground,"auto-learning-persists-source-and-alias-without-activating-main")
    guard let undo=views(noticeRoot).compactMap({$0 as? NSButton}).first(where:{$0.title == "撤销添加"}) else { throw ZiError("撤销入口缺失") }
    undo.performClick(nil)
    try check(owner.store.state.terms.first(where:{$0.id == learned.id})?.deleted == true && undo.title == "已撤销" && owner.dictionaryNotice?.window?.isVisible == true,"automatic-term-undo-is-real-soft-delete")
    owner.commitDictionaryEdit(automatic)
    try check(owner.store.state.terms.filter({$0.text == automatic.replacement}).count == 1 && owner.store.state.terms.first(where:{$0.id == learned.id})?.deleted == true,"undone-term-cannot-be-automatically-readded")
    let approvedEdit=DictionaryCorrection(original:"Coddex",replacement:"Codex")
    owner.commitDictionaryEdit(approvedEdit)
    let approved=owner.store.state.terms.first(where:{$0.text == approvedEdit.replacement})
    try check(approved?.source == "auto" && approved?.aliases == [approvedEdit.original],"model-approved-english-correction-needs-no-confirmation-popup")
    let aliasesBefore=approved?.aliases
    owner.commitDictionaryEdit(DictionaryCorrection(original:"Codeex",replacement:"CODEX"))
    try check(owner.store.state.terms.first(where:{$0.id == approved?.id})?.aliases == aliasesBefore,"case-folded-existing-word-is-not-mutated-by-auto-learning")
    owner.stopDictionaryLearning()
    owner.presentDelivery(TextDeliveryResult(status:"dispatched",method:"native_paste",reason:"paste_event_posted"),record:record)
    try check(owner.dictionaryNotice?.window?.isVisible != true && !compact.isVisible && !recovery.isVisible,"plain-dispatch-has-no-readback-warning-or-learning-popup")
    let dispatchedDescription=try await owner.web.evaluateJavaScript("deliveryDescription({delivery:'dispatched',deliveryRun:{status:'dispatched'}})") as? String
    try check(dispatchedDescription == "已发送粘贴 · 可复制最近转写","history-dispatch-does-not-claim-readback-confirmation")
    _ = try await owner.web.evaluateJavaScript("document.querySelector('#textModel').value=window.resultCardDraftBefore;editing=window.resultCardEditingBefore;delete window.resultCardDraftBefore;delete window.resultCardEditingBefore;")
    return passed
}
