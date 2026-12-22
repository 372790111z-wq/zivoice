import AppKit

struct EditorSnapshot: Equatable {
    // A range requested for the original editor element itself, not its web
    // area/ancestor, with a matching provider-reported UTF-16 length.
    struct DocumentText {
        var text: String; var length: Int
        // Start/end markers can refer to the entire web document rather than
        // this field. Both owners and field-relative bounds must independently
        // agree before an empty editing document can supersede display text.
        static func ownedEmpty(text:String?,length:Int?,start:Int?,end:Int?,startOwner:Bool?,endOwner:Bool?) -> Self? {
            guard startOwner == true, endOwner == true, start == 0,
                  let end, let length, let text, end == length,
                  length == text.utf16.count, text.isEmpty || text == "\n" else { return nil }
            return Self(text:text,length:length)
        }
    }
    var value: String?
    var selection: NSRange?
    var verifiable = true
    var emptyLineProven = false
    var evidence: [String:Int] = [:]
    static func isBlankParagraphCaret(_ selection:NSRange?) -> Bool {
        guard let selection, selection.length == 0 else { return false }
        return selection.location == 0 || selection.location == 1
    }
    static func == (lhs:Self,rhs:Self) -> Bool { lhs.value == rhs.value && lhs.selection == rhs.selection && lhs.verifiable == rhs.verifiable && lhs.emptyLineProven == rhs.emptyLineProven }
    static func validSelection(_ range:NSRange,in value:String) -> Bool {
        guard range.location >= 0, range.length >= 0, range.location <= value.utf16.count,
              range.length <= value.utf16.count-range.location, Range(range,in:value) != nil else { return false }
        let units = Array(value.utf16)
        for edge in [range.location,NSMaxRange(range)] where edge > 0 && edge < units.count {
            if (0xDC00...0xDFFF).contains(units[edge]) && (0xD800...0xDBFF).contains(units[edge-1]) { return false }
        }
        return true
    }
    // AXValue can be a display representation. Only use an independently read,
    // complete text range when it agrees with the declared character count.
    static func resolve(value:String?,selection:NSRange?,characters:Int?,placeholder:String?,multilineEditor:Bool = false,documentText:DocumentText? = nil,readRange:(NSRange)->String?) -> Self {
        var result = Self(value:value,selection:selection)
        result.evidence = ["rawUTF16":value?.utf16.count ?? -1,"characters":characters ?? -1,"source":1,"placeholderEqualsValue":value != nil && placeholder != nil && value == placeholder ? 1 : 0,"singleLF":value == "\n" ? 1 : 0,"multilineEditor":multilineEditor ? 1 : 0,"emptyLineProven":0,"emptyLineRangeStatus":0]
        result.evidence["documentRangeUTF16"] = documentText?.length ?? -1
        if let documentText {
            let coherent = documentText.length >= 0 && documentText.length <= 1_048_576 && documentText.length == documentText.text.utf16.count
            result.evidence["documentRangeCoherent"] = coherent ? 1 : 0
            // Only the independently bounded empty document/blank paragraph
            // can supersede a display value. Arbitrary truncated text cannot.
            let emptyCaret = documentText.text.isEmpty && selection == NSRange(location:0,length:0)
            let paragraphCaret = documentText.text == "\n" && Self.isBlankParagraphCaret(selection)
            if coherent, multilineEditor, emptyCaret || paragraphCaret {
                result.value = documentText.text
                result.evidence["source"] = 5
                result.evidence["canonicalCharacters"] = documentText.length
                if documentText.text == "\n" {
                    result.emptyLineProven = true; result.evidence["emptyLineProven"] = 1
                }
                return result
            }
            if !coherent || (value != nil && value != documentText.text) {
                result.verifiable = false; result.evidence["source"] = 4; return result
            }
        }
        guard let count = characters else { return result }
        guard count >= 0, count <= 1_048_576, let selection, selection.location >= 0, selection.length >= 0,
              selection.location <= count, selection.length <= count-selection.location else {
            result.verifiable = false; result.evidence["source"] = 4; return result
        }
        if let value, value.utf16.count == count {
            result.verifiable = validSelection(selection,in:value)
            // A blank multiline editing paragraph can expose one LF which the
            // editor consumes when its first real text arrives. Preserve that
            // raw value; prove this narrow representation with an independent
            // complete range, rather than trimming arbitrary whitespace.
            if multilineEditor, value == "\n", count == 1, Self.isBlankParagraphCaret(selection) {
                let full = readRange(NSRange(location:0,length:1))
                result.evidence["emptyLineRangeStatus"] = full == nil ? 2 : full == "\n" ? 1 : 3
                if full == "\n" { result.emptyLineProven = true; result.evidence["emptyLineProven"] = 1 }
            }
            return result
        }
        // A zero-length range alone proves nothing. A nonempty AXValue is only
        // treated as an empty editor when it is also the reported placeholder.
        guard count > 0 || value == nil || value == "" || (placeholder != nil && value == placeholder),
              let full = readRange(NSRange(location:0,length:count)), full.utf16.count == count,
              validSelection(selection,in:full) else {
            result.verifiable = false; result.evidence["source"] = 4; return result
        }
        result.value = full; result.evidence["source"] = count == 0 && value?.isEmpty == false ? 3 : 2
        return result
    }

}
struct TextDeliveryResult: Codable {
    var status: String // dispatched (paste event posted, not read), inserted (strict readback), displayed (presence only), unconfirmed, card
    var method: String
    var reason: String
    var axStatus: Int32?
    var focusStatus: String?
    var timings: [String:Double]?
    var readback: [String:Int]?
    var learningEvidence: String?
    // Ephemeral, exact delivered-span context. Never serialize field contents
    // into history or diagnostics, and never reconstruct it from status alone.
    var learningObservation: DictionaryObservation? = nil
    // UI hint only. A dispatched paste remains unverified in history.
    var offerCopy: Bool = false
    enum CodingKeys: String, CodingKey {
        case status, method, reason, axStatus, focusStatus, timings, readback, learningEvidence
    }
}
struct EditorCapabilities { var canReplaceAX: Bool; var canPaste: Bool }
enum DictationRoute { case copyOnly, paste, pasteWithCopy }
enum PasteAttempt { case posted, notPosted(String) }
enum DirectInputAttempt { case posted, notPosted(String), partiallyPosted(String) }
enum DirectInputPlan {
    // No newline, shortcut/control character or unbounded typing fallback.
    // Keep extended grapheme clusters intact, below the event's UTF16 limit.
    static func chunks(_ text:String) -> [[UniChar]]? {
        guard !text.isEmpty, text.utf16.count <= 512,
              !text.unicodeScalars.contains(where: { (CharacterSet.controlCharacters.contains($0) && $0.value != 0x200D) || CharacterSet.newlines.contains($0) }) else { return nil }
        var result:[[UniChar]] = [], pending:[UniChar] = []
        for character in text {
            let units = Array(String(character).utf16)
            guard units.count <= 16 else { return nil }
            if pending.count + units.count > 16 { result.append(pending); pending = [] }
            pending += units
        }
        if !pending.isEmpty { result.append(pending) }
        return result
    }
    static func events(_ chunks:[[UniChar]], source:CGEventSource) -> [(CGEvent,CGEvent)]? {
        var events:[(CGEvent,CGEvent)] = []
        for chunk in chunks {
            guard !chunk.isEmpty, chunk.count <= 16,
                  let down = CGEvent(keyboardEventSource:source,virtualKey:0,keyDown:true),
                  let up = CGEvent(keyboardEventSource:source,virtualKey:0,keyDown:false) else { return nil }
            down.flags = []; up.flags = []
            chunk.withUnsafeBufferPointer { buffer in
                down.keyboardSetUnicodeString(stringLength:chunk.count,unicodeString:buffer.baseAddress!)
                up.keyboardSetUnicodeString(stringLength:chunk.count,unicodeString:buffer.baseAddress!)
            }
            events.append((down,up))
        }
        return events
    }
}
enum EditorFocusState { case same, changed, retryableUnavailable, unavailable }
@MainActor protocol EditorDeliveryEndpoint: AnyObject {
    var selectionAtCapture: NSRange? { get }
    var selectedTextAtCapture: String { get }
    var canReplaceAX: Bool { get }
    var canPaste: Bool { get }
    var prefersPaste: Bool { get }
    var canTypeDirect: Bool { get }
    var hasUnselectedNativeCaret: Bool { get }
    func capabilities() -> EditorCapabilities
    func isCurrent() -> Bool
    func focusState() -> EditorFocusState
    func didRetryFocus()
    func snapshot() -> EditorSnapshot
    func text(in range: NSRange) -> String?
    func replaceAX(_ text: String) -> Int32
    func beginPaste(_ text: String, before: EditorSnapshot) -> PasteAttempt
    func beginDirectInput(_ text:String, before:EditorSnapshot) -> DirectInputAttempt
    func finishPaste(confirmed: Bool)
    // Decide from the current editing affordances without reading field text.
    func acceptsClipboardFallback() -> Bool
    func dispatchRoute() -> DictationRoute
    func beginDispatch(_ text: String, expecting route: DictationRoute) -> PasteAttempt
}

@MainActor extension EditorDeliveryEndpoint {
    var canTypeDirect: Bool { false }
    var hasUnselectedNativeCaret: Bool { false }
    func beginDirectInput(_ text:String, before:EditorSnapshot) -> DirectInputAttempt { .notPosted("direct_input_unsupported") }
    func acceptsClipboardFallback() -> Bool { false }
    func dispatchRoute() -> DictationRoute { .copyOnly }
    func beginDispatch(_ text: String, expecting route: DictationRoute) -> PasteAttempt { .notPosted("dispatch_unsupported") }
    func capabilities() -> EditorCapabilities { EditorCapabilities(canReplaceAX:canReplaceAX,canPaste:canPaste) }
    func focusState() -> EditorFocusState { isCurrent() ? .same : .changed }
    func didRetryFocus() {}
}

@MainActor enum TextDelivery {
    // Re-read only the original target after a messaging failure. A different
    // application/element is terminal; this never captures or follows new focus.
    static func focusFailure(_ endpoint: any EditorDeliveryEndpoint) async throws -> String? {
        for attempt in 0..<3 {
            try Task.checkCancellation()
            switch endpoint.focusState() {
            case .same: return nil
            case .changed: return "focus_changed"
            case .unavailable: return "focus_unavailable"
            case .retryableUnavailable:
                guard attempt < 2 else { return "focus_unavailable" }
                endpoint.didRetryFocus()
                try await Task.sleep(nanoseconds:40_000_000)
            }
        }
        return "focus_unavailable"
    }
    static func allowsEditing(role: String, subrole: String) -> Bool { role != "AXSecureTextField" && subrole != "AXSecureTextField" }
    // AX providers may expose the same focused node via multiple paths.
    // Absence of a child can preserve a custom editor. Ambiguous or unsafe
    // children must never fall back to posting a paste to the parent.
    static func resolveEditor<T>(root:T, nested:T?, system:T?, same:(T,T)->Bool, valid:(T)->Bool) -> T? {
        let candidates = [nested,system].compactMap{$0}.filter{!same($0,root)}
        guard let field = candidates.first else { return root }
        guard candidates.allSatisfy({same($0,field)}), valid(field) else { return nil }
        return field
    }
    static func sentDictation(_ outcome:TextDeliveryResult) -> Bool {
        outcome.status == "dispatched" || outcome.status == "inserted"
    }
    static func acceptsNestedEditor(role:String, subrole:String, focused:Bool?, enabled:Bool?,
                                    editable:Bool?, range:NSRange?) -> Bool {
        guard let range, range.location >= 0, range.location != NSNotFound, range.length == 0 else { return false }
        return focused == true && enabled == true && editable != false &&
            allowsEditing(role:role,subrole:subrole) && ["AXTextField","AXTextArea","AXSearchField"].contains(role)
    }
    static func dictationRoute(role: String, subrole: String, editable: Bool?,
                               textSetter: Bool, caret: Bool, canvas: Bool = false) -> DictationRoute {
        guard allowsEditing(role:role, subrole:subrole), editable != false else { return .copyOnly }
        switch role {
        case "AXTextArea", "AXTextField", "AXComboBox", "AXSearchField":
            // A selectable read-only field can also report a zero-length range.
            guard editable == true || textSetter else { return .copyOnly }
            return caret ? .paste : .pasteWithCopy
        case "AXGroup", "AXSplitGroup", "AXScrollArea", "AXLayoutArea", "AXWebArea", "AXDocument":
            // A range in arbitrary page content does not prove editability.
            guard caret && (canvas || editable == true || textSetter) else { return .copyOnly }
            return .pasteWithCopy
        default: return .copyOnly
        }
    }
    static func allowsDirectInput(role:String,subrole:String) -> Bool {
        allowsEditing(role:role,subrole:subrole) && ["AXTextArea","AXTextField","AXComboBox"].contains(role)
    }
    static func allowsPaste(role: String, subrole: String, selectedTextSettable: Bool, valueSettable: Bool) -> Bool { allowsEditing(role:role,subrole:subrole) && ["AXTextArea","AXTextField","AXComboBox"].contains(role) && (selectedTextSettable || valueSettable) }
    static func expectedValue(before: EditorSnapshot, text: String) -> String? {
        guard let value = before.value, let range = before.selection, EditorSnapshot.validSelection(range,in:value) else { return nil }
        return (value as NSString).replacingCharacters(in: range, with: text)
    }
    // Rich AX providers may count paragraph separators differently in their
    // native caret and displayed value. Prove the *entire* net insertion from
    // both snapshots instead of guessing a coordinate offset or stripping text.
    // Multiple valid insertion sites cannot supply an exact learning anchor.
    static func uniqueInsertionRange(before:EditorSnapshot,after:EditorSnapshot,text:String) -> NSRange? {
        guard before.verifiable,after.verifiable,!text.isEmpty,
              let prior=before.value,let actual=after.value,!prior.isEmpty,
              let start=before.selection,let end=after.selection,
              start.length == 0,end.length == 0,start.location >= 0,
              start.location <= prior.utf16.count,
              end.location == start.location+text.utf16.count,
              prior.utf16.count <= 12000,actual.utf16.count <= 12000,
              before.evidence["characters"] == prior.utf16.count,
              after.evidence["characters"] == actual.utf16.count else {return nil}
        let old=Array(prior.utf16),new=Array(actual.utf16),added=text.utf16.count
        guard new.count == old.count+added else {return nil}
        var prefix=0,suffix=0
        while prefix<old.count && old[prefix] == new[prefix] {prefix+=1}
        while suffix<old.count && old[old.count-1-suffix] == new[new.count-1-suffix] {suffix+=1}
        let lower=old.count-suffix,upper=min(prefix,old.count)
        guard lower<=upper else {return nil}
        let full=actual as NSString
        var cursor=lower,found:NSRange?
        while cursor<=upper {
            let hit=full.range(of:text,options:.literal,range:NSRange(location:cursor,length:upper+added-cursor))
            guard hit.location != NSNotFound,hit.location<=upper else {break}
            let site=NSRange(location:hit.location,length:0)
            if EditorSnapshot.validSelection(site,in:prior),EditorSnapshot.validSelection(hit,in:actual) {
                guard found == nil else {return nil}
                found=site
            }
            cursor=hit.location+1
        }
        guard let found,(prior as NSString).replacingCharacters(in:found,with:text) == actual else {return nil}
        return found
    }
    static func verified(before: EditorSnapshot, after: EditorSnapshot, text: String, endpoint: any EditorDeliveryEndpoint) -> Bool {
        guard before.verifiable, after.verifiable else { return false }
        if let expected = expectedValue(before: before, text: text), let actual = after.value {
            guard actual == expected else { return uniqueInsertionRange(before:before,after:after,text:text) != nil }
            if expected == before.value, let range = before.selection { return after.selection == NSRange(location:range.location+text.utf16.count,length:0) && after.selection != before.selection }
            return true
        }
        guard let range = before.selection, let caret = after.selection,
              range.location >= 0, caret.length == 0,
              caret.location == range.location + text.utf16.count,
              caret != range else { return false }
        return endpoint.text(in: NSRange(location:range.location,length:text.utf16.count)) == text
    }
    static func verifiedEmptyLine(before:EditorSnapshot,after:EditorSnapshot,text:String) -> Bool {
        // This is a separate, exact transition, not a relaxed expected-value
        // match: the entire post-edit document must be this insertion, with its
        // declared count and caret both matching. Never discard real draft text.
        !text.isEmpty && before.verifiable && after.verifiable && before.emptyLineProven &&
        before.value == "\n" && EditorSnapshot.isBlankParagraphCaret(before.selection) &&
        (before.evidence["canonicalCharacters"] ?? before.evidence["characters"]) == 1 && before.evidence["multilineEditor"] == 1 &&
        after.value == text && after.value != before.value &&
        after.evidence["characters"] == text.utf16.count &&
        after.selection == NSRange(location:text.utf16.count,length:0)
    }
    // Presence is deliberately weaker than a verified edit. It never erases
    // prior content from the model, confirms its preservation, or enables learning.
    // Restrict to a changed full field after a single unselected insertion;
    // the original caret need not be zero: that cannot prove preservation.
    // a pre-existing occurrence, substring, selection replacement or unknown
    // count/caret cannot qualify. The caller also requires two stable reads
    // and the original focused element before returning this separate status.
    static func completeResultVisible(before:EditorSnapshot,after:EditorSnapshot,text:String) -> Bool {
        guard !text.isEmpty, before.verifiable, after.verifiable,
              let prior=before.value, !prior.isEmpty, !prior.contains(text),
              let caret = before.selection, caret.length == 0,
              EditorSnapshot.validSelection(caret,in:prior),
              after.value == text, after.value != before.value,
              after.evidence["characters"] == text.utf16.count,
              after.selection == NSRange(location:text.utf16.count,length:0) else {return false}
        return true
    }
    // Some editors update their caret before AXValue and character count.
    // An exact independent range proves presence only, never preservation.
    static func insertedRangeVisible(before: EditorSnapshot, after: EditorSnapshot, text: String, endpoint: any EditorDeliveryEndpoint) -> Bool {
        guard before.verifiable, !after.verifiable, !text.isEmpty, text.utf16.count <= 12000,
              let prior = before.value, !prior.contains(text), after.value == prior,
              let start = before.selection, let end = after.selection,
              start.length == 0, end.length == 0, EditorSnapshot.validSelection(start, in: prior),
              before.evidence["characters"] == prior.utf16.count,
              after.evidence["characters"] == prior.utf16.count,
              end.location == start.location + text.utf16.count,
              end.location > prior.utf16.count else { return false }
        return endpoint.text(in: NSRange(location: start.location, length: text.utf16.count)) == text
    }

    // Plain dictation ends when one standard paste has been posted. The result
    // is only "dispatched": no readback decides completion, no second
    // insertion or Return is ever sent, and no field text is read here.
    static func dispatch(_ text: String, to endpoint: any EditorDeliveryEndpoint) async throws -> TextDeliveryResult {
        try Task.checkCancellation()
        guard !text.isEmpty else { return TextDeliveryResult(status:"card",method:"none",reason:"empty_text") }
        if let reason = try await focusFailure(endpoint) { return TextDeliveryResult(status:"card",method:"none",reason:reason) }
        if TemporaryPasteboard.hasPendingRestores {
            try await TemporaryPasteboard.waitForPendingRestores()
            if let reason = try await focusFailure(endpoint) { return TextDeliveryResult(status:"card",method:"none",reason:reason) }
        }
        let route = endpoint.dispatchRoute()
        guard route != .copyOnly else { return TextDeliveryResult(status:"card",method:"none",reason:"not_editable") }
        // An unconfirmed queued event keeps the short clipboard-restore drain.
        defer { endpoint.finishPaste(confirmed:false) }
        switch endpoint.beginDispatch(text, expecting:route) {
        case .posted:
            return TextDeliveryResult(status:"dispatched",method:"native_paste",reason:"paste_event_posted",
                                      offerCopy:route == .pasteWithCopy)
        case .notPosted(let reason):
            // These two failures happen before clearContents and before posting.
            // Address the exact AX element once; never type simulated keys, replace
            // an entire value, or retry after an ambiguous write.
            let blocked = TextDeliveryResult(status:"card",method:"none",reason:reason)
            guard route == .paste, ["clipboard_unreadable_format","clipboard_read_unavailable"].contains(reason),
                  DirectInputPlan.chunks(text) != nil, !Task.isCancelled,
                  let caret = endpoint.selectionAtCapture, caret.length == 0,
                  endpoint.acceptsClipboardFallback() else { return blocked }
            let before = endpoint.snapshot()
            guard before.verifiable, before.selection == caret,
                  let expected = expectedValue(before:before,text:text),
                  endpoint.snapshot() == before, endpoint.acceptsClipboardFallback(),
                  !Task.isCancelled else { return blocked }
            let status = endpoint.replaceAX(text)
            let uncertain = TextDeliveryResult(status:"unconfirmed",method:"ax_selected_text",
                                              reason:"clipboard_fallback_unconfirmed",axStatus:status)
            guard status == 0, endpoint.isCurrent() else { return uncertain }
            let after = endpoint.snapshot()
            guard after.verifiable, after.value == expected,
                  after.selection == NSRange(location:caret.location+text.utf16.count,length:0),
                  endpoint.isCurrent() else { return uncertain }
            return TextDeliveryResult(status:"inserted",method:"ax_selected_text",
                                      reason:"clipboard_fallback_verified",axStatus:status)
        }
    }

    static func deliver(_ text: String, replacingSelection: Bool, requireCapturedSelection: Bool = false, to endpoint: any EditorDeliveryEndpoint) async throws -> TextDeliveryResult {
        try Task.checkCancellation()
        guard !text.isEmpty else { return TextDeliveryResult(status:"card",method:"none",reason:"empty_text") }
        if let reason = try await focusFailure(endpoint) { return TextDeliveryResult(status:"card",method:"none",reason:reason) }
        if TemporaryPasteboard.hasPendingRestores {
            try await TemporaryPasteboard.waitForPendingRestores()
            if let reason = try await focusFailure(endpoint) { return TextDeliveryResult(status:"card",method:"none",reason:reason) }
        }
        let capabilities = endpoint.capabilities()
        guard capabilities.canReplaceAX || capabilities.canPaste else { return TextDeliveryResult(status:"card",method:"none",reason:"not_editable") }
        let before = endpoint.snapshot()
        if requireCapturedSelection {
            guard !replacingSelection, endpoint.selectedTextAtCapture.isEmpty,
                  (endpoint.selectionAtCapture?.length ?? 0) == 0, (before.selection?.length ?? 0) == 0 else {
                return TextDeliveryResult(status:"card",method:"none",reason:"selection_present")
            }
            guard capabilities.canPaste else { return TextDeliveryResult(status:"card",method:"none",reason:"not_editable") }
        }
        if requireCapturedSelection, endpoint.selectionAtCapture == nil || before.selection == nil,
           replacingSelection || !endpoint.hasUnselectedNativeCaret {
            return TextDeliveryResult(status:"card",method:"none",reason:"selection_unavailable")
        }
        if before.value != nil, before.selection != nil, expectedValue(before:before,text:text) == nil { return TextDeliveryResult(status:"card",method:"none",reason:"invalid_selection_range") }
        if let captured = endpoint.selectionAtCapture, let now = before.selection, now != captured { return TextDeliveryResult(status:"card",method:"none",reason:"selection_changed") }
        if replacingSelection {
            guard !endpoint.selectedTextAtCapture.isEmpty, let range = before.selection,
                  endpoint.text(in:range) == endpoint.selectedTextAtCapture else { return TextDeliveryResult(status:"card",method:"none",reason:"replacement_selection_changed") }
        }
        let usePaste = capabilities.canPaste && (requireCapturedSelection || endpoint.prefersPaste || !capabilities.canReplaceAX || before.value == nil || before.selection == nil)
        let method: String, axStatus: Int32?
        var readbackConfirmed = false
        defer { endpoint.finishPaste(confirmed:readbackConfirmed) }
        if usePaste {
            if let reason = try await focusFailure(endpoint) { return TextDeliveryResult(status:"card",method:"none",reason:reason) }
            switch endpoint.beginPaste(text,before:before) {
            case .posted: method = "native_paste"; axStatus = nil
            case .notPosted(let reason):
                // Only a preparation failure proves that no editing event was
                // sent. Never fall back after an attempted paste or changed text.
                guard !requireCapturedSelection, ["clipboard_unavailable","clipboard_unreadable_format","clipboard_read_unavailable","diagnostic_direct_input"].contains(reason), before.value != nil, before.selection != nil,
                      endpoint.isCurrent(), endpoint.snapshot() == before else {
                    return TextDeliveryResult(status:"card",method:"none",reason:reason)
                }
                if endpoint.canTypeDirect {
                    guard reason != "clipboard_unavailable", !replacingSelection, before.selection?.length == 0, DirectInputPlan.chunks(text) != nil else {
                        return TextDeliveryResult(status:"card",method:"none",reason:"direct_input_not_safe")
                    }
                    switch endpoint.beginDirectInput(text,before:before) {
                    case .posted: method = "unicode_after_unposted_paste"; axStatus = nil
                    case .notPosted(let failure): return TextDeliveryResult(status:"card",method:"none",reason:failure)
                    case .partiallyPosted(let failure): return TextDeliveryResult(status:"unconfirmed",method:"unicode_after_unposted_paste",reason:failure)
                    }
                } else {
                    guard endpoint.canReplaceAX else { return TextDeliveryResult(status:"card",method:"none",reason:reason) }
                    axStatus = endpoint.replaceAX(text); method = "accessibility_after_unposted_paste"
                }
            }
        } else {
            if let reason = try await focusFailure(endpoint) { return TextDeliveryResult(status:"card",method:"none",reason:reason) }
            if requireCapturedSelection, endpoint.snapshot() != before || !endpoint.isCurrent() {
                return TextDeliveryResult(status:"card",method:"none",reason:"editor_changed_before_replacement")
            }
            axStatus = endpoint.replaceAX(text); method = "accessibility"
        }
        // A successful setter or a posted paste is only an attempt. Do not send
        // another insertion if verification is missing: it could duplicate text.
        var sawUnexpectedChange = false
        var lastAfter = before
        var previousVisible: EditorSnapshot?
        func result(_ status:String,_ reason:String) -> TextDeliveryResult {
            var evidence: [String:Int] = [:]
            for (prefix,snapshot) in [("before",before),("after",lastAfter)] {
                for (key,value) in snapshot.evidence { evidence[prefix+"_"+key] = value }
                evidence[prefix+"_valueUTF16"] = snapshot.value?.utf16.count ?? -1
                evidence[prefix+"_selectionLocation"] = snapshot.selection?.location ?? -1
                evidence[prefix+"_selectionLength"] = snapshot.selection?.length ?? -1
                evidence[prefix+"_verifiable"] = snapshot.verifiable ? 1 : 0
            }
            evidence["insertedUTF16"] = text.utf16.count
            evidence["expectedUTF16"] = expectedValue(before:before,text:text)?.utf16.count ?? -1
            evidence["afterEqualsInserted"] = lastAfter.value == text ? 1 : 0
            evidence["completeResultStableReads"] = status == "displayed" && reason == "complete_result_visible_original_change_unverified" ? 2 : 0
            evidence["insertedRangeStableReads"] = reason == "inserted_range_visible_stale_value" ? 2 : 0
            var result=TextDeliveryResult(status:status,method:method,reason:reason,axStatus:axStatus,readback:evidence)
            if status == "inserted" {
                result.learningObservation=DictionaryObservation.verifiedDelivery(before:before,after:lastAfter,inserted:text)
                result.learningEvidence=result.learningObservation == nil ? "confirmed_without_full_span" : "confirmed_exact_span"
            } else { result.learningEvidence=status == "displayed" ? "presence_only_not_learnable" : "delivery_not_confirmed" }
            return result
        }
        for attempt in 0..<9 {
            try Task.checkCancellation()
            if let reason = try await focusFailure(endpoint) { return result("unconfirmed",reason+"_after_attempt") }
            let after = endpoint.snapshot()
            lastAfter = after
            let exact=verified(before:before,after:after,text:text,endpoint:endpoint)
            let normalized=["native_paste","unicode_after_unposted_paste"].contains(method) && !replacingSelection && verifiedEmptyLine(before:before,after:after,text:text)
            let visible=["native_paste","unicode_after_unposted_paste"].contains(method) && !replacingSelection && completeResultVisible(before:before,after:after,text:text)
            let rangeVisible = method == "native_paste" && !replacingSelection && insertedRangeVisible(before: before, after: after, text: text, endpoint: endpoint)
            if exact || normalized || visible || rangeVisible {
                guard endpoint.isCurrent() else {return result("unconfirmed","focus_changed_during_readback")}
            }
            if exact || normalized {
                readbackConfirmed = true
                let expected=expectedValue(before:before,text:text)
                let exactReason=expected != nil && expected != after.value ? "readback_full_insertion_delta" : "readback_matched"
                return result("inserted",exact ? exactReason : "readback_empty_line_normalized")
            }
            if visible || rangeVisible, previousVisible == after {
                // Keep the unconfirmed-event clipboard drain: visible text is
                // not proof that every queued native event has been consumed.
                return result("displayed", rangeVisible ? "inserted_range_visible_stale_value" : "complete_result_visible_original_change_unverified")
            }
            previousVisible = visible || rangeVisible ? after : nil
            // Rich editors can expose an intermediate accessibility value while
            // consuming a posted paste. Observe within the existing readback
            // window, without another edit, and require the same exact match.
            if let prior = before.value, let now = after.value, prior != now { sawUnexpectedChange = true }
            if attempt < 8 { try await Task.sleep(nanoseconds:40_000_000) }
        }
        return result("unconfirmed",sawUnexpectedChange ? "unexpected_value_change" : "readback_not_confirmed")
    }
}

/// Preserve every retrievable format, and never overwrite a subsequent user copy.
@MainActor final class TemporaryPasteboard {
    enum PreparationFailure: Error {
        case unreadableFormat, readUnavailable, changed, writeFailed
        var code:String {
            switch self {
            case .unreadableFormat: return "clipboard_unreadable_format"
            case .readUnavailable: return "clipboard_read_unavailable"
            case .changed: return "clipboard_changed_during_preparation"
            case .writeFailed: return "clipboard_write_failed"
            }
        }
    }
    // Existing screenshot/clipboard observers recognize this marker. Restoring
    // an old image is not a new user copy and must not be imported again.
    static let transientType = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")
    private static var pending: [UUID:TemporaryPasteboard] = [:]
    static var hasPendingRestores: Bool { !pending.isEmpty }
    static func finishPendingRestores() { for lease in Array(pending.values) { lease.restoreNow() } }
    static func waitForPendingRestores() async throws {
        let deadline = Date().addingTimeInterval(1)
        while hasPendingRestores {
            try Task.checkCancellation()
            guard Date() < deadline else { throw ZiError("上一次输入仍在恢复剪贴板，请稍后重试。") }
            try await Task.sleep(nanoseconds:10_000_000)
        }
    }
    private let id = UUID()
    private let board: NSPasteboard
    private let saved: [[NSPasteboard.PasteboardType: Data]]
    private var ownedChange: Int
    private var finished = false
    private var scheduled = false
    var ownsContents: Bool { !finished && !scheduled && board.changeCount == ownedChange }
    init(text: String, board: NSPasteboard = .general) throws {
        self.board = board
        guard board.accessBehavior != .alwaysDeny else { throw PreparationFailure.readUnavailable }
        let initialChange = board.changeCount
        // A nil item list with advertised formats is not an empty clipboard.
        let items = board.pasteboardItems
        if items == nil {
            guard let types = board.types, types.isEmpty else { throw PreparationFailure.readUnavailable }
        }
        saved = try (items ?? []).map { item in
            var values: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                guard let data = item.data(forType:type) else { throw PreparationFailure.unreadableFormat }
                values[type] = data
            }
            return values
        }
        guard board.changeCount == initialChange else { throw PreparationFailure.changed }
        ownedChange = board.clearContents()
        guard board.changeCount == ownedChange else { throw PreparationFailure.changed }
        let item = NSPasteboardItem()
        item.setString(text,forType:.string)
        let marker = Data(id.uuidString.utf8)
        item.setData(marker,forType:Self.transientType)
        // Publish content and marker together; never briefly expose an
        // unmarked restoration for an image observer to ingest.
        guard board.writeObjects([item]) else { restore(); throw PreparationFailure.writeFailed }
        let published = board.changeCount
        guard board.data(forType:Self.transientType) == marker, board.changeCount == published else {
            throw PreparationFailure.changed
        }
        ownedChange = published
    }
    func restore(after delay: TimeInterval = 0) {
        guard !finished, !scheduled else { return }
        if delay > 0 {
            scheduled = true; Self.pending[id] = self
            DispatchQueue.main.asyncAfter(deadline:.now()+delay) { self.restoreNow() }
        } else { restoreNow() }
    }
    private func restoreNow() {
        guard !finished else { return }; finished = true
        Self.pending.removeValue(forKey:id)
        guard board.changeCount == ownedChange else { return }
        board.clearContents()
        let items = saved.map { values -> NSPasteboardItem in
            let item = NSPasteboardItem(); for (type,data) in values { item.setData(data,forType:type) }; return item
        }
        for (index,item) in items.enumerated() where saved[index][Self.transientType] == nil {
            item.setData(Data(),forType:Self.transientType)
        }
        if !items.isEmpty { board.writeObjects(items) }
    }
}
