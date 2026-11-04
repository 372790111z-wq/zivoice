import AppKit
import WebKit

@MainActor func resultCardTests(owner: ApplicationController) async throws -> [String] {
    var passed: [String] = []
    func check(_ condition: Bool, _ name: String) throws {
        guard condition else { throw ZiError("断言失败：" + name) }; passed.append(name)
    }
    let saved = owner.store.state
    defer { owner.resultCard?.close(); owner.resultCard = nil; owner.store.state = saved; try? owner.store.save() }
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
    try check(owner.resultCard?.window?.isVisible == false, "ordinary-dictation-unconfirmed-presentation-remains-unchanged")
    _ = try await owner.web.evaluateJavaScript("document.querySelector('#textModel').value=window.resultCardDraftBefore;editing=window.resultCardEditingBefore;delete window.resultCardDraftBefore;delete window.resultCardEditingBefore;")
    return passed
}
