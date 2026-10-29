import AppKit

/// Listens only inside ZiVoice while the user explicitly edits a shortcut.
@MainActor final class ShortcutCapture {
    private var monitor: Any?
    private var fnGesture = FnShortcutGesture()
    private var completion: ((String?) -> Void)?
    var isActive: Bool { monitor != nil }
    func start(_ completion: @escaping (String?) -> Void) {
        stop(); self.completion = completion
        fnGesture = FnShortcutGesture(rightShiftDown: CGEventSource.keyState(.combinedSessionState, key: 60))
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            let passThrough = MainActor.assumeIsolated { guard let self else { return true }; return self.consume(event) != nil }
            return passThrough ? event : nil
        }
    }
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil; completion = nil; fnGesture.reset()
    }
    private func finish(_ value: String?) {
        let callback = completion; stop(); callback?(value)
    }
    func consume(_ event: NSEvent) -> NSEvent? {
        guard isActive else { return event }
        let flags = event.modifierFlags
        let type: CGEventType = event.type == .flagsChanged ? .flagsChanged : .keyDown
        switch fnGesture.consume(type: type, code: Int64(event.keyCode), fn: flags.contains(.function), shift: flags.contains(.shift), otherModifier: !flags.intersection([.command, .control, .option]).isEmpty) {
        case .shortcut(let value): finish(value); return nil
        case .consumed: return nil
        case .passThrough: break
        }
        guard event.type == .keyDown else { return event }
        if event.isARepeat { return nil }
        if event.keyCode == 53 && flags.intersection([.command, .control, .option, .shift]).isEmpty { finish(nil); return nil }
        guard flags.contains(.command) || flags.contains(.control) || flags.contains(.option), let key = ShortcutMonitor.codes[Int64(event.keyCode)] else { return nil }
        var parts: [String] = []
        if flags.contains(.command) { parts.append("Cmd") }
        if flags.contains(.control) { parts.append("Ctrl") }
        if flags.contains(.option) { parts.append("Alt") }
        if flags.contains(.shift) { parts.append("Shift") }
        parts.append(key); finish(parts.joined(separator: " + ")); return nil
    }
}
