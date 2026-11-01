import Foundation
import CoreAudio

struct OutputMuteResult: Codable {
    var status = "not_requested"
    var message = "未请求临时静音；采集不主动修改输出音量"
    var deviceID: UInt32?
}

// Only constructed/observed when the user explicitly enabled temporary mute.
// The default capture never adds a playback node, sets volume, or starts a listener.
final class OutputMuteLease {
    private let read: (UInt32) -> Bool?
    private let write: (UInt32, Bool) -> Bool
    private let observe: (UInt32, @escaping () -> Void) -> (() -> Void)?
    private var stopObserving: (() -> Void)?
    private var owns = false
    private var awaitingOwnNotification = false
    private var id: UInt32?
    private var generation = 0
    private(set) var result = OutputMuteResult()
    init(read: @escaping (UInt32) -> Bool? = Hardware.muted,
         write: @escaping (UInt32, Bool) -> Bool = Hardware.setMute,
         observe: @escaping (UInt32, @escaping () -> Void) -> (() -> Void)? = OutputMuteLease.listen) {
        self.read = read; self.write = write; self.observe = observe
    }
    static func listen(_ id: UInt32, changed: @escaping () -> Void) -> (() -> Void)? {
        var address = AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyMute,mScope:kAudioDevicePropertyScopeOutput,mElement:kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { _, _ in changed() }
        guard AudioObjectAddPropertyListenerBlock(id, &address, .main, block) == noErr else { return nil }
        return { var address = address; _ = AudioObjectRemovePropertyListenerBlock(id, &address, .main, block) }
    }
    func begin(deviceID: UInt32?) {
        end(); result = OutputMuteResult(); id = deviceID; result.deviceID = deviceID
        guard let id = deviceID, let muted = read(id) else { result.status = "unsupported"; result.message = "无法读取输出静音状态，本次未静音"; return }
        guard !muted else { result.status = "already_muted"; result.message = "输出原本已静音，应用不接管或恢复它"; return }
        generation += 1; let ticket = generation
        guard let observation = observe(id, { [weak self] in self?.changed(ticket:ticket) }) else {
            result.status = "unsupported"; result.message = "无法跟踪用户的静音更改，本次不修改输出"; return
        }
        stopObserving = observation; awaitingOwnNotification = true
        guard write(id, true) else {
            owns = false; stopObserving?(); stopObserving = nil
            result.status = "unsupported"; result.message = "设备拒绝临时静音，本次未静音"; return
        }
        owns = true
        guard read(id) == true else {
            // A successful setter followed by an unknown read must keep the lease
            // until end(), so a temporary change isn't silently abandoned.
            result.status = "failed"; result.message = "临时静音未能确认，请检查设备；结束时仅尝试恢复应用持有的更改"; return
        }
        result.status = "muted"; result.message = "本次已临时静音；不暂停播放器"
    }
    private func changed(ticket: Int) {
        guard ticket == generation, let id, owns else { return }
        let value = read(id)
        if awaitingOwnNotification && value == true { awaitingOwnNotification = false; return }
        owns = false; result.status = "user_changed"; result.message = "检测到新的静音更改或状态不可读；不再覆盖该状态"
    }
    func end() {
        generation += 1; stopObserving?(); stopObserving = nil
        defer { owns = false; awaitingOwnNotification = false; id = nil }
        guard owns, let id else { return }
        guard read(id) == true else { result.status = "user_changed"; result.message = "静音状态已改变或不可读，未覆盖当前设置"; return }
        if write(id, false), read(id) == false { result.status = "restored"; result.message = "已恢复本应用的临时静音" }
        else { result.status = "restore_failed"; result.message = "输出静音恢复失败，请检查系统声音设置" }
    }
    deinit { stopObserving?() }
}
