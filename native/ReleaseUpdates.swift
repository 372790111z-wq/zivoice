import AppKit

struct DailyRelease: Codable, Equatable {
    let version: String
    let build: String
    let notes: String
    let digest: String

    static func incompatibleShortcuts(target: String, bindings: ShortcutMonitor.Bindings) -> Bool {
        target < "202612242330" && bindings.values.joined().contains {
            ModifierTap.names.contains(ShortcutMonitor.canonical($0))
        }
    }

    func offer(current: String, skipped: String?, later: Date?, manual: Bool, now: Date = Date()) -> Bool {
        guard let remote = UInt64(build), let local = UInt64(current), remote > local else { return false }
        return manual || (skipped != build && (later ?? .distantPast) <= now)
    }
}

@MainActor final class ReleaseUpdates: NSObject {
    weak var owner: ApplicationController?
    private let submenu = NSMenu()
    private var entry = NSMenuItem()
    private var offer: DailyRelease?
    private var busy = false
    private(set) var restarting = false
    private var status = "检查更新…"
    private var timer: Timer?
    private let defaults = UserDefaults.standard
    private let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? ""
    private let app = Bundle.main.bundleURL
    private var available: Bool {
        ZiVoicePaths.isSelfUsePackage && !ZiVoicePaths.isPreviewBuild && ZiVoicePaths.validationRoot == nil &&
        Bundle.main.bundleIdentifier == "com.zivoice.desktop"
    }
    private var previous: (build:String, version:String)? {
        let file = app.deletingLastPathComponent().appendingPathComponent(".ZiVoice-updates/Previous.app/Contents/Info.plist")
        guard let info = NSDictionary(contentsOf:file), let version = info["CFBundleShortVersionString"] as? String,
              let old = info["CFBundleVersion"] as? String, old.count == 12, old < build else { return nil }
        return (old, version)
    }

    func attach(_ owner: ApplicationController, _ menu:NSMenu) {
        self.owner = owner
        bind(menu)
    }
    func bind(_ menu: NSMenu) {
        entry.submenu = nil
        submenu.autoenablesItems = false
        entry = menu.addItem(withTitle:status,action:nil,keyEquivalent:"")
        entry.submenu = submenu
        refresh()
    }
    func schedule() {
        guard available, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval:3600,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.check(manual:false) }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds:15_000_000_000)
            self?.check(manual:false)
        }
    }

    private func setStatus(_ title:String, notify:Bool) {
        status = title
        if notify { owner?.lastMessage = title; owner?.broadcast() }
        refresh()
    }
    func refresh() {
        entry.title = busy ? status : offer.map { "有新版本 · " + $0.version } ?? status
        owner?.statusItem?.length = offer == nil ? NSStatusItem.squareLength : NSStatusItem.variableLength
        owner?.statusItem?.button?.imagePosition = offer == nil ? .imageOnly : .imageLeading
        owner?.statusItem?.button?.title = offer == nil ? "" : " •"
        submenu.removeAllItems()
        func row(_ text:String,_ action:Selector? = nil,_ enabled:Bool = true) {
            let item = submenu.addItem(withTitle:text,action:action,keyEquivalent:"")
            item.target = self; item.isEnabled = action != nil && enabled && !busy
        }
        row("当前版本 " + (owner?.appVersion ?? "") + " · " + build)
        if owner?.switchInputReady == false { row("请先选择可用的麦克风") }
        else if owner?.canSwitchVersion == false { row("请先完成任务或关闭结果卡") }
        if let release = offer {
            row("可更新至 " + release.version)
            for line in release.notes.split(separator:"\n").prefix(5) {
                row(String(line.prefix(62)))
            }
            submenu.addItem(.separator())
            row("立即更新并重启",#selector(install),owner?.canSwitchVersion == true)
            row("稍后提醒（明天）",#selector(later))
            row("跳过此版本",#selector(skip))
            submenu.addItem(.separator())
        }
        if busy || status != "检查更新…" { row(status) }
        row("检查更新…",#selector(manualCheck),available)
        if let old = previous {
            row("回退到 " + old.version + " 并重启",#selector(restore),owner?.canSwitchVersion == true)
        }
    }
    @objc private func manualCheck() { check(manual:true) }
    @objc private func later() {
        guard !busy else { return }
        defaults.set(Date().addingTimeInterval(86400),forKey:"releaseLater")
        offer = nil; setStatus("明天再提醒",notify:true)
    }
    @objc private func skip() {
        guard !busy, let offer else { return }
        defaults.set(offer.build,forKey:"releaseSkipped")
        self.offer = nil; setStatus("已跳过 " + offer.version,notify:true)
    }
    @objc private func install() {
        if let offer { request("install",target:offer.build,digest:offer.digest,manual:true) }
    }
    @objc private func restore() {
        if let previous { request("restore",target:previous.build,digest:"",manual:true) }
    }
    func check(manual:Bool) {
        if !manual {
            guard owner?.phase == "idle", owner?.firstRun?.preparing == false, (defaults.object(forKey:"releaseLater") as? Date ?? .distantPast) <= Date() else { return }
        }
        request("check",target:"",digest:"",manual:manual)
    }

    private func request(_ action:String, target:String, digest:String, manual:Bool) {
        guard available, !busy, !restarting, let owner else { return }
        func canRestore() -> Bool {
            guard action == "restore",
                  DailyRelease.incompatibleShortcuts(target: target, bindings: owner.store.state.preferences.shortcuts)
            else { return true }
            setStatus("旧版不支持左右修饰键单键，请先在设置中改绑或移除这些单键。",notify:true)
            return false
        }
        guard canRestore() else { return }
        let checking = action == "check"
        guard checking || owner.canSwitchVersion else {
            setStatus("请先完成当前任务或关闭结果卡",notify:true); return
        }
        busy = true
        setStatus(checking ? "正在检查更新…" : action == "restore" ? "正在校验旧版…" : "正在下载并校验更新…",notify:manual)
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = QwenASRModel.python
        process.arguments = ["-I","-B","-u",app.appendingPathComponent("Contents/Resources/update_worker.py").path,
                             action,String(getpid()),target,digest]
        process.environment = ["HOME":NSHomeDirectory(),"PATH":"/usr/bin:/bin","TMPDIR":NSTemporaryDirectory()]
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        do { try process.run() }
        catch { busy = false; setStatus("更新组件不可用",notify:manual); return }
        try? input.fileHandleForReading.close(); try? output.fileHandleForWriting.close()
        Task { @MainActor in
            defer { try? input.fileHandleForWriting.close() }
            let response = await Task.detached(priority:.utility) {
                var data = Data()
                while data.count < 32768 {
                    let part = output.fileHandleForReading.availableData
                    if part.isEmpty { break }
                    data.append(part)
                    if data.contains(10) { break }
                }
                return data
            }.value
            busy = false
            if checking {
                guard let release = try? JSONDecoder().decode(DailyRelease.self,from:response) else {
                    setStatus("无法获取更新，请稍后重试",notify:manual); return
                }
                let show = release.offer(current:build,skipped:defaults.string(forKey:"releaseSkipped"),
                                         later:defaults.object(forKey:"releaseLater") as? Date,manual:manual)
                offer = show ? release : nil
                setStatus(show ? "发现 " + release.version + "，请在菜单栏 ZiVoice 中更新" :
                    release.build > build ? "已跳过此版本" : "已是最新版本",notify:manual)
                return
            }
            guard let receipt = try? JSONDecoder().decode([String:Bool].self,from:response),
                  receipt["prepared"] == true, process.isRunning else {
                setStatus("更新未完成，请检查网络、安装位置和签名",notify:true); return
            }
            guard owner.canSwitchVersion else {
                setStatus("当前任务未结束，已取消切换，请稍后重试",notify:true); return
            }
            guard canRestore() else { return }
            do {
                try owner.store.save()
                restarting = true
                try input.fileHandleForWriting.write(contentsOf:Data("commit\n".utf8))
                NSApp.terminate(nil)
            } catch {
                restarting = false
                setStatus("无法保存或切换版本，已保留原版",notify:true)
            }
        }
    }
}
