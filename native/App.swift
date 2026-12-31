import Carbon.HIToolbox
import AppKit
import WebKit
import AVFoundation
import Speech
import ServiceManagement

// A web edit, once submitted, cannot be rolled back by cancelling the ASR task.
// Keep cancellation closed until the one-shot reply has been accounted for.
@MainActor final class LocalFieldCommit {
    private(set) var pending = false
    func submit(timeout:TimeInterval = 3,
                send: (@escaping @MainActor (String?) -> Void) -> Void) async -> String? {
        guard !pending, !Task.isCancelled else { return nil }
        pending = true
        defer { pending = false }
        return await withCheckedContinuation { continuation in
            var resolved = false
            let finish: @MainActor (String?) -> Void = { value in
                guard !resolved else { return }
                resolved = true
                continuation.resume(returning:value)
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+timeout) { finish(nil) }
            send(finish)
        }
    }
}

@MainActor final class ApplicationController: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSMenuItemValidation, WKScriptMessageHandlerWithReply, WKNavigationDelegate {
    let store: StateStore
    private let identityBrowser=IdentityBrowser()
    private var sync:AccountSync?
    var accountReadyForUpdate:Bool { sync?.canSwitchVersion != false }
    let recorder = Recorder()
    let services: ModelServices
    let localText = LocalTextRuntime()
    var firstRun: FirstRunSetup?
    let credentialReader: (String) -> String?
    let sessionCredentials: SessionCredentials
    var credentialPresence: [String: Bool]
    let shortcuts = ShortcutMonitor()
    let publicPairShortcuts = ShortcutMonitor()
    var publicPairProbe: PublicASRPairProbe?
    let shortcutCapture = ShortcutCapture()
    var shortcutCaptureID: String?
    private var mainWindowOpen = false
    private var recordingRequestedAt: Double?
    private func checkpoint(_ row:VoiceRecord) {
        let ticket = generation
        store.checkpoint(row) { [weak self] error in
            guard let self, self.generation == ticket, self.current?.id == row.id, self.phase != "idle" else { return }
            self.lastMessage = "录音进度暂存失败，完成时将再次保存。"
            self.sendProgress()
        }
    }
    var window: NSWindow!
    var web: WKWebView!
    var statusItem: NSStatusItem!
    var microphoneMenu: NSMenu?
    var floating: NSPanel!
    var recordingHUD: RecordingHUD!
    var blockedNoticePanel: BlockedNoticePanel?
    var shortcutRecoveryTask: Task<Void, Never>?
    var resultCard: ResultCard?
    private var visibleTranslation: TranslationPanel?
    var translationPanel: TranslationPanel {
        if let existing = visibleTranslation { return existing }
        let panel = TranslationPanel()
        visibleTranslation = panel
        return panel
    }
    var compactResult: CompactResultPanel?
    var deliveryRecovery: DeliveryRecoveryPanel?
    var failureRecovery: FailureRecoveryPanel?
    var dictionaryNotice: CompactResultPanel?
    let dictionaryLearner=DictionaryLearningCoordinator()
    let editObserver=ExpressionWatch()
    private var dictionaryFeedback=""
    // Transient feedback only. Never log or persist editor contents.
    private var styleFeedback = ""
    private var styleHintsSent: [String] = []
    var dictionaryNoticeTask:Task<Void,Never>?
    var appleSession: (any AppleRecognitionSession)?
    var current: VoiceRecord?
    // Do not expose a generic web editing bridge. Only the bundled main page
    // can consume a one-use recording ID; the page never returns field contents.
    private let localCommit = LocalFieldCommit()
    private var localRecording: String?
    private var localPageReady: Bool {
        guard let window, let web, NSApp.isActive, window.isKeyWindow, window.isVisible,
              !window.isMiniaturized, web.window === window, !IsSecureEventInputEnabled(),
              let page = Bundle.main.url(forResource:"index",withExtension:"html",subdirectory:"web")
        else { return false }
        return web.url?.standardizedFileURL == page.standardizedFileURL
    }
    private func armLocalField(_ record: VoiceRecord) {
        localRecording = nil
        guard record.mode == "dictation", !ZiVoicePaths.isPreviewBuild, localPageReady else { return }
        let id = record.id
        localRecording = id
        web.callAsyncJavaScript("return localDictation.arm(token)", arguments:["token":id],
                                in:nil, in:.page) { [weak self] result in
            guard let self, self.localRecording == id else { return }
            if case .success(let value) = result, value as? Bool == false { self.localRecording = nil }
        }
    }
    private func insertLocal(_ text:String, id:String) async -> TextDeliveryResult {
        let blocked = TextDeliveryResult(status:"card",method:"none",reason:"local_focus_changed")
        guard localRecording == id, localPageReady, current?.id == id, phase == "delivering",
              !Task.isCancelled else { return blocked }
        localRecording = nil
        let status = await localCommit.submit { finish in
            web.callAsyncJavaScript("return Date.now() <= expires ? localDictation.insert(token, text) : 'blocked'",
                                    arguments:["token":id,"text":text,"expires":Date().addingTimeInterval(2).timeIntervalSince1970*1000], in:nil, in:.page) { result in
                switch result {
                case .success(let value): finish(value as? String)
                case .failure: finish(nil)
                }
            }
        }
        switch status {
        case "inserted": return TextDeliveryResult(status:"inserted",method:"local_field",reason:"local_field_verified")
        case "blocked": return blocked
        default: return TextDeliveryResult(status:"unconfirmed",method:"local_field",reason:"local_readback_unknown")
        }
    }
    var target: FocusTarget?
    var activeTask: Task<Void, Never>?
    let updates = ReleaseUpdates()
    var switchInputReady: Bool {
        let microphone = store.state.preferences.microphone
        return visibleDevices.contains { $0.input && (microphone == "auto" || String($0.id) == microphone) }
    }
    var canSwitchVersion: Bool { safeToExitForUpdate && switchInputReady }
    private var safeToExitForUpdate: Bool {
        phase == "idle" && !askingForMic && !shortcutCapture.isActive && accountReadyForUpdate &&
        !TemporaryPasteboard.hasPendingRestores && !updates.restarting &&
        firstRun?.preparing == false && ![compactResult?.window, resultCard?.window,
            visibleTranslation?.window, failureRecovery?.window, deliveryRecovery?.window].contains { $0?.isVisible == true }
    }
    var phase = "idle" { didSet { if oldValue != phase { updates.activityChanged(); if phase=="idle" {sync?.wake()} } } }
    var generation = 0
    var sessionPreferences: Preferences?
    var connectionStates: [String: String] = [:]
    var probeRequests: [String: UUID] = [:]
    var lastMessage = ""
    var hudNoticeID: UUID?
    var audioStatus = "尚未处理录音"
    private var askingForMic=false
    var asrDiagnosticArmed = false
    var asrDiagnosticRecordID: String?
    let loginItem = LoginItemController()
    var loginItemState: LoginItemState?
    let recordings: URL
    var appVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "开发构建" }
    init(store: StateStore, services: ModelServices = ModelServices(), credentialReader: @escaping (String) -> String? = Credentials.read) throws {
        self.store = store; self.services = services; self.credentialReader = credentialReader
        sessionCredentials = SessionCredentials(reader: credentialReader); credentialPresence = ZiVoicePaths.isPreviewBuild ? ["asr":false,"text":false] : ["asr": Credentials.has("asr"), "text": Credentials.has("text")]
        recordings = store.directory.appendingPathComponent("Recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        super.init()
        var dirty = !FileManager.default.fileExists(atPath:store.file.path) || ZiVoicePaths.isPreviewBuild
        let names = (try? FileManager.default.contentsOfDirectory(atPath:recordings.path)).map { Set($0.map { $0.lowercased() }) }
        for i in store.state.records.indices {
            let discard = (store.state.records[i].audioRetention ?? store.state.preferences.audioRetention) == "discard"
            if discard {
                let id = store.state.records[i].id.lowercased()
                if names?.contains(id + ".caf") != false || names?.contains(id + ".wav") != false { removeAudio(store.state.records[i]) }
                if store.state.records[i].audioPath != nil { store.state.records[i].audioPath = nil; dirty = true }
            }
            if ["starting", "recording", "processing_asr", "processing_text", "delivering"].contains(store.state.records[i].status) {
                dirty = true
                store.state.records[i].status = "interrupted"
                store.state.records[i].error = discard ? "上次应用退出中断此任务，临时录音已按保留策略清理。" : "上次应用退出中断此任务；若录音完整，可重试。"
            }
        }
        if dirty { try store.save() } else { store.primeHistory() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        let background = ZiVoicePaths.quietUpgrade || LoginItemController.backgroundLaunch(event:NSAppleEventManager.shared().currentAppleEvent)
        ZiVoiceBrand.installApplicationIcon()
        updateActivationPolicy()
        NSApp.appearance = NSAppearance(named: store.state.preferences.theme == "dark" ? .darkAqua : .aqua)
        sync=AccountSync.configured(store)
        sync?.idle={ [weak self] in self?.phase=="idle" && self?.editObserver.observing==false }
        sync?.changed={ [weak self] in self?.broadcast() }
        sync?.authorize={ [weak self] url in
            guard let self else{throw SyncFailure.offline}
            self.identityBrowser.window=self.window
            return try await self.identityBrowser.authorize(url)
        }
        sync?.confirmOwner = {
            try await BindOwnerConfirmation.verify()
        }
        sync?.activate()
        buildMainMenu(); buildWindow(); buildStatusMenu(); buildFloating()
        localText.onChange = { [weak self] in self?.broadcast() }
        services.onASRStateChange = { [weak self] in self?.broadcast() }
        if ZiVoicePaths.isSelfUsePackage {
            firstRun = FirstRunSetup(owner:self); firstRun?.onChange = { [weak self] in self?.broadcast() }
            if firstRun?.automaticallyRequired == true {
                let needsB3 = store.state.preferences.localDictation == true && !LocalTextModel.available
                if !ZiVoicePaths.isPreviewBuild && !background && (store.state.needsAutomaticLocalSetup == true || needsB3) {
                    firstRun?.visible = true
                    firstRun?.start()
                } else {
                    // Model setup can already be saved when macOS asks to relaunch for access.
                    // Reuse local models and resume the guide without running the downloader.
                    if !background, !ZiVoicePaths.isPreviewBuild, let setup = firstRun,
                       !FnGate.missingPermissions(setup.permissions).isEmpty {
                        setup.visible = true
                    }
                    firstRun?.startExistingOnly()
                }
            }
        } else {
            if store.state.preferences.localDictation == true { localText.warm() }
            services.warmASR(store.state.preferences.asr)
        }
        shortcuts.bindings = store.state.preferences.shortcuts
        shortcuts.onTrigger = { [weak self] mode in Task { @MainActor in guard self?.shortcutCapture.isActive == false else { return }; await self?.toggle(mode: mode, source:"shortcut") } }
        shortcuts.onPlainReturn = { [weak self] in self?.editObserver.plainReturn() }
        shortcuts.onContextLost = { [weak self] in
            self?.editObserver.loseContext()
            self?.dictionaryLearner.stop()
        }
        shortcuts.onRecordingEscape = { [weak self] in
            // ShortcutMonitor's tap is installed on the main run loop.
            MainActor.assumeIsolated {
                guard let self, !self.shortcutCapture.isActive else { return false }
                return self.visibleTranslation?.requestEscape() == true || self.requestRecordingEscape()
            }
        }
        startShortcutListening()
        let pairFlags = (ZiVoicePaths.isPreviewBuild ? [] : ["--public-asr-pair-test","--public-asr-source-pair-test"]).filter { CommandLine.arguments.contains($0) }
        if let flag = pairFlags.first, let index = CommandLine.arguments.firstIndex(of:flag), index+1 < CommandLine.arguments.count {
            do {
                guard pairFlags.count == 1, CommandLine.arguments.filter({$0 == flag}).count == 1 else { throw ZiError("公开测试入口重复，未启用采样。") }
                guard !shortcuts.bindings.values.flatMap({$0}).contains(PublicASRPairProbe.shortcut) else { throw ZiError("公开测试快捷键与已有设置冲突，未启用采样。") }
                publicPairProbe = try PublicASRPairProbe(directory:URL(fileURLWithPath:CommandLine.arguments[index+1]).standardizedFileURL,retainsOriginal:flag == "--public-asr-source-pair-test")
                publicPairShortcuts.bindings = ["public_pair":[PublicASRPairProbe.shortcut]]
                publicPairShortcuts.onTrigger = { [weak self] _ in Task { @MainActor in
                    guard let self, !self.shortcutCapture.isActive, let probe = self.publicPairProbe else { return }
                    if self.phase == "recording", self.current?.startSource == probe.sourceName { await self.stopRun(source:probe.sourceName) }
                    else if self.phase == "idle", probe.canReserve() { await self.toggle(mode:"dictation",source:probe.sourceName) }
                } }
                _ = publicPairShortcuts.start()
            } catch { publicPairProbe = nil; fputs("Public pair test not enabled: \(error.localizedDescription)\n",stderr) }
        }
        recorder.onLevel = { [weak self] value in self?.recordingHUD?.updateLevel(value) }
        recorder.onReady = { [weak self] in
            guard let self, self.phase == "starting" else { return }
            if let start = self.recordingRequestedAt {
                self.current?.timingMs?["recordingReady"] = Int((ProcessInfo.processInfo.systemUptime-start)*1000)
            }
            self.setPhase("recording")
            if let prefs = self.sessionPreferences, let current = self.current,
               LocalTextModel.usesLocal(prefs,mode:current.mode), current.refinementLevel == "natural" {
                let ticket = self.generation
                self.localText.prepareDictationPrefix { [weak self] in
                    self?.generation == ticket && self?.phase == "recording"
                }
            }
            if let current = self.current { self.checkpoint(current) }
        }
        recorder.onFailure = { [weak self] message in self?.captureFailed(message) }
        loginItemState = loginItem.snapshot
        if !background { showWindow() }
        updates.schedule()
        if ZiVoicePaths.quietUpgrade {
            Task { @MainActor [weak self] in await self?.confirmStartup() }
        }
    }

    private func confirmStartup() async {
        let mode = ZiVoicePaths.upgradeMode
        let start = ProcessInfo.processInfo.systemUptime
        var reason = UpgradeBlock.startup
        while true {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let loginReady = sync?.restoredForUpgrade ?? (store.state.syncLedger == nil)
            let block = UpgradeBlock.first(
                login: loginReady ? nil : (sync?.loginBlock ?? .account),
                shortcuts: shortcuts.readiness, permission: CGPreflightListenEventAccess(), recording: fnGateBlockage?.reason,
                models: firstRun?.modelsReady == true || firstRun?.automaticallyRequired == false,
                input: switchInputReady, music: ZiVoicePaths.protectsMusic, daily: !ZiVoicePaths.isPreviewBuild)
            guard let block else {
                let shadow = "ZiVoiceShadow enabled=\(store.state.preferences.styleLearningEnabled) apply=false review=false\n"
                FileHandle.standardError.write(Data((shadow + "ZiVoiceReady input=true music=true daily=true\n").utf8))
                return
            }
            reason = block
            let limit = mode.startupSeconds(asked: sync?.askedForUpgradeLogin == true)
            if (!loginReady && sync?.loginBlock != nil) || ProcessInfo.processInfo.systemUptime - start >= Double(limit) { break }
        }
        reason.report()
        // Older helpers cannot explain a rollback and stop waiting after 60s.
        if mode == .legacy && reason != .declined {
            _ = await UpgradeNotice(failure: reason).present(seconds: 7) { true }
        }
        for _ in 0..<10 {
            if safeToExitForUpdate && !window.isVisible && !NSApp.isActive {
                NSApp.terminate(nil)
                return
            }
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
    }
    func application(_ application: NSApplication,open urls:[URL]) {
        guard urls.count==1,let url=urls.first,url.scheme=="com.zivoice.desktop" else{return}
        Task { @MainActor [weak self] in await self?.sync?.acceptLink(url) }
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        sync?.wake()
        if mainWindowOpen, window?.isMiniaturized == true {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
        }
        firstRun?.refreshPermissions(); loginItemState = loginItem.snapshot; recheckListeningAfterActivation(); broadcast() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !mainWindowOpen || window.isMiniaturized || !flag { showWindow() }
        return false
    }
    func buildMainMenu() {
        let menu = NSMenu(), appItem = NSMenuItem(), appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 ZiVoice", action: #selector(about), keyEquivalent: "")
        appMenu.addItem(withTitle: "设置…", action: #selector(openSettings), keyEquivalent: ",")
        appMenu.addItem(.separator()); appMenu.addItem(withTitle: "隐藏 ZiVoice", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 ZiVoice", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu; menu.addItem(appItem)
        let edit = NSMenuItem(), editMenu = NSMenu(title: "编辑")
        for (title, action, key) in [("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] { editMenu.addItem(withTitle: title, action: Selector(action), keyEquivalent: key) }
        edit.submenu = editMenu; menu.addItem(edit); NSApp.mainMenu = menu
    }
    static func makeMainWindow() -> NSWindow {
        // Keep the native drag region above the web view and its editable controls.
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1080,height:750),
                              styleMask:[.titled,.closable,.miniaturizable,.resizable],
                              backing:.buffered,defer:false)
        window.isMovable = true
        window.isMovableByWindowBackground = false
        return window
    }
    func buildWindow() {
        let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
        config.userContentController.addScriptMessageHandler(self, contentWorld: .page, name: "native")
        if ProcessInfo.processInfo.environment["ZIVOICE_DEV"] == "1" { config.preferences.setValue(true, forKey: "developerExtrasEnabled") }
        web = WKWebView(frame: .zero, configuration: config); web.navigationDelegate = self
        window = Self.makeMainWindow()
        window.title = ZiVoicePaths.isPreviewBuild ? "ZiVoice 音乐保护试用版" : "ZiVoice"; window.titleVisibility = .visible
        window.delegate = self
        window.minSize = NSSize(width: 760, height: 580); window.contentView = web; window.center(); window.isReleasedWhenClosed = false
        guard let url = Bundle.main.url(forResource: "index", withExtension: "html", subdirectory: "web") else { lastMessage = "界面资源缺失，请重新构建。"; return }
        web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
    }
    func buildFloating() {
        floating = RecordingPanel(contentRect: NSRect(x: 0, y: 0, width: 140, height: 58), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        floating.level = .floating; floating.isFloatingPanel = true; floating.hidesOnDeactivate = false; floating.titleVisibility = .hidden; floating.titlebarAppearsTransparent = true; floating.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        floating.isOpaque = false; floating.backgroundColor = .clear; floating.hasShadow = false
        recordingHUD = RecordingHUD(target: self, stop: #selector(stopPressed), cancel: #selector(cancelPressed(_:)))
        floating.contentView = recordingHUD
    }
    func buildStatusMenu() {
        if statusItem == nil { statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength) }
        statusItem.button?.image = ZiVoiceBrand.menuIcon()
        statusItem.button?.setAccessibilityLabel("ZiVoice"); statusItem.button?.toolTip = "ZiVoice"
        let menu = NSMenu()
        func item(_ title: String, _ action: Selector, _ key: String = "") { let row = NSMenuItem(title: title, action: action, keyEquivalent: key); row.target = self; menu.addItem(row) }
        item("打开 ZiVoice 主页", #selector(openHome)); item("显示历史记录", #selector(openHistory)); item("复制最近转写", #selector(copyLatestTranscription)); item("将词汇添加到词典", #selector(addDictionaryTerm)); menu.addItem(.separator())
        let recheck = NSMenuItem(title: "重新检查录音准备", action: #selector(recheckReadinessPressed), keyEquivalent: ""); recheck.target = self; recheck.tag = 9001; menu.addItem(recheck)
        item("开始 / 结束口述", #selector(dictationPressed));
        if !ZiVoicePaths.isPreviewBuild { item("开始 / 结束翻译", #selector(translationPressed)); item("开始 / 结束问答", #selector(askPressed)); }
        item("取消当前任务", #selector(cancelPressed(_:))); item("设置…", #selector(openSettings), ",")
        let mic = NSMenuItem(title: "选择麦克风", action: nil, keyEquivalent: ""), sub = NSMenu()
        microphoneMenu = sub; sub.delegate = self; populateMicrophoneMenu(sub, devices: visibleDevices)
        mic.submenu = sub; menu.addItem(mic); menu.addItem(.separator()); let version = NSMenuItem(title: "ZiVoice \(appVersion)", action: nil, keyEquivalent: ""); version.isEnabled = false; menu.addItem(version); updates.attach(self,menu); item("退出 ZiVoice", #selector(quit), "q"); menu.delegate = self; statusItem.menu = menu
    }
    func populateMicrophoneMenu(_ sub: NSMenu, devices: [AudioDevice]) {
        sub.removeAllItems()
        let automatic = NSMenuItem(title: store.state.preferences.preferBuiltIn ? "自动检测（优先内置麦克风）" : "自动检测（系统默认）", action: #selector(selectMic(_:)), keyEquivalent: ""); automatic.target = self; automatic.representedObject = "auto"; automatic.state = store.state.preferences.microphone == "auto" ? .on : .off; sub.addItem(automatic)
        let inputs = devices.filter { $0.input }
        for device in inputs { let row = NSMenuItem(title: device.name, action: #selector(selectMic(_:)), keyEquivalent: ""); row.target = self; row.representedObject = String(device.id); row.state = store.state.preferences.microphone == String(device.id) ? .on : .off; sub.addItem(row) }
        if store.state.preferences.microphone != "auto", !inputs.contains(where: { String($0.id) == store.state.preferences.microphone }) {
            let unavailable = NSMenuItem(title: "已选麦克风不可用，请重新选择", action: nil, keyEquivalent: ""); unavailable.isEnabled = false; unavailable.state = .on; sub.addItem(unavailable)
        }
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === microphoneMenu { populateMicrophoneMenu(menu, devices: visibleDevices) }
        if menu === statusItem?.menu { rebuildReadinessMenuItems(menu); updates.refresh() }
    }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(copyLatestTranscription) { return phase == "idle" && latestTranscription != nil }
        if menuItem.action == #selector(cancelPressed(_:)) { return phase != "idle" && !localCommit.pending }
        if menuItem.action == #selector(selectMic(_:)) { return phase == "idle" }
        if [#selector(dictationPressed), #selector(translationPressed), #selector(askPressed)].contains(menuItem.action) { return phase == "idle" || phase == "recording" }
        return menuItem.action != nil
    }
    @objc func openHome() { navigate("home") }
    @objc func openHistory() { navigate("history") }
    @objc func openDictionary() { navigate("dictionary") }
    @objc func addDictionaryTerm() { navigate("dictionary"); emit(["type": "addTerm"]) }
    var latestTranscription: VoiceRecord? {
        store.state.records.filter { !$0.deleted && $0.mode == "dictation" && $0.status == "completed" && $0.asrRun?.status != "review" && !$0.finalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .max { $0.createdAt < $1.createdAt }
    }
    @objc func copyLatestTranscription() {
        guard phase == "idle", let record = latestTranscription else { return }
        do {
            try HistoryCopy.write(record)
            showTransientNotice("已复制最近转写")
        } catch {
            showTransientNotice("复制失败")
            report(error)
        }
    }
    static func dictationCopyTitle(_ outcome: TextDeliveryResult, record: VoiceRecord) -> String? {
        guard record.mode == "dictation", !record.deleted,
              !record.finalText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return nil }
        switch outcome.status {
        case "card": return "复制最后的转录"
        case "dispatched" where outcome.offerCopy: return "请先检查原输入框"
        case "unconfirmed": return "请先检查原输入框"
        default: return nil
        }
    }
    @objc func openSettings() { showWindow(); emit(["type": "settings", "tab": "设置"]) }
    @objc func about() { showWindow(); emit(["type": "settings", "tab": "关于"]) }
    @objc func checkUpdates() { updates.check(manual:true) }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func dictationPressed() { Task { await toggle(mode: "dictation", source:"menu") } }
    @objc func translationPressed() { Task { await toggle(mode: "translation", source:"menu") } }
    @objc func askPressed() { Task { await toggle(mode: "ask", source:"menu") } }
    @objc func stopPressed() { Task { await stopRun(source:"hud_finish") } }
    @objc func cancelPressed(_ sender: Any?) { cancelRun(source:sender is NSMenuItem ? "menu_cancel" : "hud_cancel") }
    func saveMicrophoneSelection(_ id: String) throws {
        guard phase == "idle" else { throw ZiError("请在当前任务结束后修改麦克风。") }
        guard id == "auto" || visibleDevices.contains(where: { $0.input && String($0.id) == id }) else { throw ZiError("选择的麦克风已不可用，请重新选择。") }
        let previous = store.state.preferences.microphone; store.state.preferences.microphone = id
        do { try store.save() } catch { store.state.preferences.microphone = previous; throw error }
    }
    @objc func selectMic(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        do { try saveMicrophoneSelection(id); buildStatusMenu(); broadcast() } catch { report(error) }
    }
    private func updateActivationPolicy() {
        let policy: NSApplication.ActivationPolicy = mainWindowOpen || store.state.preferences.showDock ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }
    func showWindow() {
        let reopening = !mainWindowOpen
        mainWindowOpen = true
        if reopening && web?.url != nil { broadcast() }
        updateActivationPolicy()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === window else { return }
        mainWindowOpen = false
        updateActivationPolicy()
    }
    func navigate(_ page: String) { showWindow(); emit(["type": "navigate", "page": page]) }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func windowDidResignKey(_ notification: Notification) { endShortcutCapture(notify: true) }
    func endShortcutCapture(notify: Bool = false) {
        guard shortcutCapture.isActive else { return }
        let requestID = shortcutCaptureID ?? ""; shortcutCaptureID = nil
        shortcutCapture.stop(); startShortcutListening()
        if notify { emit(["type": "shortcutCaptured", "value": NSNull(), "requestID": requestID]) }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if phase != "idle" { let alert = NSAlert(); alert.messageText = "当前任务尚未完成"; alert.informativeText = "退出将取消当前任务。按已选择策略，本次失败临时录音在退出时清理；文字历史仍保留。"; alert.addButton(withTitle: "继续任务"); alert.addButton(withTitle: "退出并取消"); if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel } }
        updates.shutdown()
        shortcutRecoveryTask?.cancel(); shortcutRecoveryTask = nil
        firstRun?.stop(); shortcutCapture.stop(); cancelRun(source:"application_exit"); shortcuts.stop(); publicPairShortcuts.stop(); recorder.cancel(); localText.stop(); stopDictionaryLearning(); stopStyleLearning()
        target?.finishPaste(confirmed:false)
        for i in store.state.records.indices where (store.state.records[i].audioRetention ?? store.state.preferences.audioRetention) == "discard" { removeAudio(store.state.records[i]); store.state.records[i].audioPath = nil }
        try? store.save()
        if TemporaryPasteboard.hasPendingRestores {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.6) { TemporaryPasteboard.finishPendingRestores(); sender.reply(toApplicationShouldTerminate:true) }
            return .terminateLater
        }
        return .terminateNow
    }
    private func hasRetryText(_ record: VoiceRecord) -> Bool {
        record.mode == "dictation" && !record.rawText.isEmpty && record.asrRun?.status == "success"
    }
    private func retryFromAudio(_ record: VoiceRecord, _ options: RecognitionAudioOptions) -> Bool {
        guard ZiVoicePaths.protectsMusic, hasRetryText(record), (record.recognitionAudioLabel ?? RecognitionAudioOptions().label) != options.label,
              let path=record.audioPath else { return false }
        return FileManager.default.fileExists(atPath:path)
    }
    private func canRetry(_ record: VoiceRecord) -> Bool {
        guard !record.deleted, record.mode != "command", ["failed", "interrupted"].contains(record.status) else { return false }
        if hasRetryText(record) { return true }
        guard let path = record.audioPath else { return false }
        var directory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath:path,isDirectory:&directory), !directory.boolValue,
              let audio = try? AVAudioFile(forReading:URL(fileURLWithPath:path)), audio.processingFormat.sampleRate > 0 else { return false }
        return Double(audio.length) / audio.processingFormat.sampleRate >= 0.25
    }
    private var visibleDevices: [AudioDevice] {
        Hardware.devices().map { device in
            var result=device
            if ZiVoicePaths.protectsMusic && result.input { result.input=Hardware.musicSafeInput(result.id) }
            return result
        }
    }
    func snapshot() -> [String: Any] {
        let listening = shortcuts.readiness
        return ["account":sync?.snapshot ?? ["available":false], "release":updates.snapshot, "setup":firstRun?.snapshot ?? ["visible":false], "qwenASR": ["available":QwenASRModel.available,"directory":QwenASRModel.directory.path,"name":QwenASRModel.name,"status":services.qwenASRRuntime?.stateDescription ?? "未启动"], "asrDiagnosticArmed": asrDiagnosticArmed, "localText": ["available": LocalTextModel.available, "model": LocalTextModel.name, "status": localText.status], "loginItem": jsonObject(loginItemState ?? loginItem.snapshot), "temporaryMute": jsonObject(recorder.outputMute.result), "nativeRecordingHUD": true, "preferences": jsonObject(store.state.preferences), "records": jsonObject(store.state.records), "retryableRecordIDs": store.state.records.filter(canRetry).map(\.id), "terms": jsonObject(store.state.terms), "expression":store.memory.report(),"dictionaryFeedback":dictionaryFeedback,"styleFeedback":styleFeedback,"styleHintsSent":styleHintsSent, "styleReport": jsonObject(LocalStyleEngine.report(profile: store.effectiveStyleProfile, enabled: store.state.preferences.styleLearningEnabled)), "devices": jsonObject(visibleDevices), "phase": phase, "current": current.map { jsonObject($0) } ?? NSNull(), "message": lastMessage, "permissions": ["microphone": AVCaptureDevice.authorizationStatus(for: .audio).rawValue, "accessibility": AXIsProcessTrusted(), "inputMonitoring": CGPreflightListenEventAccess()], "shortcutsEnabled": listening.eventTap, "fnFallback": listening.fnFallback, "shortcutDefaults": Preferences().shortcuts, "appleSpeech": services.appleCapabilities(locale: store.state.preferences.locale), "credentials": credentialPresence, "connections": connectionStates, "version": appVersion, "audioTrial": ZiVoicePaths.isPreviewBuild, "musicProtection": ZiVoicePaths.protectsMusic, "audioProcessingStatus": audioStatus, "audioCapabilities": ["echoCancellation": false, "noiseSuppression": true, "automaticGain": true, "monitoring": false, "outputDeviceSelection": false], "dataDirectory": store.directory.path]
    }
    func emit(_ event: [String: Any]) { guard let data = try? JSONSerialization.data(withJSONObject: event), let string = String(data: data, encoding: .utf8) else { return }; web?.evaluateJavaScript("window.ZiVoiceNativeEvent && window.ZiVoiceNativeEvent(\(string))", completionHandler: nil) }
    func broadcast() {
        guard mainWindowOpen || window?.isVisible == true else { return }
        emit(["type":"state","state":snapshot()])
    }
    private func sendProgress() {
        guard mainWindowOpen || window?.isVisible == true else { return }
        emit(["type":"progress","phase":phase,"asrDiagnosticArmed":asrDiagnosticArmed,"current":current.map { jsonObject($0) } ?? NSNull(),
              "message":lastMessage, "temporaryMute":jsonObject(recorder.outputMute.result),
              "audioProcessingStatus":audioStatus])
    }
    func report(_ error: Error) { lastMessage = (error as? ZiError)?.message ?? "操作失败：\(error.localizedDescription)"; broadcast() }
    func setPhase(_ next: String) {
        if next != "idle" { hudNoticeID = nil }
        phase = next; if var record = current { record.status = next; current = record }
        recordingHUD?.update(phase: next, mode: current?.mode ?? "dictation")
        if next == "idle" { floating.orderOut(nil) } else {
            let point = NSEvent.mouseLocation
            let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main
            if let screen { floating.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - 70, y: screen.visibleFrame.minY - 4)) }
            floating.orderFrontRegardless()
        }; sendProgress()
    }
    func hideRecordingHUD() { hudNoticeID = nil; recordingHUD?.update(phase: "idle", mode: current?.mode ?? "dictation"); floating?.orderOut(nil) }
    func showNoSpeechNotice() {
        showTransientNotice("未听到有效语音")
    }
    func showTransientNotice(_ text: String) {
        guard let floating, let recordingHUD else { return }
        let ticket = UUID(); hudNoticeID = ticket
        recordingHUD.showNotice(text)
        let point = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main { floating.setFrameOrigin(NSPoint(x:screen.visibleFrame.midX-70,y:screen.visibleFrame.minY-4)) }
        floating.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline:.now()+1.8) { [weak self] in self?.finishHUDNotice(ticket) }
    }
    func finishHUDNotice(_ ticket: UUID) { guard phase == "idle", hudNoticeID == ticket else { return }; hideRecordingHUD() }
    func keepsExternalFocus(_ record: VoiceRecord?) -> Bool {
        guard let record else { return false }
        return record.mode != "ask" && (record.startSource == "shortcut" || record.targetMetadata != nil)
    }
    private func showCopyResult(_ record: VoiceRecord, title: String, uncertain:Bool=false) {
        let panel = compactResult ?? CompactResultPanel()
        compactResult = panel
        let note = record.refinement?.status == "model_direct" ? (record.processingNote ?? Self.recoveryWarning(record)) : Self.recoveryWarning(record)
        let caution = uncertain ? "请先检查原输入框，避免重复粘贴。" : nil
        let lines = [caution, note].compactMap { $0 }.filter { !$0.isEmpty }
        panel.configure(title:uncertain ? "转录完成" : title,body:record.finalText,closeOnSuccess:true,
                        note:lines.isEmpty ? nil : lines.joined(separator:"\n")) { [weak self] in
            guard let self, let saved = self.store.state.records.first(where: { $0.id == record.id && !$0.deleted }),
                  saved.mode == record.mode, saved.finalText == record.finalText else { throw ZiError("记录已变化，请到历史记录查看。") }
            try HistoryCopy.write(saved)
        }
        panel.present()
    }
    func presentDelivery(_ outcome: TextDeliveryResult, record: VoiceRecord) {
        deliveryRecovery?.close(); failureRecovery?.close()
        visibleTranslation?.close()
        guard !record.deleted else { return }
        if record.mode == "dictation" {
            compactResult?.close()
            guard !record.finalText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        }
        if let title = Self.dictationCopyTitle(outcome, record:record) {
            showCopyResult(record, title:title, uncertain:outcome.status != "card")
            return
        }
        if ["inserted","displayed","dispatched"].contains(outcome.status) { return }
        if outcome.status == "unconfirmed",record.mode != "ask",!record.finalText.isEmpty {
            let recovery=deliveryRecovery ?? DeliveryRecoveryPanel();deliveryRecovery=recovery
            recovery.present { [weak self] in
                guard let self,let saved=self.store.state.records.first(where:{$0.id == record.id}),!saved.deleted else {return}
                if saved.mode == "translation" { self.presentTranslation(saved); return }
                let panel=self.compactResult ?? CompactResultPanel();self.compactResult=panel
                panel.configure(title:"请先检查原输入框",body:saved.finalText,closeOnSuccess:true) { [weak self] in
                    guard let self,let latest=self.store.state.records.first(where:{$0.id == record.id}) else {throw ZiError("记录不存在。")}
                    try HistoryCopy.write(latest)
                };panel.present()
            }
            return
        }
        if record.mode == "translation", outcome.status == "card", !record.finalText.isEmpty {
            presentTranslation(record); return
        }
        if outcome.status == "card", outcome.reason == "retry_preview",
           !record.finalText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            showCopyResult(record,title:"复制最后的转录")
            return
        }
        if ResultCardPresentation.detached(mode: record.mode, delivery: outcome.status) {
            let card = resultCard ?? ResultCard(); resultCard = card
            card.configure(record) { [weak self] in
                guard let self, let current = self.store.state.records.first(where: { $0.id == record.id }) else { throw ZiError("记录不存在。") }
                try HistoryCopy.write(current)
            }
            card.present(); return
        }
        if outcome.status == "unconfirmed" { showTransientNotice("未能核验输入") }
        else if keepsExternalFocus(record) { showTransientNotice("结果已保存") }
        else { showWindow(); emit(["type":"result","id":record.id]) }
    }
    func stopDictionaryLearning() {
        editObserver.stop(); dictionaryLearner.stop()
        dictionaryNoticeTask?.cancel();dictionaryNoticeTask=nil
        dictionaryNotice?.window?.orderOut(nil)
    }
    func stopStyleLearning() {
        editObserver.stop()
        styleFeedback = ""
        styleHintsSent = []
    }
    func receiveStyleEdit(scenario: StyleScenario, rawText: String, before: String, after: String, fieldIsCurrent: @escaping @MainActor () -> Bool) {
        guard phase == "idle", store.state.preferences.styleLearningEnabled else { return }
        guard fieldIsCurrent() else { updateStyleFeedback("原输入框已改变"); return }
        guard let signal = LocalStyleEngine.observe(before: before, after: after, rawText: rawText) else {
            updateStyleFeedback("修改涉及内容或多种变化，未计入偏好")
            return
        }
        do {
            try store.recordStyleObservation(scenario: scenario, dimension: signal.dimension, direction: signal.direction)
            let state = store.effectiveStyleProfile.evaluation(scenario: scenario, dimension: signal.dimension)
            let count = store.effectiveStyleProfile.scenarios[scenario.rawValue]?.record(for: signal.dimension).recent.filter { $0 == signal.direction }.count ?? 0
            let progress = state.activeDirection == signal.direction ? "已生效" : "最近同向 " + String(count) + " 次"
            styleFeedback = scenario.title + "已记录「" + signal.direction.title + "」，" + progress
            broadcast()
        } catch {
            styleFeedback = "学习记录保存失败"
            report(error)
        }
    }
    private func updateStyleFeedback(_ reason: String) {
        guard store.state.preferences.styleLearningEnabled else { return }
        styleFeedback = reason
        emit(["type":"styleFeedback", "message":reason])
    }
    private func updateDictionaryFeedback(_ text:String) {
        dictionaryFeedback=text
        if mainWindowOpen { emit(["type":"dictionaryFeedback","message":text]) }
    }
    func receiveDictionaryEdit(before:String,after:String,fieldIsCurrent:@escaping @MainActor () -> Bool) {
        dictionaryLearner.start(before:before,after:after,valid:{ [weak self] in
            guard let self else {return false}
            return self.phase == "idle" && self.store.state.preferences.learnDictionary == true &&
                self.store.state.preferences.useDictionary && fieldIsCurrent()
        },skipped:{ [weak self] message in
            self?.updateDictionaryFeedback(message)
        },judge:{ [weak self] sample in
            guard let self else {return nil}
            return try await DictionaryLearningJudge.evaluate(sample,runtime:self.localText)
        },commit:{ [weak self] edit in self?.commitDictionaryEdit(edit) })
    }
    func commitDictionaryEdit(_ edit:DictionaryCorrection) {
        guard phase == "idle",store.state.preferences.learnDictionary == true,store.state.preferences.useDictionary else {return}
        do {
            guard let id=try store.learnAutomaticTerm(edit) else {
                updateDictionaryFeedback("已有相同或冲突的词条，包括已删除项。未重复添加。")
                return
            }
            updateDictionaryFeedback("已自动添加一条纠正。")
            broadcast()
            let panel=dictionaryNotice ?? CompactResultPanel();dictionaryNotice=panel
            panel.configure(title:"已自动添加到词典",body:edit.original+" → "+edit.replacement,button:"撤销添加",success:"已撤销") { [weak self] in
                guard let self,let term=self.store.state.terms.first(where:{$0.id == id}),!term.deleted else {return}
                guard term.source == "auto",term.text == edit.replacement,term.aliases == [edit.original] else {throw ZiError("词条已修改，请到词典中处理。")}
                self.editObserver.stop();self.dictionaryLearner.stop()
                try self.store.setTermDeleted(id:id,deleted:true)
                self.updateDictionaryFeedback("已撤销自动添加。");self.broadcast()
            }
            panel.present()
            dictionaryNoticeTask?.cancel()
            dictionaryNoticeTask=Task { @MainActor [weak self,weak panel] in
                do {try await Task.sleep(nanoseconds:6_000_000_000)} catch {return}
                guard !Task.isCancelled else {return}
                panel?.window?.orderOut(nil);self?.dictionaryNoticeTask=nil
            }
        } catch { updateDictionaryFeedback("词条未保存，可在历史记录中补录。") }
    }
    func consumeASRDiagnostic(mode:String,provider:String,recordID:String) {
        guard asrDiagnosticArmed, mode == "dictation", ["apple","whisper","qwen3"].contains(provider) else { return }
        asrDiagnosticArmed = false; asrDiagnosticRecordID = recordID
    }
    func toggle(mode: String, source: String = "unspecified") async {
        guard !updates.restarting, !ZiVoicePaths.isPreviewBuild || mode=="dictation" else { return }
        if phase == "recording" { await stopRun(source:source); return }
        guard phase == "idle" else { return }
        recordingRequestedAt = ProcessInfo.processInfo.systemUptime
        audioStatus="尚未处理录音"
        if ZiVoicePaths.isPreviewBuild {
            guard mode=="dictation", !askingForMic else { return }
            if AVCaptureDevice.authorizationStatus(for:.audio) == .notDetermined {
                askingForMic=true
                _ = await AVCaptureDevice.requestAccess(for:.audio)
                askingForMic=false
                guard phase=="idle" else { return }
                firstRun?.refreshPermissions()
            }
        }
        if let blockage = fnGateBlockage {
            broadcast()
            presentFnBlockedFeedback(blockage)
            return
        }
        blockedNoticePanel?.orderOut(nil)
        var preferences = store.state.preferences
        if ZiVoicePaths.isPreviewBuild { preferences.applyMusicProtection() }
        // Old written profiles opt in to the same smart path as natural.
        // Keep the persisted value (and the original level for historical retries).
        if mode == "dictation", preferences.refinementLevel == "written" {
            preferences.refinementLevel = RefinementLevel.natural.rawValue
        }
        guard preferences.asr.provider != "none" else { lastMessage = "请先在模型与服务中选择语音识别服务。"; showWindow(); emit(["type": "settings", "tab": "模型与服务"]); broadcast(); return }
        if mode != "dictation", ["none", "off"].contains(preferences.text.provider) { lastMessage = "翻译、问答和改写需要先配置文本模型。"; broadcast(); return }
        target = ZiVoicePaths.isPreviewBuild ? nil : FocusTarget.capture(readSelection: mode == "command")
        if mode == "command", target?.selectedText.isEmpty != false { lastMessage = "请在目标应用选中文字，并使用改写快捷键。"; broadcast(); return }
        visibleTranslation?.close(); resultCard?.window?.orderOut(nil); compactResult?.window?.orderOut(nil); deliveryRecovery?.close();failureRecovery?.close();dictionaryNotice?.window?.orderOut(nil); stopDictionaryLearning(); stopStyleLearning()
        generation += 1; let ticket = generation
        var record = VoiceRecord(); record.mode = mode; record.audioRetention = preferences.audioRetention; recorder.sourceURL = nil; record.targetApplication = target?.application ?? "结果卡片"; current = record; sessionPreferences = preferences
        consumeASRDiagnostic(mode:mode,provider:preferences.asr.provider,recordID:record.id)
        setPhase("starting")
        record.refinementLevel = mode == "dictation" ? preferences.refinementLevel : nil; record.startSource = source; record.targetMetadata = target?.metadata; current = record
        armLocalField(record)
        services.warmASR(preferences.asr)
        if LocalTextModel.usesLocal(preferences, mode: mode) { localText.warm() }
        else if !["none", "off"].contains(preferences.text.provider) { sessionCredentials.prepare("text") }
        if ["local", "remote"].contains(preferences.asr.provider) { sessionCredentials.prepare("asr") }
        var authorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined { authorized = await AVCaptureDevice.requestAccess(for: .audio) }
        guard ticket == generation else { return }
        guard authorized else { failRun(ZiError("麦克风未授权。请在系统设置 → 隐私与安全性 → 麦克风允许 ZiVoice。")); return }
        do {
            if [PublicASRPairProbe.source,PublicASRPairProbe.originalSource].contains(source) {
                guard preferences.asr.provider == "qwen3", try publicPairProbe?.reserve(id:record.id,source:source) == true else { throw ZiError("公开测试名额已用完或过期；未开始录音。") }
            }
            let requested = recordingRequestedAt ?? ProcessInfo.processInfo.systemUptime
            record.timingMs = ["prepare":Int((ProcessInfo.processInfo.systemUptime-requested)*1000)]
            let saving = ProcessInfo.processInfo.systemUptime
            try store.upsert(record)
            record.timingMs?["initialSave"] = Int((ProcessInfo.processInfo.systemUptime-saving)*1000)
            current = record
            if preferences.asr.provider == "apple" {
                let terms = preferences.useDictionary ? store.state.terms.filter { !$0.deleted }.map { $0.text } : []
                let live = try await AppleSpeechSession.begin(locale: preferences.locale, terms: terms)
                guard ticket == generation else { live.cancel(); return }
                appleSession = live
                recorder.onSpeechBuffer = live.audioHandler
            }
            audioStatus="正在采集原音，停录后处理"
            current?.timingMs?["beforeCapture"] = Int((ProcessInfo.processInfo.systemUptime-requested)*1000)
            try recorder.start(preferences: preferences, directory: recordings, id: record.id)
            if ["failed","unsupported"].contains(recorder.outputMute.result.status) { lastMessage = recorder.outputMute.result.message }
            if var captured = current { captured.audioPath = recorder.sourceURL?.path; captured.audioCapture = recorder.diagnostics; current = captured }
            if !ZiVoicePaths.protectsMusic, preferences.sound { NSSound(named: "Tink")?.play() }
            if let current { checkpoint(current) }
        }
        catch { failRun(error) }
    }
    func stopRun(source: String = "unspecified") async {
        guard phase == "recording" else { return }
        let stoppedAt = Date(), stoppedUptime = ProcessInfo.processInfo.systemUptime
        do {
            let (url, duration) = try recorder.stop(onInputEnded: { self.appleSession?.endAudio() }); if !ZiVoicePaths.protectsMusic, sessionPreferences?.sound == true { NSSound(named: "Tink")?.play() }
            if recorder.outputMute.result.status == "restore_failed" { lastMessage = recorder.outputMute.result.message }
            guard var record = current else { return }
            record.audioFinalizeMs = Int(Date().timeIntervalSince(stoppedAt) * 1000)
            record.endSource = source; record.duration = duration; record.audioPath = url.path; record.audioCapture = recorder.diagnostics; current = record; checkpoint(record)
            if record.startSource == PublicASRPairProbe.originalSource {
                let copyStarted = ProcessInfo.processInfo.systemUptime
                guard try publicPairProbe?.capture(url,original:recorder.sourceURL,record:record) == true else { throw ZiError("本条公开原音对照未完整保存，本次未交付；日常录音策略未变。") }
                record.publicSampleMs = Int((ProcessInfo.processInfo.systemUptime-copyStarted)*1000); current = record; try store.upsert(record)
            }
            let ticket = generation, preferences = sessionPreferences ?? store.state.preferences
            setPhase("processing_asr")
            let live = appleSession; appleSession = nil
            activeTask = Task { await self.process(record: record, url: url, preferences: preferences, ticket: ticket, liveApple: live, stoppedAt: stoppedAt, stoppedUptime: stoppedUptime) }
        } catch { if var record = current { record.audioPath = recorder.sourceURL?.path; current = record }; failRun(error) }
    }
    func process(record: VoiceRecord, url: URL, preferences: Preferences, ticket: Int, liveApple: (any AppleRecognitionSession)? = nil, stoppedAt: Date? = nil, stoppedUptime: Double? = nil, recoveryPreview: Bool = false, captureDeliveryTarget: @MainActor () -> FocusTarget? = { FocusTarget.capture(dictation:true) }) async {
        // Preserve a usable transcript across all failed retry stages, including
        // local refinement timeout and final persistence failure.
        let retryOriginal = ZiVoicePaths.protectsMusic && recoveryPreview && !record.rawText.isEmpty ? record : nil
        var record = record
        let activeTerms=preferences.useDictionary ? store.state.terms.filter { !$0.deleted } : []
        let terms=DictionaryPolicy.hotwords(activeTerms)
        do {
            if phase != "processing_asr" { setPhase("processing_asr") }
            await Task.yield()
            guard ticket == generation else { return }; try Task.checkCancellation()
            if let stoppedUptime { record.timingMs?["beforeASR"] = Int((ProcessInfo.processInfo.systemUptime-stoppedUptime)*1000) }
            let recognized: RecognitionOutput
            let recognitionLocale = preferences.recognitionLocale(for:record.mode)
            let options=preferences.recognitionAudio
            let reread = recoveryPreview && preferences.asr.provider == "qwen3" && retryFromAudio(record,options)
            let reuse = !reread && !record.rawText.isEmpty && record.asrRun?.status == "success"
            if reuse { recognized = RecognitionOutput(text: record.rawText, run: record.asrRun!, note: record.recognitionNote, sourceText: record.asrSourceText) }
            else if preferences.asr.provider == "qwen3" {
                audioStatus="正在识别，处理方式为"+options.label
                if ZiVoicePaths.protectsMusic { sendProgress() }
                recognized = try await services.transcribeQwenASR(url:url,config:preferences.asr,locale:recognitionLocale,terms:terms,audio:options)
                try Task.checkCancellation()
                guard ticket == generation else { return }
                if reread {
                    guard recognized.run.status=="success", !recognized.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
                        throw ZiError("本次重新识别没有获得可靠结果，已保留之前的转写。")
                    }
                    record.finalText=""; record.deliveryRun=nil; record.delivery="pending"
                    record.textRun=nil; record.refinement=nil; record.processingNote=nil
                    record.refinementAttempts=nil; record.dictionaryCorrections=nil; record.error=""
                }
                record.recognitionAudioLabel=options.label
            }
            else if preferences.asr.provider == "whisper" { recognized = try await services.transcribeWhisper(url: url, config: preferences.asr, locale: recognitionLocale) }
            else if let liveApple { recognized = try await liveApple.finish() }
            else if preferences.asr.provider == "apple" { recognized = try await services.recognizeApple(url: url, locale: preferences.locale, terms: terms) }
            else { recognized = try await services.transcribe(url: url, config: preferences.asr, key: await sessionCredentials.read("asr"), terms: terms) }
            guard ticket == generation else { return }; try Task.checkCancellation()
            if !reuse && preferences.asr.provider != "qwen3" { record.recognitionAudioLabel=RecognitionAudioOptions().label }
            audioStatus = reuse ? "本次沿用已有转写" : "本次识别使用"+(record.recognitionAudioLabel ?? "原音")
            if recognized.run.status == "review" {
                if retryOriginal != nil { throw ZiError("重新识别仍待核对，已保留之前的转写。") }
                record.rawText=recognized.text; record.finalText=recognized.text
                record.asrRun=recognized.run; record.asrSourceText=recognized.sourceText
                record.recognitionNote=recognized.sourceText == nil ? nil : "无词典复核稿"
                record.dictionaryApplied=true; record.dictionaryCorrections=nil
                record.textRun=nil; record.translation=nil; record.refinement=nil; record.refinementAttempts=nil
                record.processingNote=[recognized.note,Self.recoveryWarning(record)].compactMap { $0 }.joined(separator:" ")
                record.deliveryRun=TextDeliveryResult(status:"card",method:"none",reason:"glossary_review")
                // Preserve pending audio for a preview-only retry under the existing
                // failed-record retention policy, including on the previous build.
                record.delivery="card"; record.status="failed"; record.error="识别待核对，未自动输入。"
                try store.upsert(record)
                target=nil; asrDiagnosticRecordID=nil; current=record
                lastMessage="识别待核对，未自动输入。"; phase="idle"; hideRecordingHUD(); activeTask=nil; broadcast()
                let card=resultCard ?? ResultCard(); resultCard=card
                let id=record.id
                card.configure(record) { [weak self] in
                    guard let saved=self?.store.state.records.first(where:{$0.id == id && !$0.deleted}), saved.asrRun?.status=="review", saved.finalText==recognized.text else { throw ZiError("记录已更新，请到历史查看。") }
                    try HistoryCopy.write(saved)
                }
                card.present()
                return
            }
            if record.asrRun?.status == "review" {
                record.finalText=""; record.delivery="pending"; record.deliveryRun=nil
                record.processingNote=nil; record.error=""; record.status="processing_asr"
            }
            record.rawText = recognized.text; record.asrRun = recognized.run; record.asrSourceText = recognized.sourceText; record.recognitionNote = recognized.note; record.dictionaryApplied = !terms.isEmpty && preferences.asr.provider != "whisper"; current = record
            // Retry is transactional. On cancellation the cached record is still
            // available, even after ASR has completed and refinement is running.
            if !ZiVoicePaths.protectsMusic || !recoveryPreview { try store.upsert(record) }
            var diagnosticNote: String?
            if record.startSource == PublicASRPairProbe.source {
                do {
                    if try publicPairProbe?.capture(url,record:record) == true { diagnosticNote = "本条由专用测试快捷键明确触发，已本机保留公开测试副本；普通录入不留副本。" }
                } catch { diagnosticNote = "本条公开测试副本未完整保存，请核对诊断清单；日常录音策略未变。" }
            } else if record.startSource == PublicASRPairProbe.originalSource {
                do {
                    if try publicPairProbe?.updateASR(record) == true { diagnosticNote = "本条由专用测试快捷键明确触发，已本机保留原始CAF与识别WAV及实际识别结果；普通录入不留副本。" }
                } catch { diagnosticNote = "公开原音对照的识别元数据未完整保存，请核对诊断清单；音频副本保留，日常录音策略未变。" }
            }
            if asrDiagnosticRecordID == record.id {
                asrDiagnosticRecordID = nil; let started = Date()
                do { _ = try await ASRComparison.run(url:url, record:record, locale:preferences.locale, terms:terms, directory:store.directory, qwenServices:services); diagnosticNote = [diagnosticNote,"本次已完成同音频本机识别对照，包含额外诊断等待，不作为日常速度验收。"].compactMap{$0}.joined(separator:" ") }
                catch is CancellationError { throw CancellationError() }
                catch { diagnosticNote = [diagnosticNote,"本次识别对照未完成：" + ((error as? ZiError)?.message ?? "结果保存或识别失败")].compactMap{$0}.joined(separator:" ") }
                record.asrComparisonMs = Int(Date().timeIntervalSince(started)*1000)
                guard ticket == generation else { return }; try Task.checkCancellation()
            }
            let spelling=DictionaryPolicy.corrected(recognized.text,terms:activeTerms)
            let processingText=record.mode == "dictation" ? spelling.text : recognized.text
            record.dictionaryCorrections=record.mode == "dictation" ? spelling.edits : []
            let modelTerms = record.mode == "dictation" && preferences.refinementLevel == "natural" ? activeTerms.map(\.text) : terms
            // Analyze fresh speech concurrently with refinement. Neither
            // the editor text nor the learned phrases go into the request.
            let discover=record.mode=="dictation" && !recoveryPreview && !ZiVoicePaths.isPreviewBuild
                && preferences.styleLearningEnabled && store.state.preferences.styleLearningEnabled
                && recognized.run.status=="success" && spelling.edits.isEmpty
            let extraction = discover ? Task.detached(priority:.utility) { [raw=record.rawText] in
                OpenExpressions.extract(raw)
            } : nil
            defer { extraction?.cancel() }
            var final = processingText
            if let previous = record.refinement { record.refinementAttempts = (record.refinementAttempts ?? []) + [previous] }; record.processingNote = nil; record.refinement = nil; record.refinementLevel = record.mode == "dictation" ? preferences.refinementLevel : nil
            if record.mode == "translation" {
                guard !processingText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw NoSpeechDetected() }
                record.textRun = nil
                record.translation = try TranslationRoute.resolve(processingText, preferences:preferences)
                if record.translation == nil {
                    setPhase("processing_text")
                    hideRecordingHUD()
                    let choice = await translationPanel.choose(processingText)
                    guard ticket == generation else { return }
                    guard let choice, !Task.isCancelled else {
                        cancelRun(source:"translation_choice_cancel")
                        return
                    }
                    record.translation = try TranslationRoute.resolve(processingText, preferences:preferences, choice:choice)
                }
                guard record.translation != nil else { throw ZiError("请重新选择翻译方向。") }
                current = record
            }
            if record.translation?.unchanged == true && record.mode == "translation" {
                record.processingNote = "原文已是目标语言，保留原文。"
            } else if LocalTextModel.usesLocal(preferences, mode: record.mode) {
                setPhase("processing_text")
                try LocalTextModel.validateText(processingText)
                let waiting = Date(); let connection = try await localText.ready()
                record.localModelWaitMs = Int(Date().timeIntervalSince(waiting) * 1000); record.credentialWaitMs = 0
                guard ticket == generation else { return }; try Task.checkCancellation()
                // M5 shadow build. The learner has no path into the B3 request.
                let processed = try await localText.services.dailyDictation(processingText, language:preferences.translationTarget, config:connection.config, key:connection.key, terms:modelTerms, level:preferences.refinementLevel)
                guard ticket == generation else { return }
                if processed.refinement?.status == "model_direct", store.state.preferences.styleLearningEnabled {
                    styleHintsSent = []
                }
                final = processed.text; record.textRun = processed.run; record.processingNote = processed.note; record.refinement = processed.refinement; record.dictionaryApplied = record.dictionaryApplied || !terms.isEmpty
            } else if !["none", "off"].contains(preferences.text.provider) {
                setPhase("processing_text")
                let credentialStarted = Date(); let key = await sessionCredentials.read("text")
                record.credentialWaitMs = Int(Date().timeIntervalSince(credentialStarted) * 1000)
                guard ticket == generation else { return }; try Task.checkCancellation()
                let selected = record.mode == "command" ? target?.selectedText ?? "" : ""
                let processed = try await services.process(text: processingText, selected: selected, mode: record.mode, language: record.translation?.target ?? preferences.translationTarget, config: preferences.text, key: key, terms: modelTerms, refinementLevel: record.mode == "dictation" ? preferences.refinementLevel : nil)
                guard ticket == generation else { return }
                if record.mode == "translation" { try record.translation?.validateAutomaticResult(processed.text, original:processingText) }
                final = processed.text; record.textRun = processed.run; record.processingNote = processed.note; record.refinement = processed.refinement; record.dictionaryApplied = record.dictionaryApplied || !terms.isEmpty
            } else if record.mode == "dictation" {
                record.textRun = nil; record.processingNote = "未启用文本模型。"
            } else { throw ZiError("此模式需要文本模型，请配置后重试。") }
            guard ticket == generation else { return }; try Task.checkCancellation()
            if let diagnosticNote { record.processingNote = [record.processingNote, diagnosticNote].compactMap { $0 }.joined(separator:" ") }
            if recoveryPreview, let warning = Self.recoveryWarning(record) { record.processingNote = [record.processingNote,warning].compactMap { $0 }.joined(separator:" ") }
            // Only fresh, successful ordinary dictations contribute. Never mine
            // old history, model outputs, retries, translations or editor text.
            let observing=record.mode=="dictation" && !recoveryPreview && !ZiVoicePaths.isPreviewBuild
                && preferences.styleLearningEnabled && store.state.preferences.styleLearningEnabled
            let collectSpeech=observing && recognized.run.status=="success"
            let smart=collectSpeech && ["natural","written"].contains(preferences.refinementLevel ?? "")
                && record.refinement?.status=="model_direct" && spelling.edits.isEmpty
                && (record.refinement?.corrections ?? []).isEmpty
            let modelText=final
            if smart,let spoken=store.memory.spoken {
                let personalized=spoken.apply(raw:record.rawText,text:final)
                if personalized != final {
                    final=personalized
                    record.processingNote=[record.processingNote,"已使用你确认的常用表达。"].compactMap{$0}.joined(separator:" ")
                }
            }
            let genericFinal = final
            let deliveryPhaseStart = ProcessInfo.processInfo.systemUptime
            record.finalText = genericFinal; current = record; setPhase("delivering")
            await Task.yield()
            guard ticket == generation else { return }; try Task.checkCancellation()
            let local = record.mode == "dictation" && localRecording == record.id &&
                !ZiVoicePaths.isPreviewBuild && !recoveryPreview
            var deliveredText = genericFinal
            var usedExpression:String?
            var destinationScene:StyleScenario?
            let dictionaryEnabled=record.mode=="dictation" && !recoveryPreview && !ZiVoicePaths.isPreviewBuild
                && preferences.useDictionary && preferences.learnDictionary==true
                && store.state.preferences.useDictionary && store.state.preferences.learnDictionary==true
            var styleScenario: StyleScenario?
            var preDispatchFieldValue: String?
            if !ZiVoicePaths.isPreviewBuild, !recoveryPreview, record.mode == "dictation" {
                // Always re-capture the destination. Never dispatch a personalized
                // result into a different scenario or retry the model behind the user.
                target = local ? nil : captureDeliveryTarget()
                let resolved = StyleScenario.resolve(bundleIdentifier: target?.bundleIdentifier)
                destinationScene=resolved
                if smart,let scene=resolved,modelText==genericFinal,
                   let match=store.memory.discovered?.match(raw:record.rawText,text:modelText,scene:scene) {
                    deliveredText=match.text
                    usedExpression=match.id
                }
                record.targetApplication = target?.application ?? "结果卡片"
                record.targetMetadata = target?.metadata
                if observing {
                    styleFeedback = "本次整理未满足学习条件"
                    if LocalStyleEngine.canObserve(level: preferences.refinementLevel, modelStatus: record.textRun?.status,
                        refinement: record.refinement?.status, corrected: !spelling.edits.isEmpty || !(record.refinement?.corrections ?? []).isEmpty) {
                        if target == nil { styleFeedback = "没有可用的当前输入框" }
                        else if resolved == nil { styleFeedback = "暂不支持此应用，未读取输入框内容用于学习" }
                        else if !LocalStyleEngine.canWatch(raw: record.rawText, delivered: deliveredText) {
                            styleFeedback = "文字为空或超过学习长度限制"
                        } else {
                            styleScenario = resolved
                        }
                    }
                }
                if styleScenario != nil || (dictionaryEnabled && deliveredText.count <= 3000) {
                    preDispatchFieldValue=target?.dictionaryFieldValue()
                    if styleScenario != nil {
                        styleFeedback = preDispatchFieldValue == nil ? "无法读取原输入框" : "等待核对输入和修改"
                    }
                }
                current = record
            }
            let deliveryStarted = Date()
            let outcome: TextDeliveryResult
            if local {
                outcome = await insertLocal(genericFinal,id:record.id)
                if outcome.status == "inserted" { record.targetApplication = "ZiVoice" }
            } else if record.translation?.manual == true, !recoveryPreview {
                outcome = TextDeliveryResult(status:"card",method:"none",reason:"manual_translation")
            } else if !ZiVoicePaths.isPreviewBuild, !recoveryPreview, record.mode != "ask", let target {
                let dictation = record.mode == "dictation"
                let replacing = record.mode == "command"
                outcome = dictation ? try await target.dispatch(deliveredText) : try await target.deliver(final,replacingSelection:replacing)
            }
            else { outcome = TextDeliveryResult(status:"card",method:"none",reason:recoveryPreview ? "retry_preview" : ZiVoicePaths.isPreviewBuild ? "audio_trial_preview" : record.mode == "ask" ? "answer_card" : "no_target") }
            guard ticket == generation else { return }; try Task.checkCancellation()
            if record.mode == "dictation", TextDelivery.sentDictation(outcome), !local {
                final = deliveredText
                record.finalText = deliveredText
                if usedExpression != nil {
                    record.processingNote=[record.processingNote,"已使用你确认的常用表达。"].compactMap{$0}.joined(separator:" ")
                }
            } else {
                usedExpression=nil
                final = genericFinal
                record.finalText = genericFinal
            }
            let delivered = outcome.status == "inserted"
            if record.mode == "dictation", store.state.preferences.styleLearningEnabled, outcome.status != "dispatched", !recoveryPreview {
                styleFeedback = delivered ? "本次输入不参与学习" : "未发送到输入框，本次不学习"
            }
            record.deliveryRun = outcome
            record.deliveryMs = Int(Date().timeIntervalSince(deliveryStarted) * 1000)
            record.delivery = outcome.status; record.status = "completed"; record.error = ""
            if stoppedUptime != nil { record.timingMs?["delivery"] = Int((ProcessInfo.processInfo.systemUptime-deliveryPhaseStart)*1000) }
            record.postStopElapsedMs = stoppedUptime.map { Int((ProcessInfo.processInfo.systemUptime-$0)*1000) } ?? stoppedAt.map { Int(Date().timeIntervalSince($0) * 1000) }
            let discard = (record.audioRetention ?? preferences.audioRetention) == "discard"
            if discard { record.audioPath = nil }
            let canWatch=TextDelivery.sentDictation(outcome) && !local && target != nil && preDispatchFieldValue != nil
            let watching=canWatch && styleScenario != nil
            let watchDictionary=canWatch && dictionaryEnabled && final.count <= 3000
            if record.mode=="dictation" && !recoveryPreview {
                dictionaryFeedback = dictionaryEnabled && !watchDictionary ? "本次未能在原输入框核实修改。" : ""
            }
            let event=observing ? ExpressionEvent(date:Date(),reason:watching ? "未核实到修改或观察已中断" : styleFeedback,
                watched:false,changed:false,learned:false,hint:false,matched:false,reversed:false,habit:nil) : nil
            // No asynchronous result can mutate an old profile after a
            // handoff. Commit only in the original dictation transaction.
            let phrases=await extraction?.value ?? []
            guard ticket==generation else{return}
            try Task.checkCancellation()
            let discovery=discover ? OpenExpressions.Input(scene:destinationScene,phrases:phrases,used:usedExpression):nil
            try store.upsert(record,observation:event,collectSpeech:collectSpeech,discovery:discovery)
            if discard { removeAudio(record) }
            current = record; lastMessage = outcome.status == "dispatched" ? "已发送到 \(record.targetApplication)" : delivered ? "已输入到 \(record.targetApplication)" : outcome.status == "displayed" ? "文字已显示；原内容变化未核验。" : outcome.status == "unconfirmed" ? "已尝试输入，未能核验；可查看或复制结果，请先检查原输入框。" : "处理完成，结果已保留为卡片。"; phase = "idle"; hideRecordingHUD(); activeTask = nil; broadcast()
            presentDelivery(outcome,record:record)
            if record.refinement?.status == "model_direct", TextDelivery.sentDictation(outcome), record.processingNote != nil {
                showTransientNotice("请核对整理稿")
            }
            if watching || watchDictionary,let target,let prior=preDispatchFieldValue {
                let learnedID=usedExpression ?? (genericFinal != modelText ? "legacy" : nil)
                let raw=record.rawText,output=final,app=target.bundleIdentifier ?? ""
                let correction:((String,DictionaryEditProof)->Void)? = watchDictionary ? { [weak self] after,proof in
                    self?.receiveDictionaryEdit(before:output,after:after,fieldIsCurrent:{ proof.valid() })
                } : nil
                editObserver.start(target:target,prior:prior,text:output,correction:correction) { [weak self] value,why in
                    if watchDictionary && value==nil { self?.updateDictionaryFeedback(why) }
                    guard watching,let event else{return}
                    self?.observeExpression(id:event.id,app:app,raw:raw,before:output,after:value,reason:why,used:learnedID)
                }
            }
        } catch {
            guard ticket == generation else { return }
            if let retryOriginal {
                current=retryOriginal
                failRun(error)
                return
            }
            let stage = phase
            if stage == "processing_text", let level = preferences.refinementLevel, record.mode == "dictation" { record.refinement = RefinementEvidence(level: level, status: error is NoSpeechDetected ? "no_content" : Task.isCancelled ? "cancelled" : (error as? URLError)?.code == .timedOut ? "timeout" : "failed", reason: error is NoSpeechDetected ? "only_delimited_hesitations" : "text_service_incomplete", validationMs: nil, corrections: []) }
            if stage == "processing_asr", record.asrRun?.status != "review", !(ZiVoicePaths.protectsMusic && hasRetryText(record)) { record.asrRun = failedRun(preferences.asr) } else if stage == "processing_text", !(error is NoSpeechDetected) { record.textRun = failedRun(LocalTextModel.usesLocal(preferences, mode: record.mode) ? ServiceConfig(provider: "local", endpoint: "on-device", model: LocalTextModel.alias) : preferences.text) }
            current = record; failRun(error)
        }
    }
    func failedRun(_ config: ServiceConfig) -> ModelRun { ModelRun(provider: config.provider, endpoint: config.endpoint, configuredModel: config.model, requestedModel: config.model, reportedModel: nil, status: "failed", elapsedMs: nil) }
    func failRun(_ error: Error) {
        audioStatus="本次任务未完成。已保存的识别方式可在历史记录中查看。"
        asrDiagnosticRecordID = nil
        recorder.cancel(); appleSession?.cancel(); appleSession = nil; let noSpeech = error is NoSpeechDetected
        let message = noSpeech ? error.localizedDescription : (error as? ZiError)?.message ?? (error is CancellationError ? "任务已取消。" : "请求失败，请检查服务与网络后重试。")
        if var record = current {
            if recorder.sourceURL?.deletingPathExtension().lastPathComponent == record.id {
                if record.audioPath == nil { record.audioPath = recorder.sourceURL?.path }
                record.audioCapture = recorder.diagnostics ?? record.audioCapture
                if record.duration == 0, recorder.sampleRate > 0 { record.duration = Double(recorder.frames) / recorder.sampleRate }
            }
            record.status = "failed"; record.error = message; current = record; try? store.upsert(record)
        }
        phase = "idle"; activeTask = nil; hideRecordingHUD(); lastMessage = message; broadcast()
        if noSpeech { showNoSpeechNotice() }
        else if let record = current { showFailureRecovery(record) }
        else { showTransientNotice("录入失败，请重新录音") }
    }
    static func recoveryWarning(_ record: VoiceRecord) -> String? {
        guard record.audioCapture?.incompleteReason != nil || (record.audioCapture?.frameIntegrity?.discontinuities ?? 0) > 0 else { return nil }
        return "录音有中断，重试结果可能不完整，请核对后复制。"
    }
    func captureFailed(_ message: String) {
        guard ["starting","recording"].contains(phase) else { return }
        generation += 1; activeTask?.cancel(); activeTask = nil
        failRun(ZiError(message))
    }
    func showFailureRecovery(_ record: VoiceRecord) {
        let panel = failureRecovery ?? FailureRecoveryPanel(); failureRecovery = panel
        let retryable = canRetry(record)
        let instruction = retryable ? "重试后展示文字供复制，不会自动输入。" : record.mode == "command" ? "请重新选择需要改写的文字并录音。" : "没有可恢复的文字或有效录音。"
        let detail = Self.recoveryWarning(record) ?? [record.error,instruction].filter { !$0.isEmpty }.joined(separator:"\n")
        var action: (() -> Void)?
        if retryable {
            action = { [weak self] in
                guard let self else { return }
                do { try self.retryRecord(id:record.id) }
                catch {
                    self.report(error)
                    if self.phase == "idle", let latest=self.store.state.records.first(where:{$0.id == record.id && !$0.deleted}) { self.showFailureRecovery(latest) }
                }
            }
        }
        panel.present(detail:detail,action:action)
    }
    func retryRecord(id: String) throws {
        guard !updates.restarting else { throw ZiError("正在切换版本") }
        guard var record = store.state.records.first(where: { $0.id == id && !$0.deleted }) else { throw ZiError("记录不存在或已删除。") }
        if record.status == "completed" || (phase != "idle" && current?.id == id) { return }
        guard phase == "idle" else { throw ZiError("请等当前任务结束后再重试。") }
        guard canRetry(record) else { throw ZiError("这条记录没有可重试的文字或录音。") }
        resultCard?.window?.orderOut(nil)
        // Keep the previous text and metadata until a replacement is confirmed.
        let hasText = hasRetryText(record) && !(store.state.preferences.asr.provider == "qwen3" && retryFromAudio(record,store.state.preferences.recognitionAudio))
        let source = record.audioPath.map { URL(fileURLWithPath:$0) } ?? recordings.appendingPathComponent("unused-text-retry.wav")
        visibleTranslation?.close(); failureRecovery?.close(); compactResult?.close(); deliveryRecovery?.close(); stopDictionaryLearning(); stopStyleLearning()
        target = nil; generation += 1; let ticket = generation; current = record
        var preferences = store.state.preferences
        if let level=record.refinementLevel { preferences.refinementLevel=level }
        if ZiVoicePaths.isPreviewBuild { preferences.applyMusicProtection() }
        setPhase("processing_asr")
        activeTask = Task {
            await Task.yield()
            guard ticket == self.generation, !Task.isCancelled else { return }
            do {
                var url=source
                if !hasText, source.pathExtension.lowercased() == "caf" {
                    url=source.deletingPathExtension().appendingPathExtension("wav")
                    let integrity=try Recorder.convert(source:source,output:url)
                    if record.duration == 0 { record.duration=integrity.expectedOutputFrames / 16000 }
                }
                await self.process(record:record,url:url,preferences:preferences,ticket:ticket,recoveryPreview:true)
            } catch {
                guard ticket == self.generation, !Task.isCancelled else { return }
                self.current=record; self.failRun(error)
            }
        }
    }
    @discardableResult func requestRecordingEscape() -> Bool {
        guard !shortcutCapture.isActive, ["starting","recording"].contains(phase), let record = current else { return false }
        let ticket = generation, recordID = record.id
        // Return from the event tap immediately; don't drain capture or write
        // history inside a system keyboard callback. Bind to this exact task.
        Task { @MainActor [weak self] in
            guard let self, self.generation == ticket, self.current?.id == recordID,
                  ["starting","recording"].contains(self.phase), !self.shortcutCapture.isActive else { return }
            self.cancelRun(source:"escape_key")
            self.showTransientNotice("已取消录音")
        }
        return true
    }
    func cancelRun(message: String = "任务已取消，未自动交付。", source: String = "unspecified") {
        guard !localCommit.pending else { return }
        stopDictionaryLearning(); stopStyleLearning()
        asrDiagnosticRecordID = nil
        visibleTranslation?.close()
        localText.cancelPrefix()
        audioStatus="本次录音已取消"
        generation += 1; activeTask?.cancel(); activeTask = nil; recorder.cancel(); appleSession?.cancel(); appleSession = nil
        // No audio has reached the worker during capture. All in-flight
        // recognition and explicit shutdown paths retain full cancellation.
        services.cancel(keepIdleQwen: (phase == "starting" || phase == "recording") &&
                        sessionPreferences?.asr.provider == "qwen3")
        if ZiVoicePaths.protectsMusic, let pending=current, phase != "idle",
           let saved=store.state.records.first(where: { $0.id==pending.id && !$0.deleted && ["failed","interrupted"].contains($0.status) }) {
            current=saved
        } else if var record = current, !["completed", "cancelled", "failed"].contains(record.status) { record.audioCapture = recorder.diagnostics ?? record.audioCapture; record.status = "cancelled"; record.cancelSource = source; record.error = message; if record.duration == 0, recorder.sampleRate > 0 { record.duration = Double(recorder.frames)/recorder.sampleRate }; if record.audioPath == nil { record.audioPath = recorder.sourceURL?.path }; current = record; try? store.upsert(record) }
        phase = "idle"; hideRecordingHUD(); lastMessage = message; broadcast()
    }
    func removeAudio(_ record: VoiceRecord) {
        for ext in ["caf", "wav"] { let file = recordings.appendingPathComponent(record.id + "." + ext); if file.deletingLastPathComponent().standardizedFileURL == recordings.standardizedFileURL { try? FileManager.default.removeItem(at: file) } }
    }
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, message.frameInfo.request.url?.isFileURL == true, let body = message.body as? [String: Any], let action = body["action"] as? String else { replyHandler(nil, "禁止的桥接请求"); return }
        Task { @MainActor in
            do { let response = try await handle(action, args: body["args"] as? [String: Any] ?? [:]); replyHandler(response, nil) }
            catch { replyHandler(nil, (error as? ZiError)?.message ?? "操作失败，请检查配置后重试。") }
        }
    }
    func handle(_ action: String, args: [String: Any]) async throws -> Any {
        switch action {
        case "account":
            guard let sync,let op=args["op"] as? String,op != "auto" else{throw ZiError("本版本未配置同步服务。")}
            await sync.perform(op,args)
            return snapshot()
        case "state": loginItemState = loginItem.snapshot; return snapshot()
        case "refreshSettings": loginItemState = loginItem.snapshot; broadcast(); return snapshot()
        case "loginItem":
            guard !ZiVoicePaths.isPreviewBuild else { throw ZiError("独立试用版不设置登录启动。") }
            guard phase == "idle", let enabled = args["enabled"] as? Bool else { throw ZiError("请在当前任务结束后更改登录启动。") }
            do { try loginItem.setEnabled(enabled) } catch { loginItemState = loginItem.snapshot; broadcast(); throw error }
            loginItemState = loginItem.snapshot; broadcast(); return snapshot()
        case "loginSettings": SMAppService.openSystemSettingsLoginItems(); return ["success":true]
        case "setupStart":
            guard phase == "idle" else { throw ZiError("请在当前录入结束后检查资源。") }
            if let firstRun {
                firstRun.visible = !ZiVoicePaths.isPreviewBuild
                if ZiVoicePaths.isPreviewBuild || (firstRun.checkingExisting && store.state.needsAutomaticLocalSetup != true) {
                    firstRun.startExistingOnly()
                } else {
                    firstRun.start()
                }
            }
            return snapshot()
        case "setupPause": firstRun?.pause(); return snapshot()
        case "setupRefresh": firstRun?.refreshPermissions(); return snapshot()
        case "setupComplete": try firstRun?.complete(); return snapshot()
        case "toggle": await toggle(mode: args["mode"] as? String ?? "dictation", source:"web_button"); return ["phase":phase]
        case "stop": await stopRun(source:"web_stop"); return ["phase":phase]
        case "cancel": cancelRun(source:"web_cancel"); return ["phase":phase]
        case "beginShortcutCapture":
            guard !ZiVoicePaths.isPreviewBuild else { throw ZiError("独立试用版不接管全局快捷键，请使用窗口录音按钮。") }
            guard phase == "idle", window.isKeyWindow else { throw ZiError("请先激活 ZiVoice 窗口，再录入快捷键。") }
            let requestID = args["requestID"] as? String ?? UUID().uuidString; shortcutCaptureID = requestID
            shortcuts.stop()
            shortcutCapture.start { [weak self] value in
                guard let self, self.shortcutCaptureID == requestID else { return }; self.shortcutCaptureID = nil
                self.startShortcutListening()
                self.emit(["type": "shortcutCaptured", "value": value as Any? ?? NSNull(), "requestID": requestID])
            }
            guard shortcutCapture.isActive else { shortcutCaptureID = nil; startShortcutListening(); throw ZiError("按键录入暂不可用，请手动输入组合名称。") }
            return ["capturing": true]
        case "cancelShortcutCapture": endShortcutCapture(); return ["capturing": false]
        case "preferences", "preferenceChanges":
            guard phase == "idle" else { throw ZiError("请在当前任务结束后修改设置。") }
            // Merge on the main actor, not against a potentially stale WebKit snapshot.
            let patch = action == "preferenceChanges"
            let previous = store.state.preferences
            var payload = args
            if patch {
                let fields: Set<String> = ["asr","text","localDictation","refinementLevel","locale","targetLanguages",
                    "translationMode","translationTarget","microphone","preferBuiltIn","sound","muteWhileRecording",
                    "audioNoiseSuppression","audioAutomaticGain","audioEchoCancellation","audioMicrophoneMonitoring",
                    "useDictionary","learnStyle","showDock","theme","shortcuts","audioRetention","_credentialUpdates"]
                guard Set(args.keys).isSubset(of: fields), !args.isEmpty,
                      var merged = jsonObject(previous) as? [String:Any] else { throw ZiError("设置字段无效。") }
                if let updates = args["_credentialUpdates"] {
                    guard let keys = updates as? [String:String], keys.keys.allSatisfy({ args[$0] != nil && ["asr","text"].contains($0) })
                    else { throw ZiError("凭据与模型配置不匹配。") }
                }
                for (key,value) in args where key != "_credentialUpdates" {
                    guard !(value is NSNull) else { throw ZiError("设置值不能为空。") }
                    merged[key] = value
                }
                payload = merged
            }
            let data = try JSONSerialization.data(withJSONObject: payload)
            var preferences = try JSONDecoder().decode(Preferences.self, from: data)
            if ZiVoicePaths.isPreviewBuild {
                guard args["_credentialUpdates"] == nil else { throw ZiError("独立试用版不保存网络服务密钥。") }
                guard ["none", "qwen3", "whisper"].contains(preferences.asr.provider),
                      ["none", "off"].contains(preferences.text.provider), !preferences.asr.allowRemote, !preferences.text.allowRemote else {
                    throw ZiError("独立试用版只使用本机模型。")
                }
                preferences.applyMusicProtection()
            }
            if let level = preferences.refinementLevel, RefinementLevel(rawValue: level) == nil, level != store.state.preferences.refinementLevel { throw ZiError("整理程度不合法，设置未保存。") }
            try ShortcutMonitor.validate(preferences.shortcuts, previous: previous.shortcuts)
            preferences.shortcuts = preferences.shortcuts.mapValues { $0.map(ShortcutMonitor.canonical) }
            for (stage,config) in [("asr",preferences.asr), ("text",preferences.text)] where (!patch || args[stage] != nil) && !["none", "off", "apple", "whisper", "qwen3"].contains(config.provider) { _ = try validatedServiceURL(config, suffix: "models") }
            if !patch || args["asr"] != nil, preferences.asr.provider == "whisper" { _ = try ModelServices.validateWhisper(preferences.asr) }
            if !patch || args["asr"] != nil, preferences.asr.provider == "qwen3" { _ = try QwenASRModel.validate(preferences.asr) }
            if !patch || args["localDictation"] != nil, preferences.localDictation == true, !LocalTextModel.available { throw ZiError("本机整理模型或运行时尚未安装完整，未保存设置。") }
            guard ["none", "apple", "whisper", "qwen3", "local", "remote"].contains(preferences.asr.provider), ["none", "off", "local", "remote"].contains(preferences.text.provider), preferences.validTranslationSettings, ["discard", "keep"].contains(preferences.audioRetention) else { throw ZiError("设置值不合法。") }
            guard ["light","dark"].contains(preferences.theme) || preferences.theme == store.state.preferences.theme else { throw ZiError("外观设置无效。") }
            guard preferences.microphone == "auto" || preferences.microphone == store.state.preferences.microphone || visibleDevices.contains(where: { $0.input && String($0.id) == preferences.microphone }) else { throw ZiError("选择的麦克风已不可用。") }
            let updates = args["_credentialUpdates"] as? [String:String] ?? [:]
            if patch {
                if args["locale"] != nil, !["zh-CN","en-US","ja-JP"].contains(preferences.locale) { throw ZiError("识别语言无效。") }
                for (stage,config) in [("asr",preferences.asr), ("text",preferences.text)] where args[stage] != nil {
                    let old = stage == "asr" ? previous.asr : previous.text
                    if config.provider == "remote" && !config.allowRemote { throw ZiError("请确认远程发送授权。") }
                    if ["local","remote"].contains(config.provider), config.endpoint != old.endpoint,
                       credentialPresence[stage] == true, updates[stage]?.isEmpty != false {
                        throw ZiError("服务地址已变化，请重新填写新服务的密钥。")
                    }
                }
            }
            do {
                try SettingsCredentialTransaction.perform(keys:updates,read:Credentials.readForUpdate,write:{try Credentials.write($1,account:$0)},remove:Credentials.removeNewTransactionItem) {
                    let changing = previous.shortcuts != preferences.shortcuts
                    if changing && (shortcutCapture.isActive || ZiVoicePaths.isPreviewBuild) {
                        throw ZiError("当前无法更改全局快捷键。")
                    }
                    defer { if changing { scheduleShortcutRecoveryIfNeeded() } }
                    try ShortcutMonitor.commit(from: previous.shortcuts, to: preferences.shortcuts, activate: { bindings in
                        shortcuts.rebind(bindings, saved: previous.shortcuts)
                    }) {
                        store.state.preferences = preferences
                        do { try store.save() } catch { store.state.preferences = previous; throw error }
                    }
                }
            } catch {
                for account in updates.keys { sessionCredentials.invalidate(account); credentialPresence[account] = Credentials.has(account) }
                throw error
            }
            if previous.useDictionary != preferences.useDictionary || previous.learnDictionary != preferences.learnDictionary {
                stopDictionaryLearning(); dictionaryNotice?.window?.orderOut(nil)
            }
            if previous.learnStyle != preferences.learnStyle {
                stopStyleLearning()
            }
            for (account,key) in updates where !key.isEmpty { sessionCredentials.invalidate(account); credentialPresence[account] = true; connectionStates.removeValue(forKey:account); probeRequests.removeValue(forKey:account) }
            if previous.asr != preferences.asr || previous.locale != preferences.locale { connectionStates.removeValue(forKey: "asr"); probeRequests.removeValue(forKey: "asr"); asrDiagnosticArmed = false; asrDiagnosticRecordID = nil }
            if previous.asr != preferences.asr { services.whisperRuntime?.stop(); services.qwenASRRuntime?.stop(); services.warmASR(preferences.asr) }
            if previous.text != preferences.text { connectionStates.removeValue(forKey: "text"); probeRequests.removeValue(forKey: "text") }
            if previous.localDictation != preferences.localDictation { if preferences.localDictation == true { localText.warm() } else { localText.stop() } }
            if previous.showDock != preferences.showDock { updateActivationPolicy() }
            if previous.theme != preferences.theme { NSApp.appearance = NSAppearance(named: preferences.theme == "dark" ? .darkAqua : .aqua) }
            buildStatusMenu(); broadcast(); return snapshot()
        case "credential":
            guard !ZiVoicePaths.isPreviewBuild else { throw ZiError("独立试用版不使用网络服务密钥。") }
            guard phase == "idle" else { throw ZiError("请在当前任务结束后修改服务密钥。") }
            guard let account = args["stage"] as? String, ["asr", "text"].contains(account), let key = args["key"] as? String else { throw ZiError("凭据参数无效。") }; try Credentials.write(key, account: account); if !key.isEmpty { sessionCredentials.invalidate(account); credentialPresence[account] = true; connectionStates.removeValue(forKey: account); probeRequests.removeValue(forKey: account) }; return snapshot()
        case "probe":
            guard !ZiVoicePaths.isPreviewBuild else { throw ZiError("独立试用版不探测外部服务。") }
            guard phase == "idle" else { throw ZiError("任务运行中，请稍后测试连接。") }
            let stage = args["stage"] as? String ?? "asr"
            guard ["asr", "text"].contains(stage) else { throw ZiError("无效的模型阶段。") }
            let config = stage == "asr" ? store.state.preferences.asr : store.state.preferences.text
            guard !["none", "off"].contains(config.provider) else { throw ZiError("请先保存可用的模型配置。") }
            if config.provider == "whisper" { _ = try ModelServices.validateWhisper(config); connectionStates[stage] = "本地可执行文件和权重已找到；尚未执行识别"; broadcast(); return snapshot() }
            if config.provider == "qwen3" { _ = try QwenASRModel.validate(config); connectionStates[stage] = "本机模型与隔离环境已找到；尚未执行识别"; broadcast(); return snapshot() }
            if config.provider == "apple" { return services.appleCapabilities(locale: store.state.preferences.locale) }
            let requestID = UUID(); probeRequests[stage] = requestID; connectionStates[stage] = "正在核验已保存配置…"; broadcast()
            do {
                let result = try await services.probe(config: config, key: await sessionCredentials.read(stage), stage: stage)
                guard probeRequests[stage] == requestID else { throw ZiError("配置或密钥已更改，旧连接核验结果已忽略。") }
                probeRequests.removeValue(forKey: stage); connectionStates[stage] = result; broadcast(); return snapshot()
            } catch {
                guard probeRequests[stage] == requestID else { throw ZiError("配置或密钥已更改，旧连接核验结果已忽略。") }
                probeRequests.removeValue(forKey: stage)
                connectionStates[stage] = (error as? ZiError)?.message ?? "连接测试失败，请检查网络或稍后重试。"; broadcast(); throw error
            }
        case "prepareASRComparison":
            guard phase == "idle", ["apple","whisper","qwen3"].contains(store.state.preferences.asr.provider) else { throw ZiError("请先保存本机Apple、Whisper或Qwen3识别设置，并等待当前任务结束。") }
            asrDiagnosticArmed.toggle()
            lastMessage = asrDiagnosticArmed ? "已准备对照下一次20秒内口述；仅使用本机已安装引擎，额外诊断等待不计日常速度，音频仍按原策略清理。" : "已取消下一次识别对照。"
            broadcast(); return snapshot()
        case "dictionaryOptions":
            guard phase == "idle",let enabled=args["useDictionary"] as? Bool,let learn=args["learnDictionary"] as? Bool else { throw ZiError("请在当前任务结束后修改词典设置。") }
            stopDictionaryLearning();dictionaryNotice?.window?.orderOut(nil)
            let previous=store.state.preferences;store.state.preferences.useDictionary=enabled;store.state.preferences.learnDictionary=learn
            do { try store.save() } catch { store.state.preferences=previous;throw error };broadcast();return snapshot()
        case "spokenControl":
            guard phase=="idle",let action=args["action"] as? String,let id=args["id"] as? String else {
                throw ZiError("请在录音结束后操作。")
            }
            try store.controlSpoken(id:id,action:action)
            broadcast()
            return snapshot()
        case "expressionControl":
            guard phase=="idle",let action=args["action"] as? String else{throw ZiError("请在录音结束后操作。")}
            var memory=store.memory
            switch action {
            case "observe": memory.observeOnly=true
            case "apply": throw ZiError("此本机版本只观察，不会改变 B3 输出。")
            case "disable","resume","forget":
                guard let id=args["id"] as? String,let i=memory.habits.firstIndex(where:{$0.id==id}) else{throw ZiError("找不到这条习惯。")}
                if action=="forget" {
                    memory.habits.remove(at:i)
                    memory.events.removeAll{$0.habit==id || $0.forecast==id}
                } else {memory.habits[i].disabled=action=="disable"}
            default:throw ZiError("无法识别的学习操作。")
            }
            stopStyleLearning()
            try store.commitMemory(memory)
            broadcast()
            return snapshot()
        case "resetStyleProfile":
            guard phase == "idle" else { throw ZiError("请在当前任务结束后清空写作风格数据。") }
            stopStyleLearning()
            try sync?.pauseLearningForLocalReset()
            try store.resetStyleProfile()
            lastMessage = "已清空本机写作风格学习数据。"
            broadcast()
            return snapshot()
        case "addTerm","editTerm":
            let text=args["text"] as? String ?? "", aliases=args["aliases"] as? [String] ?? []
            let id=args["id"] as? String ?? ""
            if let recordID=args["recordID"] as? String {
                guard store.state.records.contains(where: {
                    $0.id==recordID && !$0.deleted && $0.mode=="dictation" && $0.status=="completed"
                }) else { throw ZiError("原口述已变化，请重新确认。") }
                if action=="editTerm" {
                    guard let existing=store.state.terms.first(where:{$0.id==id && !$0.deleted}),
                          let expected=args["previousAliases"] as? [String],
                          existing.text==text,(existing.aliases ?? [])==expected,
                          aliases.starts(with:expected),aliases.count>expected.count else {
                        throw ZiError("原词条已变化，请重新核对要追加的写法。")
                    }
                }
            }
            if action=="addTerm" { try store.addTerm(text,aliases:aliases) }
            else { stopDictionaryLearning();try store.updateTerm(id:id,text:text,aliases:aliases) }
            broadcast()
            return snapshot()
        case "termsState": stopDictionaryLearning(); try store.setTermsDeleted(ids:args["ids"] as? [String] ?? [],deleted:args["deleted"] as? Bool ?? true); broadcast(); return snapshot()
        case "termState": stopDictionaryLearning(); try store.setTermDeleted(id: args["id"] as? String ?? "", deleted: args["deleted"] as? Bool ?? true); broadcast(); return snapshot()
        case "recordState":
            if ZiVoicePaths.protectsMusic, phase != "idle", let id=args["id"] as? String, current?.id==id {
                throw ZiError("请先结束当前任务，再修改这条记录。")
            }
            guard var record = store.state.records.first(where: { $0.id == args["id"] as? String }) else { throw ZiError("记录不存在。") }; record.deleted = args["deleted"] as? Bool ?? true; try store.upsert(record); broadcast(); return snapshot()
        case "manageUpdate": updates.present(); return true
        case "checkUpdates": checkUpdates(); return snapshot()
        case "retry":
            try retryRecord(id:args["id"] as? String ?? ""); return snapshot()
        case "copy":
            guard let record = store.state.records.first(where: { $0.id == args["id"] as? String }) else { throw ZiError("记录不存在。") }
            let source = try HistoryCopy.write(record); return ["success":true,"source":source]
        case "permissions":
            guard let kind = args["kind"] as? String,
                  let action = FnGate.permissionAction(kind:kind, preview:ZiVoicePaths.isPreviewBuild,
                      microphone:AVCaptureDevice.authorizationStatus(for:.audio)) else {
                throw ZiError("此版本不支持这项权限。")
            }
            switch action {
            case .requestMicrophone: _ = await AVCaptureDevice.requestAccess(for:.audio)
            case .settings(let key):
                try FnGate.openSettings(forPermission:key) { NSWorkspace.shared.open($0) }
            case .none: break
            }
            firstRun?.refreshPermissions(); broadcast(); return snapshot()
        case "refreshShortcuts":
            guard phase == "idle", !shortcutCapture.isActive else { return snapshot() }
            startShortcutListening(); broadcast(); return snapshot()
        case "openData": NSWorkspace.shared.open(store.directory); return ["success": true]
        case "quit": NSApp.terminate(nil); return ["success": true]
        default: throw ZiError("未知操作。")
        }
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, url.isFileURL, let root = Bundle.main.resourceURL?.appendingPathComponent("web").standardizedFileURL.path, url.standardizedFileURL.path.hasPrefix(root + "/") else { decisionHandler(.cancel); return }; decisionHandler(.allow)
    }
}

extension ApplicationController {
    private func observeExpression(id:String,app:String,raw:String,before:String,after:String?,reason:String,used:String?) {
        guard phase=="idle",store.state.preferences.styleLearningEnabled else{return}
        do {
            guard let outcome=try store.finishObservation(id:id,app:app,raw:raw,before:before,after:after,reason:reason,used:used) else{return}
            styleFeedback=outcome.row.reason
            if outcome.row.changed {sync?.localChange()} else {sync?.wake()}
            if outcome.notify {
                styleFeedback="已累计 30 次真实修改，请到个性化的效果报告查看首次审查。"
                if !ZiVoicePaths.isPreviewBuild && ZiVoicePaths.validationRoot==nil {
                    showTransientNotice("30 条审查完成")
                }
            }
            if mainWindowOpen || window?.isVisible==true {
                emit(["type":"expression","expression":store.memory.report(),"message":styleFeedback])
            }
        } catch {updateStyleFeedback("保存失败，未记入个人习惯")}
    }
}
