import AppKit
import ApplicationServices

@MainActor final class FocusTarget: EditorDeliveryEndpoint {
    let pid: pid_t
    let application: String
    let bundleIdentifier: String?
    let element: AXUIElement
    let selectedText: String
    let selectionAtCapture: NSRange?
    let role: String
    let subrole: String
    let webEditor: Bool
    private var pasteboard: TemporaryPasteboard?
    private var focusStatus = "not_checked"
    private var deliveryStarted: Date?
    private var timings: [String:Double] = [:]
    private var documentRangeEvidence: [String:Int] = [:]
    private func addTiming(_ key:String, since date:Date) { timings[key,default:0] += Date().timeIntervalSince(date)*1000 }
    var selectedTextAtCapture: String { selectedText }
    init(pid: pid_t, application: String, bundleIdentifier: String?, element: AXUIElement, selectedText: String, selection: NSRange?, role: String, subrole: String, webEditor: Bool) {
        self.pid = pid; self.application = application; self.bundleIdentifier = bundleIdentifier; self.element = element; self.selectedText = selectedText; selectionAtCapture = selection; self.role = role; self.subrole = subrole; self.webEditor = webEditor
    }
    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,name as CFString,&value) == .success else { return nil }; return value
    }
    private static func range(_ element: AXUIElement) -> NSRange? {
        guard let raw = attribute(element,kAXSelectedTextRangeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var value = CFRange(); guard AXValueGetValue(unsafeBitCast(raw,to:AXValue.self),.cfRange,&value), value.location >= 0, value.length >= 0 else { return nil }
        return NSRange(location:value.location,length:value.length)
    }
    private static func isWebEditor(_ element: AXUIElement) -> Bool {
        var node = element
        for _ in 0..<12 {
            AXUIElementSetMessagingTimeout(node,0.25)
            guard let role = attribute(node,kAXRoleAttribute) as? String else { break }
            if role == "AXWebArea" { return true }
            guard let parent = attribute(node,kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            let next = unsafeBitCast(parent,to:AXUIElement.self); if CFEqual(next,node) { break }; node = next
        }
        return false
    }
    static func capture(readSelection: Bool = false) -> FocusTarget? {
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let applicationElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement,0.25)
        guard let focused = attribute(applicationElement,kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = unsafeBitCast(focused,to:AXUIElement.self)
        AXUIElementSetMessagingTimeout(element,0.25)
        let role = attribute(element,kAXRoleAttribute) as? String ?? "unknown", subrole = attribute(element,kAXSubroleAttribute) as? String ?? ""
        let selected = readSelection && TextDelivery.allowsEditing(role:role,subrole:subrole) ? attribute(element,kAXSelectedTextAttribute) as? String ?? "" : ""
        return FocusTarget(pid:app.processIdentifier,application:app.localizedName ?? "目标应用",bundleIdentifier:app.bundleIdentifier,element:element,selectedText:selected,selection:range(element),role:role,subrole:subrole,webEditor:isWebEditor(element))
    }
    func isCurrent() -> Bool { if case .same = focusState() { return true }; return false }
    func didRetryFocus() { timings["focusRetryCount",default:0] += 1 }
    func focusState() -> EditorFocusState {
        let started = Date(); defer { addTiming("focusQueryMs",since:started) }
        guard AXIsProcessTrusted() else { focusStatus = "accessibility_unavailable"; return .unavailable }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { focusStatus = "application_changed"; return .changed }
        let app = AXUIElementCreateApplication(pid); AXUIElementSetMessagingTimeout(app,0.25)
        var focused: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(app,kAXFocusedUIElementAttribute as CFString,&focused)
        // The foreground may change while a slow AX server is answering.
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { focusStatus = "application_changed"; return .changed }
        guard status == .success, let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else {
            focusStatus = "focused_element_unreadable_" + String(status.rawValue)
            return status == .cannotComplete ? .retryableUnavailable : .unavailable
        }
        let matches = CFEqual(focused,element)
        focusStatus = matches ? "same_element" : "focused_element_changed"
        return matches ? .same : .changed
    }
    private func settable(_ name: String) -> Bool {
        let started = Date(); defer { addTiming("capabilityQueryMs",since:started) }
        var yes = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element,name as CFString,&yes) == .success && yes.boolValue
    }
    var canReplaceAX: Bool { TextDelivery.allowsEditing(role:role,subrole:subrole) && settable(kAXSelectedTextAttribute) }
    var canPaste: Bool { capabilities().canPaste }
    func capabilities() -> EditorCapabilities {
        guard TextDelivery.allowsEditing(role:role,subrole:subrole) else { return EditorCapabilities(canReplaceAX:false,canPaste:false) }
        let selected = settable(kAXSelectedTextAttribute)
        let paste = ["AXTextArea","AXTextField","AXComboBox"].contains(role) && (selected || settable(kAXValueAttribute))
        return EditorCapabilities(canReplaceAX:selected,canPaste:paste)
    }
    // Standard editing events also work for native custom editors whose AX
    // setter accepts a value without updating the application's editing state.
    var prefersPaste: Bool { true }
    func snapshot() -> EditorSnapshot {
        let started = Date(); defer { addTiming("snapshotQueryMs",since:started) }
        // One bounded round trip for optional value and caret. A timeout is
        // unknown, never proof that text is empty or input succeeded.
        AXUIElementSetMessagingTimeout(element,0.1)
        defer { AXUIElementSetMessagingTimeout(element,0.25) }
        var values: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element,[kAXValueAttribute,kAXSelectedTextRangeAttribute,kAXNumberOfCharactersAttribute,kAXPlaceholderValueAttribute] as CFArray,[],&values)
        func string(_ value:Any?) -> String? { value as? String ?? (value as? NSAttributedString)?.string }
        func count(_ value:Any?) -> Int? {
            guard let value, CFGetTypeID(value as CFTypeRef) == CFNumberGetTypeID(), let number = value as? NSNumber else { return nil }
            let double = number.doubleValue
            guard double.isFinite, double >= 0, double <= 1_048_576, double.rounded() == double else { return nil }
            return Int(double)
        }
        func resolved(_ value:String?,_ selection:NSRange?,_ characters:Int?,_ placeholder:String?) -> EditorSnapshot {
            let probe = webEditor && role == "AXTextArea" && selection == NSRange(location:0,length:0) && (value?.utf16.count ?? 0) > 1
            documentRangeEvidence = [:]
            var result = EditorSnapshot.resolve(value:value,selection:selection,characters:characters,placeholder:placeholder,multilineEditor:role == "AXTextArea",documentText:probe ? editorDocumentText(value:value,characters:characters) : nil,readRange:parameterizedText)
            result.evidence["documentRangeAttempted"] = probe ? 1 : 0
            for (key,value) in documentRangeEvidence { result.evidence[key] = value }
            return result
        }
        if status == .notImplemented {
            return resolved(string(Self.attribute(element,kAXValueAttribute)),Self.range(element),count(Self.attribute(element,kAXNumberOfCharactersAttribute)),string(Self.attribute(element,kAXPlaceholderValueAttribute)))
        }
        guard status == .success, let array = values as? [Any], array.count == 4 else { return EditorSnapshot(value:nil,selection:nil) }
        var selection: NSRange?
        let raw = array[1] as CFTypeRef
        if CFGetTypeID(raw) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(unsafeBitCast(raw,to:AXValue.self),.cfRange,&range), range.location >= 0, range.length >= 0 { selection = NSRange(location:range.location,length:range.length) }
        }
        return resolved(string(array[0]),selection,count(array[2]),string(array[3]))
    }
    private func editorDocumentText(value:String?,characters:Int?) -> EditorSnapshot.DocumentText? {
        let started = Date(); defer { addTiming("documentRangeQueryMs",since:started) }
        // Four bounded optional requests at most (100 ms total AX timeout).
        // Never fall back to a parent: its range could contain the whole chat.
        AXUIElementSetMessagingTimeout(element,0.025)
        defer { AXUIElementSetMessagingTimeout(element,0.1) }
        func query(_ name:String,_ parameter:CFTypeRef) -> CFTypeRef? {
            var result:CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(element,name as CFString,parameter,&result) == .success else { return nil }
            return result
        }
        let markerRange = query("AXTextMarkerRangeForUIElement",element)
        documentRangeEvidence["documentMarkerAvailable"] = markerRange == nil ? 0 : 1
        // Unsupported marker APIs remain unknown. A regular range supplies
        // length/equality diagnostics only; a clipped range cannot prove blank.
        if markerRange == nil, let count = characters, count >= 0, count <= 1_048_576 {
            let full = parameterizedText(NSRange(location:0,length:count))
            documentRangeEvidence["regularFullRangeUTF16"] = full?.utf16.count ?? -1
            documentRangeEvidence["regularFullRangeMatchesValue"] = full == nil ? -1 : full == value ? 1 : 0
        }
        guard let range = markerRange,
              CFGetTypeID(range) == AXTextMarkerRangeGetTypeID(),
              let rawLength = query("AXLengthForTextMarkerRange",range),
              CFGetTypeID(rawLength) == CFNumberGetTypeID(), let number = rawLength as? NSNumber,
              number.doubleValue.isFinite, number.doubleValue >= 0, number.doubleValue <= 1_048_576,
              number.doubleValue.rounded() == number.doubleValue,
              let text = query("AXStringForTextMarkerRange",range) as? String else { return nil }
        return EditorSnapshot.DocumentText(text:text,length:number.intValue)
    }
    private func parameterizedText(_ range:NSRange) -> String? {
        let started = Date(); defer { addTiming("rangeQueryMs",since:started) }
        guard range.location >= 0, range.length >= 0, range.location <= Int.max-range.length else { return nil }
        var cfRange = CFRange(location:range.location,length:range.length)
        guard let parameter = AXValueCreate(.cfRange,&cfRange) else { return nil }
        var result: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(element,kAXStringForRangeParameterizedAttribute as CFString,parameter,&result) == .success { return result as? String }
        return nil
    }
    func text(in range: NSRange) -> String? {
        if let text = parameterizedText(range) { return text }
        guard let value = Self.attribute(element,kAXValueAttribute) as? String, range.location >= 0, range.location <= (value as NSString).length, range.length <= (value as NSString).length-range.location else { return nil }
        return (value as NSString).substring(with:range)
    }
    func replaceAX(_ text: String) -> Int32 { AXUIElementSetAttributeValue(element,kAXSelectedTextAttribute as CFString,text as CFString).rawValue }
    func beginPaste(_ text: String) -> PasteAttempt {
        guard canPaste else { return .notPosted("not_editable_at_paste") }
        guard CGPreflightPostEventAccess() else { return .notPosted("event_permission_unavailable") }
        if let reason = pasteFocusFailure() { return .notPosted(reason) }
        guard let source = CGEventSource(stateID:.combinedSessionState),
              let down = CGEvent(keyboardEventSource:source,virtualKey:9,keyDown:true),
              let up = CGEvent(keyboardEventSource:source,virtualKey:9,keyDown:false) else { return .notPosted("event_creation_failed") }
        let beforePreparation = snapshot()
        let clipboardStarted = Date()
        defer { if timings["clipboardPreparationMs"] == nil { addTiming("clipboardPreparationMs",since:clipboardStarted) } }
        do { pasteboard = try TemporaryPasteboard(text:text); addTiming("clipboardPreparationMs",since:clipboardStarted) } catch { return .notPosted("clipboard_unavailable") }
        if let reason = pasteFocusFailure() { pasteboard?.restore(); pasteboard = nil; return .notPosted(reason) }
        guard snapshot() == beforePreparation else { pasteboard?.restore(); pasteboard = nil; return .notPosted("editor_changed_during_preparation") }
        down.flags = .maskCommand; up.flags = .maskCommand
        // Product input path, invoked only by the user's dictation action. No
        // Return/Enter, app activation or focus change is generated here.
        down.postToPid(pid); up.postToPid(pid)
        if let deliveryStarted { timings["eventPostedAfterMs"] = Date().timeIntervalSince(deliveryStarted)*1000 }
        return .posted
    }
    private func pasteFocusFailure() -> String? {
        switch focusState() {
        case .same: return nil
        case .changed: return "focus_changed_before_paste"
        case .retryableUnavailable, .unavailable: return "focus_unavailable_before_paste"
        }
    }
    func finishPaste(confirmed: Bool) {
        // Confirmed readback proves consumption. For an unconfirmed/cancelled
        // queued event, allow a short drain before restoring the old clipboard.
        pasteboard?.restore(after:confirmed ? 0 : 0.5); pasteboard = nil
    }
    var metadata: [String:String] { ["bundleIdentifier":bundleIdentifier ?? "unknown","role":role,"subrole":subrole,"webEditor":webEditor ? "true":"false","postingAllowed":CGPreflightPostEventAccess() ? "true":"false"] }
    func deliver(_ text: String, replacingSelection: Bool) async throws -> TextDeliveryResult {
        timings = [:]; deliveryStarted = Date(); focusStatus = "not_checked"
        var result = try await TextDelivery.deliver(text,replacingSelection:replacingSelection,to:self)
        if let deliveryStarted {
            let elapsed = Date().timeIntervalSince(deliveryStarted)*1000
            timings["totalMs"] = elapsed
            if let posted = timings["eventPostedAfterMs"] { timings["postEventVerificationMs"] = max(0,elapsed-posted) }
        }
        result.focusStatus = focusStatus; result.timings = timings
        return result
    }
}

/// Shared by local shortcut entry and the global listener. Unsupported Fn
/// gestures must never turn into a plain Fn press when the key is released.
struct FnShortcutGesture {
    enum Outcome { case passThrough, consumed, shortcut(String) }
    private var held = false
    private var shifted = false
    private var spaced = false
    private var invalid = false
    private var rightShiftDown: Bool
    init(rightShiftDown: Bool = false) { self.rightShiftDown = rightShiftDown }
    mutating func reset() { self = Self() }
    mutating func consume(type: CGEventType, code: Int64, fn: Bool, shift: Bool, otherModifier: Bool) -> Outcome {
        if type == .flagsChanged {
            if code == 60 { rightShiftDown = shift }
            if !shift { rightShiftDown = false }
            if fn {
                if !held {
                    guard code == 63 else { return .consumed }
                    held = true
                }
                shifted = shifted || shift
                invalid = invalid || otherModifier || rightShiftDown || ![63, 56].contains(code) || (shifted && spaced)
                return .consumed
            }
            guard held else { return .passThrough }
            let value = spaced ? "Fn + Space" : shifted ? "Fn + Left Shift" : "Fn"
            let accepted = !invalid && !otherModifier
            let rightHeld = rightShiftDown; reset(); rightShiftDown = rightHeld
            return accepted ? .shortcut(value) : .consumed
        }
        if fn || held {
            guard held else { return .consumed }
            shifted = shifted || shift
            invalid = invalid || otherModifier
            if type == .keyDown {
                if code == 49 { spaced = true } else { invalid = true }
            }
            invalid = invalid || (shifted && spaced)
            return .consumed
        }
        return .passThrough
    }
}

final class ShortcutMonitor {
    var tap: CFMachPort?
    var source: CFRunLoopSource?
    var onTrigger: ((String) -> Void)?
    var bindings: [String: [String]] = [:]
    private var fnGesture = FnShortcutGesture()
    private var held = Set<Int64>()
    static let codes: [Int64: String] = [0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",25:"9",26:"7",28:"8",29:"0",31:"O",32:"U",34:"I",35:"P",37:"L",38:"J",40:"K",45:"N",46:"M",49:"Space",36:"Return",53:"Escape"]
    func start() -> Bool {
        stop(); guard CGPreflightListenEventAccess() else { return false }
        fnGesture = FnShortcutGesture(rightShiftDown: CGEventSource.keyState(.combinedSessionState, key: 60))
        let mask = (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: CGEventMask(mask), callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<ShortcutMonitor>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { monitor.resetPressedKeys(); if let tap = monitor.tap { CGEvent.tapEnable(tap: tap, enable: true) }; return Unmanaged.passUnretained(event) }
            monitor.handle(type: type, event: event); return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return false }
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        CGEvent.tapEnable(tap: tap, enable: true); return true
    }
    func resetPressedKeys() { fnGesture.reset(); held.removeAll() }
    func stop() { if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }; if let tap { CFMachPortInvalidate(tap) }; tap = nil; source = nil; resetPressedKeys() }
    func handle(type: CGEventType, event: CGEvent) {
        let flags = event.flags, fn = flags.contains(.maskSecondaryFn)
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        // Key-up flags may already be empty if modifiers were released first.
        if type == .keyUp { held.remove(code) }
        switch fnGesture.consume(type: type, code: code, fn: fn, shift: flags.contains(.maskShift), otherModifier: !flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty) {
        case .shortcut(let combination):
            if let match = bindings.first(where: { $0.value.contains(combination) }) { onTrigger?(match.key) }
            return
        case .consumed: return
        case .passThrough: break
        }
        guard type == .keyDown else { return }
        guard let key = Self.codes[code] else { return }
        var parts: [String] = []; if flags.contains(.maskCommand) { parts.append("Cmd") }; if flags.contains(.maskControl) { parts.append("Ctrl") }; if flags.contains(.maskAlternate) { parts.append("Alt") }; if flags.contains(.maskShift) { parts.append("Shift") }; parts.append(key)
        let combination = parts.joined(separator: " + ")
        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0, !held.contains(code) else { return }
        if let match = bindings.first(where: { $0.value.contains(combination) }) { held.insert(code); onTrigger?(match.key) }
    }
    static func canonical(_ value: String) -> String {
        let parts = value.components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        let special = parts.joined(separator: " + ")
        if special.lowercased() == "fn" { return "Fn" }
        if special.lowercased() == "fn + left shift" { return "Fn + Left Shift" }
        if special.lowercased() == "fn + space" { return "Fn + Space" }
        let mods = ["Cmd", "Ctrl", "Alt", "Shift"].filter { item in parts.dropLast().contains { $0.caseInsensitiveCompare(item) == .orderedSame } }
        let key = Self.codes.values.first { $0.caseInsensitiveCompare(parts.last ?? "") == .orderedSame } ?? (parts.last ?? "")
        guard mods.count == parts.count - 1 else { return value }
        return (mods + [key]).joined(separator: " + ")
    }
    static func validate(_ bindings: [String: [String]]) throws {
        var used = Set<String>()
        for mode in ["dictation", "translation", "ask", "command"] {
            guard let values = bindings[mode], !values.isEmpty else { throw ZiError("每种模式至少保留一个快捷键。") }
            for original in values {
                let value = canonical(original)
                let special = ["Fn", "Fn + Left Shift", "Fn + Space"].contains(value)
                let parts = value.components(separatedBy: " + ")
                let regular = parts.count >= 2 && Set(parts.dropLast()).count == parts.count - 1 && parts.dropLast().allSatisfy { ["Cmd", "Ctrl", "Alt", "Shift"].contains($0) } && parts.dropLast().contains(where: { $0 != "Shift" }) && Self.codes.values.contains(parts.last ?? "")
                guard special || regular else { throw ZiError("不支持组合 \(value)。支持 Fn、Fn + Left Shift、Fn + Space，或 Cmd/Ctrl/Alt 加按键。") }
                let key = value.lowercased(); guard used.insert(key).inserted else { throw ZiError("快捷键重复：\(value)。") }
            }
        }
    }
}
