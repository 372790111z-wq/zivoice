import AppKit

// 0.1.27 and earlier wait only 60s. A new worker extends that budget only
// after seeing the permission request. Automatic recovery never asks again.
enum UpgradeMode {
    case off, legacy, managed, recovery

    static func resolve(quiet: Bool, daily: Bool, handoff: String?) -> Self {
        guard quiet && daily else { return .off }
        switch handoff {
        case nil: return .legacy
        case "switch": return .managed
        default: return .recovery
        }
    }
    var canAsk: Bool { self == .legacy || self == .managed }
    var loginSeconds: Int { self == .managed ? 155 : 40 }
    func startupSeconds(asked: Bool) -> Int { self == .managed && asked ? 165 : 45 }
}

enum UpgradeBlock: String {
    case declined, expired, permission, account, shortcuts, fn, models, input, music, edition, startup
    case setup, microphonePermission, accessibility, inputMonitoring

    var message: String {
        switch self {
        case .declined: return "已取消恢复登录，本次版本切换未完成。"
        case .expired: return "等待登录确认超时。请在能操作这台 Mac 时重试。"
        case .permission: return "钥匙串未能恢复登录。请重试并在系统提示中选择「允许」。"
        case .account: return "未能恢复原账户。请在设置中检查登录后重试。"
        case .shortcuts: return "全局快捷键监听尚未启动，请稍后重试。"
        case .setup: return "请打开 ZiVoice 主页完成首次准备，再试一次。"
        case .microphonePermission: return "请在系统设置中允许 ZiVoice 使用麦克风。"
        case .accessibility: return "请在系统设置中允许 ZiVoice 使用辅助功能。"
        case .inputMonitoring: return "请在系统设置中允许 ZiVoice 使用输入监控。"
        case .fn: return "Fn 键监听未就绪。请检查 Fn 键设置。"
        case .models: return "本地模型未就绪。请先在设置中完成模型准备。"
        case .input: return "所选麦克风不可用。请连接设备或切换到自动检测。"
        case .music: return "录音时的播放保护未就绪。请重新检查安装包。"
        case .edition: return "应用版本不匹配。请使用正式版安装包。"
        case .startup: return "无法初始化应用或打开本机资料。请检查磁盘空间和访问权限。"
        }
    }

    static func first(login: UpgradeBlock?, shortcuts: ShortcutMonitor.Readiness,
                      permission: @autoclosure () -> Bool, recording: FnGate.Reason?, models: Bool,
                      input: @autoclosure () -> Bool, music: Bool, daily: Bool) -> Self? {
        if let login { return login }
        switch recording {
        case .setupIncomplete: return .setup
        case .permissionMicrophone: return .microphonePermission
        case .permissionAccessibility: return .accessibility
        case .permissionInputMonitoring: return .inputMonitoring
        case .modelChecking, .modelWarmingASR, .modelWarmingText, .modelFailed: return .models
        case nil: break
        }
        if !shortcuts.readyForUpgrade {
            if shortcuts.eventTap { return .fn }
            return permission() ? .shortcuts : .inputMonitoring
        }
        if !models { return .models }
        if !input() { return .input }
        if !music { return .music }
        return daily ? nil : .edition
    }

    func report() { fputs("ZiVoiceBlocked \(rawValue)\n", stderr) }
}

// Non-modal so that the main loop, startup deadlines and hotkeys keep working.
// The default button cannot grant access. Only macOS displays a password field.
@MainActor final class UpgradeNotice: NSObject {
    let alert = NSAlert()
    private(set) var answer: Bool?
    init(failure: UpgradeBlock? = nil, seconds: Int = 30) {
        super.init()
        alert.messageText = failure == nil ? "需要确认才能恢复 ZiVoice 登录" : "ZiVoice 未能完成版本切换"
        alert.informativeText = failure?.message ??
            "macOS 阻止了自动读取。继续后，ZiVoice 只会请求一次钥匙串访问，用于恢复原账户。请在系统窗口点「允许」。\n\n请在 \(seconds) 秒内选择。取消或超时将停止本次更新。"
        let cancel = alert.addButton(withTitle: failure == nil ? "取消更新" : "知道了")
        cancel.target = self
        cancel.action = #selector(cancelled)
        cancel.keyEquivalent = "\u{1b}"
        if failure == nil {
            let proceed = alert.addButton(withTitle: "继续并确认")
            proceed.target = self
            proceed.action = #selector(accepted)
            proceed.keyEquivalent = ""
        }
        alert.window.standardWindowButton(.closeButton)?.isEnabled = false
    }
    @objc private func accepted() { if answer == nil { answer = true } }
    @objc private func cancelled() { if answer == nil { answer = false } }

    func present(seconds: Int, valid: () -> Bool) async -> Bool? {
        let window = alert.window
        let end = ProcessInfo.processInfo.systemUptime + Double(seconds)
        let wasActive = NSApp.isActive
        window.level = .floating
        window.center()
        window.orderFrontRegardless()
        defer {
            let focused = window.isKeyWindow
            window.orderOut(nil)
            if focused && !wasActive && NSApp.keyWindow == nil { NSApp.deactivate() }
        }
        while valid() && !Task.isCancelled && ProcessInfo.processInfo.systemUptime < end {
            if let answer { return answer }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return nil
    }
}
