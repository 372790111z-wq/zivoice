import AppKit
import AVFoundation
import os

let fnGateLog = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ZiVoice", category: "fn_gate")

/// Fn 受阻反馈与录音准备自检。只提示并记录 OSLog（时间、阶段、固定原因），
/// 绝不自动开始录音，也绝不缓存触发意图：就绪后仍需用户再次按 Fn。
enum FnGate {
    enum Reason: String, Equatable {
        case setupIncomplete, modelChecking, modelWarmingASR, modelWarmingText, modelFailed
        case permissionMicrophone, permissionAccessibility, permissionInputMonitoring
    }
    struct Blockage: Equatable { let reason: Reason; let detail: String }
    enum RecheckAction: Equatable { case guideSetup, warmExisting, none }

    static let permissionOrder = ["microphone", "accessibility", "inputMonitoring"]
    static let permissionNames = ["microphone": "麦克风", "accessibility": "辅助功能", "inputMonitoring": "输入监控"]

    static func currentPermissions() -> [String: Bool] {
        ["microphone": AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
         "accessibility": AXIsProcessTrusted(), "inputMonitoring": CGPreflightListenEventAccess()]
    }
    static func missingPermissions(_ permissions: [String: Bool]) -> [String] {
        permissionOrder.filter { permissions[$0] != true }
    }

    /// Use the same readiness inputs as the recording gate.
    static func blockage(needsSetup: Bool, modelsRequired: Bool, modelsReady: Bool, phase: String, warmingStage: String, errorCode: String, permissions: [String: Bool]) -> Blockage? {
        if needsSetup { return Blockage(reason: .setupIncomplete, detail: "打开 ZiVoice 主页完成首次准备。") }
        if modelsRequired, !modelsReady {
            switch phase {
            case "checking": return Blockage(reason: .modelChecking, detail: "正在检查本机模型，就绪后请再按快捷键。")
            case "warming": return warmingStage == "warming_text"
                ? Blockage(reason: .modelWarmingText, detail: "正在加载文字整理模型，就绪后请再按快捷键。")
                : Blockage(reason: .modelWarmingASR, detail: "正在加载语音识别模型，就绪后请再按快捷键。")
            default: return Blockage(reason: .modelFailed, detail: "请在 ZiVoice 菜单栏选择“重新检查录音准备”。")
            }
        }
        if let missing = missingPermissions(permissions).first {
            let reason: Reason = missing == "microphone" ? .permissionMicrophone : missing == "accessibility" ? .permissionAccessibility : .permissionInputMonitoring
            return Blockage(reason: reason, detail: "请在 ZiVoice 菜单栏选择“前往系统设置 · \(permissionNames[missing] ?? missing)”。")
        }
        return nil
    }

    /// 菜单栏“重新检查录音准备”的行动：首次安装只指引向导、绝不重复预热；已配置才离线重检。
    static func recheckAction(needsSetup: Bool, modelsReady: Bool) -> RecheckAction {
        if needsSetup { return .guideSetup }
        return modelsReady ? .none : .warmExisting
    }

    /// 预热自动重试策略：仅 asr/text 预热阶段、未用过重试、未取消、ticket 未过期、
    /// 配置未变、首次配置已完成时才重试一次；model-check 失败永不自动重试。
    static func shouldAutoRetryWarming(stage: String, retryUsed: Bool, cancelled: Bool, ticketValid: Bool, configChanged: Bool, setupIncomplete: Bool) -> Bool {
        guard stage == "warming_asr" || stage == "warming_text" else { return false }
        return !retryUsed && !cancelled && ticketValid && !configChanged && !setupIncomplete
    }

    static func title(_ reason: Reason) -> String {
        switch reason {
        case .setupIncomplete: return "首次准备未完成"
        case .modelChecking: return "正在离线检查本机模型"
        case .modelWarmingASR: return "正在预热语音识别模型"
        case .modelWarmingText: return "正在预热本地文本模型"
        case .modelFailed: return "本机模型未能就绪"
        case .permissionMicrophone: return "缺少麦克风权限"
        case .permissionAccessibility: return "缺少辅助功能权限"
        case .permissionInputMonitoring: return "缺少输入监控权限"
        }
    }

    /// 受阻 HUD 文案：固定标题 + 指引 + 固定菜单入口；预热重试等场景回退拼接实时 message。
    static func noticeText(_ blockage: Blockage, liveDetail: String? = nil) -> String {
        var lines = [blockage.detail]
        if [.permissionMicrophone, .permissionAccessibility, .permissionInputMonitoring, .modelFailed].contains(blockage.reason) {
            lines.insert(title(blockage.reason), at: 0)
        }
        if liveDetail != nil && [.modelWarmingASR, .modelWarmingText].contains(blockage.reason) {
            lines.append("正在自动重试一次。")
        }
        return lines.joined(separator: "\n")
    }

    /// 长提示停留时长：基础 2.6 秒，按字数加时，封顶 6.5 秒，保证完整可读。
    static func dwellSeconds(forText text: String) -> TimeInterval { min(6.5, 2.6 + 0.055 * Double(text.count)) }

    // Only explicit clicks may open Settings. Never accept a URL from web content.
    enum PermissionAction: Equatable {
        case requestMicrophone, settings(String), none
    }
    static func permissionAction(kind: String, preview: Bool, microphone: AVAuthorizationStatus) -> PermissionAction? {
        if kind == "microphone" {
            switch microphone {
            case .notDetermined: return .requestMicrophone
            case .authorized: return PermissionAction.none
            default: return .settings("microphone")
            }
        }
        guard !preview else { return nil }
        switch kind {
        case "accessibility": return .settings("accessibility")
        case "input", "inputMonitoring": return .settings("inputMonitoring")
        default: return nil
        }
    }
    static func openSettings(forPermission key: String, open: (URL) -> Bool) throws {
        guard let url = settingsURL(forPermission: key), let name = permissionNames[key] else {
            throw ZiError("无法识别这项权限。")
        }
        guard open(url) else {
            throw ZiError("未能打开系统设置。请前往「系统设置 → 隐私与安全性 → " + name + "」，为 ZiVoice 开启权限。")
        }
    }

    static func settingsURL(forPermission key: String) -> URL? {
        let anchors = ["microphone": "Privacy_Microphone", "accessibility": "Privacy_Accessibility", "inputMonitoring": "Privacy_ListenEvent"]
        guard let anchor = anchors[key] else { return nil }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")
    }
}

/// 独立的非激活提示面板，仅供 Fn 受阻长文案：鼠标完全穿透，
/// 不复用也不扩大 140pt 录音 HUD 面板的点击区域。
final class BlockedNoticePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    let label = NSTextField(wrappingLabelWithString: "")
    var hideTask: DispatchWorkItem?
    init() {
        super.init(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        level = .floating; isFloatingPanel = true; hidesOnDeactivate = false
        titleVisibility = .hidden; titlebarAppearsTransparent = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isOpaque = false; backgroundColor = .clear; hasShadow = false; ignoresMouseEvents = true
        let view = NSView(frame: .zero); view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.82).cgColor
        view.layer?.cornerRadius = 14
        label.alignment = .center; view.addSubview(label); contentView = view
    }
    func present(_ text: String, dwell: TimeInterval) {
        hideTask?.cancel()
        let style = NSMutableParagraphStyle(); style.alignment = .center
        let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor(white: 0.95, alpha: 1), .paragraphStyle: style])
        let maxWidth: CGFloat = 340
        let measured = attributed.boundingRect(with: NSSize(width: maxWidth, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
        let textWidth = min(ceil(measured.width), maxWidth), textHeight = ceil(measured.height), padding: CGFloat = 16
        let width = textWidth + padding * 2, height = textHeight + padding * 2
        setContentSize(NSSize(width: width, height: height))
        contentView?.layer?.cornerRadius = min(14, height / 2)
        label.attributedStringValue = attributed
        label.frame = NSRect(x: padding, y: padding, width: textWidth, height: textHeight)
        let point = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
        // 与录音 HUD 同样锚定鼠标所在屏幕，水平居中并上抬，避免遮挡底部录音 HUD。
        if let screen { setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - width / 2, y: screen.visibleFrame.minY + 36)) }
        orderFrontRegardless()
        let task = DispatchWorkItem { [weak self] in self?.orderOut(nil) }
        hideTask = task; DispatchQueue.main.asyncAfter(deadline: .now() + dwell, execute: task)
    }
}

// Fn 受阻反馈与录音准备重检挂在 ApplicationController 上；App.swift 只保留接线。
extension ApplicationController {
    var fnGateBlockage: FnGate.Blockage? {
        guard let firstRun, firstRun.automaticallyRequired || firstRun.visible else { return nil }
        return FnGate.blockage(needsSetup: store.state.needsAutomaticLocalSetup == true, modelsRequired: firstRun.automaticallyRequired || firstRun.visible, modelsReady: firstRun.modelsReady, phase: firstRun.phase, warmingStage: firstRun.warmingStage, errorCode: firstRun.errorCode, permissions: firstRun.permissions)
    }
    /// Fn 受阻：只提示并记录 OSLog（时间、阶段、固定原因）。就绪后必须由用户再次按 Fn。
    func presentFnBlockedFeedback(_ blockage: FnGate.Blockage) {
        guard let firstRun else { return }
        fnGateLog.notice("Recording blocked phase=\(firstRun.phase, privacy: .public) stage=\(firstRun.warmingStage, privacy: .public) reason=\(blockage.reason.rawValue, privacy: .public)")
        showBlockedNotice(FnGate.noticeText(blockage, liveDetail: firstRun.warmingRetryUsed ? firstRun.message : nil))
    }
    func showBlockedNotice(_ text: String) {
        let panel = blockedNoticePanel ?? BlockedNoticePanel()
        blockedNoticePanel = panel
        panel.present(text, dwell: FnGate.dwellSeconds(forText: text))
    }
    @objc func recheckReadinessPressed() { recheckRecordingReadiness(userInitiated: true) }
    @objc func openPermissionSettings(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String, let url = FnGate.settingsURL(forPermission: key) else { return }
        NSWorkspace.shared.open(url)
    }
    func recheckRecordingReadiness(userInitiated: Bool) {
        guard phase == "idle" else { return }
        recheckListeningAfterActivation()
        guard let firstRun else { return }
        firstRun.refreshPermissions()
        switch FnGate.recheckAction(needsSetup: store.state.needsAutomaticLocalSetup == true, modelsReady: firstRun.modelsReady) {
        case .guideSetup:
            if userInitiated { firstRun.visible = true; showWindow() }
        case .warmExisting:
            if firstRun.automaticallyRequired { firstRun.startExistingOnly() }
        case .none: break
        }
        if let blockage = fnGateBlockage {
            if userInitiated { showBlockedNotice(FnGate.noticeText(blockage)) }
        } else {
            blockedNoticePanel?.orderOut(nil)
        }
        if userInitiated { lastMessage = firstRun.message; broadcast() }
    }

    func startShortcutListening() {
        guard !ZiVoicePaths.isPreviewBuild else { return }
        _ = shortcuts.start()
        scheduleShortcutRecoveryIfNeeded()
    }

    func recheckListeningAfterActivation() {
        guard !ZiVoicePaths.isPreviewBuild, phase == "idle", !shortcutCapture.isActive else { return }
        shortcuts.recoverListening()
        scheduleShortcutRecoveryIfNeeded()
    }

    // A failed listener cannot receive a key to repair itself. Retry quietly
    // with backoff until both routes are available, without touching recording.
    func scheduleShortcutRecoveryIfNeeded() {
        guard !ZiVoicePaths.isPreviewBuild, shortcutRecoveryTask == nil, !shortcuts.listenersReady else { return }
        shortcutRecoveryTask = Task { @MainActor [weak self] in
            var delay: UInt64 = 2
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: delay * 1_000_000_000) } catch { return }
                guard let self else { return }
                if self.phase == "idle", !self.shortcutCapture.isActive {
                    let previous = self.shortcuts.readiness
                    self.shortcuts.recoverListening()
                    let current = self.shortcuts.readiness
                    if current != previous { self.broadcast() }
                    if current.fullyReady {
                        self.shortcutRecoveryTask = nil
                        return
                    }
                }
                delay = min(delay * 2, 30)
            }
        }
    }

    /// 菜单栏状态菜单动态段：固定“重新检查录音准备”，缺哪项权限就追加直达系统设置。
    func rebuildReadinessMenuItems(_ menu: NSMenu, permissions: [String: Bool]? = nil) {
        menu.items.filter { $0.tag == 9002 }.forEach { menu.removeItem($0) }
        guard let anchor = menu.items.first(where: { $0.tag == 9001 }) ?? menu.items.first(where: { $0.action == #selector(recheckReadinessPressed) }) else { return }
        var index = menu.index(of: anchor) + 1
        for key in FnGate.missingPermissions(permissions ?? firstRun?.permissions ?? FnGate.currentPermissions()) {
            let row = NSMenuItem(title: "前往系统设置 · \(FnGate.permissionNames[key] ?? key)", action: #selector(openPermissionSettings(_:)), keyEquivalent: "")
            row.target = self; row.representedObject = key; row.tag = 9002
            menu.insertItem(row, at: index); index += 1
        }
    }
}
