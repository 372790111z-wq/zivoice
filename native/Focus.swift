import AppKit
import ApplicationServices
import Carbon.HIToolbox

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
    let providerVersion: String?
    let providerBuild: String?
    private var pasteboard: TemporaryPasteboard?
    private var focusStatus = "not_checked"
    private var deliveryStarted: Date?
    private var timings: [String:Double] = [:]
    private var documentRangeEvidence: [String:Int] = [:]
    private func addTiming(_ key:String, since date:Date) { timings[key,default:0] += Date().timeIntervalSince(date)*1000 }
    var selectedTextAtCapture: String { selectedText }
    init(pid: pid_t, application: String, bundleIdentifier: String?, element: AXUIElement, selectedText: String, selection: NSRange?, role: String, subrole: String, webEditor: Bool, providerVersion:String? = nil, providerBuild:String? = nil) {
        self.pid = pid; self.application = application; self.bundleIdentifier = bundleIdentifier; self.element = element; self.selectedText = selectedText; selectionAtCapture = selection; self.role = role; self.subrole = subrole; self.webEditor = webEditor
        self.providerVersion=providerVersion;self.providerBuild=providerBuild
    }
    // Provider identity/version is diagnostic metadata only. Empty documents
    // require independently owned AX ranges. CSS class/anonymous subtree shape
    // cannot distinguish generated placeholders from readonly document content.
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
    private static func isProtected(_ element: AXUIElement) -> Bool {
        let role = attribute(element,kAXRoleAttribute) as? String ?? ""
        let subrole = attribute(element,kAXSubroleAttribute) as? String ?? ""
        return IsSecureEventInputEnabled() || !TextDelivery.allowsEditing(role:role,subrole:subrole) ||
            attribute(element,"AXProtectedContent") as? Bool == true
    }
    private var focusContainer: AXUIElement?
    private var isDictation = false
    private static func node(_ source:AXUIElement,_ name:String) -> AXUIElement? {
        guard let value = attribute(source,name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let result = unsafeBitCast(value,to:AXUIElement.self)
        AXUIElementSetMessagingTimeout(result,0.08)
        return result
    }
    // Some WebKit/Chromium hosts report a landmark instead of the focused
    // text control. Follow explicit focus evidence, never the first input on a page.
    private static func editor(in root:AXUIElement, window:AXUIElement?, pid:pid_t) -> AXUIElement? {
        guard let window, !isProtected(root), attribute(root,kAXEnabledAttribute) as? Bool != false,
              attribute(root,"AXIsEditable") as? Bool != false else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system,0.08)
        // An unsupported child query means the provider has no such path.
        // A timed-out or malformed query is not evidence that the root owns focus.
        var raw:CFTypeRef?
        let result = AXUIElementCopyAttributeValue(root,kAXFocusedUIElementAttribute as CFString,&raw)
        let nested:AXUIElement?
        if result == .attributeUnsupported || result == .noValue { nested = nil }
        else if result == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() {
            let field = unsafeBitCast(raw,to:AXUIElement.self)
            AXUIElementSetMessagingTimeout(field,0.08)
            nested = field
        } else { return nil }
        guard let global = node(system,kAXFocusedUIElementAttribute) else { return nil }
        return TextDelivery.resolveEditor(root:root,nested:nested,system:global,same:{CFEqual($0,$1)}) { field in
            var owner:pid_t = 0
            guard AXUIElementGetPid(field,&owner) == .success, owner == pid,
                  let fieldWindow = node(field,kAXWindowAttribute), CFEqual(window,fieldWindow),
                  !isProtected(field), let role = attribute(field,kAXRoleAttribute) as? String,
                  TextDelivery.acceptsNestedEditor(role:role,subrole:attribute(field,kAXSubroleAttribute) as? String ?? "",
                    focused:attribute(field,kAXFocusedAttribute) as? Bool, enabled:attribute(field,kAXEnabledAttribute) as? Bool,
                    editable:attribute(field,"AXIsEditable") as? Bool, range:range(field)) else { return false }
            var child = field
            for _ in 0..<10 {
                guard let parent = node(child,kAXParentAttribute), !CFEqual(child,parent) else { return false }
                if CFEqual(parent,root) { return true }
                child = parent
            }
            return false
        }
    }
    static func capture(readSelection: Bool = false, dictation:Bool = false) -> FocusTarget? {
        let clicks = CGEventSource.counterForEventType(.combinedSessionState,eventType:.leftMouseDown)
        let keys = CGEventSource.counterForEventType(.combinedSessionState,eventType:.keyDown)
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        let applicationElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(applicationElement,0.25)
        guard let focused = attribute(applicationElement,kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let original = unsafeBitCast(focused,to:AXUIElement.self)
        AXUIElementSetMessagingTimeout(original,0.25)
        let window = node(applicationElement,kAXFocusedWindowAttribute)
        let group = dictation && ["AXGroup","AXWebArea","AXScrollArea","AXSplitGroup","AXLayoutArea","AXDocument"].contains(attribute(original,kAXRoleAttribute) as? String ?? "")
        let element:AXUIElement
        if group {
            guard let resolved = editor(in:original,window:window,pid:app.processIdentifier) else { return nil }
            element = resolved
        } else { element = original }
        let role = attribute(element,kAXRoleAttribute) as? String ?? "unknown", subrole = attribute(element,kAXSubroleAttribute) as? String ?? ""
        let selected = readSelection && !isProtected(element) ? attribute(element,kAXSelectedTextAttribute) as? String ?? "" : ""
        let metadata=app.bundleURL.flatMap { Bundle(url:$0) }?.infoDictionary
        let target = FocusTarget(pid:app.processIdentifier,application:app.localizedName ?? "目标应用",bundleIdentifier:app.bundleIdentifier,element:element,selectedText:selected,selection:range(element),role:role,subrole:subrole,webEditor:isWebEditor(element),providerVersion:metadata?["CFBundleShortVersionString"] as? String,providerBuild:metadata?["CFBundleVersion"] as? String)
        target.capturedWindow = window
        target.isDictation = dictation
        if group { target.focusContainer = original }
        if dictation {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid,
                  clicks == target.capturedClicks, keys == target.capturedKeys, target.userInputUnchanged else { return nil }
        }
        return target
    }
    func isCurrent() -> Bool { if case .same = focusState() { return true }; return false }
    func dictionaryFieldValue() -> String? {
        func sameField() -> Bool {
            guard AXIsProcessTrusted(),NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
            let app=AXUIElementCreateApplication(pid);AXUIElementSetMessagingTimeout(app,0.025)
            guard let focused=Self.attribute(app,kAXFocusedUIElementAttribute),CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
            return CFEqual(focused,element) && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
        guard !Self.isProtected(element),sameField() else { return nil }
        AXUIElementSetMessagingTimeout(element,0.025)
        defer { AXUIElementSetMessagingTimeout(element,0.25) }
        guard let value=Self.attribute(element,kAXValueAttribute) as? String, value.utf16.count <= 12000,
              !Self.isProtected(element),sameField() else { return nil }
        return value
    }
    func didRetryFocus() { timings["focusRetryCount",default:0] += 1 }
    static func retryableFocusError(_ status: AXError) -> Bool { status == .cannotComplete || status == .noValue }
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
            return Self.retryableFocusError(status) ? .retryableUnavailable : .unavailable
        }
        if caretOnly {
            guard let capturedWindow, let active = Self.attribute(app,kAXFocusedWindowAttribute),
                  CFEqual(active,capturedWindow),
                  (pasteEventPosted || userInputUnchanged) else {
                focusStatus = "caret_context_changed"
                return .changed
            }
        }
        if isDictation, let window = capturedWindow {
            guard let active = Self.node(app,kAXFocusedWindowAttribute), CFEqual(active,window)
            else { focusStatus = "window_changed"; return .changed }
        }
        let matches:Bool
        if let root = focusContainer {
            let current = CFEqual(focused,root) ? Self.editor(in:root,window:capturedWindow,pid:pid) : nil
            matches = current.map { CFEqual($0,element) } == true
        } else { matches = CFEqual(focused,element) }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
            focusStatus = "application_changed"; return .changed
        }
        focusStatus = matches ? "same_element" : "focused_element_changed"
        return matches ? .same : .changed
    }
    private func settable(_ name: String) -> Bool {
        let started = Date(); defer { addTiming("capabilityQueryMs",since:started) }
        var yes = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element,name as CFString,&yes) == .success && yes.boolValue
    }
    var hasSameEmptyRange: Bool {
        guard let range = selectionAtCapture, range.length == 0,
              Self.range(element) == range else { return false }
        return (Self.attribute(element,kAXSelectedTextAttribute) as? String ?? "").isEmpty
    }
    var canReplaceAX: Bool { TextDelivery.allowsEditing(role:role,subrole:subrole) && settable(kAXSelectedTextAttribute) }
    private var capturedWindow: AXUIElement?
    private let capturedClicks = CGEventSource.counterForEventType(.combinedSessionState,eventType:.leftMouseDown)
    private let capturedKeys = CGEventSource.counterForEventType(.combinedSessionState,eventType:.keyDown)
    private var pasteEventPosted = false
    private var userInputUnchanged: Bool {
        capturedClicks == CGEventSource.counterForEventType(.combinedSessionState,eventType:.leftMouseDown) &&
            capturedKeys == CGEventSource.counterForEventType(.combinedSessionState,eventType:.keyDown)
    }
    private var caretOnly = false
    private var canvasCaret: NativeCanvasCaret?
    var hasUnselectedNativeCaret: Bool { canvasCaret?.allows(self,clipboardPrepared:false) == true }
    var canPaste: Bool { capabilities().canPaste }
    func capabilities() -> EditorCapabilities {
        guard !Self.isProtected(element), Self.attribute(element,kAXEnabledAttribute) as? Bool != false else { return EditorCapabilities(canReplaceAX:false,canPaste:false) }
        let selected = settable(kAXSelectedTextAttribute)
        let editable = Self.attribute(element,"AXIsEditable") as? Bool
        if caretOnly, editable == false { return EditorCapabilities(canReplaceAX:false,canPaste:false) }
        let textField = ["AXTextArea","AXTextField","AXComboBox"].contains(role)
        let paste = textField && (selected || settable(kAXValueAttribute) || (caretOnly && editable == true))
        return EditorCapabilities(canReplaceAX:selected,canPaste:paste || hasUnselectedNativeCaret)
    }
    // Standard editing events also work for native custom editors whose AX
    // setter accepts a value without updating the application's editing state.
    var prefersPaste: Bool { true }
    var canTypeDirect: Bool { TextDelivery.allowsDirectInput(role:role,subrole:subrole) && CGPreflightPostEventAccess() }
    // CLI-only, consumed by one physical user-triggered eligible input.
    private static var directInputDiagnosticPending = CommandLine.arguments.contains("--diagnose-direct-input-once")
    // Opt-in, one eligible original-field snapshot only. Counts and AX status
    // codes are diagnostics, never evidence that an editing document is empty.
    private static var fieldLinesDiagnosticPending = CommandLine.arguments.contains("--diagnose-field-lines-once")
    static func shouldProbeDocument(role: String, selection: NSRange?, value: String?) -> Bool {
        // Custom editors may expose their text area outside an AXWebArea.
        // Probe the exact editable field, never app identity or ancestors.
        guard role == "AXTextArea",
              EditorSnapshot.isBlankParagraphCaret(selection), let value else { return false }
        // A one-LF empty paragraph has two valid caret boundaries. Eligibility
        // only permits an independent read; it is never proof of emptiness.
        return value.utf16.count > 1 && value.utf16.count <= 1_048_576
    }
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
            let probe = Self.shouldProbeDocument(role:role, selection:selection, value:value)
            documentRangeEvidence = [:]
            var result = EditorSnapshot.resolve(value:value,selection:selection,characters:characters,placeholder:placeholder,multilineEditor:role == "AXTextArea",documentText:probe ? editorDocumentText(value:value,characters:characters) : nil,readRange:parameterizedText)
            result.evidence["documentRangeAttempted"] = probe ? 1 : 0
            result.evidence["genericDocumentProbeEligible"] = probe ? 1 : 0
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
        // A shared 100 ms budget includes every optional request. Never query
        // an ancestor: its document bounds could contain the entire chat.
        let deadline = ProcessInfo.processInfo.systemUptime + 0.1
        defer { AXUIElementSetMessagingTimeout(element,0.1) }
        func prepareQuery() -> Bool {
            let remaining = deadline-ProcessInfo.processInfo.systemUptime
            guard remaining > 0.001 else { documentRangeEvidence["documentProbeBudgetExpired"] = 1; return false }
            AXUIElementSetMessagingTimeout(element,Float(min(0.025,remaining))); return true
        }
        func query(_ name:String,_ parameter:CFTypeRef) -> CFTypeRef? {
            guard prepareQuery() else { return nil }
            var result:CFTypeRef?
            guard AXUIElementCopyParameterizedAttributeValue(element,name as CFString,parameter,&result) == .success else { return nil }
            return result
        }
        if Self.fieldLinesDiagnosticPending {
            Self.fieldLinesDiagnosticPending = false
            documentRangeEvidence["fieldLinesDiagnostic"] = 1
            func diagnosticQuery(_ name:String,_ parameter:CFTypeRef,_ key:String) -> CFTypeRef? {
                guard prepareQuery() else { documentRangeEvidence[key+"Status"] = -1; return nil }
                var result:CFTypeRef?
                let status = AXUIElementCopyParameterizedAttributeValue(element,name as CFString,parameter,&result)
                documentRangeEvidence[key+"Status"] = Int(status.rawValue)
                return status == .success ? result : nil
            }
            func diagnosticRange(_ name:String,_ index:Int,_ key:String) {
                guard let raw = diagnosticQuery(name,NSNumber(value:index),key), CFGetTypeID(raw) == AXValueGetTypeID() else { return }
                var range = CFRange()
                guard AXValueGetValue(unsafeBitCast(raw,to:AXValue.self),.cfRange,&range),
                      range.location >= 0, range.location <= 1_048_576,
                      range.length >= 0, range.length <= 1_048_576-range.location else { return }
                documentRangeEvidence[key+"Location"] = range.location
                documentRangeEvidence[key+"Length"] = range.length
            }
            // A complete requested regular range may disagree with marker
            // text. Record that disagreement without normalizing either one.
            if let count = characters, count >= 0, count <= 1_048_576 {
                var full = CFRange(location:0,length:count)
                if let parameter = AXValueCreate(.cfRange,&full),
                   let text = diagnosticQuery(kAXStringForRangeParameterizedAttribute,parameter,"fieldFullRange") as? String {
                    documentRangeEvidence["fieldFullRangeUTF16"] = text.utf16.count
                    documentRangeEvidence["fieldFullRangeMatchesValue"] = text == value ? 1 : 0
                }
                diagnosticRange(kAXRangeForLineParameterizedAttribute,0,"fieldLine0")
                diagnosticRange(kAXRangeForLineParameterizedAttribute,1,"fieldLine1")
                diagnosticRange(kAXRangeForIndexParameterizedAttribute,0,"fieldIndex0")
                if count > 0 { diagnosticRange(kAXRangeForIndexParameterizedAttribute,count-1,"fieldLastIndex") }
            }
        }
        func integer(_ raw:CFTypeRef?) -> Int? {
            guard let raw, CFGetTypeID(raw) == CFNumberGetTypeID(), let n = raw as? NSNumber,
                  n.doubleValue.isFinite, n.doubleValue >= 0, n.doubleValue <= 1_048_576,
                  n.doubleValue.rounded() == n.doubleValue else { return nil }
            return n.intValue
        }
        func readDocument(_ range:CFTypeRef?) -> EditorSnapshot.DocumentText? {
            guard let range, CFGetTypeID(range) == AXTextMarkerRangeGetTypeID(),
                  let length = integer(query("AXLengthForTextMarkerRange",range)),
                  let text = query("AXStringForTextMarkerRange",range) as? String else { return nil }
            return .init(text:text,length:length)
        }
        let markerRange = query("AXTextMarkerRangeForUIElement",element)
        documentRangeEvidence["documentMarkerAvailable"] = markerRange == nil ? 0 : 1
        // Unsupported marker APIs remain unknown. A regular range supplies
        // length/equality diagnostics only; a clipped range cannot prove blank.
        if markerRange == nil, let count = characters, count >= 0, count <= 1_048_576, prepareQuery() {
            let full = parameterizedText(NSRange(location:0,length:count))
            documentRangeEvidence["regularFullRangeUTF16"] = full?.utf16.count ?? -1
            documentRangeEvidence["regularFullRangeMatchesValue"] = full == nil ? -1 : full == value ? 1 : 0
        }
        let document = readDocument(markerRange)
        if let document, document.length == document.text.utf16.count,
           document.text.isEmpty || document.text == "\n" { return document }
        // Never strip a noneditable prefix from class names or subtree shape:
        // readonly chips can expose exactly the same AX representation. Only
        // independently owned empty editing boundaries can supersede AXValue.
        documentRangeEvidence["documentBoundaryAttempted"] = 1
        guard prepareQuery() else { return document }
        var rawBounds:CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element,["AXStartTextMarker","AXEndTextMarker"] as CFArray,[],&rawBounds)
        documentRangeEvidence["documentBoundaryStatus"] = Int(status.rawValue)
        guard status == .success, let bounds = rawBounds as? [Any], bounds.count == 2 else { return document }
        let start = bounds[0] as CFTypeRef, end = bounds[1] as CFTypeRef
        guard CFGetTypeID(start) == AXTextMarkerGetTypeID(), CFGetTypeID(end) == AXTextMarkerGetTypeID() else {
            documentRangeEvidence["documentBoundaryMarkersAvailable"] = 0; return document
        }
        documentRangeEvidence["documentBoundaryMarkersAvailable"] = 1
        func owned(_ marker:CFTypeRef,_ key:String) -> Bool? {
            guard let owner = query("AXUIElementForTextMarker",marker), CFGetTypeID(owner) == AXUIElementGetTypeID() else { documentRangeEvidence[key] = -1; return nil }
            let same = CFEqual(owner,element); documentRangeEvidence[key] = same ? 1 : 0; return same
        }
        let startOwner = owned(start,"documentBoundaryStartOwner"), endOwner = owned(end,"documentBoundaryEndOwner")
        // Check ownership before reading any boundary text. Cross-document
        // markers are neither queried through a parent nor accepted as empty.
        guard startOwner == true, endOwner == true else { return document }
        let startIndex = integer(query("AXIndexForTextMarker",start)), endIndex = integer(query("AXIndexForTextMarker",end))
        documentRangeEvidence["documentBoundaryStart"] = startIndex ?? -1
        documentRangeEvidence["documentBoundaryEnd"] = endIndex ?? -1
        guard startIndex == 0, let endIndex, endIndex <= 1 else { return document }
        let boundary = readDocument(query("AXTextMarkerRangeForUnorderedTextMarkers",[start,end] as CFArray))
        documentRangeEvidence["documentBoundaryUTF16"] = boundary?.length ?? -1
        let proven = EditorSnapshot.DocumentText.ownedEmpty(text:boundary?.text,length:boundary?.length,start:startIndex,end:endIndex,startOwner:startOwner,endOwner:endOwner)
        documentRangeEvidence["documentBoundaryProven"] = proven == nil ? 0 : 1
        return proven ?? document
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
    func dispatchRoute() -> DictationRoute {
        guard AXIsProcessTrusted(), !Self.isProtected(element), userInputUnchanged,
              Self.attribute(element,kAXEnabledAttribute) as? Bool != false,
              Self.attribute(element,kAXFocusedAttribute) as? Bool != false,
              let currentRole = Self.attribute(element,kAXRoleAttribute) as? String, currentRole == role,
              Self.range(element) == selectionAtCapture, selectionAtCapture?.location != NSNotFound,
              (selectionAtCapture?.length ?? 0) == 0 else { return .copyOnly }
        if subrole == "AXLandmarkMain" || subrole == "AXLandmarkNavigation" { return .copyOnly }
        let editable = Self.attribute(element,"AXIsEditable") as? Bool
        let caret = selectionAtCapture != nil
        let standard = TextDelivery.allowsDirectInput(role:role,subrole:subrole) || role == "AXSearchField"
        let setter = editable == nil && (settable(kAXSelectedTextAttribute) ||
            (standard && settable(kAXValueAttribute)))
        if !standard, caret, editable == nil, !setter, canvasCaret == nil {
            canvasCaret = NativeCanvasCaret.capture(self)
        }
        let canvas = canvasCaret?.allows(self,clipboardPrepared:pasteboard != nil) == true
        return TextDelivery.dictationRoute(role:role,subrole:subrole,editable:editable,
                                            textSetter:setter,caret:caret,canvas:canvas)
    }
    func acceptsClipboardFallback() -> Bool {
        guard isDictation, capturedWindow != nil, selectionAtCapture?.length == 0,
              ["AXTextField","AXTextArea","AXSearchField"].contains(role),
              Self.attribute(element,kAXFocusedAttribute) as? Bool == true,
              Self.attribute(element,kAXEnabledAttribute) as? Bool == true,
              canReplaceAX, dispatchRoute() == .paste, isCurrent(),
              userInputUnchanged, !Task.isCancelled, !IsSecureEventInputEnabled() else { return false }
        return CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand,.maskControl,.maskAlternate,.maskShift]).isEmpty
    }
    func beginDispatch(_ text: String, expecting route: DictationRoute) -> PasteAttempt {
        guard route != .copyOnly, dispatchRoute() == route, CGPreflightPostEventAccess() else { return .notPosted("dispatch_unavailable") }
        if let reason = pasteFocusFailure() { return .notPosted(reason) }
        guard let source = CGEventSource(stateID:.combinedSessionState),
              let down = CGEvent(keyboardEventSource:source,virtualKey:9,keyDown:true),
              let up = CGEvent(keyboardEventSource:source,virtualKey:9,keyDown:false) else { return .notPosted("event_creation_failed") }
        do { pasteboard = try TemporaryPasteboard(text:text) }
        catch let error as TemporaryPasteboard.PreparationFailure { return .notPosted(error.code) }
        catch { return .notPosted("clipboard_unavailable") }
        func abandon(_ reason:String) -> PasteAttempt {
            pasteboard?.restore(); pasteboard = nil; return .notPosted(reason)
        }
        if Task.isCancelled { return abandon("cancelled_before_paste") }
        guard dispatchRoute() == route else { return abandon("dispatch_unavailable") }
        if let reason = pasteFocusFailure() { return abandon(reason) }
        let held = CGEventSource.flagsState(.combinedSessionState).intersection([.maskCommand,.maskControl,.maskAlternate,.maskShift])
        guard held.isEmpty else { return abandon("modifier_held") }
        // AX calls may have blocked long enough for new user input or a new copy.
        guard pasteboard?.ownsContents == true, userInputUnchanged, !Task.isCancelled,
              !IsSecureEventInputEnabled() else { return abandon("dispatch_interrupted") }
        down.flags = .maskCommand; up.flags = .maskCommand
        pasteEventPosted = true
        down.postToPid(pid); up.postToPid(pid)
        if let deliveryStarted { timings["eventPostedAfterMs"] = Date().timeIntervalSince(deliveryStarted)*1000 }
        return .posted
    }
    func dispatch(_ text:String) async throws -> TextDeliveryResult {
        timings = [:]; deliveryStarted = Date(); focusStatus = "not_checked"
        defer { pasteEventPosted = false; canvasCaret = nil }
        var result = try await TextDelivery.dispatch(text,to:self)
        if let deliveryStarted { timings["totalMs"] = Date().timeIntervalSince(deliveryStarted)*1000 }
        result.focusStatus = focusStatus; result.timings = timings
        return result
    }
    func beginPaste(_ text: String, before: EditorSnapshot) -> PasteAttempt {
        guard canPaste else { return .notPosted("not_editable_at_paste") }
        guard CGPreflightPostEventAccess() else { return .notPosted("event_permission_unavailable") }
        if let reason = pasteFocusFailure() { return .notPosted(reason) }
        if canTypeDirect, Self.directInputDiagnosticPending {
            Self.directInputDiagnosticPending = false; timings["directInputDiagnostic"] = 1
            return .notPosted("diagnostic_direct_input")
        }
        guard let source = CGEventSource(stateID:.combinedSessionState),
              let down = CGEvent(keyboardEventSource:source,virtualKey:9,keyDown:true),
              let up = CGEvent(keyboardEventSource:source,virtualKey:9,keyDown:false) else { return .notPosted("event_creation_failed") }
        guard snapshot() == before else { return .notPosted("editor_changed_before_paste") }
        if caretOnly, !hasSameEmptyRange || Self.isProtected(element) || !isCurrent() {
            return .notPosted("caret_changed_before_paste")
        }
        let clipboardStarted = Date()
        defer { if timings["clipboardPreparationMs"] == nil { addTiming("clipboardPreparationMs",since:clipboardStarted) } }
        timings["clipboardAccessBehavior"] = Double(NSPasteboard.general.accessBehavior.rawValue)
        do { pasteboard = try TemporaryPasteboard(text:text); addTiming("clipboardPreparationMs",since:clipboardStarted) }
        catch let error as TemporaryPasteboard.PreparationFailure { return .notPosted(error.code) }
        catch { return .notPosted("clipboard_unavailable") }
        guard snapshot() == before else { pasteboard?.restore(); pasteboard = nil; return .notPosted("editor_changed_during_preparation") }
        if let reason = pasteFocusFailure() { pasteboard?.restore(); pasteboard = nil; return .notPosted(reason) }
        if let canvasCaret, !canvasCaret.allows(self,clipboardPrepared:true) {
            pasteboard?.restore(); pasteboard = nil; return .notPosted("canvas_caret_changed")
        }
        if caretOnly {
            guard hasSameEmptyRange, !Self.isProtected(element), isCurrent() else {
                pasteboard?.restore(); pasteboard = nil; return .notPosted("caret_changed_before_paste")
            }
        }
        down.flags = .maskCommand; up.flags = .maskCommand
        guard pasteboard?.ownsContents == true, !Task.isCancelled, !IsSecureEventInputEnabled() else {
            pasteboard?.restore(); pasteboard = nil; return .notPosted("paste_interrupted")
        }
        // Product input path, invoked only by the user's dictation action. No
        // Return/Enter, app activation or focus change is generated here.
        pasteEventPosted = true
        down.postToPid(pid); up.postToPid(pid)
        if let deliveryStarted { timings["eventPostedAfterMs"] = Date().timeIntervalSince(deliveryStarted)*1000 }
        return .posted
    }
    func beginDirectInput(_ text:String, before:EditorSnapshot) -> DirectInputAttempt {
        guard canTypeDirect, CGPreflightPostEventAccess(),
              let chunks = DirectInputPlan.chunks(text), let source = CGEventSource(stateID:.combinedSessionState) else { return .notPosted("direct_input_unavailable") }
        // Construct every event before the first edit. The virtual key is not
        // Return/Enter; text is a bounded Unicode payload, never a shortcut.
        guard let events = DirectInputPlan.events(chunks,source:source) else { return .notPosted("direct_event_creation_failed") }
        var posted = 0
        for (down,up) in events {
            let held = CGEventSource.flagsState(.combinedSessionState).intersection([.maskCommand,.maskControl,.maskAlternate,.maskShift])
            guard held.isEmpty, isCurrent(), posted > 0 || snapshot() == before else {
                return posted == 0 ? .notPosted("direct_focus_or_modifier_changed") : .partiallyPosted("direct_input_interrupted")
            }
            down.postToPid(pid); up.postToPid(pid); posted += 1
        }
        timings["directInputChunks"] = Double(posted)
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
    var metadata: [String:String] { ["bundleIdentifier":bundleIdentifier ?? "unknown","role":role,"subrole":subrole,"webEditor":webEditor ? "true":"false","postingAllowed":CGPreflightPostEventAccess() ? "true":"false","providerVersion":providerVersion ?? "unknown","providerBuild":providerBuild ?? "unknown"] }
    func deliver(_ text: String, replacingSelection: Bool, requireCapturedSelection: Bool = false) async throws -> TextDeliveryResult {
        timings = [:]; deliveryStarted = Date(); focusStatus = "not_checked"
        caretOnly = requireCapturedSelection
        defer { canvasCaret = nil; caretOnly = false; pasteEventPosted = false }
        if caretOnly {
            // A click or Tab may reach the application before its AX focus update.
            // Let that pending update settle, then check the original target.
            let idle = min(CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:.leftMouseDown),
                           CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:.keyDown))
            if idle >= 0, idle < 0.25 {
                try await Task.sleep(nanoseconds:UInt64((0.25-idle)*1_000_000_000))
            }
            canvasCaret = NativeCanvasCaret.capture(self)
        }
        var result = try await TextDelivery.deliver(text,replacingSelection:replacingSelection,requireCapturedSelection:requireCapturedSelection,to:self)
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
    // Return true only when the app accepted cancellation for an active
    // recording. The existing listen-only tap never swallows another app's Esc.
    var onPlainReturn:(()->Void)?
    var onContextLost:(()->Void)?
    var onRecordingEscape: (() -> Bool)?
    var bindings: [String: [String]] = [:] {
        didSet { watchesModifiers = bindings.values.joined().contains(where: ModifierTap.names.contains) }
    }
    private var watchesModifiers = false
    private var single = ModifierTap()
    private var contextObservers: [NSObjectProtocol] = []
    private var fnInput = FnInputRouter()
    private let hardwareFn = HardwareFnMonitor()
    private var held = Set<Int64>()
    static let codes: [Int64: String] = [0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",25:"9",26:"7",28:"8",29:"0",31:"O",32:"U",34:"I",35:"P",37:"L",38:"J",40:"K",45:"N",46:"M",49:"Space",36:"Return",53:"Escape"]
    func start() -> Bool {
        stop(); guard CGPreflightListenEventAccess() else { return false }
        fnInput.reset(discardingThrough: DispatchTime.now().uptimeNanoseconds, rightShiftDown: CGEventSource.keyState(.combinedSessionState, key: 60))
        let types: [CGEventType] = [.flagsChanged,.keyDown,.keyUp,.leftMouseDown,.rightMouseDown,
            .otherMouseDown,.leftMouseUp,.rightMouseUp,.otherMouseUp,.scrollWheel]
        // AppKit system/media and trackpad events are cancellation signals only.
        let interruptions: [NSEvent.EventType] = [.systemDefined,.gesture,.magnify,.rotate,.swipe,.pressure]
        let interruptMask = interruptions.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let mask = types.reduce(interruptMask) { $0 | (CGEventMask(1) << $1.rawValue) }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: CGEventMask(mask), callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let monitor = Unmanaged<ShortcutMonitor>.fromOpaque(info).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput { monitor.resetPressedKeys(); if let tap = monitor.tap { CGEvent.tapEnable(tap: tap, enable: true) }; return Unmanaged.passUnretained(event) }
            monitor.handle(type: type, event: event); return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { return false }
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let source { CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes) }
        CGEvent.tapEnable(tap: tap, enable: true)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.willSleepNotification,
                     NSWorkspace.didWakeNotification, NSWorkspace.sessionDidResignActiveNotification] {
            contextObservers.append(center.addObserver(forName:name, object:nil, queue:.main) { [weak self] _ in
                self?.onContextLost?()
                self?.single.reset(through: DispatchTime.now().uptimeNanoseconds)
            })
        }
        hardwareFn.onChange = { [weak self] down, timestamp in
            guard let self else { return }
            self.handleHardwareFn(down: down, flags: CGEventSource.flagsState(.combinedSessionState), timestamp: timestamp)
        }
        hardwareFn.onCancel = { [weak self] in self?.resetPressedKeys() }
        if usesHardwareFn || watchesModifiers { _ = hardwareFn.start() }
        return listenersReady
    }
    func resetPressedKeys() { single.reset(through: DispatchTime.now().uptimeNanoseconds); fnInput.reset(discardingThrough: DispatchTime.now().uptimeNanoseconds, rightShiftDown: CGEventSource.keyState(.combinedSessionState, key: 60)); held.removeAll() }
    private var usesHardwareFn: Bool { bindings.values.joined().contains { $0.hasPrefix("Fn") } }
    private var tapReady: Bool {
        guard let tap, let source, CFRunLoopSourceIsValid(source) else { return false }
        return CFMachPortIsValid(tap) && CGEvent.tapIsEnabled(tap: tap)
    }
    // The event tap handles ordinary combinations and native Fn events. The
    // separate HID stream supplements keyboards that do not emit native Fn.
    struct Readiness: Equatable {
        let eventTap: Bool
        let fnFallback: Bool
        let readyForUpgrade: Bool
        var fullyReady: Bool { eventTap && !fnFallback }

        init(bindings: Bindings, eventTap: Bool, hardwareFn: Bool) {
            self.eventTap = eventTap
            let usesFn = bindings.values.joined().contains { $0.hasPrefix("Fn") }
            fnFallback = eventTap && usesFn && !hardwareFn
            // Keep the hardware check when dictation depends entirely on Fn.
            let dictation = bindings["dictation"] ?? []
            let needsFn = !dictation.isEmpty && dictation.allSatisfy { $0.hasPrefix("Fn") }
            readyForUpgrade = eventTap && (!needsFn || hardwareFn)
        }
    }
    var readiness: Readiness {
        Readiness(bindings: bindings, eventTap: tapReady && CGPreflightListenEventAccess(),
                  hardwareFn: hardwareFn.isRunning)
    }
    var listenersReady: Bool { readiness.fullyReady }

    @discardableResult func recoverListening() -> Bool {
        guard CGPreflightListenEventAccess() else { return false }
        if !tapReady { return start() }
        if (usesHardwareFn || watchesModifiers) && !hardwareFn.isRunning { _ = hardwareFn.start() }
        if !usesHardwareFn && !watchesModifiers && hardwareFn.isRunning { hardwareFn.stop() }
        return listenersReady
    }
    func stop() {
        for token in contextObservers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        contextObservers.removeAll()
        hardwareFn.stop()
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil; source = nil
        resetPressedKeys()
    }
    func handleHardwareFn(down: Bool, flags: CGEventFlags, timestamp: UInt64) {
        single.cancel()
        if case .shortcut(let combination) = fnInput.hardware(down: down, flags: flags, timestamp: timestamp),
           let match = bindings.first(where: { $0.value.contains(combination) }) { onTrigger?(match.key) }
    }
    func handle(type: CGEventType, event: CGEvent) {
        guard type == .flagsChanged || type == .keyDown || type == .keyUp else {
            single.cancel()
            return
        }
        let flags = event.flags
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        var tapName: String?
        if watchesModifiers {
            let mouse = type == .flagsChanged && (CGEventSource.buttonState(.combinedSessionState, button:.left) ||
                CGEventSource.buttonState(.combinedSessionState, button:.right) ||
                CGEventSource.buttonState(.combinedSessionState, button:.center))
            tapName = single.consume(type, code:code, flags:flags, time:event.timestamp,
                                     pointerDown:mouse || fnInput.hardwareHeld)
        }
        // Key-up flags may already be empty if modifiers were released first.
        if type == .keyUp { held.remove(code) }
        switch fnInput.native(type: type, code: code, flags: flags, timestamp: event.timestamp) {
        case .shortcut(let combination):
            if let match = bindings.first(where: { $0.value.contains(combination) }) { onTrigger?(match.key) }
            return
        case .consumed: return
        case .passThrough: break
        }
        if let tapName, let match = bindings.first(where: { $0.value.contains(tapName) }) {
            onTrigger?(match.key)
            return
        }
        guard type == .keyDown else { return }
        if code == 36, flags.intersection([.maskCommand,.maskControl,.maskAlternate,.maskShift,.maskSecondaryFn]).isEmpty,
           event.getIntegerValueField(.keyboardEventAutorepeat)==0 {
            onPlainReturn?() // Never consume Return, read text or call AX inside the event tap.
        }
        if code == 53, flags.intersection([.maskCommand,.maskControl,.maskAlternate,.maskShift,.maskSecondaryFn]).isEmpty {
            guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0, !held.contains(code) else { return }
            if onRecordingEscape?() == true { held.insert(code); return }
        }
        guard let key = Self.codes[code] else { return }
        var parts: [String] = []; if flags.contains(.maskCommand) { parts.append("Cmd") }; if flags.contains(.maskControl) { parts.append("Ctrl") }; if flags.contains(.maskAlternate) { parts.append("Alt") }; if flags.contains(.maskShift) { parts.append("Shift") }; parts.append(key)
        let combination = parts.joined(separator: " + ")
        guard event.getIntegerValueField(.keyboardEventAutorepeat) == 0, !held.contains(code) else { return }
        if let match = bindings.first(where: { $0.value.contains(combination) }) { held.insert(code); onTrigger?(match.key) }
    }
    static func canonical(_ value: String) -> String {
        let parts = value.components(separatedBy: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        let special = parts.joined(separator: " + ")
        if let single = ModifierTap.canonical(special) { return single }
        if special.lowercased() == "fn" { return "Fn" }
        if special.lowercased() == "fn + left shift" { return "Fn + Left Shift" }
        if special.lowercased() == "fn + space" { return "Fn + Space" }
        let mods = ["Cmd", "Ctrl", "Alt", "Shift"].filter { item in parts.dropLast().contains { $0.caseInsensitiveCompare(item) == .orderedSame } }
        let key = Self.codes.values.first { $0.caseInsensitiveCompare(parts.last ?? "") == .orderedSame } ?? (parts.last ?? "")
        guard mods.count == parts.count - 1 else { return value }
        return (mods + [key]).joined(separator: " + ")
    }
    typealias Bindings = [String: [String]]

    // Synchronous on the main run loop. The tap reads bindings directly.
    // Keep it for recording Escape even when all four lists are empty.
    static func acceptsRebind(from saved: Bindings, to next: Bindings, status: Readiness) -> Bool {
        if status.fullyReady { return true }
        guard status.eventTap else { return false }
        // An existing Fn fallback must not block ordinary edits or rollback.
        // Keep the stricter check when adding a new Fn binding.
        return next.allSatisfy { mode, keys in
            keys.allSatisfy { !$0.hasPrefix("Fn") || saved[mode]?.contains($0) == true }
        }
    }

    func rebind(_ next: Bindings, saved: Bindings) -> Bool {
        resetPressedKeys()
        bindings = next
        recoverListening()
        return Self.acceptsRebind(from: saved, to: next, status: readiness)
    }

    static func commit(from old: Bindings, to next: Bindings, activate: (Bindings) -> Bool,
                       persist: () throws -> Void) throws {
        guard old != next else { return try persist() }
        do {
            guard activate(next) else { throw ZiError("新快捷键的监听尚未就绪，请稍后重试。") }
            try persist()
        } catch {
            guard activate(old) else { throw ZiError("已保留原设置，快捷键监听暂不可用。请检查输入监控权限。") }
            throw error
        }
    }

    static func validate(_ bindings: Bindings, previous: Bindings = [:]) throws {
        let names = ["dictation":"语音输入", "translation":"翻译", "ask":"随便问", "command":"选中文字后改写"]
        guard Set(bindings.keys) == Set(names.keys) else { throw ZiError("快捷键设置不完整，请重新打开设置。") }
        var used = [String:String]()
        for mode in names.keys.sorted() {
            let values = bindings[mode] ?? []
            for original in values {
                let value = canonical(original)
                let special = ["Fn", "Fn + Left Shift", "Fn + Space"].contains(value)
                let parts = value.components(separatedBy: " + ")
                let regular = parts.count >= 2 && Set(parts.dropLast()).count == parts.count - 1 && parts.dropLast().allSatisfy { ["Cmd", "Ctrl", "Alt", "Shift"].contains($0) } && parts.dropLast().contains(where: { $0 != "Shift" }) && Self.codes.values.contains(parts.last ?? "")
                guard special || regular || ModifierTap.names.contains(value) else { throw ZiError("不支持组合 \(value)。支持左右 Cmd、Option、Ctrl、Shift 单键、Fn 系列或 Cmd/Ctrl/Alt 组合键。") }
                if let first = used[value] {
                    let owner = [first, mode].first { previous[$0]?.map(canonical).contains(value) == true } ?? first
                    throw ZiError("快捷键重复，\(value) 已由「\(names[owner] ?? owner)」使用。请先删除原绑定。")
                }
                used[value] = mode
            }
        }
    }
}
