import AppKit

@MainActor final class FixtureEditor: EditorDeliveryEndpoint {
    var selectionAtCapture: NSRange? = NSRange(location:0,length:0)
    var selectedTextAtCapture = ""
    var canReplaceAX = true, canPaste = true, prefersPaste = false
    var current = true, loseFocusAfterAttempt = false
    var axChangesValue = true, pasteChangesValue = true, unexpectedAXValue = false
    var state = EditorSnapshot(value:"",selection:NSRange(location:0,length:0))
    var axCalls = 0, pasteCalls = 0, restoreCalls = 0, capabilityReads = 0
    var pasteFailure: String?, changeBeforeFailedPaste = false
    var intermediateSnapshots: [EditorSnapshot] = []
    var postAttemptReads = 0, loseFocusAfterReads: Int?
    var snapshotTransform: ((EditorSnapshot)->EditorSnapshot)?
    func capabilities() -> EditorCapabilities { capabilityReads += 1; return EditorCapabilities(canReplaceAX:canReplaceAX,canPaste:canPaste) }
    func isCurrent() -> Bool { current && !(loseFocusAfterAttempt && axCalls+pasteCalls>0) && !(axCalls+pasteCalls>0 && loseFocusAfterReads.map { postAttemptReads >= $0 } == true) }
    func snapshot() -> EditorSnapshot {
        if axCalls+pasteCalls>0 {
            postAttemptReads += 1
            if !intermediateSnapshots.isEmpty { return intermediateSnapshots.removeFirst() }
        }
        return snapshotTransform?(state) ?? state
    }
    func text(in range: NSRange) -> String? {
        guard let value = state.value, range.location >= 0, NSMaxRange(range) <= (value as NSString).length else { return nil }
        return (value as NSString).substring(with:range)
    }
    private func apply(_ text: String) {
        let prior = state
        if let value = TextDelivery.expectedValue(before:prior,text:text), let selection = prior.selection { state = EditorSnapshot(value:value,selection:NSRange(location:selection.location+text.utf16.count,length:0)) }
    }
    func replaceAX(_ text: String) -> Int32 { axCalls += 1; if unexpectedAXValue { state.value = "partial-unexpected" } else if axChangesValue { apply(text) }; return 0 }
    func beginPaste(_ text: String) -> PasteAttempt {
        pasteCalls += 1
        if let pasteFailure { if changeBeforeFailedPaste { state.value = "concurrent user edit" }; return .notPosted(pasteFailure) }
        if pasteChangesValue { apply(text) }; return .posted
    }
    func finishPaste(confirmed: Bool) { restoreCalls += 1 }
}

@MainActor func runTextDeliveryChecks() async throws -> [String] {
    var passed: [String] = []
    func check(_ value: Bool,_ name: String) throws {
        guard value else { throw ZiError("输入检查失败："+name) }; passed.append(name)
        if ProcessInfo.processInfo.environment["ZIVOICE_TEST_TRACE"] == "1" { fputs("PASS \(name)\n",stderr) }
    }
    let native = FixtureEditor()
    let nativeResult = try await TextDelivery.deliver("真实输入",replacingSelection:false,to:native)
    try check(nativeResult.status == "inserted" && nativeResult.reason == "readback_matched" && native.axCalls == 1 && native.pasteCalls == 0,"native-input-is-confirmed-by-readback-not-setter-status")
    let noOp = FixtureEditor(); noOp.axChangesValue = false
    let noOpResult = try await TextDelivery.deliver("不能假成功",replacingSelection:false,to:noOp)
    try check(noOpResult.status == "unconfirmed" && noOp.axCalls == 1 && noOp.pasteCalls == 0,"ax-success-without-visible-effect-is-unconfirmed-and-never-blindly-repeated")
    let identical = FixtureEditor(); identical.state = EditorSnapshot(value:"abc",selection:NSRange(location:0,length:3)); identical.selectionAtCapture = identical.state.selection; identical.selectedTextAtCapture = "abc"; identical.axChangesValue = false
    let identicalResult = try await TextDelivery.deliver("abc",replacingSelection:true,to:identical)
    try check(identicalResult.status == "unconfirmed", "unchanged-selected-value-without-caret-transition-is-not-fake-insertion-proof")
    let rich = FixtureEditor(); rich.prefersPaste = true
    let richResult = try await TextDelivery.deliver("富文本输入",replacingSelection:false,to:rich)
    try check(richResult.status == "inserted" && richResult.method == "native_paste" && rich.axCalls == 0 && rich.pasteCalls == 1 && rich.restoreCalls == 1,"web-editor-uses-one-standard-paste-with-readback-and-cleanup")
    try check(rich.capabilityReads == 1,"delivery-queries-edit-capabilities-once-before-preparation-instead-of-repeated-ax-roundtrips")
    var rangeReads = 0
    let ordinarySnapshot = EditorSnapshot.resolve(value:"正文",selection:NSRange(location:2,length:0),characters:2,placeholder:"提示",readRange:{ _ in rangeReads += 1; return nil })
    try check(ordinarySnapshot.verifiable && ordinarySnapshot.value == "正文" && rangeReads == 0,"consistent-ax-value-does-not-add-an-extra-range-query")
    let emptyHint = EditorSnapshot.resolve(value:"说点什么",selection:NSRange(location:0,length:0),characters:0,placeholder:"说点什么",readRange:{ $0 == NSRange(location:0,length:0) ? "" : nil })
    try check(emptyHint.value == "" && emptyHint.verifiable && emptyHint.evidence["source"] == 3,"declared-empty-placeholder-can-be-read-as-an-empty-editable-range")
    let literalHint = EditorSnapshot.resolve(value:"说点什么",selection:NSRange(location:4,length:0),characters:4,placeholder:"说点什么",readRange:{ _ in rangeReads += 1; return nil })
    try check(literalHint.value == "说点什么" && literalHint.verifiable && rangeReads == 0,"real-content-identical-to-placeholder-is-never-stripped")
    let unprovenHint = EditorSnapshot.resolve(value:"说点什么",selection:NSRange(location:0,length:0),characters:nil,placeholder:"说点什么",readRange:{ _ in "" })
    try check(unprovenHint.value == "说点什么" && unprovenHint.evidence["source"] == 1,"unsupported-character-count-does-not-turn-placeholder-like-content-into-empty")
    let contradictoryZero = EditorSnapshot.resolve(value:"真实正文",selection:NSRange(location:0,length:0),characters:0,placeholder:"提示",readRange:{ _ in "" })
    try check(!contradictoryZero.verifiable && contradictoryZero.value == "真实正文","empty-range-alone-cannot-discard-a-non-placeholder-value")
    let missingRange = EditorSnapshot.resolve(value:"提示",selection:NSRange(location:0,length:0),characters:0,placeholder:"提示",readRange:{ _ in nil })
    try check(!missingRange.verifiable && missingRange.value == "提示","unsupported-parameterized-range-is-unknown-not-proof-of-empty")
    let decorated = EditorSnapshot.resolve(value:"显示：A🙂B",selection:NSRange(location:1,length:2),characters:4,placeholder:nil,readRange:{ $0 == NSRange(location:0,length:4) ? "A🙂B" : nil })
    try check(decorated.value == "A🙂B" && decorated.verifiable && decorated.evidence["source"] == 2,"decorated-value-uses-complete-independent-utf16-range-without-dropping-real-text")
    let truncatedRange = EditorSnapshot.resolve(value:"显示：正文",selection:NSRange(location:2,length:0),characters:2,placeholder:nil,readRange:{ _ in "正" })
    try check(!truncatedRange.verifiable,"truncated-range-readback-cannot-confirm-an-editor-snapshot")
    let invalidCaret = EditorSnapshot.resolve(value:"提示",selection:NSRange(location:1,length:0),characters:0,placeholder:"提示",readRange:{ _ in "" })
    let splitEmoji = EditorSnapshot.resolve(value:"显示：🙂",selection:NSRange(location:1,length:0),characters:2,placeholder:nil,readRange:{ _ in "🙂" })
    try check(!invalidCaret.verifiable && !splitEmoji.verifiable,"contradictory-caret-and-split-surrogate-cannot-be-canonicalized")
    let placeholderEditor = FixtureEditor(); placeholderEditor.prefersPaste = true
    placeholderEditor.snapshotTransform = { state in
        let body = state.value ?? ""
        return EditorSnapshot.resolve(value:body.isEmpty ? "说点什么" : body,selection:state.selection,characters:body.utf16.count,placeholder:"说点什么",readRange:{ range in
            guard let swiftRange = Range(range,in:body) else { return nil }; return String(body[swiftRange])
        })
    }
    let placeholderResult = try await TextDelivery.deliver("首次输入正文",replacingSelection:false,to:placeholderEditor)
    try check(placeholderResult.status == "inserted" && placeholderEditor.pasteCalls == 1 && placeholderEditor.axCalls == 0 && placeholderResult.readback?["before_source"] == 3,"first-paste-with-placeholder-display-is-confirmed-by-canonical-exact-readback-once")
    let contradictoryEditor = FixtureEditor(); contradictoryEditor.prefersPaste = true
    contradictoryEditor.snapshotTransform = { state in var s=state; s.verifiable=false; return s }
    let contradictoryResult = try await TextDelivery.deliver("不能假确认",replacingSelection:false,to:contradictoryEditor)
    try check(contradictoryResult.status == "unconfirmed" && contradictoryEditor.pasteCalls == 1 && contradictoryEditor.axCalls == 0,"contradictory-editor-attributes-never-confirm-or-repeat-an-edit")
    let evidenceJSON = String(decoding:try JSONEncoder().encode(placeholderResult),as:UTF8.self)
    try check(!evidenceJSON.contains("说点什么") && !evidenceJSON.contains("首次输入正文") && placeholderResult.readback?["insertedUTF16"] == 6,"stored-readback-evidence-contains-only-counts-and-status-not-editor-content")
    let settling = FixtureEditor(); settling.prefersPaste = true
    settling.intermediateSnapshots = [EditorSnapshot(value:"中间快照",selection:NSRange(location:0,length:0)),EditorSnapshot(value:"",selection:NSRange(location:0,length:0))]
    let settlingResult = try await TextDelivery.deliver("最终准确文字",replacingSelection:false,to:settling)
    try check(settlingResult.status == "inserted" && settling.pasteCalls == 1 && settling.axCalls == 0 && settling.postAttemptReads == 3,"transient-rich-editor-snapshot-can-settle-within-existing-window-without-another-insertion")
    let settlingMoved = FixtureEditor(); settlingMoved.prefersPaste = true; settlingMoved.loseFocusAfterReads = 1
    settlingMoved.intermediateSnapshots = [EditorSnapshot(value:"中间快照",selection:NSRange(location:0,length:0))]
    let settlingMovedResult = try await TextDelivery.deliver("不能追随新焦点",replacingSelection:false,to:settlingMoved)
    try check(settlingMovedResult.status == "unconfirmed" && settlingMovedResult.reason == "focus_changed_after_attempt" && settlingMoved.pasteCalls == 1 && settlingMoved.postAttemptReads == 1,"settling-readback-stops-immediately-when-focus-changes")
    let settlingCancelled = FixtureEditor(); settlingCancelled.prefersPaste = true
    settlingCancelled.intermediateSnapshots = Array(repeating:EditorSnapshot(value:"中间快照",selection:NSRange(location:0,length:0)),count:9)
    let settlingTask = Task { @MainActor in try await TextDelivery.deliver("取消回读",replacingSelection:false,to:settlingCancelled) }
    while settlingCancelled.postAttemptReads == 0 { await Task.yield() }; settlingTask.cancel()
    do { _ = try await settlingTask.value; throw ZiError("瞬态回读取消没有生效") }
    catch is CancellationError { try check(settlingCancelled.pasteCalls == 1 && settlingCancelled.restoreCalls == 1,"cancelling-transient-readback-cleans-up-without-repeating-the-edit") }
    let opaque = FixtureEditor(); opaque.prefersPaste = true; opaque.state = EditorSnapshot(value:nil,selection:nil); opaque.selectionAtCapture = nil
    let opaqueFailure = FixtureEditor(); opaqueFailure.prefersPaste = true; opaqueFailure.state = opaque.state; opaqueFailure.selectionAtCapture = nil; opaqueFailure.pasteFailure = "clipboard_unavailable"
    let opaqueFailureResult = try await TextDelivery.deliver("不能猜选区",replacingSelection:false,to:opaqueFailure)
    try check(opaqueFailureResult.status == "card" && opaqueFailure.axCalls == 0,"unreadable-editor-cannot-use-ax-alternative-after-unposted-paste")
    let unavailable = FixtureEditor(); unavailable.prefersPaste = true; unavailable.pasteFailure = "clipboard_unavailable"
    let alternative = try await TextDelivery.deliver("保留结果",replacingSelection:false,to:unavailable)
    try check(alternative.status == "inserted" && alternative.method == "accessibility_after_unposted_paste" && unavailable.axCalls == 1 && unavailable.pasteCalls == 1,"unposted-clipboard-preparation-failure-allows-one-verified-ax-alternative")
    let changedBeforeFallback = FixtureEditor(); changedBeforeFallback.prefersPaste = true; changedBeforeFallback.pasteFailure = "clipboard_unavailable"; changedBeforeFallback.changeBeforeFailedPaste = true
    let blockedFallback = try await TextDelivery.deliver("不能覆盖",replacingSelection:false,to:changedBeforeFallback)
    try check(blockedFallback.status == "card" && changedBeforeFallback.axCalls == 0,"clipboard-failure-cannot-overwrite-user-text-changed-during-preparation")
    let denied = FixtureEditor(); denied.prefersPaste = true; denied.pasteFailure = "event_permission_unavailable"
    let deniedResult = try await TextDelivery.deliver("不能绕过",replacingSelection:false,to:denied)
    try check(deniedResult.reason == "event_permission_unavailable" && denied.axCalls == 0,"unposted-permission-failure-is-specific-and-does-not-trigger-an-alternative")
    let postedNoEffect = FixtureEditor(); postedNoEffect.prefersPaste = true; postedNoEffect.pasteChangesValue = false
    let postedResult = try await TextDelivery.deliver("不能重复",replacingSelection:false,to:postedNoEffect)
    try check(postedResult.status == "unconfirmed" && postedNoEffect.pasteCalls == 1 && postedNoEffect.axCalls == 0,"posted-paste-without-confirmation-never-falls-back-to-another-edit")
    let opaqueResult = try await TextDelivery.deliver("只尝试一次",replacingSelection:false,to:opaque)
    try check(opaqueResult.status == "unconfirmed" && opaque.pasteCalls == 1 && opaque.restoreCalls == 1,"unreadable-editor-never-reports-confirmed-or-retries-a-posted-paste")
    let partial = FixtureEditor(); partial.unexpectedAXValue = true
    let partialResult = try await TextDelivery.deliver("完整文本",replacingSelection:false,to:partial)
    try check(partialResult.status == "unconfirmed" && partialResult.reason == "unexpected_value_change" && partial.pasteCalls == 0,"partial-or-concurrent-change-cannot-cause-duplicate-paste")
    let focus = FixtureEditor(); focus.current = false
    let focusResult = try await TextDelivery.deliver("不要错写",replacingSelection:false,to:focus)
    try check(focusResult.status == "card" && focus.axCalls == 0 && focus.pasteCalls == 0,"changed-foreground-target-blocks-all-insertion")
    let changed = FixtureEditor(); changed.state = EditorSnapshot(value:"abc",selection:NSRange(location:2,length:0))
    let changedResult = try await TextDelivery.deliver("x",replacingSelection:false,to:changed)
    try check(changedResult.reason == "selection_changed" && changed.axCalls == 0,"caret-move-during-recording-blocks-insertion")
    let readonly = FixtureEditor(); readonly.canPaste = false; readonly.canReplaceAX = false
    let readonlyResult = try await TextDelivery.deliver("x",replacingSelection:false,to:readonly)
    try check(readonlyResult.reason == "not_editable" && readonly.axCalls == 0 && readonly.pasteCalls == 0,"read-only-focused-element-is-not-a-keyboard-paste-target")
    try check(!TextDelivery.allowsPaste(role:"AXTextField",subrole:"AXSecureTextField",selectedTextSettable:true,valueSettable:true) && !TextDelivery.allowsEditing(role:"AXSecureTextField",subrole:""),"secure-fields-cannot-use-either-insertion-path")
    try check(TextDelivery.allowsPaste(role:"AXTextArea",subrole:"",selectedTextSettable:true,valueSettable:false) && !TextDelivery.allowsPaste(role:"AXButton",subrole:"",selectedTextSettable:true,valueSettable:true),"paste-requires-a-supported-editable-text-role")
    let unicode = FixtureEditor(); unicode.state = EditorSnapshot(value:"A🙂B",selection:NSRange(location:1,length:2)); unicode.selectionAtCapture = unicode.state.selection; unicode.selectedTextAtCapture = "🙂"
    let unicodeResult = try await TextDelivery.deliver("中文",replacingSelection:true,to:unicode)
    try check(unicodeResult.status == "inserted" && unicode.state.value == "A中文B","replacement-and-readback-use-utf16-ranges-for-emoji-and-chinese")
    let invalid = FixtureEditor(); invalid.state = EditorSnapshot(value:"A🙂B",selection:NSRange(location:1,length:1)); invalid.selectionAtCapture = invalid.state.selection
    let invalidResult = try await TextDelivery.deliver("x",replacingSelection:false,to:invalid)
    try check(invalidResult.reason == "invalid_selection_range" && invalid.axCalls == 0,"invalid-surrogate-range-does-not-reach-an-editor")
    let movedAfter = FixtureEditor(); movedAfter.prefersPaste = true; movedAfter.loseFocusAfterAttempt = true
    let movedResult = try await TextDelivery.deliver("x",replacingSelection:false,to:movedAfter)
    try check(movedResult.status == "unconfirmed" && movedAfter.pasteCalls == 1 && movedAfter.restoreCalls == 1,"focus-change-after-attempt-is-not-called-verified-and-still-cleans-up")
    let cancelled = FixtureEditor(); cancelled.prefersPaste = true; cancelled.pasteChangesValue = false
    let task = Task { @MainActor in try await TextDelivery.deliver("取消测试",replacingSelection:false,to:cancelled) }
    for _ in 0..<100 where cancelled.pasteCalls == 0 { await Task.yield() }
    task.cancel()
    do { _ = try await task.value; throw ZiError("取消没有生效") }
    catch is CancellationError { try check(cancelled.pasteCalls == 1 && cancelled.restoreCalls == 1,"cancelled-verification-restores-pasteboard-without-repeating-input") }
    // A named private pasteboard; never read/change the user's general clipboard.
    let board = NSPasteboard.withUniqueName(); defer { board.releaseGlobally() }
    let item = NSPasteboardItem(); item.setString("old fixture",forType:.string); let custom = NSPasteboard.PasteboardType("com.zivoice.fixture-data"); item.setData(Data([0,1,255]),forType:custom); board.writeObjects([item])
    let lease = try TemporaryPasteboard(text:"temporary fixture",board:board)
    try check(board.string(forType:.string) == "temporary fixture","temporary-pasteboard-contains-only-dictation-while-owned")
    lease.restore(); lease.restore()
    try check(board.string(forType:.string) == "old fixture" && board.data(forType:custom) == Data([0,1,255]),"pasteboard-restoration-is-idempotent-and-retains-nontext-formats")
    let replacement = try TemporaryPasteboard(text:"temporary",board:board)
    board.clearContents(); board.setString("new user copy",forType:.string); replacement.restore()
    try check(board.string(forType:.string) == "new user copy","pasteboard-lease-never-overwrites-a-later-user-copy")
    let delayed = try TemporaryPasteboard(text:"queued paste fixture",board:board)
    delayed.restore(after:0.03)
    try check(TemporaryPasteboard.hasPendingRestores && board.string(forType:.string) == "queued paste fixture","unconfirmed-paste-retains-lease-through-a-short-event-drain")
    try await TemporaryPasteboard.waitForPendingRestores()
    try check(!TemporaryPasteboard.hasPendingRestores && board.string(forType:.string) == "new user copy","pending-pasteboard-restores-complete-even-without-an-editor-owner")
    return passed
}
