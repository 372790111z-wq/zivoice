import AppKit

func fnKeyInputChecks() throws -> [String] {
    var passed: [String] = []
    func check(_ yes: Bool, _ name: String) throws {
        guard yes else { throw ZiError("Fn 兼容检查失败：" + name) }; passed.append(name)
    }
    enum Event {
        case hid(Bool, UInt64, CGEventFlags)
        case key(CGEventType, Int64, UInt64, CGEventFlags)
    }
    func run(_ events: [Event], rightShiftDown: Bool = false) -> [String] {
        var router = FnInputRouter(rightShiftDown: rightShiftDown), output: [String] = []
        for event in events {
            let outcome: FnShortcutGesture.Outcome
            switch event {
            case let .hid(down, time, flags): outcome = router.hardware(down: down, flags: flags, timestamp: time)
            case let .key(type, code, time, flags): outcome = router.native(type: type, code: code, flags: flags, timestamp: time)
            }
            if case .shortcut(let value) = outcome { output.append(value) }
        }
        return output
    }
    let hd = Event.hid(true, 10, []), hu = Event.hid(false, 20, [])
    let nd = Event.key(.flagsChanged, 63, 11, .maskSecondaryFn), nu = Event.key(.flagsChanged, 63, 21, [])
    try check(run([hd, hu]) == ["Fn"], "fn-hardware-only-press-release-restores-missing-translated-event")
    try check(run([nd, nu]) == ["Fn"], "fn-native-only-source-remains-supported")
    for (index, events) in [[hd, nd, hu, nu], [hd, nd, nu, hu], [nd, hd, hu, nu], [nd, hd, nu, hu], [hd, hu, nd, nu], [nd, nu, hd, hu]].enumerated() {
        try check(run(events) == ["Fn"], "fn-dual-stream-order-\(index)-never-double-triggers")
    }
    try check(run([hd, hd, hu, hu]) == ["Fn"], "fn-duplicate-hardware-values-do-not-rearm")
    try check(run([hd, hu, .hid(true, 22, []), .hid(false, 23, []), nd, nu]) == ["Fn", "Fn"], "fn-fast-second-tap-is-retained-late-first-native-copy-is-discarded")
    try check(run([hd, .key(.keyDown, 49, 12, []), .key(.keyUp, 49, 14, []), hu]) == ["Fn + Space"], "fn-hardware-space-works-without-secondary-fn-flag")
    try check(run([hd, .key(.flagsChanged, 56, 12, .maskShift), .key(.flagsChanged, 56, 14, []), hu]) == ["Fn + Left Shift"], "fn-hardware-left-shift-survives-shift-release-before-fn")
    try check(run([.hid(true, 10, .maskShift), .hid(false, 20, .maskShift)]) == ["Fn + Left Shift"], "fn-hardware-preheld-left-shift-is-supported")
    try check(run([.hid(true, 10, .maskShift), .hid(false, 20, .maskShift)], rightShiftDown: true).isEmpty, "fn-hardware-preheld-right-shift-is-rejected")
    try check(run([hd, .key(.flagsChanged, 60, 12, .maskShift), hu]).isEmpty, "fn-hardware-right-shift-is-not-translation")
    try check(run([hd, .key(.keyDown, 40, 12, []), .key(.keyUp, 40, 13, []), hu]).isEmpty, "fn-hardware-letter-is-not-dictation")
    try check(run([hd, .key(.flagsChanged, 56, 12, .maskShift), .key(.keyDown, 49, 14, .maskShift), hu]).isEmpty, "fn-hardware-shift-space-is-not-a-supported-mode")
    for (index, flags) in [CGEventFlags.maskCommand, .maskControl, .maskAlternate].enumerated() {
        try check(run([.hid(true, 10, flags), .hid(false, 20, [])]).isEmpty, "fn-hardware-other-modifier-\(index)-cannot-fall-back-to-dictation")
    }
    try check(run([hu, nu]).isEmpty, "fn-unarmed-release-never-triggers")
    var reset = FnInputRouter()
    _ = reset.hardware(down: true, flags: [], timestamp: 10)
    reset.reset(discardingThrough: 25)
    var values: [String] = []
    for outcome in [reset.hardware(down: false, flags: [], timestamp: 20),
                    reset.native(type: .flagsChanged, code: 63, flags: .maskSecondaryFn, timestamp: 11),
                    reset.native(type: .flagsChanged, code: 63, flags: [], timestamp: 21),
                    reset.hardware(down: true, flags: [], timestamp: 30),
                    reset.hardware(down: false, flags: [], timestamp: 40)] {
        if case .shortcut(let value) = outcome { values.append(value) }
    }
    try check(values == ["Fn"], "fn-stop-disconnect-reset-discards-old-gesture-and-allows-new-press")
    var plain = FnInputRouter()
    if case .passThrough = plain.native(type: .keyDown, code: 2, flags: [.maskCommand, .maskShift], timestamp: 10) {
        passed.append("fn-router-preserves-ordinary-cmd-shift-d")
    } else { throw ZiError("Fn 路由阻止普通组合键") }
    var hardware = HardwareFnKeyState()
    hardware.connect(1, initiallyDown: false)
    try check(hardware.receive(1, down: true) == true && hardware.receive(1, down: true) == nil && hardware.receive(1, down: false) == false && hardware.receive(1, down: false) == nil,
              "fn-device-repeated-values-produce-only-one-press-and-release")
    for initial in [Optional(true), nil] {
        var state = HardwareFnKeyState(); state.connect(1, initiallyDown: initial)
        try check(state.receive(1, down: true) == nil && state.receive(1, down: false) == nil && state.receive(1, down: true) == true && state.receive(1, down: false) == false,
                  "fn-device-start-held-or-unknown-\(initial == nil ? "unknown" : "held")-requires-fresh-press")
    }
    hardware.connect(2, initiallyDown: false)
    try check(hardware.receive(1, down: true) == true && hardware.receive(2, down: true) == nil && hardware.receive(1, down: false) == nil && hardware.receive(2, down: false) == false,
              "fn-two-keyboards-share-one-held-gesture-until-both-release")
    _ = hardware.receive(1, down: true)
    hardware.connect(1, initiallyDown: true)
    try check(hardware.receive(1, down: false) == false, "fn-duplicate-device-discovery-does-not-disarm-current-gesture")
    _ = hardware.receive(1, down: true)
    try check(hardware.remove(1) && hardware.receive(1, down: false) == nil && hardware.receive(2, down: true) == true && hardware.receive(2, down: false) == false,
              "fn-device-removal-cancels-without-fabricating-a-release-trigger")
    // Synthetic events only. No event tap, keyboard posting or real input.
    let allKeys = ModifierTap.keys.sorted { $0.key < $1.key }
    try check(allKeys.count == 8 && ModifierTap.names.count == 8, "eight-distinct-modifiers")
    for (code,key) in allKeys {
        let name = key.name
        let flag = key.flag
        var s = ModifierTap()
        let initial = CGEventFlags(rawValue:flag.rawValue | key.deviceBit)
        try check(s.consume(.flagsChanged,code:code,flags:initial,time:1)==nil, "no-down-"+name)
        try check(s.consume(.flagsChanged,code:code,flags:[],time:85_000_001)==name, "tap-"+name)
        try check(s.consume(.flagsChanged,code:code,flags:[],time:85_000_002)==nil, "orphan-"+name)
        _ = s.consume(.flagsChanged,code:code,flags:flag,time:90_000_000)
        try check(s.consume(.flagsChanged,code:code,flags:[],time:110_000_000)==name,"aggregate-"+name)
        _ = s.consume(.flagsChanged,code:code,flags:flag,time:120_000_000)
        try check(s.consume(.flagsChanged,code:code,flags:[],time:580_000_000)==nil,"long-"+name)
        for type: CGEventType in [.keyDown,.keyUp,.leftMouseDown,.rightMouseDown,.otherMouseDown,.scrollWheel,.leftMouseDragged] {
            s.reset()
            _ = s.consume(.flagsChanged,code:code,flags:flag,time:1)
            _ = s.consume(type,code:8,flags:flag,time:2)
            try check(s.consume(.flagsChanged,code:code,flags:[],time:3)==nil,"cancel-\(name)-\(type.rawValue)")
        }
        for (other,v) in allKeys {
            s.reset()
            _ = s.consume(.flagsChanged,code:code,flags:flag,time:1)
            _ = s.consume(.flagsChanged,code:other,flags:flag.union(v.flag),time:2)
            _ = s.consume(.flagsChanged,code:code,flags:v.flag,time:3)
            try check(s.consume(.flagsChanged,code:other,flags:[],time:4)==nil,"overlap-\(code)-\(other)")
        }
        s.reset()
        _ = s.consume(.flagsChanged,code:code,flags:flag,time:10,pointerDown:true)
        try check(s.consume(.flagsChanged,code:code,flags:[],time:20)==nil,"pointer-already-down-"+name)
        _ = s.consume(.flagsChanged,code:code,flags:flag,time:30)
        s.reset(through:40)
        try check(s.consume(.flagsChanged,code:code,flags:[],time:50)==nil,"interrupted-"+name)
        _ = s.consume(.flagsChanged,code:code,flags:flag,time:60)
        try check(s.consume(.flagsChanged,code:code,flags:[],time:59)==nil,"stale-"+name)
    }
    let aliases = ["右 cmd":"Right Cmd","左 ⌘":"Left Cmd","Right Command":"Right Cmd",
        "Left Alt":"Left Option","右 Option":"Right Option","左 Control":"Left Ctrl",
        "右 Ctrl":"Right Ctrl","左 Shift":"Left Shift","RightShift":"Right Shift"]
    for (input,output) in aliases {
        try check(ShortcutMonitor.canonical(input)==output,"alias-"+input)
    }
    var slots = Preferences().shortcuts.mapValues { _ in [String]() }
    slots["dictation"] = allKeys.map { $0.value.name }
    try ShortcutMonitor.validate(slots)
    try check(DailyRelease.incompatibleShortcuts(target:"202612242246",bindings:slots) &&
              !DailyRelease.incompatibleShortcuts(target:"202612242330",bindings:slots) &&
              !DailyRelease.incompatibleShortcuts(target:"202612242246",bindings:Preferences().shortcuts),
              "downgrade-check-only-when-needed")
    for invalid in ["右 cmd","Shift","Cmd","Right Cmd + C","Left Alt + Ctrl","右","Left Shift + Fn"] {
        slots["ask"] = [invalid]
        do { try ShortcutMonitor.validate(slots); throw ZiError("unexpected valid binding") }
        catch let err as ZiError { try check(err.localizedDescription.contains(invalid == "右 cmd" ? "重复" : "不支持"), "reject-"+invalid) }
    }
    return passed
}
