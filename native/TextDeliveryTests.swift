import AppKit

private final class UnreadablePasteboardFixture: NSObject, NSPasteboardItemDataProvider {
    func pasteboard(_ pasteboard:NSPasteboard?, item:NSPasteboardItem, provideDataForType type:NSPasteboard.PasteboardType) {}
}

@MainActor final class FixtureEditor: EditorDeliveryEndpoint {
    var selectionAtCapture: NSRange? = NSRange(location:0,length:0)
    var selectedTextAtCapture = ""
    var canReplaceAX = true, canPaste = true, prefersPaste = false
    var canTypeDirect = false, directCalls = 0
    var directResult: DirectInputAttempt = .posted
    var directSnapshot: EditorSnapshot?
    var current = true, loseFocusAfterAttempt = false
    var axChangesValue = true, pasteChangesValue = true, unexpectedAXValue = false
    var state = EditorSnapshot(value:"",selection:NSRange(location:0,length:0))
    var snapshotCalls = 0
    var axCalls = 0, pasteCalls = 0, restoreCalls = 0, capabilityReads = 0
    var restoreConfirmed:Bool?
    var pasteFailure: String?, changeBeforeFailedPaste = false
    var independentRangeText: String?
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
        snapshotCalls += 1
        if axCalls+pasteCalls>0 {
            postAttemptReads += 1
            if !intermediateSnapshots.isEmpty { return intermediateSnapshots.removeFirst() }
        }
        return snapshotTransform?(state) ?? state
    }
    func text(in range: NSRange) -> String? {
        if let independentRangeText { return independentRangeText }
        guard let value = state.value, range.location >= 0, NSMaxRange(range) <= (value as NSString).length else { return nil }
        return (value as NSString).substring(with:range)
    }
    private func apply(_ text: String) {
        let prior = state
        if let value = TextDelivery.expectedValue(before:prior,text:text), let selection = prior.selection { state = EditorSnapshot(value:value,selection:NSRange(location:selection.location+text.utf16.count,length:0)) }
    }
    func replaceAX(_ text: String) -> Int32 { axCalls += 1; if unexpectedAXValue { state.value = "partial-unexpected" } else if axChangesValue { apply(text) }; return 0 }
    var fallbackReady = false
    func acceptsClipboardFallback() -> Bool { fallbackReady && isCurrent() && dispatchRoute() == .paste }
    var route = DictationRoute.paste
    func dispatchRoute() -> DictationRoute { canPaste ? route : .copyOnly }
    var changedRoute: DictationRoute?
    func beginDispatch(_ text:String, expecting route: DictationRoute) -> PasteAttempt {
        guard (changedRoute ?? dispatchRoute()) == route else { return .notPosted("dispatch_unavailable") }
        return beginPaste(text,before:state)
    }
    func beginPaste(_ text: String, before: EditorSnapshot) -> PasteAttempt {
        pasteCalls += 1
        if let pasteFailure { if changeBeforeFailedPaste { state.value = "concurrent user edit" }; return .notPosted(pasteFailure) }
        if let pasteResult { state = pasteResult } else if pasteChangesValue { apply(text) }; return .posted
    }
    func beginDirectInput(_ text:String, before:EditorSnapshot) -> DirectInputAttempt {
        directCalls += 1
        if case .posted = directResult { if let directSnapshot { state = directSnapshot } else { apply(text) } }
        return directResult
    }
    func finishPaste(confirmed: Bool) { restoreCalls += 1;restoreConfirmed=confirmed }
}

@MainActor func runTextDeliveryChecks() async throws -> [String] {
    var passed: [String] = []
    func check(_ value: Bool,_ name: String) throws {
        guard value else { throw ZiError("输入检查失败："+name) }; passed.append(name)
        if ProcessInfo.processInfo.environment["ZIVOICE_TEST_TRACE"] == "1" { fputs("PASS \(name)\n",stderr) }
    }
    for role in ["AXGroup","AXWebArea","AXDocument","AXWindow","AXScrollArea","AXStaticText","AXButton","AXMenuItem","unknown"] {
        let route = TextDelivery.dictationRoute(role:role,subrole:"",editable:nil,textSetter:false,caret:false)
        let editor = FixtureEditor(); editor.route = route
        let result = try await TextDelivery.dispatch("保留本次口述",to:editor)
        try check(result.status == "card" && editor.pasteCalls == 0 && editor.snapshotCalls == 0,"copy-without-caret-"+role)
    }
    for role in ["AXTextArea","AXTextField","AXComboBox"] {
        try check(TextDelivery.dictationRoute(role:role,subrole:"",editable:nil,textSetter:true,caret:true) == .paste,"standard-caret-"+role)
        try check(TextDelivery.dictationRoute(role:role,subrole:"",editable:nil,textSetter:false,caret:true) == .copyOnly,"readonly-zero-range-"+role)
        try check(TextDelivery.dictationRoute(role:role,subrole:"",editable:true,textSetter:false,caret:true) == .paste,"explicitly-editable-"+role)
        try check(TextDelivery.dictationRoute(role:role,subrole:"",editable:false,textSetter:true,caret:true) == .copyOnly,"read-only-"+role)
        try check(TextDelivery.dictationRoute(role:role,subrole:"AXSecureTextField",editable:true,textSetter:true,caret:true) == .copyOnly,"secure-"+role)
    }
    try check(TextDelivery.dictationRoute(role:"AXGroup",subrole:"",editable:nil,textSetter:false,caret:true) == .copyOnly,"range-alone-is-not-editor")
    let weakened = FixtureEditor(); weakened.changedRoute = .pasteWithCopy
    let stopped = try await TextDelivery.dispatch("不误贴",to:weakened)
    try check(stopped.status == "card" && weakened.pasteCalls == 0,"weaker-proof-aborts-before-paste")
    let customEditor = FixtureEditor()
    customEditor.route = TextDelivery.dictationRoute(role:"AXGroup",subrole:"",editable:true,textSetter:false,caret:true)
    let posted = try await TextDelivery.dispatch("自绘编辑器",to:customEditor)
    try check(posted.status == "dispatched" && posted.offerCopy && customEditor.pasteCalls == 1 && customEditor.snapshotCalls == 0,"customEditor-one-paste-with-copy")
    try check(TextDelivery.dictationRoute(role:"AXTextArea",subrole:"",editable:true,textSetter:false,caret:false) == .pasteWithCopy,"opaque-editable-copy")
    try check(TextDelivery.dictationRoute(role:"AXGroup",subrole:"",editable:nil,textSetter:false,caret:true,canvas:true) == .pasteWithCopy,"verified-native-canvas")
    let dispatched = FixtureEditor(); dispatched.state = EditorSnapshot(value:nil,selection:nil)
    let dispatchResult = try await TextDelivery.dispatch("一次发送",to:dispatched)
    try check(dispatchResult.status == "dispatched" && !dispatchResult.offerCopy && dispatched.pasteCalls == 1 && dispatched.axCalls == 0 && dispatched.snapshotCalls == 0 && dispatched.restoreCalls == 1 && dispatched.restoreConfirmed == false,"plain-dictation-dispatches-once-with-zero-text-readback")
    let changedDispatch = FixtureEditor(); changedDispatch.current = false
    let changedDispatchResult = try await TextDelivery.dispatch("不能发送",to:changedDispatch)
    try check(changedDispatchResult.status == "card" && changedDispatch.pasteCalls == 0 && changedDispatch.snapshotCalls == 0,"dispatch-focus-change-prevents-post")
    let disabledDispatch = FixtureEditor(); disabledDispatch.canPaste = false
    let disabledResult = try await TextDelivery.dispatch("不能发送",to:disabledDispatch)
    try check(disabledResult.status == "card" && disabledDispatch.pasteCalls == 0,"disabled-dispatch-prevents-post")
    let failedDispatch = FixtureEditor(); failedDispatch.pasteFailure = "clipboard_unavailable"
    let failedResult = try await TextDelivery.dispatch("不重试",to:failedDispatch)
    try check(failedResult.status == "card" && failedDispatch.pasteCalls == 1 && failedDispatch.snapshotCalls == 0,"dispatch-preparation-failure-is-not-retried")
    do {
        let webCommit = LocalFieldCommit()
        var reply: (@MainActor (String?) -> Void)?
        let delayed = Task { @MainActor in await webCommit.submit { reply = $0 } }
        while reply == nil { await Task.yield() }
        try check(webCommit.pending,"no-cancellation-while-awaiting-reply")
        var duplicate = false
        let blocked = await webCommit.submit { _ in duplicate = true }
        try check(!duplicate && blocked == nil && webCommit.pending,"no-second-commit")
        reply?("inserted"); reply?("blocked")
        let firstReply = await delayed.value
        try check(firstReply == "inserted" && !webCommit.pending,"first-reply-wins")
        let timeout = await webCommit.submit(timeout:0.005) { reply = $0 }
        reply?("inserted")
        try check(timeout == nil && !webCommit.pending,"timeout-cannot-be-replayed")
        // A focused group may itself be a rich editor. Unsafe descendants
        // invalidate the whole route, even if the parent otherwise accepts paste.
        for sub in ["locked","password","selection","other-window","unrelated","button","input"] {
            for system in ["group","input","other-window"] {
                let chosen = TextDelivery.resolveEditor(root:"group",nested:sub,system:system,same:==,valid:{$0=="input"})
                let valid = sub == "input" && system != "other-window"
                try check(chosen == (valid ? "input":nil),"group-refuses-unsafe-child-"+sub+"-"+system)
            }
        }
        let original = TextDelivery.resolveEditor(root:"editor",nested:nil,system:"editor",same:==,valid:{_ in false})
        let replaced = TextDelivery.resolveEditor(root:"editor",nested:"password",system:"editor",same:==,valid:{_ in false})
        try check(original == "editor" && replaced == nil && replaced != original,"group-focus-rechecked-before-post")
        for status in ["dispatched","inserted","card","unconfirmed"] {
            let result = TextDeliveryResult(status:status,method:"fixture",reason:"fixture")
            try check(TextDelivery.sentDictation(result) == ["dispatched","inserted"].contains(status),"preserve-history-and-risk-"+status)
        }
    }
    for role in ["AXTextField","AXTextArea","AXSearchField","AXGroup","AXButton","AXCheckBox","AXStaticText","AXSecureTextField"] {
        for focused:Bool? in [true,false,nil] {
            for enabled:Bool? in [true,false,nil] {
                for editable:Bool? in [true,false,nil] {
                    for secure in [false,true] {
                        for caret in [nil,NSRange(location:0,length:0),NSRange(location:0,length:1),NSRange(location:NSNotFound,length:0)] {
                            let allowed = TextDelivery.acceptsNestedEditor(role:role,subrole:secure ? "AXSecureTextField" : "",
                                focused:focused,enabled:enabled,editable:editable,range:caret)
                            let expected = ["AXTextField","AXTextArea","AXSearchField"].contains(role) &&
                                focused == true && enabled == true && editable != false && !secure && caret == NSRange(location:0,length:0)
                            try check(allowed == expected,"nested-focus-proof-"+String(passed.count))
                        }
                    }
                }
            }
        }
    }
    for failure in ["clipboard_unreadable_format","clipboard_read_unavailable","clipboard_unavailable",
                    "clipboard_changed_during_preparation","clipboard_write_failed","modifier_held","dispatch_interrupted"] {
        let editor = FixtureEditor()
        editor.fallbackReady = true; editor.pasteFailure = failure
        let result = try await TextDelivery.dispatch("本地输入",to:editor)
        let safe = ["clipboard_unreadable_format","clipboard_read_unavailable"].contains(failure)
        try check(result.status == (safe ? "inserted":"card") && editor.pasteCalls == 1 && editor.axCalls == (safe ? 1:0) &&
                  editor.directCalls == 0 && editor.state.value == (safe ? "本地输入":""),"fallback-only-before-write-"+failure)
    }
    for variant in ["secure","focus","range","changed","selection","weak","opaque","newline","oversize","partial","unconfirmed"] {
        let editor = FixtureEditor()
        editor.fallbackReady = variant != "secure"; editor.pasteFailure = "clipboard_unreadable_format"
        switch variant {
        case "focus": editor.loseFocusAfterAttempt = true
        case "range": editor.state.selection = NSRange(location:1,length:0)
        case "changed": editor.snapshotTransform = { state in
            var changed = state; if editor.snapshotCalls > 1 { changed.value = "用户新增" }; return changed
        }
        case "selection": editor.selectionAtCapture = NSRange(location:0,length:1)
        case "weak": editor.route = .pasteWithCopy
        case "opaque": editor.state.value = nil
        case "partial": editor.unexpectedAXValue = true
        case "unconfirmed": editor.axChangesValue = false
        default: break
        }
        let value = variant == "newline" ? "不\n提交" : variant == "oversize" ? String(repeating:"字",count:513) : "本机"
        let result = try await TextDelivery.dispatch(value,to:editor)
        let attempted = variant == "partial" || variant == "unconfirmed"
        try check(result.status == (attempted ? "unconfirmed":"card") && editor.axCalls == (attempted ? 1:0) &&
                  editor.directCalls == 0 && editor.pasteCalls == 1,"clipboard-no-retry-"+variant)
        editor.snapshotTransform = nil
    }
    let cancelledDispatch = FixtureEditor()
    let cancelledTask = Task { @MainActor in try await TextDelivery.dispatch("取消",to:cancelledDispatch) }
    cancelledTask.cancel()
    do { _ = try await cancelledTask.value; try check(false,"cancelled-dispatch-must-throw") } catch is CancellationError {}
    try check(cancelledDispatch.pasteCalls == 0,"cancelled-dispatch-never-posts")
    let native = FixtureEditor()
    let nativeResult = try await TextDelivery.deliver("真实输入",replacingSelection:false,to:native)
    try check(nativeResult.status == "inserted" && nativeResult.reason == "readback_matched" && native.axCalls == 1 && native.pasteCalls == 0,"native-input-is-confirmed-by-readback-not-setter-status")
    try check(nativeResult.learningObservation?.text(in:"真实输人") == "真实输人" && nativeResult.learningEvidence == "confirmed_exact_span","confirmed-delivery-hands-exact-span-to-learning")
    let privateEvidence=String(decoding:try JSONEncoder().encode(nativeResult),as:UTF8.self)
    let decodedResult=try JSONDecoder().decode(TextDeliveryResult.self,from:Data(privateEvidence.utf8))
    try check(!privateEvidence.contains("真实输入") && !privateEvidence.contains("prefix") && decodedResult.learningObservation == nil,"learning-anchor-is-ephemeral-and-cannot-restart-from-history")
    let duplicate=FixtureEditor();duplicate.state=EditorSnapshot(value:"Coddex|",selection:NSRange(location:7,length:0));duplicate.selectionAtCapture=duplicate.state.selection
    let duplicateResult=try await TextDelivery.deliver("Coddex",replacingSelection:false,to:duplicate)
    try check(duplicateResult.learningObservation?.text(in:"Coddex|Codex") == "Codex" && duplicateResult.learningObservation?.text(in:"Codex|Coddex") == nil,"duplicate-words-track-only-the-proven-inserted-span")
    let noOp = FixtureEditor(); noOp.axChangesValue = false
    let noOpResult = try await TextDelivery.deliver("不能假成功",replacingSelection:false,to:noOp)
    try check(noOpResult.status == "unconfirmed" && noOp.axCalls == 1 && noOp.pasteCalls == 0,"ax-success-without-visible-effect-is-unconfirmed-and-never-blindly-repeated")
    try check(noOpResult.learningObservation == nil && noOpResult.learningEvidence == "delivery_not_confirmed","failed-readback-never-starts-dictionary-learning")
    let identical = FixtureEditor(); identical.state = EditorSnapshot(value:"abc",selection:NSRange(location:0,length:3)); identical.selectionAtCapture = identical.state.selection; identical.selectedTextAtCapture = "abc"; identical.axChangesValue = false
    let identicalResult = try await TextDelivery.deliver("abc",replacingSelection:true,to:identical)
    try check(identicalResult.status == "unconfirmed", "unchanged-selected-value-without-caret-transition-is-not-fake-insertion-proof")
    let rich = FixtureEditor(); rich.prefersPaste = true
    let richResult = try await TextDelivery.deliver("富文本输入",replacingSelection:false,to:rich)
    try check(richResult.status == "inserted" && richResult.method == "native_paste" && rich.axCalls == 0 && rich.pasteCalls == 1 && rich.restoreCalls == 1,"web-editor-uses-one-standard-paste-with-readback-and-cleanup")
    try check(rich.capabilityReads == 1,"delivery-queries-edit-capabilities-once-before-preparation-instead-of-repeated-ax-roundtrips")
    // This fixture reproduces a real Chromium discrepancy: AXValue contains
    // a paragraph separator which the native selection offset does not count.
    // Post-edit values are independent constants, not produced by expectedValue.
    let draft="📎公开附件\u{feff}\n原有金额123.45元，不要转账。"
    let added="明天下午四点。"
    func richSnapshot(_ value:String,_ location:Int,_ length:Int=0) -> EditorSnapshot {
        EditorSnapshot(value:value,selection:NSRange(location:location,length:length),evidence:["characters":value.utf16.count])
    }
    let richBefore=richSnapshot(draft,draft.utf16.count-1)
    let richAfter=richSnapshot(draft+added,draft.utf16.count-1+added.utf16.count)
    let projected=FixtureEditor();projected.prefersPaste=true;projected.state=richBefore;projected.selectionAtCapture=richBefore.selection;projected.pasteResult=richAfter
    let projectedResult=try await TextDelivery.deliver(added,replacingSelection:false,to:projected)
    try check(projectedResult.status == "inserted" && projected.pasteCalls == 1 && projectedResult.reason == "readback_full_insertion_delta","rich-full-delta-confirms-one-insertion-with-independent-paragraph-coordinates")
    try check(projectedResult.learningObservation?.text(in:draft+"明天下午五点。") == "明天下午五点。" && projectedResult.learningObservation?.text(in:draft.replacingOccurrences(of:"123.45",with:"132.45")+added) == nil,"rich-full-delta-learning-tracks-only-proven-insertion-and-preserves-earlier-facts")
    for (name,value,caret) in [
        ("lost-draft",added,richAfter.selection!.location),
        ("changed-negation",draft.replacingOccurrences(of:"不要",with:"需要")+added,richAfter.selection!.location),
        ("normalized-newline",draft.replacingOccurrences(of:"\n",with:"")+added,richAfter.selection!.location),
        ("duplicated-result",draft+added+added,richAfter.selection!.location),
        ("unmoved-caret",draft+added,richBefore.selection!.location),
        ("unrelated-change",draft+"另一个结果。",richAfter.selection!.location)
    ] {
        let after=richSnapshot(value,caret)
        try check(TextDelivery.uniqueInsertionRange(before:richBefore,after:after,text:added) == nil,"rich-full-delta-rejects-"+name)
    }
    var unknownCount=richAfter;unknownCount.evidence=[:]
    var changedCount=richAfter;changedCount.evidence["characters"]=0
    var unknownValue=richAfter;unknownValue.verifiable=false
    for (name,after) in [("unknown-count",unknownCount),("inconsistent-count",changedCount),("unverifiable-snapshot",unknownValue)] {
        try check(TextDelivery.uniqueInsertionRange(before:richBefore,after:after,text:added) == nil,"rich-full-delta-rejects-"+name)
    }
    let selected=richSnapshot(draft,2,1)
    try check(TextDelivery.uniqueInsertionRange(before:selected,after:richAfter,text:added) == nil,"rich-full-delta-does-not-reinterpret-selection-replacements")
    let duplicateBefore=richSnapshot("AAAA",1),duplicateAfter=richSnapshot("AAAAA",2)
    try check(TextDelivery.uniqueInsertionRange(before:duplicateBefore,after:duplicateAfter,text:"A") == nil,"rich-full-delta-rejects-multiple-indistinguishable-insertion-spans")
    let middleBefore=richSnapshot("附件\n甲|尾部",2),middleAfter=richSnapshot("附件\n甲|新增尾部",4)
    try check(TextDelivery.uniqueInsertionRange(before:middleBefore,after:middleAfter,text:"新增") == NSRange(location:5,length:0),"rich-full-delta-proves-middle-insertion-without-assuming-end-caret")
    let existingBefore=richSnapshot("新增|附件\n正文",5),existingAfter=richSnapshot("新增|附件\n正文新增",7)
    try check(TextDelivery.uniqueInsertionRange(before:existingBefore,after:existingAfter,text:"新增") == NSRange(location:existingBefore.value!.utf16.count,length:0),"rich-full-delta-distinguishes-preexisting-text-from-unique-new-span")
    let huge=String(repeating:"字",count:12001)
    try check(TextDelivery.uniqueInsertionRange(before:richSnapshot(huge,2),after:richSnapshot(huge+"新增",4),text:"新增") == nil,"rich-full-delta-bounds-verification-work")
    let loss=FixtureEditor();loss.prefersPaste=true;loss.state=richBefore;loss.selectionAtCapture=richBefore.selection;loss.pasteResult=richSnapshot(added,richAfter.selection!.location)
    let lossResult=try await TextDelivery.deliver(added,replacingSelection:false,to:loss)
    try check(lossResult.status == "unconfirmed" && lossResult.learningObservation == nil && loss.pasteCalls == 1,"rich-full-delta-lost-draft-is-never-confirmed-learned-or-repasted")
    let encoded=String(decoding:try JSONEncoder().encode(projectedResult),as:UTF8.self)
    try check(!encoded.contains(draft) && !encoded.contains(added),"rich-full-delta-keeps-draft-and-learning-anchor-out-of-history")
    let rangeOnly=FixtureEditor();rangeOnly.prefersPaste=true;rangeOnly.state=EditorSnapshot(value:nil,selection:NSRange(location:0,length:0));rangeOnly.pasteResult=EditorSnapshot(value:"仅范围",selection:NSRange(location:3,length:0))
    let rangeOnlyResult=try await TextDelivery.deliver("仅范围",replacingSelection:false,to:rangeOnly)
    try check(rangeOnlyResult.status == "inserted" && rangeOnlyResult.reason == "readback_matched" && rangeOnlyResult.learningObservation == nil,"range-only-proof-is-not-mislabeled-as-full-insertion-delta-or-learned")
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
    for selection in [NSRange(location:2,length:0),NSRange(location:0,length:1)] {
        let s = EditorSnapshot.resolve(value:"\n",selection:selection,characters:1,placeholder:nil,multilineEditor:true,readRange:{ _ in lineRangeReads += 1; return "\n" })
        try check(!s.emptyLineProven && lineRangeReads == 1,"empty-line-proof-requires-unselected-caret-within-paragraph-"+String(selection.location)+"-"+String(selection.length))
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
    let firstDirectLine = lineEditor(); firstDirectLine.canTypeDirect = true; firstDirectLine.pasteFailure = "clipboard_read_unavailable"; firstDirectLine.directSnapshot = EditorSnapshot(value:"首次正文",selection:NSRange(location:4,length:0))
    let firstDirectResult = try await TextDelivery.deliver("首次正文",replacingSelection:false,to:firstDirectLine)
    try check(firstDirectResult.status == "inserted" && firstDirectResult.reason == "readback_empty_line_normalized" && firstDirectResult.readback?["before_emptyLineProven"] == 1 && firstDirectLine.directCalls == 1 && firstDirectLine.axCalls == 0 && firstDirectLine.postAttemptReads == 2,"direct-first-input-uses-same-independent-empty-line-and-exact-full-document-proof")
    let endLine = lineEditor(); endLine.state.selection = NSRange(location:1,length:0)
    endLine.selectionAtCapture = endLine.state.selection
    endLine.pasteResult = EditorSnapshot(value:"首次正文",selection:NSRange(location:4,length:0))
    let endLineResult = try await TextDelivery.deliver("首次正文",replacingSelection:false,to:endLine)
    try check(endLineResult.status == "inserted" && endLineResult.reason == "readback_empty_line_normalized" && endLine.pasteCalls == 1 && endLine.postAttemptReads == 1,"empty-paragraph-end-is-proven-with-one-insertion-and-full-readback")
    try check(endLineResult.learningObservation?.prefix == "" && endLineResult.learningObservation?.suffix == "","consumed-empty-paragraph-end-learning-anchors-at-actual-zero-not-native-one")
    let keptEnd = lineEditor(); keptEnd.state.selection = NSRange(location:1,length:0)
    keptEnd.selectionAtCapture = keptEnd.state.selection
    keptEnd.pasteResult = EditorSnapshot(value:"\n首次正文",selection:NSRange(location:5,length:0))
    let keptEndResult = try await TextDelivery.deliver("首次正文",replacingSelection:false,to:keptEnd)
    try check(keptEndResult.status == "inserted" && keptEndResult.reason == "readback_matched" && keptEndResult.learningObservation?.prefix == "\n" && keptEndResult.learningObservation?.suffix == "","preserved-empty-paragraph-end-keeps-newline-and-learning-offset")
    let endDisplay = String(repeating:"P",count:27)
    let provedEnd = EditorSnapshot.resolve(value:endDisplay,selection:NSRange(location:1,length:0),characters:27,placeholder:nil,multilineEditor:true,documentText:.init(text:"\n",length:1),readRange:{ _ in nil })
    try check(provedEnd.value == "\n" && provedEnd.selection == NSRange(location:1,length:0) && provedEnd.emptyLineProven && provedEnd.evidence["canonicalCharacters"] == 1,"independent-one-lf-document-overrides-display-without-rewriting-native-caret")
    let provenEndEditor = FixtureEditor(); provenEndEditor.prefersPaste = true; provenEndEditor.state = provedEnd
    provenEndEditor.selectionAtCapture = provedEnd.selection
    provenEndEditor.pasteResult = EditorSnapshot(value:"首次正文",selection:NSRange(location:4,length:0),evidence:["characters":4])
    let provenEndResult = try await TextDelivery.deliver("首次正文",replacingSelection:false,to:provenEndEditor)
    try check(provenEndResult.status == "inserted" && provenEndResult.learningObservation?.prefix == "" && provenEndResult.learningObservation?.suffix == "" && provenEndEditor.pasteCalls == 1,"display-placeholder-plus-owned-blank-paragraph-end-confirms-only-exact-full-result")
    for (name,document) in [("unavailable",nil as EditorSnapshot.DocumentText?),("empty-out-of-bounds",.init(text:"",length:0)),("nonempty",.init(text:"x",length:1)),("incoherent",.init(text:"\n",length:2)),("two-lines",.init(text:"\n\n",length:2))] {
        let s = EditorSnapshot.resolve(value:endDisplay,selection:NSRange(location:1,length:0),characters:27,placeholder:nil,multilineEditor:true,documentText:document,readRange:{ _ in "\n" })
        try check(!s.emptyLineProven && s.value == endDisplay,"paragraph-end-never-infers-blank-from-"+name)
        let e = FixtureEditor(); e.prefersPaste = true; e.state = s; e.pasteResult = provenEndEditor.pasteResult
        e.selectionAtCapture = s.selection
        let r = try await TextDelivery.deliver("首次正文",replacingSelection:false,to:e)
        let expectedStatus = name == "unavailable" ? "displayed" : "unconfirmed"
        try check(r.status == expectedStatus && r.learningObservation == nil && e.pasteCalls == 1,"unproven-paragraph-end-never-strictly-confirms-learns-or-repeats-"+name)
    }
    for (name,value,caret) in [("partial","首次",2),("extra","首次正文多",5),("wrong-caret","首次正文",1)] {
        let e = lineEditor(); e.state.selection = NSRange(location:1,length:0)
        e.selectionAtCapture = e.state.selection
        e.pasteResult = EditorSnapshot(value:value,selection:NSRange(location:caret,length:0))
        let r = try await TextDelivery.deliver("首次正文",replacingSelection:false,to:e)
        try check(r.status == "unconfirmed" && r.learningObservation == nil && e.pasteCalls == 1,"paragraph-end-rejects-"+name+"-post-edit-evidence")
    }
    for (name,body,proof,after,caret) in [("unknown-placeholder","十三字原有内容不可丢弃",false,"首次正文",4),("unproven-line","\n",false,"首次正文",4),("partial","\n",true,"首次",2),("caret-mismatch","\n",true,"首次正文",0),("draft","\n正文",true,"首次正文",4)] {
        let e = lineEditor(body); e.canTypeDirect = true; e.pasteFailure = "clipboard_unreadable_format"; e.directSnapshot = EditorSnapshot(value:after,selection:NSRange(location:caret,length:0))
        if !proof { e.snapshotTransform = nil }
        let r = try await TextDelivery.deliver("首次正文",replacingSelection:false,to:e)
        let expectedStatus = name == "draft" ? "displayed" : "unconfirmed"
        try check(r.status == expectedStatus && r.learningObservation == nil && e.restoreConfirmed == false && e.directCalls == 1 && e.axCalls == 0 && e.pasteCalls == 1,"direct-empty-line-proof-never-confirms-preservation-or-learning-"+name+"-without-duplicate-input")
    }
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
        try check(r.status == "displayed" && r.reason == "complete_result_visible_original_change_unverified" && r.learningObservation == nil && e.restoreConfirmed == false && e.pasteCalls == 1,"full-result-presence-never-proves-preservation-of-"+name)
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
    // Recorded editor shape: stale 6-character value/count, caret advances
    // by 24. Only an independent exact text read may prove presence.
    let stalePrior = "公开原有内容"
    let staleText = String(repeating: "测", count: 24)
    for evidence in [nil, "错误读数", staleText] as [String?] {
        let editor = FixtureEditor()
        editor.prefersPaste = true
        editor.state = EditorSnapshot.resolve(value: stalePrior, selection: NSRange(location:6,length:0), characters:6, placeholder:nil, readRange:{ _ in nil })
        editor.selectionAtCapture = editor.state.selection
        editor.pasteResult = EditorSnapshot.resolve(value:stalePrior, selection:NSRange(location:30,length:0), characters:6, placeholder:nil, readRange:{ _ in nil })
        editor.independentRangeText = evidence
        let outcome = try await TextDelivery.deliver(staleText, replacingSelection:false, requireCapturedSelection:true, to:editor)
        let visible = evidence == staleText
        try check(outcome.status == (visible ? "displayed" : "unconfirmed") && editor.pasteCalls == 1 && editor.axCalls == 0 && outcome.learningObservation == nil,
                  "stale-text-provider-requires-exact-range-presence-" + (visible ? "matching" : evidence == nil ? "unavailable" : "wrong"))
        if visible { try check(outcome.reason == "inserted_range_visible_stale_value" && outcome.readback?["insertedRangeStableReads"] == 2 && editor.restoreConfirmed == false, "stale-range-presence-never-proves-full-edit-or-event-drain") }
    }
    let emptyHint = EditorSnapshot.resolve(value:"说点什么",selection:NSRange(location:0,length:0),characters:0,placeholder:"说点什么",readRange:{ $0 == NSRange(location:0,length:0) ? "" : nil })
    try check(emptyHint.value == "" && emptyHint.verifiable && emptyHint.evidence["source"] == 3,"declared-empty-placeholder-can-be-read-as-an-empty-editable-range")
    let literalHint = EditorSnapshot.resolve(value:"说点什么",selection:NSRange(location:4,length:0),characters:4,placeholder:"说点什么",readRange:{ _ in rangeReads += 1; return nil })
    try check(literalHint.value == "说点什么" && literalHint.verifiable && rangeReads == 0,"real-content-identical-to-placeholder-is-never-stripped")
    let unprovenHint = EditorSnapshot.resolve(value:"说点什么",selection:NSRange(location:0,length:0),characters:nil,placeholder:"说点什么",readRange:{ _ in "" })
    try check(unprovenHint.value == "说点什么" && unprovenHint.evidence["source"] == 1,"unsupported-character-count-does-not-turn-placeholder-like-content-into-empty")
    let display = "Display value"
    let documentEmpty = EditorSnapshot.resolve(value:display,selection:NSRange(location:0,length:0),characters:13,placeholder:nil,multilineEditor:true,documentText:.init(text:"",length:0),readRange:{ _ in nil })
    try check(documentEmpty.value == "" && documentEmpty.verifiable && documentEmpty.evidence["rawUTF16"] == 13 && documentEmpty.evidence["source"] == 5,"independent-editor-bounded-empty-range-can-resolve-a-display-value-without-text-logging")
    let ownedBlank = EditorSnapshot.DocumentText.ownedEmpty(text:"",length:0,start:0,end:0,startOwner:true,endOwner:true)
    let ownedLine = EditorSnapshot.DocumentText.ownedEmpty(text:"\n",length:1,start:0,end:1,startOwner:true,endOwner:true)
    try check(ownedBlank?.text == "" && ownedBlank?.length == 0 && ownedLine?.text == "\n" && ownedLine?.length == 1,"owned-start-and-end-document-bounds-can-prove-empty-or-one-lf")
    for (name,text,length,start,end,ownerA,ownerB) in [
        ("ancestor-start","",0,0,0,false as Bool?,true as Bool?),
        ("ancestor-end","",0,0,0,true,false),
        ("unsupported-owner","",0,0,0,nil,true),
        ("unknown-end-owner","",0,0,0,true,nil),
        ("not-document-start","",0,16,16,true,true),
        ("partial-empty-range","",0,0,16,true,true),
        ("truncated-length","",16,0,16,true,true),
        ("empty-range-with-real-text","真实正文",0,0,0,true,true),
        ("nonempty-draft","真实正文",4,0,4,true,true),
        ("two-paragraphs","\n\n",2,0,2,true,true),
        ("astral-character","🙂",2,0,2,true,true)
    ] {
        try check(EditorSnapshot.DocumentText.ownedEmpty(text:text,length:length,start:start,end:end,startOwner:ownerA,endOwner:ownerB) == nil,"owned-empty-proof-rejects-"+name)
    }
    try check(EditorSnapshot.DocumentText.ownedEmpty(text:nil,length:0,start:0,end:0,startOwner:true,endOwner:true) == nil,"missing-boundary-text-is-not-empty")
    try check(EditorSnapshot.DocumentText.ownedEmpty(text:"",length:nil,start:0,end:0,startOwner:true,endOwner:true) == nil,"missing-boundary-length-is-not-empty")
    // Neither application metadata nor a placeholder-looking class/readonly
    // subtree authorizes dropping prior content. Ordinary strict readback keeps it.
    for display in ["提示文字", "ABCDEFGHIJKLM", "0123456789ABCDEF\n"] {
        let e=FixtureEditor();e.prefersPaste=true;e.state=EditorSnapshot(value:display,selection:NSRange(location:0,length:0))
        e.pasteResult=EditorSnapshot(value:"测试正文",selection:NSRange(location:4,length:0))
        let r=try await TextDelivery.deliver("测试正文",replacingSelection:false,to:e)
        try check(r.status == "unconfirmed" && r.learningObservation == nil && e.pasteCalls==1,"ambiguous-display-or-readonly-prefix-not-normalized-"+String(display.utf16.count))
    }
    let visibleText="本次结果🙂"
    let visibleSnapshot=EditorSnapshot(value:visibleText,selection:NSRange(location:visibleText.utf16.count,length:0),evidence:["characters":visibleText.utf16.count])
    for prior in ["任意提示文字\n","真实只读内容","🙂提示"] {
      for position in [0,1,prior.utf16.count] where EditorSnapshot.validSelection(NSRange(location:position,length:0),in:prior) {
        let e=FixtureEditor();e.prefersPaste=true;e.state=EditorSnapshot(value:prior,selection:NSRange(location:position,length:0));e.selectionAtCapture=e.state.selection;e.pasteResult=visibleSnapshot
        let r=try await TextDelivery.deliver(visibleText,replacingSelection:false,to:e)
        let label=String(prior.utf16.count)+"-caret-"+String(position)
        try check(r.status == "displayed" && r.reason == "complete_result_visible_original_change_unverified" && r.readback?["completeResultStableReads"] == 2 && e.postAttemptReads==2 && e.pasteCalls==1 && e.axCalls==0 && e.restoreConfirmed==false,"visible-result-is-presence-only-not-draft-preservation-"+label)
        try check(r.learningObservation == nil && r.learningEvidence == "presence_only_not_learnable","presence-only-never-learns-"+label)
      }
    }
    let original=EditorSnapshot(value:"任意提示",selection:NSRange(location:0,length:0))
    for (name,before,after) in [
        ("prior-same-result",EditorSnapshot(value:visibleText,selection:NSRange(location:0,length:0)),visibleSnapshot),
        ("prior-contained-result",EditorSnapshot(value:"前文"+visibleText,selection:NSRange(location:0,length:0)),visibleSnapshot),
        ("unknown-before",EditorSnapshot(value:nil,selection:NSRange(location:0,length:0)),visibleSnapshot),
        ("unverifiable-before",EditorSnapshot(value:"提示",selection:NSRange(location:0,length:0),verifiable:false),visibleSnapshot),
        ("selection",EditorSnapshot(value:"提示",selection:NSRange(location:0,length:1)),visibleSnapshot),
        ("unknown-caret",EditorSnapshot(value:"提示",selection:nil),visibleSnapshot),
        ("negative-caret",EditorSnapshot(value:"提示",selection:NSRange(location:-1,length:0)),visibleSnapshot),
        ("out-of-bounds-caret",EditorSnapshot(value:"提示",selection:NSRange(location:3,length:0)),visibleSnapshot),
        ("split-surrogate-caret",EditorSnapshot(value:"🙂提示",selection:NSRange(location:1,length:0)),visibleSnapshot),
        ("unknown-count",original,EditorSnapshot(value:visibleText,selection:visibleSnapshot.selection)),
        ("wrong-count",original,EditorSnapshot(value:visibleText,selection:visibleSnapshot.selection,evidence:["characters":2])),
        ("wrong-caret",original,EditorSnapshot(value:visibleText,selection:NSRange(location:0,length:0),evidence:visibleSnapshot.evidence)),
        ("partial-result",original,EditorSnapshot(value:"本次",selection:NSRange(location:2,length:0),evidence:["characters":2])),
        ("substring-only",original,EditorSnapshot(value:"别处"+visibleText,selection:NSRange(location:visibleText.utf16.count+2,length:0),evidence:["characters":visibleText.utf16.count+2])),
        ("unverifiable-after",original,EditorSnapshot(value:visibleText,selection:visibleSnapshot.selection,verifiable:false,evidence:visibleSnapshot.evidence))
    ] {try check(!TextDelivery.completeResultVisible(before:before,after:after,text:visibleText),"presence-proof-rejects-"+name)}
    for position in [1,4] {
        let start=EditorSnapshot(value:"真实草稿",selection:NSRange(location:position,length:0))
        let transient=FixtureEditor();transient.prefersPaste=true;transient.state=start;transient.selectionAtCapture=start.selection;transient.pasteChangesValue=false;transient.intermediateSnapshots=[visibleSnapshot]
        let transientResult=try await TextDelivery.deliver(visibleText,replacingSelection:false,to:transient)
        try check(transientResult.status == "unconfirmed" && transientResult.learningObservation == nil && transient.pasteCalls == 1,"nonzero-caret-single-transient-read-does-not-confirm-"+String(position))
        let moved=FixtureEditor();moved.prefersPaste=true;moved.state=start;moved.selectionAtCapture=start.selection;moved.pasteResult=visibleSnapshot;moved.loseFocusAfterReads=2
        let movedResult=try await TextDelivery.deliver(visibleText,replacingSelection:false,to:moved)
        try check(movedResult.status == "unconfirmed" && movedResult.learningObservation == nil && moved.pasteCalls == 1,"nonzero-caret-focus-loss-before-second-proof-never-confirms-"+String(position))
    }
    let selectedPresence=FixtureEditor();selectedPresence.prefersPaste=true;selectedPresence.state=EditorSnapshot(value:"原文",selection:NSRange(location:0,length:1));selectedPresence.selectionAtCapture=selectedPresence.state.selection;selectedPresence.selectedTextAtCapture="原";selectedPresence.pasteResult=visibleSnapshot
    let selectedPresenceResult=try await TextDelivery.deliver(visibleText,replacingSelection:true,to:selectedPresence)
    try check(selectedPresenceResult.status == "unconfirmed" && selectedPresenceResult.learningObservation == nil && selectedPresence.pasteCalls == 1,"selection-rewrite-cannot-use-complete-result-presence-when-original-suffix-disappears")
    let transient=FixtureEditor();transient.prefersPaste=true;transient.state=original;transient.pasteChangesValue=false;transient.intermediateSnapshots=[visibleSnapshot]
    let transientResult=try await TextDelivery.deliver(visibleText,replacingSelection:false,to:transient)
    try check(transientResult.status == "unconfirmed" && transient.pasteCalls==1,"one-transient-visible-read-does-not-confirm-presence")
    let unstable=FixtureEditor();unstable.prefersPaste=true;unstable.state=original;unstable.pasteChangesValue=false;unstable.intermediateSnapshots=[visibleSnapshot,original,visibleSnapshot,original,visibleSnapshot,original,visibleSnapshot,original,visibleSnapshot]
    let unstableResult=try await TextDelivery.deliver(visibleText,replacingSelection:false,to:unstable)
    try check(unstableResult.status == "unconfirmed" && unstable.pasteCalls==1,"nonconsecutive-visible-reads-do-not-confirm-presence")
    let focusLost=FixtureEditor();focusLost.prefersPaste=true;focusLost.state=original;focusLost.pasteResult=visibleSnapshot;focusLost.loseFocusAfterReads=2
    let lostResult=try await TextDelivery.deliver(visibleText,replacingSelection:false,to:focusLost)
    try check(lostResult.status == "unconfirmed" && lostResult.learningObservation == nil && focusLost.pasteCalls==1,"focus-change-during-final-read-prevents-presence-confirmation")
    let strictLater=FixtureEditor();strictLater.prefersPaste=true;strictLater.state=original;strictLater.intermediateSnapshots=[visibleSnapshot]
    let strictLaterResult=try await TextDelivery.deliver(visibleText,replacingSelection:false,to:strictLater)
    try check(strictLaterResult.status == "inserted" && strictLaterResult.learningObservation != nil,"strict-full-value-proof-takes-priority-over-transient-presence")
    for role in ["AXTextArea","AXTextField","AXComboBox"] {
        try check(TextDelivery.allowsDirectInput(role:role,subrole:""),"direct-fallback-capability-not-provider-identity-"+role)
    }
    for (role,subrole) in [("AXSecureTextField",""),("AXTextField","AXSecureTextField"),("AXButton",""),("unknown","")] {
        try check(!TextDelivery.allowsDirectInput(role:role,subrole:subrole),"direct-fallback-rejects-noneditable-or-sensitive-"+role+subrole)
    }
    try check(FocusTarget.shouldProbeDocument(role:"AXTextArea",selection:NSRange(location:0,length:0),value:"提示文字"),"custom-text-area-probed-without-provider-identity")
    try check(FocusTarget.shouldProbeDocument(role:"AXTextArea",selection:NSRange(location:1,length:0),value:"提示文字"),"empty-paragraph-end-eligible-for-independent-probe-without-provider-identity")
    try check(!FocusTarget.shouldProbeDocument(role:"AXButton",selection:NSRange(location:0,length:0),value:"提示文字") && !FocusTarget.shouldProbeDocument(role:"AXTextArea",selection:NSRange(location:2,length:0),value:"正文"),"document-probe-keeps-role-and-caret-bounds")
    try check(!FocusTarget.shouldProbeDocument(role:"AXTextArea",selection:NSRange(location:1,length:1),value:"正文") && !FocusTarget.shouldProbeDocument(role:"AXTextArea",selection:nil,value:"正文"),"paragraph-end-probe-rejects-selected-or-unknown-caret")
    let sixteen = "0123456789ABCDEF"
    let boundaryBlank = EditorSnapshot.resolve(value:sixteen,selection:NSRange(location:0,length:0),characters:sixteen.utf16.count,placeholder:nil,multilineEditor:true,documentText:ownedBlank,readRange:{ _ in nil })
    let proved = FixtureEditor(); proved.prefersPaste = true; proved.state = boundaryBlank
    let provedResult = try await TextDelivery.deliver("首次输入正文",replacingSelection:false,to:proved)
    try check(provedResult.status == "inserted" && provedResult.reason == "readback_matched" && proved.pasteCalls == 1,"independently-owned-empty-boundaries-still-require-full-post-edit-text-once")
    let realSixteen = FixtureEditor(); realSixteen.prefersPaste = true
    realSixteen.state = EditorSnapshot.resolve(value:sixteen,selection:NSRange(location:0,length:0),characters:sixteen.utf16.count,placeholder:nil,multilineEditor:true,documentText:.init(text:sixteen,length:sixteen.utf16.count),readRange:{ _ in nil })
    realSixteen.pasteResult = EditorSnapshot(value:"首次输入正文",selection:NSRange(location:6,length:0))
    let realSixteenResult = try await TextDelivery.deliver("首次输入正文",replacingSelection:false,to:realSixteen)
    try check(realSixteenResult.status == "unconfirmed" && realSixteen.pasteCalls == 1 && realSixteen.axCalls == 0,"coherent-nonempty-document-disappearing-remains-unconfirmed-and-is-never-retried")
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
    let direct = FixtureEditor(); direct.prefersPaste = true; direct.canTypeDirect = true; direct.pasteFailure = "clipboard_unreadable_format"
    let directResult = try await TextDelivery.deliver("金额123.45元，不要转账🙂",replacingSelection:false,to:direct)
    try check(directResult.status == "inserted" && directResult.method == "unicode_after_unposted_paste" && direct.directCalls == 1 && direct.axCalls == 0 && direct.pasteCalls == 1,"unreadable-clipboard-allows-one-bounded-direct-input-with-strict-readback")
    let interrupted = FixtureEditor(); interrupted.prefersPaste = true; interrupted.canTypeDirect = true; interrupted.pasteFailure = "clipboard_unreadable_format"; interrupted.directResult = .partiallyPosted("direct_input_interrupted")
    let interruptedResult = try await TextDelivery.deliver("不可重复",replacingSelection:false,to:interrupted)
    try check(interruptedResult.status == "unconfirmed" && interrupted.directCalls == 1 && interrupted.axCalls == 0 && interrupted.pasteCalls == 1,"partially-posted-direct-input-never-retries-an-edit")
    for reason in ["clipboard_changed_during_preparation","clipboard_write_failed","event_permission_unavailable","editor_changed_during_preparation","clipboard_unavailable"] {
        let blocked = FixtureEditor(); blocked.prefersPaste = true; blocked.canTypeDirect = true; blocked.pasteFailure = reason
        let result = try await TextDelivery.deliver("保留结果",replacingSelection:false,to:blocked)
        try check(result.status == "card" && blocked.directCalls == 0 && blocked.axCalls == 0,"direct-input-blocks-unsafe-failure-"+reason)
    }
    let directChanged = FixtureEditor(); directChanged.prefersPaste = true; directChanged.canTypeDirect = true; directChanged.pasteFailure = "clipboard_unreadable_format"; directChanged.changeBeforeFailedPaste = true
    _ = try await TextDelivery.deliver("不能追写",replacingSelection:false,to:directChanged)
    try check(directChanged.directCalls == 0 && directChanged.axCalls == 0,"direct-fallback-requires-the-original-unchanged-snapshot")
    let directSelection = FixtureEditor(); directSelection.prefersPaste = true; directSelection.canTypeDirect = true; directSelection.pasteFailure = "clipboard_read_unavailable"; directSelection.state = EditorSnapshot(value:"原文",selection:NSRange(location:0,length:2)); directSelection.selectionAtCapture = directSelection.state.selection; directSelection.selectedTextAtCapture = "原文"
    let selectionResult = try await TextDelivery.deliver("改文",replacingSelection:true,to:directSelection)
    try check(selectionResult.status == "card" && directSelection.directCalls == 0 && directSelection.axCalls == 0,"selected-rewrite-never-uses-direct-input-fallback")
    for unsafe in ["两行\n内容","回车\r","制表\t","\u{1b}","\u{2028}",String(repeating:"字",count:513),String(repeating:"👩‍👩‍👧‍👦",count:1)] {
        // A single family emoji is <=16 UTF16 and remains intact.
        if unsafe == "👩‍👩‍👧‍👦" { try check(DirectInputPlan.chunks(unsafe)?.count == 1,"direct-input-keeps-extended-grapheme-clusters-intact"); continue }
        try check(DirectInputPlan.chunks(unsafe) == nil,"direct-input-rejects-control-or-unbounded-text-"+String(passed.count))
    }
    let chunkText = String(repeating:"文",count:15)+"🙂中文"+String(repeating:"e\u{301}",count:9)
    let chunks = DirectInputPlan.chunks(chunkText) ?? []
    try check(chunks.allSatisfy { !$0.isEmpty && $0.count <= 16 } && chunks.flatMap { $0 } == Array(chunkText.utf16),"direct-input-chunking-retains-all-unicode-code-units-without-splitting-surrogates")
    if let source = CGEventSource(stateID:.combinedSessionState), let events = DirectInputPlan.events(chunks,source:source) {
        var roundtrip:[UniChar] = []
        for (index,pair) in events.enumerated() {
            for event in [pair.0,pair.1] {
                var count = 0, payload = [UniChar](repeating:0,count:32)
                event.keyboardGetUnicodeString(maxStringLength:32,actualStringLength:&count,unicodeString:&payload)
                try check(count == chunks[index].count && Array(payload.prefix(count)) == chunks[index] && event.flags.isEmpty && event.getIntegerValueField(.keyboardEventKeycode) != 36,"native-event-unicode-payload-roundtrips-without-modifiers-or-enter-"+String(passed.count))
            }
            var count = 0, payload = [UniChar](repeating:0,count:32)
            pair.0.keyboardGetUnicodeString(maxStringLength:32,actualStringLength:&count,unicodeString:&payload); roundtrip += payload.prefix(count)
        }
        try check(roundtrip == Array(chunkText.utf16),"constructed-event-sequence-retains-complete-unicode-text-without-posting")
    } else { throw ZiError("无法构造有界事件检查") }
    let directPosted = FixtureEditor(); directPosted.prefersPaste = true; directPosted.canTypeDirect = true; directPosted.pasteChangesValue = false
    _ = try await TextDelivery.deliver("不能补打",replacingSelection:false,to:directPosted)
    try check(directPosted.directCalls == 0 && directPosted.axCalls == 0 && directPosted.pasteCalls == 1,"posted-paste-cannot-reach-direct-fallback-even-without-readback")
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
    try check(changedResult.reason == "selection_changed" && changed.axCalls == 0,"caret-move-after-target-capture-blocks-insertion")
    let stopTarget = FixtureEditor(); stopTarget.prefersPaste = true
    stopTarget.state = EditorSnapshot(value:"甲旧文乙",selection:NSRange(location:1,length:2))
    stopTarget.selectionAtCapture = stopTarget.state.selection; stopTarget.selectedTextAtCapture = "旧文"
    let stoppedReplacement = try await TextDelivery.deliver("新句",replacingSelection:false,requireCapturedSelection:true,to:stopTarget)
    try check(stoppedReplacement.reason == "selection_present" && stopTarget.state.value == "甲旧文乙" && stopTarget.pasteCalls == 0 && stopTarget.axCalls == 0,"dictation-preserves-captured-selection-without-sending-any-input")
    let changedStopTarget = FixtureEditor(); changedStopTarget.prefersPaste = true
    changedStopTarget.state = EditorSnapshot(value:"甲异文乙",selection:NSRange(location:1,length:2))
    changedStopTarget.selectionAtCapture = changedStopTarget.state.selection; changedStopTarget.selectedTextAtCapture = "旧文"
    let changedStopResult = try await TextDelivery.deliver("新句",replacingSelection:true,to:changedStopTarget)
    try check(changedStopResult.reason == "replacement_selection_changed" && changedStopTarget.pasteCalls == 0,"command-rejects-replacement-when-selected-content-changed-at-the-same-range")
    let lateSelection = FixtureEditor()
    lateSelection.state = EditorSnapshot(value:"草稿", selection:NSRange(location:0,length:2))
    let held = try await TextDelivery.deliver("保留",replacingSelection:false,requireCapturedSelection:true,to:lateSelection)
    try check(held.reason == "selection_present" && lateSelection.pasteCalls == 0 && lateSelection.axCalls == 0,"dictation-preserves-selection-formed-after-capture")
    let noClipboard = FixtureEditor()
    noClipboard.canTypeDirect = true; noClipboard.pasteFailure = "clipboard_unreadable_format"
    let unposted = try await TextDelivery.deliver("保留",replacingSelection:false,requireCapturedSelection:true,to:noClipboard)
    try check(unposted.method == "none" && noClipboard.pasteCalls == 1 && noClipboard.directCalls == 0 && noClipboard.axCalls == 0,"dictation-never-injects-fallback-after-paste-preparation-failure")
    for lostAtStop in [true,false] {
        let unknownSelection = FixtureEditor(); unknownSelection.prefersPaste = true
        if lostAtStop { unknownSelection.selectionAtCapture = nil }
        else { unknownSelection.state.selection = nil }
        let unknownResult = try await TextDelivery.deliver("新句",replacingSelection:false,requireCapturedSelection:true,to:unknownSelection)
        try check(unknownResult.reason == "selection_unavailable" && unknownSelection.pasteCalls == 0 && unknownSelection.axCalls == 0,"dictation-requires-readable-selection-at-stop-and-delivery-\(lostAtStop)")
    }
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
    let promised = NSPasteboardItem(), provider = UnreadablePasteboardFixture()
    let promisedType = NSPasteboard.PasteboardType("com.zivoice.fixture-unreadable")
    promised.setString("owned public fixture",forType:.string); promised.setDataProvider(provider,forTypes:[promisedType]); board.writeObjects([promised])
    let originalChange = board.changeCount
    do { _ = try TemporaryPasteboard(text:"must not replace",board:board); throw ZiError("未拒绝不可读格式") }
    catch let error as TemporaryPasteboard.PreparationFailure {
        try check(error.code == "clipboard_unreadable_format" && board.changeCount == originalChange && board.string(forType:.string) == "owned public fixture","unreadable-promised-format-fails-before-mutation-with-specific-error")
    }
    board.clearContents()
    let item = NSPasteboardItem(); item.setString("old fixture",forType:.string); let custom = NSPasteboard.PasteboardType("com.zivoice.fixture-data"); item.setData(Data([0,1,255]),forType:custom); board.writeObjects([item])
    let lease = try TemporaryPasteboard(text:"temporary fixture",board:board)
    try check(board.string(forType:.string) == "temporary fixture","temporary-pasteboard-contains-only-dictation-while-owned")
    lease.restore(); lease.restore()
    try check(board.string(forType:.string) == "old fixture" && board.data(forType:custom) == Data([0,1,255]),"pasteboard-restoration-is-idempotent-and-retains-nontext-formats")
    let replacement = try TemporaryPasteboard(text:"temporary",board:board)
    try check(replacement.ownsContents && !lease.ownsContents,"active-lease-only")
    board.clearContents(); board.setString("new user copy",forType:.string)
    try check(!replacement.ownsContents,"external-copy-vetoes-paste")
    replacement.restore()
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
