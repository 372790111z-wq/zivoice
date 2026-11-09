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
    let codexEmptyParagraphContract: Bool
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
        codexEmptyParagraphContract = Self.supportsCodexEmptyParagraph(bundleIdentifier:bundleIdentifier,version:providerVersion,build:providerBuild)
    }
    static func supportsCodexEmptyParagraph(bundleIdentifier:String?,version:String?,build:String?) -> Bool {
        // Each exact pair was audited against the installed, integrity-checked
        // editor asset: the decoration is emitted only for one empty text block.
        // This enables structural proof, never infers emptiness from a version.
        guard bundleIdentifier == "com.openai.codex",let version,let build else { return false }
        return ["26.1027.61615/24141","26.1103.41825/25679"].contains(version+"/"+build)
    }
    static func supportsCodexComposerPlaceholder(bundleIdentifier:String?,version:String?,build:String?) -> Bool {
        // Audited main-composer plugin, distinct from the generic markdown editor.
        bundleIdentifier == "com.openai.codex" && version == "26.1103.41825" && build == "25679"
    }
    static func emptyParagraphMarker(classes:[String]?,allowComposer:Bool = false) -> String? {
        guard let classes else {return nil}
        let legacy=classes.contains("prosemirror-placeholder")
        let composer=classes.contains("placeholder")
        guard !(legacy && composer) else {return nil}
        if legacy {return "prosemirror-placeholder"}
        return allowComposer && composer ? "placeholder" : nil
    }
    // Diagnostic codes are stable and contain no field text. Missing API
    // results remain distinct from a supported attribute with another value.
    static func emptyParagraphStructureFailure(classes:[String]?,childCount:Int?,paragraphClasses:[String]?,fieldNames:[String]?,allowComposer:Bool = false) -> Int {
        guard let classes else {return 1}
        guard classes.contains("ProseMirror") else {return 2}
        guard let childCount else {return 3}
        guard childCount == 1 else {return 4}
        guard let paragraphClasses else {return 5}
        guard emptyParagraphMarker(classes:paragraphClasses,allowComposer:allowComposer) != nil else {return 6}
        guard let fieldNames else {return 7}
        guard fieldNames.contains("AXEditableAncestor") else {return 8}
        guard fieldNames.contains("AXHighestEditableAncestor") else {return 9}
        return 0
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
        let metadata=app.bundleURL.flatMap { Bundle(url:$0) }?.infoDictionary
        return FocusTarget(pid:app.processIdentifier,application:app.localizedName ?? "目标应用",bundleIdentifier:app.bundleIdentifier,element:element,selectedText:selected,selection:range(element),role:role,subrole:subrole,webEditor:isWebEditor(element),providerVersion:metadata?["CFBundleShortVersionString"] as? String,providerBuild:metadata?["CFBundleVersion"] as? String)
    }
    func isCurrent() -> Bool { if case .same = focusState() { return true }; return false }
    func dictionaryFieldValue() -> String? {
        func sameField() -> Bool {
            guard AXIsProcessTrusted(),NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
            let app=AXUIElementCreateApplication(pid);AXUIElementSetMessagingTimeout(app,0.025)
            guard let focused=Self.attribute(app,kAXFocusedUIElementAttribute),CFGetTypeID(focused) == AXUIElementGetTypeID() else { return false }
            return CFEqual(focused,element) && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
        guard TextDelivery.allowsEditing(role:role,subrole:subrole),sameField() else { return nil }
        AXUIElementSetMessagingTimeout(element,0.025)
        defer { AXUIElementSetMessagingTimeout(element,0.25) }
        guard let value=Self.attribute(element,kAXValueAttribute) as? String, value.utf16.count <= 12000,
              sameField() else { return nil }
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
    var canTypeDirect: Bool { bundleIdentifier == "com.openai.codex" && role == "AXTextArea" && TextDelivery.allowsEditing(role:role,subrole:subrole) }
    // CLI-only, consumed by one physical user-triggered eligible input.
    private static var directInputDiagnosticPending = CommandLine.arguments.contains("--diagnose-direct-input-once")
    // Opt-in, one eligible original-field snapshot only. Counts and AX status
    // codes are diagnostics, never evidence that an editing document is empty.
    private static var fieldLinesDiagnosticPending = CommandLine.arguments.contains("--diagnose-field-lines-once")
    static func shouldProbeDocument(role: String, webEditor: Bool, bundleIdentifier: String?, selection: NSRange?, value: String?) -> Bool {
        // Codex can expose its editable area outside an AXWebArea. Apply the
        // same independent proof to that exact field, never to its ancestors.
        guard role == "AXTextArea", webEditor || bundleIdentifier == "com.openai.codex",
              selection == NSRange(location: 0, length: 0), let value else { return false }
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
            let probe = Self.shouldProbeDocument(role:role, webEditor:webEditor, bundleIdentifier:bundleIdentifier, selection:selection, value:value)
            documentRangeEvidence = [:]
            var result = EditorSnapshot.resolve(value:value,selection:selection,characters:characters,placeholder:placeholder,multilineEditor:role == "AXTextArea",documentText:probe ? editorDocumentText(value:value,characters:characters) : nil,readRange:parameterizedText)
            result.evidence["documentRangeAttempted"] = probe ? 1 : 0
            result.evidence["codexEmptyParagraphContractSupported"] = codexEmptyParagraphContract ? 1 : 0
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
        // AXStartTextMarker/AXEndTextMarker may describe the entire web page.
        // Use the audited editor's explicit empty-paragraph contract and the
        // complete original-field range, with one noneditable display leaf.
        // A real draft, readonly chip before the caret, missing provider APIs,
        // cross-field marker or nonempty suffix is never normalized away.
        if codexEmptyParagraphContract, let markerRange, let document, document.text == value, document.length == characters {
            documentRangeEvidence["displayPrefixProbeStep"]=1
            func boundedAttribute(_ node:AXUIElement,_ name:String,evidenceKey:String? = nil) -> CFTypeRef? {
                guard prepareQuery() else { if let evidenceKey { documentRangeEvidence[evidenceKey+"Status"] = -1 }; return nil }
                let remaining = deadline-ProcessInfo.processInfo.systemUptime
                AXUIElementSetMessagingTimeout(node,Float(max(0.001,min(0.015,remaining))))
                defer { if !CFEqual(node,element) { AXUIElementSetMessagingTimeout(node,0.25) } }
                var raw:CFTypeRef?
                let status=AXUIElementCopyAttributeValue(node,name as CFString,&raw)
                if let evidenceKey { documentRangeEvidence[evidenceKey+"Status"]=Int(status.rawValue) }
                return status == .success ? raw : nil
            }
            func names(_ node:AXUIElement,evidenceKey:String? = nil) -> [String]? {
                guard prepareQuery() else { if let evidenceKey { documentRangeEvidence[evidenceKey+"Status"] = -1 }; return nil }
                let remaining=deadline-ProcessInfo.processInfo.systemUptime
                AXUIElementSetMessagingTimeout(node,Float(max(0.001,min(0.015,remaining))))
                defer {if !CFEqual(node,element) {AXUIElementSetMessagingTimeout(node,0.25)}}
                var raw:CFArray?
                let status=AXUIElementCopyAttributeNames(node,&raw)
                if let evidenceKey { documentRangeEvidence[evidenceKey+"Status"]=Int(status.rawValue) }
                return status == .success ? raw as? [String] : nil
            }
            var containedNodes=[element]
            func contained(_ node:AXUIElement) -> Bool {
                var current = node
                var chain:[AXUIElement]=[]
                for _ in 0..<8 {
                    if containedNodes.contains(where:{CFEqual($0,current)}) {containedNodes+=chain;return true}
                    chain.append(current)
                    guard let raw=boundedAttribute(current,kAXParentAttribute),CFGetTypeID(raw)==AXUIElementGetTypeID() else { return false }
                    let parent=unsafeBitCast(raw,to:AXUIElement.self)
                    if CFEqual(parent,current) { return false };current=parent
                }
                return false
            }
            func ownedRange(_ range:CFTypeRef) -> Bool {
                guard CFGetTypeID(range)==AXTextMarkerRangeGetTypeID() else {return false}
                let typed=unsafeBitCast(range,to:AXTextMarkerRange.self)
                for marker in [AXTextMarkerRangeCopyStartMarker(typed),AXTextMarkerRangeCopyEndMarker(typed)] {
                    guard let raw=query("AXUIElementForTextMarker",marker),CFGetTypeID(raw)==AXUIElementGetTypeID(),contained(unsafeBitCast(raw,to:AXUIElement.self)) else {return false}
                }
                return true
            }
            func prefixDocument() -> EditorSnapshot.DocumentText? {
                let classes=boundedAttribute(element,"AXDOMClassList",evidenceKey:"displayFieldClasses") as? [String]
                let paragraphs=boundedAttribute(element,kAXChildrenAttribute,evidenceKey:"displayFieldChildren") as? [AXUIElement]
                let paragraphClasses=paragraphs?.count == 1 ? boundedAttribute(paragraphs![0],"AXDOMClassList",evidenceKey:"displayParagraphClasses") as? [String] : nil
                let fieldNames=names(element,evidenceKey:"displayFieldAttributeNames")
                let allowComposer=Self.supportsCodexComposerPlaceholder(bundleIdentifier:bundleIdentifier,version:providerVersion,build:providerBuild)
                let paragraphMarker=Self.emptyParagraphMarker(classes:paragraphClasses,allowComposer:allowComposer)
                documentRangeEvidence["displayComposerContractSupported"]=allowComposer ? 1 : 0
                documentRangeEvidence["displayParagraphIsComposerPlaceholder"]=paragraphClasses.map {$0.contains("placeholder") ? 1 : 0} ?? -1
                documentRangeEvidence["displayParagraphContractKind"]=paragraphMarker == "placeholder" ? 2 : paragraphMarker == "prosemirror-placeholder" ? 1 : 0
                documentRangeEvidence["displayFieldClassesParsed"]=classes == nil ? 0 : 1
                documentRangeEvidence["displayFieldIsProseMirror"]=classes.map {$0.contains("ProseMirror") ? 1 : 0} ?? -1
                documentRangeEvidence["displayFieldChildCount"]=paragraphs?.count ?? -1
                documentRangeEvidence["displayParagraphIsPlaceholder"]=paragraphClasses.map {$0.contains("prosemirror-placeholder") ? 1 : 0} ?? -1
                documentRangeEvidence["displayFieldHasEditableAncestor"]=fieldNames.map {$0.contains("AXEditableAncestor") ? 1 : 0} ?? -1
                documentRangeEvidence["displayFieldHasHighestEditableAncestor"]=fieldNames.map {$0.contains("AXHighestEditableAncestor") ? 1 : 0} ?? -1
                let failure=Self.emptyParagraphStructureFailure(classes:classes,childCount:paragraphs?.count,paragraphClasses:paragraphClasses,fieldNames:fieldNames,allowComposer:allowComposer)
                documentRangeEvidence["displayStructureFailure"]=failure
                guard failure == 0,let paragraphs,let paragraphMarker,!document.text.isEmpty else {return nil}
                documentRangeEvidence["displayPrefixProbeStep"]=2
                guard ownedRange(markerRange) else {return nil}
                documentRangeEvidence["displayPrefixProbeStep"]=3
                // In the audited editor the marker is a document-state
                // declaration: one empty text block, not arbitrary readonly
                // text. Account for its sole blank paragraph separately.
                let tail=EditorSnapshot.DocumentText(text:document.text.hasSuffix("\n") ? "\n" : "",length:document.text.hasSuffix("\n") ? 1 : 0)
                let prefix=EditorSnapshot.DocumentText(text:tail.length==1 ? String(document.text.dropLast()) : document.text,length:document.length-tail.length)
                guard prefix.length>0 else {return nil}
                documentRangeEvidence["codexEmptyParagraphContract"]=1
                documentRangeEvidence["displayPrefixUTF16"]=prefix.length
                var pending=[element],seen:[AXUIElement]=[],matched=false
                while !pending.isEmpty && seen.count<16 && !matched {
                    let node=pending.removeFirst()
                    if seen.contains(where:{CFEqual($0,node)}) {continue};seen.append(node)
                    guard contained(node) else {return nil}
                    if boundedAttribute(node,kAXRoleAttribute) as? String == "AXStaticText",
                       boundedAttribute(node,kAXValueAttribute) as? String == prefix.text,
                       let leafNames=names(node),!leafNames.contains("AXEditableAncestor"),!leafNames.contains("AXHighestEditableAncestor"),
                       let leafRange=query("AXTextMarkerRangeForUIElement",node),ownedRange(leafRange),let leaf=readDocument(leafRange),
                       leaf.text==prefix.text,leaf.length==prefix.length {
                        matched=true;break
                    }
                    if let children=boundedAttribute(node,kAXChildrenAttribute) as? [AXUIElement] {pending+=children}
                }
                guard matched else {return nil}
                documentRangeEvidence["displayPrefixProbeStep"]=4
                guard boundedAttribute(element,kAXValueAttribute) as? String == value,
                      Self.emptyParagraphMarker(classes:boundedAttribute(paragraphs[0],"AXDOMClassList") as? [String],allowComposer:allowComposer)==paragraphMarker,
                      let selectionRaw=boundedAttribute(element,kAXSelectedTextRangeAttribute),CFGetTypeID(selectionRaw)==AXValueGetTypeID() else {return nil}
                var selection=CFRange()
                guard AXValueGetValue(unsafeBitCast(selectionRaw,to:AXValue.self),.cfRange,&selection),selection.location==0,selection.length==0 else {return nil}
                documentRangeEvidence["displayPrefixProbeStep"]=5
                return EditorSnapshot.DocumentText.afterDisplayPrefix(full:document,prefix:prefix,tail:tail,selection:NSRange(location:0,length:0),owned:true,noneditableLeafMatches:matched,emptyContract:codexEmptyParagraphContract)
            }
            if let canonical=prefixDocument() {
                documentRangeEvidence["displayPrefixProven"]=1
                return canonical
            }
            documentRangeEvidence["displayPrefixProven"]=0
        }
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
        let clipboardStarted = Date()
        defer { if timings["clipboardPreparationMs"] == nil { addTiming("clipboardPreparationMs",since:clipboardStarted) } }
        timings["clipboardAccessBehavior"] = Double(NSPasteboard.general.accessBehavior.rawValue)
        do { pasteboard = try TemporaryPasteboard(text:text); addTiming("clipboardPreparationMs",since:clipboardStarted) }
        catch let error as TemporaryPasteboard.PreparationFailure { return .notPosted(error.code) }
        catch { return .notPosted("clipboard_unavailable") }
        guard snapshot() == before else { pasteboard?.restore(); pasteboard = nil; return .notPosted("editor_changed_during_preparation") }
        if let reason = pasteFocusFailure() { pasteboard?.restore(); pasteboard = nil; return .notPosted(reason) }
        down.flags = .maskCommand; up.flags = .maskCommand
        // Product input path, invoked only by the user's dictation action. No
        // Return/Enter, app activation or focus change is generated here.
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
    var bindings: [String: [String]] = [:]
    private var fnInput = FnInputRouter()
    private let hardwareFn = HardwareFnMonitor()
    private var held = Set<Int64>()
    static let codes: [Int64: String] = [0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",18:"1",19:"2",20:"3",21:"4",22:"6",23:"5",25:"9",26:"7",28:"8",29:"0",31:"O",32:"U",34:"I",35:"P",37:"L",38:"J",40:"K",45:"N",46:"M",49:"Space",36:"Return",53:"Escape"]
    func start() -> Bool {
        stop(); guard CGPreflightListenEventAccess() else { return false }
        fnInput.reset(discardingThrough: DispatchTime.now().uptimeNanoseconds, rightShiftDown: CGEventSource.keyState(.combinedSessionState, key: 60))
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
        CGEvent.tapEnable(tap: tap, enable: true)
        if bindings.values.flatMap({ $0 }).contains(where: { $0.hasPrefix("Fn") }) {
            hardwareFn.onChange = { [weak self] down, timestamp in
                guard let self else { return }
                self.handleHardwareFn(down: down, flags: CGEventSource.flagsState(.combinedSessionState), timestamp: timestamp)
            }
            hardwareFn.onCancel = { [weak self] in self?.resetPressedKeys() }
            hardwareFn.start()
        }
        return true
    }
    func resetPressedKeys() { fnInput.reset(discardingThrough: DispatchTime.now().uptimeNanoseconds, rightShiftDown: CGEventSource.keyState(.combinedSessionState, key: 60)); held.removeAll() }
    func stop() { hardwareFn.stop(); if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }; if let tap { CFMachPortInvalidate(tap) }; tap = nil; source = nil; resetPressedKeys() }
    func handleHardwareFn(down: Bool, flags: CGEventFlags, timestamp: UInt64) {
        if case .shortcut(let combination) = fnInput.hardware(down: down, flags: flags, timestamp: timestamp),
           let match = bindings.first(where: { $0.value.contains(combination) }) { onTrigger?(match.key) }
    }
    func handle(type: CGEventType, event: CGEvent) {
        let flags = event.flags
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        // Key-up flags may already be empty if modifiers were released first.
        if type == .keyUp { held.remove(code) }
        switch fnInput.native(type: type, code: code, flags: flags, timestamp: event.timestamp) {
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
