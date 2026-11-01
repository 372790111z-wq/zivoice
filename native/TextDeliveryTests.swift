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
    var pasteResult: EditorSnapshot?
    var intermediateSnapshots: [EditorSnapshot] = []
    var postAttemptReads = 0, loseFocusAfterReads: Int?
    var snapshotTransform: ((EditorSnapshot)->EditorSnapshot)?
    var focusSequence: [EditorFocusState] = []
    var focusRetries = 0
    func capabilities() -> EditorCapabilities { capabilityReads += 1; return EditorCapabilities(canReplaceAX:canReplaceAX,canPaste:canPaste) }
    func isCurrent() -> Bool { current && !(loseFocusAfterAttempt && axCalls+pasteCalls>0) && !(axCalls+pasteCalls>0 && loseFocusAfterReads.map { postAttemptReads >= $0 } == true) }
    func focusState() -> EditorFocusState { focusSequence.isEmpty ? (isCurrent() ? .same : .changed) : focusSequence.removeFirst() }
    func didRetryFocus() { focusRetries += 1 }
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
        if let pasteResult { state = pasteResult } else if pasteChangesValue { apply(text) }; return .posted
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
    var lineRangeReads = 0
    let blankLine = EditorSnapshot.resolve(value:"\n",selection:NSRange(location:0,length:0),characters:1,placeholder:nil,multilineEditor:true,readRange:{ range in
        lineRangeReads += 1; return range == NSRange(location:0,length:1) ? "\n" : nil
    })
    try check(blankLine.value == "\n" && blankLine.emptyLineProven && lineRangeReads == 1,"multiline-empty-line-proof-retains-raw-lf-and-requires-one-independent-complete-range")
    let singleLine = EditorSnapshot.resolve(value:"\n",selection:NSRange(location:0,length:0),characters:1,placeholder:nil,readRange:{ _ in lineRangeReads += 1; return "\n" })
    try check(!singleLine.emptyLineProven && lineRangeReads == 1,"single-line-control-is-not-an-eligible-multiline-paragraph-and-adds-no-range-query")
    for (name,rangeValue) in [("unsupported",nil as String?),("empty",""),("different","x")] {
        let s = EditorSnapshot.resolve(value:"\n",selection:NSRange(location:0,length:0),characters:1,placeholder:nil,multilineEditor:true,readRange:{ _ in rangeValue })
        try check(!s.emptyLineProven,"multiline-empty-line-rejects-"+name+"-independent-range-proof")
    }
    let uncountedLine = EditorSnapshot.resolve(value:"\n",selection:NSRange(location:0,length:0),characters:nil,placeholder:nil,multilineEditor:true,readRange:{ _ in "\n" })
    try check(!uncountedLine.emptyLineProven,"missing-character-count-cannot-prove-an-empty-multiline-line")
    for selection in [NSRange(location:1,length:0),NSRange(location:0,length:1)] {
        let s = EditorSnapshot.resolve(value:"\n",selection:selection,characters:1,placeholder:nil,multilineEditor:true,readRange:{ _ in lineRangeReads += 1; return "\n" })
        try check(!s.emptyLineProven && lineRangeReads == 1,"empty-line-proof-requires-unselected-caret-at-zero-"+String(selection.location)+"-"+String(selection.length))
    }
    for (name,body) in [("space"," "),("tab","\t"),("zero-width","\u{200B}"),("object","\u{FFFC}"),("carriage-return","\r"),("double-line","\n\n"),("real-draft","\n正文")] {
        let s = EditorSnapshot.resolve(value:body,selection:NSRange(location:0,length:0),characters:body.utf16.count,placeholder:nil,multilineEditor:true,readRange:{ _ in lineRangeReads += 1; return body })
        try check(!s.emptyLineProven && s.value == body && lineRangeReads == 1,"empty-line-proof-never-normalizes-"+name)
    }
    func lineEditor(_ body:String = "\n",multiline:Bool = true) -> FixtureEditor {
        let e = FixtureEditor(); e.prefersPaste = true
        e.state = EditorSnapshot(value:body,selection:NSRange(location:0,length:0))
        e.snapshotTransform = { state in
            let value = state.value ?? ""
            return EditorSnapshot.resolve(value:state.value,selection:state.selection,characters:value.utf16.count,placeholder:nil,multilineEditor:multiline,readRange:{ range in
                guard EditorSnapshot.validSelection(range,in:value), let r = Range(range,in:value) else { return nil }; return String(value[r])
            })
        }
        return e
    }
    let firstLine = lineEditor(); firstLine.pasteResult = EditorSnapshot(value:"首次正文",selection:NSRange(location:4,length:0))
    let firstLineResult = try await TextDelivery.deliver("首次正文",replacingSelection:false,to:firstLine)
    try check(firstLineResult.status == "inserted" && firstLineResult.reason == "readback_empty_line_normalized" && firstLineResult.readback?["before_emptyLineProven"] == 1 && firstLine.pasteCalls == 1 && firstLine.axCalls == 0 && firstLine.postAttemptReads == 1,"proven-first-multiline-empty-line-transition-confirms-exact-full-text-and-caret-with-one-paste")
    let preservedLine = lineEditor()
    let preservedLineResult = try await TextDelivery.deliver("正文",replacingSelection:false,to:preservedLine)
    try check(preservedLineResult.status == "inserted" && preservedLineResult.reason == "readback_matched" && preservedLine.state.value == "正文\n","editor-preserving-the-blank-line-still-uses-original-exact-expected-value")
    for (name,value,caret) in [("partial","首次",2),("extra","首次正文多",5),("wrong-caret","首次正文",0),("unchanged","\n",0)] {
        let e = lineEditor(); e.pasteResult = EditorSnapshot(value:value,selection:NSRange(location:caret,length:0))
        let r = try await TextDelivery.deliver("首次正文",replacingSelection:false,to:e)
        try check(r.status == "unconfirmed" && e.pasteCalls == 1 && e.axCalls == 0,"empty-line-transition-rejects-"+name+"-without-repeating-input")
    }
    for (name,body,multiline) in [("real-character","x",true),("space"," ",true),("single-line-control","\n",false),("draft-after-newline","\n正文",true)] {
        let e = lineEditor(body,multiline:multiline); e.pasteResult = EditorSnapshot(value:"首次正文",selection:NSRange(location:4,length:0))
        let r = try await TextDelivery.deliver("首次正文",replacingSelection:false,to:e)
        try check(r.status == "unconfirmed" && e.pasteCalls == 1,"full-result-equality-cannot-hide-discarded-"+name)
    }
    var fullLine = firstLine.snapshot(); fullLine.evidence["characters"] = -1
    try check(!TextDelivery.verifiedEmptyLine(before:blankLine,after:fullLine,text:"首次正文"),"empty-line-transition-requires-consistent-after-character-count")
    fullLine = firstLine.snapshot(); fullLine.verifiable = false
    try check(!TextDelivery.verifiedEmptyLine(before:blankLine,after:fullLine,text:"首次正文"),"empty-line-transition-never-confirms-contradictory-after-snapshot")
    try check(!TextDelivery.verifiedEmptyLine(before:blankLine,after:blankLine,text:"\n"),"unchanged-line-is-not-insertion-evidence")
    let movedLine = lineEditor(); movedLine.loseFocusAfterAttempt = true; movedLine.pasteResult = EditorSnapshot(value:"首次正文",selection:NSRange(location:4,length:0))
    let movedLineResult = try await TextDelivery.deliver("首次正文",replacingSelection:false,to:movedLine)
    try check(movedLineResult.status == "unconfirmed" && movedLineResult.reason == "focus_changed_after_attempt" && movedLine.pasteCalls == 1,"empty-line-proof-never-relaxes-foreground-focus-verification")
    let lineEvidenceJSON = String(decoding:try JSONEncoder().encode(firstLineResult),as:UTF8.self)
    try check(!lineEvidenceJSON.contains("首次正文") && firstLineResult.readback?["before_singleLF"] == 1 && firstLineResult.readback?["afterEqualsInserted"] == 1,"empty-line-diagnostics-store-only-enum-count-and-boolean-evidence")
    let unprovenLine = FixtureEditor(); unprovenLine.prefersPaste = true
    unprovenLine.state = EditorSnapshot(value:"\n",selection:NSRange(location:0,length:0))
    unprovenLine.pasteResult = EditorSnapshot(value:"首次正文",selection:NSRange(location:4,length:0))
    let unprovenLineResult = try await TextDelivery.deliver("首次正文",replacingSelection:false,to:unprovenLine)
    try check(unprovenLineResult.status == "unconfirmed" && unprovenLine.pasteCalls == 1,"one-character-difference-and-exact-output-alone-do-not-prove-empty-line-normalization")
    let emptyHint = EditorSnapshot.resolve(value:"说点什么",selection:NSRange(location:0,length:0),characters:0,placeholder:"说点什么",readRange:{ $0 == NSRange(location:0,length:0) ? "" : nil })
    try check(emptyHint.value == "" && emptyHint.verifiable && emptyHint.evidence["source"] == 3,"declared-empty-placeholder-can-be-read-as-an-empty-editable-range")
    let literalHint = EditorSnapshot.resolve(value:"说点什么",selection:NSRange(location:4,length:0),characters:4,placeholder:"说点什么",readRange:{ _ in rangeReads += 1; return nil })
    try check(literalHint.value == "说点什么" && literalHint.verifiable && rangeReads == 0,"real-content-identical-to-placeholder-is-never-stripped")
    let unprovenHint = EditorSnapshot.resolve(value:"说点什么",selection:NSRange(location:0,length:0),characters:nil,placeholder:"说点什么",readRange:{ _ in "" })
    try check(unprovenHint.value == "说点什么" && unprovenHint.evidence["source"] == 1,"unsupported-character-count-does-not-turn-placeholder-like-content-into-empty")
    let display = "Display value"
    let documentEmpty = EditorSnapshot.resolve(value:display,selection:NSRange(location:0,length:0),characters:13,placeholder:nil,multilineEditor:true,documentText:.init(text:"",length:0),readRange:{ _ in nil })
    try check(documentEmpty.value == "" && documentEmpty.verifiable && documentEmpty.evidence["rawUTF16"] == 13 && documentEmpty.evidence["source"] == 5,"independent-editor-bounded-empty-range-can-resolve-a-display-value-without-text-logging")
    let unavailableDocument = EditorSnapshot.resolve(value:display,selection:NSRange(location:0,length:0),characters:13,placeholder:nil,multilineEditor:true,readRange:{ _ in "" })
    try check(unavailableDocument.value == display && unavailableDocument.evidence["source"] == 1,"thirteen-characters-and-zero-caret-alone-never-prove-placeholder")
    let actualDraft = EditorSnapshot.resolve(value:display,selection:NSRange(location:0,length:0),characters:13,placeholder:display,multilineEditor:true,documentText:.init(text:display,length:13),readRange:{ _ in nil })
    try check(actualDraft.value == display && actualDraft.verifiable,"nonempty-marker-range-preserves-real-draft-even-if-it-equals-placeholder")
    let brokenDocument = EditorSnapshot.resolve(value:display,selection:NSRange(location:0,length:0),characters:13,placeholder:nil,multilineEditor:true,documentText:.init(text:"",length:13),readRange:{ _ in "" })
    try check(!brokenDocument.verifiable && brokenDocument.value == display,"incoherent-marker-length-cannot-normalize-empty-editor")
    let partialDocument = EditorSnapshot.resolve(value:display,selection:NSRange(location:0,length:0),characters:13,placeholder:nil,multilineEditor:true,documentText:.init(text:"D",length:1),readRange:{ _ in nil })
    try check(!partialDocument.verifiable && partialDocument.value == display,"nonempty-short-marker-text-is-not-a-license-to-truncate-draft")
    let movedCaret = EditorSnapshot.resolve(value:display,selection:NSRange(location:13,length:0),characters:13,placeholder:nil,multilineEditor:true,documentText:.init(text:"",length:0),readRange:{ _ in nil })
    try check(!movedCaret.verifiable && movedCaret.value == display,"blank-document-proof-cannot-override-nonzero-caret")
    let markerEditor = FixtureEditor(); markerEditor.prefersPaste = true
    markerEditor.snapshotTransform = { state in
        guard state.value == "" else { return state }
        return documentEmpty
    }
    let markerResult = try await TextDelivery.deliver("首次输入",replacingSelection:false,to:markerEditor)
    try check(markerResult.status == "inserted" && markerResult.reason == "readback_matched" && markerEditor.pasteCalls == 1 && markerResult.readback?["before_rawUTF16"] == 13 && markerResult.readback?["expectedUTF16"] == 4,"canonical-empty-editor-still-requires-exact-entire-post-edit-document-once")
    let lostDraft = FixtureEditor(); lostDraft.prefersPaste = true; lostDraft.state = actualDraft
    lostDraft.pasteResult = EditorSnapshot(value:"首次输入",selection:NSRange(location:4,length:0))
    let lostDraftResult = try await TextDelivery.deliver("首次输入",replacingSelection:false,to:lostDraft)
    try check(lostDraftResult.status == "unconfirmed" && lostDraft.pasteCalls == 1,"disappearing-real-draft-is-unconfirmed-even-when-after-equals-insertion")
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
    let transientFocus = FixtureEditor(); transientFocus.prefersPaste = true; transientFocus.focusSequence = [.retryableUnavailable,.same]
    let recoveredFocus = try await TextDelivery.deliver("同一输入框",replacingSelection:false,to:transientFocus)
    try check(recoveredFocus.status == "inserted" && transientFocus.focusRetries == 1 && transientFocus.pasteCalls == 1 && transientFocus.axCalls == 0,"transient-focus-messaging-failure-retries-only-original-target-before-one-paste")
    let twiceFocus = FixtureEditor(); twiceFocus.prefersPaste = true; twiceFocus.focusSequence = [.retryableUnavailable,.retryableUnavailable,.same]
    let twiceResult = try await TextDelivery.deliver("恢复后输入",replacingSelection:false,to:twiceFocus)
    try check(twiceResult.status == "inserted" && twiceFocus.focusRetries == 2 && twiceFocus.pasteCalls == 1,"focus-recovery-is-bounded-to-two-extra-reads")
    let lostDuringRecovery = FixtureEditor(); lostDuringRecovery.focusSequence = [.retryableUnavailable,.changed,.same]
    let lostRecoveryResult = try await TextDelivery.deliver("不追随焦点",replacingSelection:false,to:lostDuringRecovery)
    try check(lostRecoveryResult.reason == "focus_changed" && lostDuringRecovery.focusRetries == 1 && lostDuringRecovery.pasteCalls == 0 && lostDuringRecovery.axCalls == 0,"actual-focus-change-during-recovery-is-terminal-without-edit")
    let exhaustedFocus = FixtureEditor(); exhaustedFocus.focusSequence = Array(repeating:.retryableUnavailable,count:4)
    let exhaustedResult = try await TextDelivery.deliver("保留结果",replacingSelection:false,to:exhaustedFocus)
    try check(exhaustedResult.reason == "focus_unavailable" && exhaustedFocus.focusRetries == 2 && exhaustedFocus.focusSequence.count == 1 && exhaustedFocus.pasteCalls == 0 && exhaustedFocus.axCalls == 0,"persistent-focus-timeout-stays-unavailable-not-falsely-changed-or-inserted")
    let unavailableFocus = FixtureEditor(); unavailableFocus.focusSequence = [.unavailable,.same]
    let unavailableFocusResult = try await TextDelivery.deliver("权限未知",replacingSelection:false,to:unavailableFocus)
    try check(unavailableFocusResult.reason == "focus_unavailable" && unavailableFocus.focusRetries == 0 && unavailableFocus.pasteCalls == 0 && unavailableFocus.axCalls == 0,"nonretryable-focus-failure-does-not-wait-or-insert")
    let cancelledFocus = FixtureEditor(); cancelledFocus.focusSequence = [.retryableUnavailable,.same]
    let focusTask = Task { @MainActor in try await TextDelivery.deliver("取消焦点恢复",replacingSelection:false,to:cancelledFocus) }
    while cancelledFocus.focusRetries == 0 { await Task.yield() }; focusTask.cancel()
    do { _ = try await focusTask.value; throw ZiError("取消焦点读取没有生效") }
    catch is CancellationError { try check(cancelledFocus.pasteCalls == 0 && cancelledFocus.axCalls == 0,"cancellation-during-focus-recovery-never-posts-an-edit") }
    let postFocus = FixtureEditor(); postFocus.prefersPaste = true; postFocus.focusSequence = [.same,.same,.retryableUnavailable,.same]
    let postFocusResult = try await TextDelivery.deliver("只发一次",replacingSelection:false,to:postFocus)
    try check(postFocusResult.status == "inserted" && postFocus.focusRetries == 1 && postFocus.pasteCalls == 1 && postFocus.axCalls == 0,"post-paste-focus-recovery-only-reads-and-never-repeats-insertion")
    let postUnavailable = FixtureEditor(); postUnavailable.prefersPaste = true; postUnavailable.focusSequence = [.same,.same,.unavailable]
    let postUnavailableResult = try await TextDelivery.deliver("未确认不补贴",replacingSelection:false,to:postUnavailable)
    try check(postUnavailableResult.status == "unconfirmed" && postUnavailableResult.reason == "focus_unavailable_after_attempt" && postUnavailable.pasteCalls == 1 && postUnavailable.axCalls == 0 && postUnavailable.restoreCalls == 1,"post-paste-unavailable-focus-stays-unconfirmed-and-cleans-up-once")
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

    // Integration contract with screenshot watchers, on a private pasteboard.
    // Synthetic PNG only: never read a user's screenshot/general pasteboard.
    let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:2,pixelsHigh:2,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:8,bitsPerPixel:32)!
    bitmap.bitmapData!.initialize(repeating:0,count:bitmap.bytesPerRow*bitmap.pixelsHigh)
    let png = bitmap.representation(using:.png,properties:[:])!
    func freshImageItem() -> NSPasteboardItem { let item = NSPasteboardItem(); item.setData(png,forType:.png); return item }
    func watcherAcceptsImage() -> Bool {
        guard let items = board.pasteboardItems, items.count == 1, let item = items.first else { return false }
        let types = Set(item.types)
        return !types.contains(.string) && !types.contains(.fileURL) && !types.contains(.URL) &&
            !types.contains(NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")) &&
            !types.contains(TemporaryPasteboard.transientType) && item.data(forType:.png).flatMap(NSImage.init(data:)) != nil
    }
    board.clearContents(); board.writeObjects([freshImageItem()])
    try check(watcherAcceptsImage(),"fresh-synthetic-user-image-is-eligible-for-screenshot-watcher")
    let imageLease = try TemporaryPasteboard(text:"口述测试",board:board)
    try check(!watcherAcceptsImage() && board.types?.contains(TemporaryPasteboard.transientType) == true && board.data(forType:.png) == nil,"temporary-text-publishes-marker-without-stale-image-flavors")
    imageLease.restore()
    try check(board.data(forType:.png) == png && NSImage(pasteboard:board) != nil && board.types?.contains(TemporaryPasteboard.transientType) == true && !watcherAcceptsImage(),"restored-image-remains-pasteable-but-does-not-reimport-as-new-screenshot")
    let restoredCount = board.changeCount; imageLease.restore()
    try check(board.changeCount == restoredCount,"restoring-image-twice-does-not-create-another-clipboard-event")
    board.clearContents(); board.writeObjects([freshImageItem()])
    try check(watcherAcceptsImage() && board.types?.contains(TemporaryPasteboard.transientType) != true,"a-later-real-user-image-copy-is-not-suppressed-by-previous-lease")
    return passed
}
