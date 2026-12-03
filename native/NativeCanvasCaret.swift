import AppKit

/// Some native text editors paint their own canvas and expose a caret range
/// without offering an AX text setter. Confirm the same unselected canvas and
/// its editing commands before allowing the normal one-shot keyboard paste.
@MainActor struct NativeCanvasCaret {
    let window: AXUIElement
    let title: String
    let cut: AXUIElement
    let copy: AXUIElement
    let paste: AXUIElement

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }
    static func capture(_ target: FocusTarget) -> Self? {
        guard ["AXGroup","AXSplitGroup","AXScrollArea","AXLayoutArea"].contains(target.role),
              target.subrole.isEmpty, !target.webEditor, target.selectedText.isEmpty,
              target.selectionAtCapture?.length == 0, target.isCurrent() else { return nil }
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let win = attribute(app,kAXFocusedWindowAttribute), CFGetTypeID(win) == AXUIElementGetTypeID(),
              let owner = attribute(target.element,kAXWindowAttribute), CFEqual(owner,win) else { return nil }
        let window = unsafeBitCast(win, to: AXUIElement.self)
        guard attribute(window,kAXSubroleAttribute) as? String == "AXStandardWindow",
              let title = attribute(window,kAXTitleAttribute) as? String,
              let parts = attribute(target.element,kAXChildrenAttribute) as? [AXUIElement],
              parts.allSatisfy({ attribute($0,kAXRoleAttribute) as? String == "AXScrollBar" }),
              !parts.isEmpty || attribute(target.element,kAXInsertionPointLineNumberAttribute) is NSNumber,
              let raw = attribute(app,kAXMenuBarAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        for item in children(unsafeBitCast(raw,to:AXUIElement.self)) {
            guard let menu = children(item).first else { continue }
            var commands: [String: AXUIElement] = [:]
            for entry in children(menu) {
                guard let key = (attribute(entry,kAXMenuItemCmdCharAttribute) as? String)?.lowercased(),
                      ["x","c","v"].contains(key), attribute(entry,kAXMenuItemCmdModifiersAttribute) as? Int == 0,
                      commands[key] == nil else { continue }
                commands[key] = entry
            }
            guard let cut = commands["x"], let copy = commands["c"], let paste = commands["v"] else { continue }
            let caret = Self(window:window,title:title,cut:cut,copy:copy,paste:paste)
            return caret.allows(target, clipboardPrepared:false) ? caret : nil
        }
        return nil
    }
    // Some editors leave Paste disabled after a temporary text clipboard is
    // published, even though their keyboard handler accepts it. Require an
    // independent visible character range from the same focused text canvas.
    private func pasteAvailable(_ target: FocusTarget) -> Bool {
        guard let enabled = Self.attribute(paste,kAXEnabledAttribute) as? Bool else { return false }
        if enabled { return true }
        guard Self.attribute(target.element,kAXFocusedAttribute) as? Bool == true,
              Self.attribute(target.element,"AXIsEditable") as? Bool != false,
              let caret = target.selectionAtCapture, caret.length == 0,
              let raw = Self.attribute(target.element,kAXVisibleCharacterRangeAttribute),
              CFGetTypeID(raw) == AXValueGetTypeID() else { return false }
        var visible = CFRange()
        guard AXValueGetValue(unsafeBitCast(raw,to:AXValue.self),.cfRange,&visible),
              visible.location >= 0, visible.length >= 0, caret.location >= visible.location else { return false }
        return caret.location - visible.location <= visible.length
    }
    func allows(_ target: FocusTarget, clipboardPrepared: Bool) -> Bool {
        let app = AXUIElementCreateApplication(target.pid)
        AXUIElementSetMessagingTimeout(app,0.2)
        guard let active = Self.attribute(app,kAXFocusedWindowAttribute), CFEqual(active,window),
              Self.attribute(window,kAXTitleAttribute) as? String == title,
              Self.attribute(target.element,kAXEnabledAttribute) as? Bool == true,
              target.hasSameEmptyRange,
              Self.attribute(cut,kAXEnabledAttribute) as? Bool == false,
              Self.attribute(copy,kAXEnabledAttribute) as? Bool == false,
              !clipboardPrepared || pasteAvailable(target) else { return false }
        return target.isCurrent()
    }
}
