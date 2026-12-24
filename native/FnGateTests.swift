import Foundation

/// FnGate 纯逻辑自检：Fn 受阻原因区分、预热重试上限、重检并发防抖与回退提示。
func fnGateChecks() throws -> [String] {
    var passed: [String] = []
    func check(_ condition: @autoclosure () -> Bool, _ name: String) throws { guard condition() else { throw ZiError("断言失败：" + name) }; passed.append(name) }
    let initial = Preferences().shortcuts
    let empty = initial.mapValues { _ in [String]() }
    try ShortcutMonitor.validate(empty)
    var saved = Preferences()
    saved.shortcuts = empty
    let reloaded = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(saved))
    try check(reloaded.shortcuts == empty, "shortcuts-unset-survives-reload")
    func rejected(_ b: ShortcutMonitor.Bindings, _ reason: String) throws -> Bool {
        do { try ShortcutMonitor.validate(b, previous: initial); return false }
        catch let error as ZiError { return error.localizedDescription.contains(reason) }
    }
    var candidate = empty
    candidate.removeValue(forKey: "command")
    let missing = try rejected(candidate, "不完整")
    candidate = empty
    candidate["ask"] = [""]
    let blank = try rejected(candidate, "不支持")
    candidate = initial
    candidate["ask"] = ["shift+cmd+k"]
    let owner = try rejected(candidate, "选中文字后改写")
    try check(missing && blank && owner, "shortcuts-reject-malformed-and-report-original-owner")
    var current = initial
    var disk = initial
    func change(_ b: ShortcutMonitor.Bindings, ready: Bool = true, writable: Bool = true) throws {
        try ShortcutMonitor.validate(b)
        try ShortcutMonitor.commit(from: disk, to: b, activate: { current = $0; return ready || current == disk }) {
            if !writable { throw ZiError("磁盘故障") }
            disk = b
        }
    }
    do { try change(empty, ready: false); throw NSError(domain:"expected",code:1) } catch is ZiError {}
    try check(current == initial && disk == initial, "shortcuts-monitor-failure-no-save")
    do { try change(empty, writable: false); throw NSError(domain:"expected",code:2) } catch is ZiError {}
    try check(current == initial && disk == initial, "shortcuts-write-failure-restores-monitor")
    try change(empty)
    for key in initial.keys {
        var moved = empty
        moved[key] = ["Fn", "Cmd + Shift + K"]
        try change(moved)
        try check(current == moved && disk == moved, "shortcuts-reuse-" + key)
        try change(empty)
    }
    try change(initial)
    try check(current == initial && disk == initial, "shortcuts-defaults-restored")

    let granted = ["microphone": true, "accessibility": true, "inputMonitoring": true]

    // 预热自动重试上限
    try check(FnGate.shouldAutoRetryWarming(stage: "warming_asr", retryUsed: false, cancelled: false, ticketValid: true, configChanged: false, setupIncomplete: false)
           && FnGate.shouldAutoRetryWarming(stage: "warming_text", retryUsed: false, cancelled: false, ticketValid: true, configChanged: false, setupIncomplete: false), "fn-gate-recoverable-warming-failures-retry")
    try check(!FnGate.shouldAutoRetryWarming(stage: "warming_asr", retryUsed: true, cancelled: false, ticketValid: true, configChanged: false, setupIncomplete: false), "fn-gate-warming-retry-happens-at-most-once")
    try check(!FnGate.shouldAutoRetryWarming(stage: "model_check", retryUsed: false, cancelled: false, ticketValid: true, configChanged: false, setupIncomplete: false), "fn-gate-model-check-failures-never-retry")
    try check(!FnGate.shouldAutoRetryWarming(stage: "warming_asr", retryUsed: false, cancelled: true, ticketValid: true, configChanged: false, setupIncomplete: false)
           && !FnGate.shouldAutoRetryWarming(stage: "warming_asr", retryUsed: false, cancelled: false, ticketValid: false, configChanged: false, setupIncomplete: false)
           && !FnGate.shouldAutoRetryWarming(stage: "warming_asr", retryUsed: false, cancelled: false, ticketValid: true, configChanged: true, setupIncomplete: false)
           && !FnGate.shouldAutoRetryWarming(stage: "warming_asr", retryUsed: false, cancelled: false, ticketValid: true, configChanged: false, setupIncomplete: true), "fn-gate-cancel-expired-ticket-config-change-and-unfinished-setup-forbid-retry")

    // 重检动作：首次安装指引向导，不重复预热
    try check(FnGate.recheckAction(needsSetup: true, modelsReady: false) == .guideSetup && FnGate.recheckAction(needsSetup: true, modelsReady: true) == .guideSetup, "fn-gate-first-install-guides-wizard-and-never-retries-warming")
    try check(FnGate.recheckAction(needsSetup: false, modelsReady: false) == .warmExisting && FnGate.recheckAction(needsSetup: false, modelsReady: true) == .none, "fn-gate-configured-recheck-warms-existing-models-only-when-not-ready")

    // 受阻原因按实际状态区分
    try check(FnGate.blockage(needsSetup: true, modelsRequired: true, modelsReady: false, phase: "warming", warmingStage: "warming_asr", errorCode: "", permissions: granted)?.reason == .setupIncomplete, "fn-gate-unfinished-setup-is-the-first-blockage")
    try check(FnGate.blockage(needsSetup: false, modelsRequired: true, modelsReady: false, phase: "checking", warmingStage: "", errorCode: "", permissions: granted)?.reason == .modelChecking, "fn-gate-distinguishes-offline-checking")
    try check(FnGate.blockage(needsSetup: false, modelsRequired: true, modelsReady: false, phase: "warming", warmingStage: "warming_asr", errorCode: "", permissions: granted)?.reason == .modelWarmingASR, "fn-gate-distinguishes-asr-warming")
    try check(FnGate.blockage(needsSetup: false, modelsRequired: true, modelsReady: false, phase: "warming", warmingStage: "warming_text", errorCode: "", permissions: granted)?.reason == .modelWarmingText, "fn-gate-distinguishes-text-warming")
    try check(FnGate.blockage(needsSetup: false, modelsRequired: true, modelsReady: false, phase: "error", warmingStage: "warming_asr", errorCode: "runtime", permissions: granted)?.reason == .modelFailed, "fn-gate-distinguishes-model-failure")
    try check(FnGate.blockage(needsSetup: false, modelsRequired: true, modelsReady: false, phase: "warming", warmingStage: "warming_asr", errorCode: "", permissions: ["microphone": false, "accessibility": true, "inputMonitoring": true])?.reason == .modelWarmingASR, "fn-gate-model-states-reported-before-permissions")
    try check(FnGate.blockage(needsSetup: false, modelsRequired: true, modelsReady: true, phase: "ready", warmingStage: "", errorCode: "", permissions: ["microphone": false, "accessibility": false, "inputMonitoring": false])?.reason == .permissionMicrophone, "fn-gate-missing-permissions-reported-in-fixed-order")
    try check(FnGate.blockage(needsSetup: false, modelsRequired: true, modelsReady: true, phase: "ready", warmingStage: "", errorCode: "", permissions: ["microphone": true, "accessibility": false, "inputMonitoring": false])?.reason == .permissionAccessibility, "fn-gate-accessibility-blockage-names-the-permission")
    try check(FnGate.blockage(needsSetup: false, modelsRequired: false, modelsReady: false, phase: "checking", warmingStage: "", errorCode: "", permissions: granted) == nil, "fn-gate-setups-without-model-requirement-never-block-fn")
    try check(FnGate.blockage(needsSetup: false, modelsRequired: true, modelsReady: true, phase: "ready", warmingStage: "", errorCode: "", permissions: granted) == nil, "fn-gate-ready-state-never-blocks-fn")

    // 回退提示与固定入口
    let warming = FnGate.blockage(needsSetup: false, modelsRequired: true, modelsReady: false, phase: "warming", warmingStage: "warming_asr", errorCode: "", permissions: granted)!
    try check(FnGate.noticeText(warming, liveDetail: "模型预热失败，正在自动重试一次；登录启动不会下载资源。").contains("正在自动重试一次"), "fn-gate-warming-blockage-falls-back-to-live-retry-message")
    let failed = FnGate.blockage(needsSetup: false, modelsRequired: true, modelsReady: false, phase: "error", warmingStage: "", errorCode: "runtime", permissions: granted)!
    try check(FnGate.noticeText(failed).contains("重新检查录音准备"), "fn-gate-blocked-notice-always-names-the-menu-entry")
    try check(FnGate.settingsURL(forPermission: "microphone")?.absoluteString.contains("Privacy_Microphone") == true
           && FnGate.settingsURL(forPermission: "accessibility")?.absoluteString.contains("Privacy_Accessibility") == true
           && FnGate.settingsURL(forPermission: "inputMonitoring")?.absoluteString.contains("Privacy_ListenEvent") == true
           && FnGate.settingsURL(forPermission: "unknown") == nil, "fn-gate-permission-deep-links-target-the-right-settings-pane")
    try check(FnGate.dwellSeconds(forText: "短") >= 2.5
           && FnGate.dwellSeconds(forText: String(repeating: "字", count: 200)) <= 6.5
           && FnGate.dwellSeconds(forText: String(repeating: "字", count: 200)) > FnGate.dwellSeconds(forText: "短"), "fn-gate-dwell-scales-with-length-within-bounds")
    for (kind, key, anchor) in [("accessibility","accessibility","Privacy_Accessibility"),
                               ("input","inputMonitoring","Privacy_ListenEvent"),
                               ("inputMonitoring","inputMonitoring","Privacy_ListenEvent")] {
        try check(FnGate.permissionAction(kind:kind,preview:false,microphone:.authorized) == .settings(key), "route-" + kind)
        try check(FnGate.permissionAction(kind:kind,preview:true,microphone:.authorized) == nil, "restricted-" + kind)
        var targets: [URL] = []
        try FnGate.openSettings(forPermission:key) { targets.append($0); return true }
        try check(targets.map(\.absoluteString) == ["x-apple.systempreferences:com.apple.preference.security?" + anchor], "pane-" + kind)
        var failure = ""
        do { try FnGate.openSettings(forPermission:key) { _ in false } } catch let error as ZiError { failure = error.message }
        try check(failure.contains(FnGate.permissionNames[key]!) && failure.contains("系统设置"),"failure-" + kind)
    }
    try check(FnGate.permissionAction(kind:"https://invalid.example",preview:false,microphone:.notDetermined) == nil, "reject-arbitrary-input")
    try check(FnGate.permissionAction(kind:"microphone",preview:false,microphone:.notDetermined) == .requestMicrophone, "microphone-first")
    try check(FnGate.permissionAction(kind:"microphone",preview:false,microphone:.denied) == .settings("microphone"), "microphone-denied")
    try check(FnGate.permissionAction(kind:"microphone",preview:false,microphone:.authorized) == FnGate.PermissionAction.none, "microphone-granted")
    return passed
}
