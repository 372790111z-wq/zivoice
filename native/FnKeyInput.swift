import AppKit
import IOKit.hid

/// Shared by shortcut capture and the listen-only global tap. A modifier is
/// tentative until its own release. Never suppress a normal keyboard event.
struct ModifierTap {
    struct Key {
        let name: String
        let flag: CGEventFlags
        let deviceBit: UInt64
    }
    // Physical virtual key and NX_DEVICE*KEYMASK. Some keyboards supply
    // only the aggregate flag. Contradictory side information fails closed.
    static let keys: [Int64:Key] = [
        55: Key(name:"Left Cmd",    flag:.maskCommand,   deviceBit:0x08),
        54: Key(name:"Right Cmd",   flag:.maskCommand,   deviceBit:0x10),
        58: Key(name:"Left Option", flag:.maskAlternate, deviceBit:0x20),
        61: Key(name:"Right Option",flag:.maskAlternate, deviceBit:0x40),
        59: Key(name:"Left Ctrl",   flag:.maskControl,   deviceBit:0x01),
        62: Key(name:"Right Ctrl",  flag:.maskControl,   deviceBit:0x2000),
        56: Key(name:"Left Shift",  flag:.maskShift,     deviceBit:0x02),
        60: Key(name:"Right Shift", flag:.maskShift,     deviceBit:0x04)
    ]
    static let names = Set(keys.values.map(\.name))
    static func canonical(_ input: String) -> String? {
        let s = input.lowercased().filter { !$0.isWhitespace }
        for (prefix,side) in [("左","Left"),("右","Right"),("left","Left"),("right","Right")] where s.hasPrefix(prefix) {
            switch s.dropFirst(prefix.count) {
            case "cmd","command","⌘": return side + " Cmd"
            case "option","alt","⌥": return side + " Option"
            case "ctrl","control","⌃": return side + " Ctrl"
            case "shift","⇧": return side + " Shift"
            default: return nil
            }
        }
        return nil
    }

    private var pending: (code:Int64, time:UInt64)?
    private var blocked = false
    private var last: UInt64 = 0
    private var down = Set<Int64>()
    private static let flags: CGEventFlags = [.maskCommand,.maskShift,.maskControl,.maskAlternate,.maskSecondaryFn]

    mutating func reset(through time: UInt64 = 0) {
        self = Self()
        last = time
    }
    mutating func cancel() {
        if pending != nil { blocked = true }
        pending = nil
    }
    mutating func consume(_ type: CGEventType, code: Int64, flags: CGEventFlags,
                          time: UInt64, pointerDown: Bool = false) -> String? {
        guard type == .flagsChanged || type == .keyDown || type == .keyUp else {
            cancel()
            return nil
        }
        guard time > last else { cancel(); return nil }
        last = time
        let active = flags.intersection(Self.flags)
        if type != .flagsChanged {
            cancel()
            if type == .keyDown { down.insert(code) } else { down.remove(code) }
            blocked = !active.isEmpty
            return nil
        }
        let sides = flags.rawValue & 0x207f
        if active.isEmpty {
            defer { pending = nil; blocked = false }
            guard !blocked, sides == 0, !pointerDown, down.isEmpty,
                  let press = pending, press.code == code,
                  time - press.time <= 450_000_000 else { return nil }
            return Self.keys[code]?.name
        }
        guard pending == nil, !blocked, down.isEmpty, !pointerDown,
              let key = Self.keys[code], active == key.flag,
              sides == 0 || sides == key.deviceBit else {
            pending = nil
            blocked = true
            return nil
        }
        pending = (code,time)
        return nil
    }
}

/// One gesture across the hardware and translated event streams. Timestamps are
/// monotonic nanoseconds; late copies of an already completed gesture cannot arm
/// another recording. Ordinary keyboard content is never retained here.
struct FnInputRouter {
    private var gesture: FnShortcutGesture
    private(set) var hardwareHeld = false
    private var nativeHeld = false
    private var completedThrough: UInt64 = 0

    init(rightShiftDown: Bool = false) { gesture = FnShortcutGesture(rightShiftDown: rightShiftDown) }
    mutating func reset(discardingThrough timestamp: UInt64 = 0, rightShiftDown: Bool = false) {
        self = Self(rightShiftDown: rightShiftDown); completedThrough = timestamp
    }
    private func stale(_ timestamp: UInt64) -> Bool { timestamp <= completedThrough && timestamp != 0 }
    private mutating func consume(_ type: CGEventType, _ code: Int64, _ fn: Bool, _ flags: CGEventFlags) -> FnShortcutGesture.Outcome {
        gesture.consume(type: type, code: code, fn: fn, shift: flags.contains(.maskShift),
                        otherModifier: !flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty)
    }
    mutating func hardware(down: Bool, flags: CGEventFlags, timestamp: UInt64) -> FnShortcutGesture.Outcome {
        guard !stale(timestamp) else { return .consumed }
        if down {
            hardwareHeld = true
            return consume(.flagsChanged, 63, true, flags)
        }
        guard hardwareHeld else { return .consumed }
        hardwareHeld = false; nativeHeld = false
        completedThrough = max(completedThrough, timestamp)
        return consume(.flagsChanged, 63, false, flags)
    }
    mutating func native(type: CGEventType, code: Int64, flags: CGEventFlags, timestamp: UInt64) -> FnShortcutGesture.Outcome {
        if type == .flagsChanged && code == 63 {
            guard !stale(timestamp) else { return .consumed }
            if flags.contains(.maskSecondaryFn) {
                nativeHeld = true
                return consume(type, code, true, flags)
            }
            let wasHeld = nativeHeld
            nativeHeld = false
            // Hardware release is authoritative when both streams are present.
            guard !hardwareHeld else { return .consumed }
            if wasHeld { completedThrough = max(completedThrough, timestamp) }
            return consume(type, code, false, flags)
        }
        return consume(type, code, hardwareHeld || nativeHeld || flags.contains(.maskSecondaryFn), flags)
    }
}

struct HardwareFnKeyState {
    private(set) var known = Set<UInt>()
    private var blockedUntilRelease = Set<UInt>()
    private var pressed = Set<UInt>()
    mutating func connect(_ id: UInt, initiallyDown: Bool?) {
        guard known.insert(id).inserted else { return }
        if initiallyDown != false { blockedUntilRelease.insert(id) }
    }
    mutating func remove(_ id: UInt) -> Bool {
        known.remove(id); blockedUntilRelease.remove(id)
        guard pressed.remove(id) != nil else { return false }
        pressed.removeAll(); return true
    }
    mutating func receive(_ id: UInt, down: Bool) -> Bool? {
        guard known.contains(id) else { return nil }
        if blockedUntilRelease.contains(id) {
            if !down { blockedUntilRelease.remove(id) }
            return nil
        }
        let before = !pressed.isEmpty
        if down { pressed.insert(id) } else { pressed.remove(id) }
        let after = !pressed.isEmpty
        return before == after ? nil : after
    }
}

/// A narrowly matched, non-exclusive Fn observer. Some systems report physical
/// Fn (Apple vendor page 0xff, usage 3) without emitting CG flagsChanged at all.
/// No raw reports, ordinary keys, microphone data, or new permission requests.
final class HardwareFnMonitor {
    var onChange: ((Bool, UInt64) -> Void)?
    var onCancel: (() -> Void)?
    var isRunning: Bool { manager != nil }
    private var manager: IOHIDManager?
    private var keys = HardwareFnKeyState()
    private var timebase: mach_timebase_info_data_t = {
        var value = mach_timebase_info_data_t(); mach_timebase_info(&value); return value
    }()

    @discardableResult func start() -> Bool {
        stop()
        guard CGPreflightListenEventAccess() else { return false }
        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = m
        IOHIDManagerSetDeviceMatching(m, [kIOHIDDeviceUsagePageKey: 1, kIOHIDDeviceUsageKey: 6] as CFDictionary)
        IOHIDManagerSetInputValueMatching(m, [kIOHIDElementUsagePageKey: 255, kIOHIDElementUsageKey: 3] as CFDictionary)
        guard IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else { stop(); return false }
        // Snapshot only after open succeeds, before scheduling input callbacks.
        for device in (IOHIDManagerCopyDevices(m) as? Set<IOHIDDevice>) ?? [] { added(device) }
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(m, { context, _, _, device in
            guard let context else { return }
            Unmanaged<HardwareFnMonitor>.fromOpaque(context).takeUnretainedValue().added(device)
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { context, _, _, device in
            guard let context else { return }
            Unmanaged<HardwareFnMonitor>.fromOpaque(context).takeUnretainedValue().removed(device)
        }, context)
        IOHIDManagerRegisterInputValueCallback(m, { context, result, _, value in
            guard let context, result == kIOReturnSuccess else { return }
            Unmanaged<HardwareFnMonitor>.fromOpaque(context).takeUnretainedValue().received(value)
        }, context)
        IOHIDManagerScheduleWithRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        return true
    }
    func stop() {
        if let m = manager {
            IOHIDManagerRegisterInputValueCallback(m, nil, nil)
            IOHIDManagerRegisterDeviceMatchingCallback(m, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(m, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(m, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil; keys = HardwareFnKeyState()
    }
    private func key(_ device: IOHIDDevice) -> UInt { UInt(bitPattern: Unmanaged.passUnretained(device).toOpaque()) }
    private func added(_ device: IOHIDDevice) {
        guard manager != nil else { return }
        let id = key(device)
        guard !keys.known.contains(id) else { return }
        let match = [kIOHIDElementUsagePageKey: 255, kIOHIDElementUsageKey: 3] as CFDictionary
        var initialDown = false
        for element in (IOHIDDeviceCopyMatchingElements(device, match, 0) as? [IOHIDElement]) ?? [] {
            // A key held while connecting/restarting must be released before it
            // can arm a new gesture. Unknown initial state is equally unarmed.
            let initialHeld = withUnsafeTemporaryAllocation(of: Unmanaged<IOHIDValue>.self, capacity: 1) { storage in
                guard let pointer = storage.baseAddress,
                      IOHIDDeviceGetValue(device, element, pointer) == kIOReturnSuccess else { return true }
                return IOHIDValueGetIntegerValue(pointer.pointee.takeUnretainedValue()) != 0
            }
            initialDown = initialDown || initialHeld
        }
        keys.connect(id, initiallyDown: initialDown)
    }
    private func removed(_ device: IOHIDDevice) {
        let id = key(device)
        if keys.remove(id) { onCancel?() }
    }
    private func received(_ value: IOHIDValue) {
        guard manager != nil else { return }
        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == 255, IOHIDElementGetUsage(element) == 3 else { return }
        let device = IOHIDElementGetDevice(element)
        let id = key(device), down = IOHIDValueGetIntegerValue(value) != 0
        if !keys.known.contains(id) { added(device) }
        guard let nowDown = keys.receive(id, down: down) else { return }
        let ticks = IOHIDValueGetTimeStamp(value), numer = UInt64(timebase.numer), denom = UInt64(timebase.denom)
        let timestamp = (ticks / denom) * numer + ((ticks % denom) * numer) / denom
        onChange?(nowDown, timestamp)
    }
    deinit { stop() }
}
