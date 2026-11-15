import AppKit

@MainActor func recordingEscapeChecks(owner: ApplicationController) async throws -> [String] {
    var passed: [String] = []
    func check(_ ok: Bool, _ name: String) throws { guard ok else { throw ZiError("Esc取消检查失败："+name) }; passed.append(name) }
    // Construct events for the router only; never post keys to the OS.
    let monitor = ShortcutMonitor(); var accepted = 0; var combinations = [String]()
    monitor.bindings = ["dictation":["Cmd + Escape"]]
    monitor.onTrigger = { combinations.append($0) }
    monitor.onRecordingEscape = { accepted += 1; return true }
    func event(_ down: Bool, flags: CGEventFlags = [], repeatKey: Bool = false) {
        let event = CGEvent(keyboardEventSource:nil,virtualKey:53,keyDown:down)!
        event.flags=flags;event.setIntegerValueField(.keyboardEventAutorepeat,value:repeatKey ? 1 : 0)
        monitor.handle(type:down ? .keyDown : .keyUp,event:event)
    }
    event(true);event(true);event(true,repeatKey:true);event(false)
    try check(accepted == 1,"escape-single-press-repeat-and-release-cancel-only-once")
    event(true);event(false)
    try check(accepted == 2,"escape-fresh-press-is-accepted-after-release")
    for flags:CGEventFlags in [.maskCommand,.maskControl,.maskAlternate,.maskShift,.maskSecondaryFn] { event(true,flags:flags);event(false) }
    try check(accepted == 2 && combinations == ["dictation"],"escape-modifier-combinations-remain-separate-from-recording-cancel")
    monitor.stop()

    let store = try StateStore(directory:owner.store.directory.appendingPathComponent("public-escape-check"))
    let ui = try ApplicationController(store:store,credentialReader:{_ in nil})
    ui.buildWindow();ui.buildFloating();ui.window.orderOut(nil)
    defer {ui.hideRecordingHUD();ui.window.close()}
    let clipboard=NSPasteboard.general.changeCount
    for phase in ["starting","recording"] {
        var record=VoiceRecord();record.status="recording";record.startSource="shortcut"
        ui.current=record;ui.phase=phase;let before=ui.generation
        try check(ui.requestRecordingEscape(),"escape-accepted-during-"+phase)
        try await Task.sleep(nanoseconds:20_000_000)
        try check(ui.phase == "idle" && ui.generation == before+1 && ui.activeTask == nil && ui.current?.status == "cancelled" && ui.current?.cancelSource == "escape_key" && ui.current?.finalText.isEmpty == true,"escape-cancels-exact-task-without-transcription-or-delivery-"+phase)
        try check(ui.recordingHUD?.label.stringValue == "已取消录音" && ui.floating.isVisible && !ui.window.isVisible,"escape-short-notice-never-opens-home-"+phase)
        if let notice=ui.hudNoticeID {ui.finishHUDNotice(notice)}
        try check(!ui.floating.isVisible,"escape-notice-dismisses-"+phase)
    }
    for phase in ["idle","processing_asr","processing_text","delivering"] {
        ui.phase=phase;let before=ui.generation
        try check(!ui.requestRecordingEscape() && ui.generation == before,"escape-does-not-cancel-outside-recording-"+phase)
    }
    ui.phase="recording";ui.current=nil
    try check(!ui.requestRecordingEscape(),"escape-no-task-does-not-fabricate-cancelled-history")
    var old=VoiceRecord();old.status="recording";ui.current=old
    _ = ui.requestRecordingEscape()
    ui.generation += 1;var newer=VoiceRecord();newer.status="recording";ui.current=newer
    let ticket=ui.generation
    try await Task.sleep(nanoseconds:20_000_000)
    try check(ui.generation == ticket && ui.current?.id == newer.id && ui.phase == "recording","delayed-escape-never-cancels-a-new-recording")
    ui.phase="recording";_ = ui.requestRecordingEscape();ui.phase="processing_asr"
    try await Task.sleep(nanoseconds:20_000_000)
    try check(ui.phase == "processing_asr" && ui.generation == ticket,"escape-losing-stop-race-does-not-cancel-processing")
    try check(NSPasteboard.general.changeCount == clipboard && !ui.window.isVisible,"escape-never-writes-clipboard-or-opens-main-window")
    ui.phase="idle"
    return passed
}
