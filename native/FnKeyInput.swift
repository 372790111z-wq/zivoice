import AppKit
import IOKit.hid

/// One gesture across the hardware and translated event streams. Timestamps are
/// monotonic nanoseconds; late copies of an already completed gesture cannot arm
/// another recording. Ordinary keyboard content is never retained here.
struct FnInputRouter {
    private var gesture: FnShortcutGesture
    private var hardwareHeld = false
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
