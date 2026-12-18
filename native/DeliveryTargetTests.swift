import AppKit

/// Exercise the real processing orchestration with public text and injected
/// target snapshots. Invalid PIDs guarantee no events reach a real editor.
@MainActor func deliveryTargetChecks(owner: ApplicationController) async throws -> [String] {
    var passed: [String] = []
    func check(_ value: Bool, _ name: String) throws {
        guard value else { throw ZiError("交付目标检查失败：" + name) }
        passed.append(name)
    }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FixtureProtocol.self]
    let store = try StateStore(directory: owner.store.directory.appendingPathComponent("delivery-target-fixtures"))
    let ui = try ApplicationController(store: store, services: ModelServices(configuration: configuration), credentialReader: { _ in nil })
    ui.buildWindow(); ui.buildFloating(); ui.window.orderOut(nil)
    defer {
        ui.translationPanel.close(); ui.compactResult?.close(); ui.resultCard?.close(); ui.failureRecovery?.close()
        ui.deliveryRecovery?.close(); ui.floating.close(); ui.window.close()
        ui.services.cancel(); FixtureProtocol.route = "success"
    }
    var preferences = store.state.preferences
    preferences.localDictation = false; preferences.text = ServiceConfig(provider: "none")
    preferences.asr = ServiceConfig(provider: "apple")
    preferences.useDictionary = false; preferences.learnDictionary = false
    store.state.preferences = preferences
    let url = store.directory.appendingPathComponent("unused-public-fixture.wav")
    func field(_ name: String) -> FocusTarget {
        FocusTarget(pid: -1, application: name, bundleIdentifier: "fixture." + name,
                    element: AXUIElementCreateApplication(-1), selectedText: "公开选区",
                    selection: NSRange(location: 1, length: 4), role: "AXTextArea", subrole: "", webEditor: false)
    }
    let old = field("old"), latest = field("latest")
    func record(_ mode: String = "dictation") -> VoiceRecord {
        var value = VoiceRecord(); value.mode = mode; value.startSource = "shortcut"
        value.rawText = "公开输入测试。"
        value.asrRun = ModelRun(provider: "fixture", endpoint: "local", configuredModel: "fixture", requestedModel: "fixture", reportedModel: nil, status: "success", elapsedMs: nil)
        value.targetApplication = old.application; value.targetMetadata = old.metadata
        return value
    }
    func saved(_ value: VoiceRecord) -> VoiceRecord? { store.state.records.first { $0.id == value.id } }
    func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        throw ZiError("测试未进入预期等待阶段")
    }
    let clipboard = NSPasteboard.general.changeCount
    var captures = 0, capturedAfterProcessing = false
    var currentField: FocusTarget? = latest
    func capture() -> FocusTarget? {
        captures += 1
        capturedAfterProcessing = ui.phase == "delivering" && ui.current?.finalText.isEmpty == false
        return currentField
    }

    // No field at start, then a field becomes available during recording.
    var fromNoField = record(); fromNoField.targetApplication = "结果卡片"; fromNoField.targetMetadata = nil
    ui.target = nil; ui.current = fromNoField
    await ui.process(record: fromNoField, url: url, preferences: preferences, ticket: ui.generation, captureDeliveryTarget: capture)
    try check(captures == 1 && capturedAfterProcessing && ui.target === latest && saved(fromNoField)?.targetApplication == latest.application,
              "delivery-target-appearing-after-recording-start-is-selected-once-at-delivery")

    // A held recognition result lets the fixture change focus during Thinking.
    var recognizing = record(); recognizing.rawText = ""; recognizing.asrRun = nil
    ui.target = old; ui.current = recognizing; currentField = old; captures = 0
    let live = AppleSpeechSession(recognizer: nil, locale: "zh-CN", terms: [])
    let recognitionTask = Task { @MainActor in
        await ui.process(record: recognizing, url: url, preferences: preferences, ticket: ui.generation, liveApple: live, captureDeliveryTarget: capture)
    }
    try await waitUntil { live.hasEndedAudio }
    try check(captures == 0, "delivery-target-is-not-locked-while-recognition-is-pending")
    currentField = latest; live.receive(text: "公开识别结果。", final: true, failed: false)
    await recognitionTask.value
    try check(captures == 1 && capturedAfterProcessing && ui.target === latest && saved(recognizing)?.targetMetadata?["bundleIdentifier"] == latest.bundleIdentifier,
              "delivery-target-switch-during-recognition-updates-target-and-history")

    // Exercise the real async text-service boundary, without network traffic.
    var refinedPreferences = preferences
    refinedPreferences.text = ServiceConfig(provider: "remote", endpoint: "https://public-fixture.invalid/v1", model: "fixture", allowRemote: true)
    FixtureProtocol.route = "slow"
    let refining = record(); ui.target = old; ui.current = refining; currentField = old; captures = 0
    let textTask = Task { @MainActor in
        await ui.process(record: refining, url: url, preferences: refinedPreferences, ticket: ui.generation, captureDeliveryTarget: capture)
    }
    try await waitUntil { ui.phase == "processing_text" }
    try check(captures == 0, "delivery-target-is-not-locked-while-refinement-is-pending")
    currentField = latest; await textTask.value; FixtureProtocol.route = "success"
    try check(captures == 1 && capturedAfterProcessing && saved(refining)?.textRun?.status == "success" && saved(refining)?.targetApplication == latest.application,
              "delivery-target-switch-during-refinement-selects-final-current-field")
    try check(saved(refining)?.deliveryRun?.method == "none" && saved(refining)?.delivery == "card",
              "delivery-target-selection-does-not-bypass-existing-focus-guards")

    // A disappeared field clears old state; it must not paste into the old app.
    let missing = record(); ui.target = old; ui.current = missing; currentField = nil; captures = 0
    await ui.process(record: missing, url: url, preferences: preferences, ticket: ui.generation, captureDeliveryTarget: capture)
    try check(captures == 1 && ui.target == nil && saved(missing)?.targetMetadata == nil && saved(missing)?.targetApplication == "结果卡片" && saved(missing)?.deliveryRun?.reason == "no_target",
              "delivery-target-missing-at-completion-clears-stale-target-and-metadata")
    try check(ui.compactResult?.window?.isVisible == true && saved(missing)?.finalText == missing.rawText && !ui.window.isVisible,
              "delivery-target-missing-preserves-existing-copy-card-and-complete-result")

    // Retry preview and other modes must not adopt a newly focused destination.
    let retry = record(); ui.target = old; ui.current = retry; currentField = latest; captures = 0
    await ui.process(record: retry, url: url, preferences: preferences, ticket: ui.generation, recoveryPreview: true, captureDeliveryTarget: capture)
    try check(captures == 0 && ui.target === old && saved(retry)?.deliveryRun?.reason == "retry_preview",
              "delivery-target-retry-preview-never-recaptures-or-automatically-pastes")
    for mode in ["translation", "command", "ask"] {
        let other = record(mode)
        FixtureProtocol.route = mode == "translation" ? "translation" : "success"
        if mode == "translation" {try check(TranslationRoute.identify(other.rawText)==TranslationRoute.zh,"chinese-full-stop-never-requests-manual-direction")}
        ui.target = old; ui.current = other; captures = 0
        await ui.process(record: other, url: url, preferences: refinedPreferences, ticket: ui.generation, captureDeliveryTarget: capture)
        try check(captures == 0 && ui.target === old && saved(other)?.status == "completed" && saved(other)?.targetApplication == old.application,
                  "delivery-target-preserves-existing-target-policy-" + mode)
    }

    let obsolete = record(); ui.current = obsolete; captures = 0
    await ui.process(record: obsolete, url: url, preferences: preferences, ticket: ui.generation - 1, captureDeliveryTarget: capture)
    try check(captures == 0 && saved(obsolete) == nil, "delivery-target-obsolete-task-does-not-capture-or-deliver")
    for cancel in [false, true] {
        var pending = record(); pending.rawText = ""; pending.asrRun = nil
        ui.current = pending; captures = 0
        let pendingLive = AppleSpeechSession(recognizer: nil, locale: "zh-CN", terms: [])
        let ticket = ui.generation
        let task = Task { @MainActor in
            await ui.process(record: pending, url: url, preferences: preferences, ticket: ticket, liveApple: pendingLive, captureDeliveryTarget: capture)
        }
        try await waitUntil { pendingLive.hasEndedAudio }
        if cancel { task.cancel() }
        else { ui.generation += 1; pendingLive.receive(text: "过期结果。", final: true, failed: false) }
        await task.value
        try check(captures == 0 && saved(pending)?.deliveryRun == nil,
                  "delivery-target-invalidated-during-processing-does-not-capture-\(cancel)")
    }
    try check(NSPasteboard.general.changeCount == clipboard, "delivery-target-fixtures-never-write-the-system-clipboard")
    return passed
}
