import AppKit

struct DailyRelease: Codable, Equatable {
    let version: String
    let build: String
    let notes: String
    let digest: String
    var size: Int? = nil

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

struct UpdateFrame: Decodable {
    let phase: String?
    let received, total, speed: Int?
    let prepared: Bool?
    let error: String?
}

// A read may contain half a progress line, or several lines and a receipt.
struct UpdateLines {
    private var pending = Data()
    mutating func append(_ part:Data) throws -> [Data] {
        var result = [Data]()
        pending.append(part)
        while let end = pending.firstIndex(of:10) {
            guard end - pending.startIndex <= 32768 else { throw ZiError("更新响应过长") }
            result.append(Data(pending[..<end]))
            pending.removeSubrange(...end)
        }
        guard pending.count <= 32768 else { throw ZiError("更新响应过长") }
        return result
    }
}

struct UpdateDisplay {
    enum Phase: String { case idle, checking, offer, connecting, download, verify, stage, ready, restoring, restarting, failed, cancelling }
    var phase: Phase = .idle
    var release: DailyRelease?
    var message = "检查更新…"
    var received = 0, total = 0, speed = 0
    var reconnecting = false
    var percent:Int { total > 0 ? received * 100 / total : 0 }
    var title:String {
        switch phase {
        case .checking: return "正在检查更新…"
        case .offer: return "有新版本 · " + (release?.version ?? "")
        case .connecting: return "正在连接下载服务…"
        case .download where reconnecting: return "连接中断，正在自动续传　\(percent)%"
        case .download: return "正在下载更新　\(percent)%"
        case .verify: return "正在校验安装包…"
        case .stage: return "正在检查签名与运行环境…"
        case .ready: return "更新已就绪"
        case .restoring: return "正在校验旧版…"
        case .restarting: return "正在重启…"
        case .cancelling: return "正在取消下载…"
        case .failed, .idle: return message
        }
    }
    var details:String {
        guard phase == .download else { return "" }
        let amount = String(format:"%.1f / %.1f MB",Double(received)/1048576,Double(total)/1048576)
        guard speed > 0, received < total else { return amount }
        let rate = speed < 1048576 ? String(format:"%.0f KB/s",Double(speed)/1024) : String(format:"%.1f MB/s",Double(speed)/1048576)
        let seconds = (total - received + speed - 1) / speed
        return amount + "　" + rate + "　约 " + (seconds >= 60 ? "\((seconds+59)/60) 分钟" : "\(seconds) 秒")
    }
    var notes:String {
        let lines = (release?.notes ?? "").split(separator:"\n").map { $0.trimmingCharacters(in:.whitespaces) }
        return lines.filter { $0.hasPrefix("- ") || $0.hasPrefix("* ") }.prefix(3).map {
            "• " + $0.dropFirst(2).replacingOccurrences(of:"**",with:"").replacingOccurrences(of:"`",with:"")
        }.joined(separator:"\n")
    }
    var snapshot:[String:Any] {
        ["phase":phase.rawValue,"title":title,"percent":percent,"details":details,
         "version":release?.version ?? "","notes":notes,"size":release?.size ?? 0]
    }
    mutating func update(_ frame:UpdateFrame) -> Bool {
        // Keep the existing download controls and progress visible during backoff.
        let retry = frame.phase == "retry"
        guard let name=frame.phase, let next=Phase(rawValue:retry ? "download" : name),
              let amount=frame.received, let length=frame.total, let rate=frame.speed,
              length == release?.size, (1...1073741824).contains(length),
              (0...length).contains(amount), (0...Int.max/2).contains(rate) else { return false }
        // A server which ignores Range may force a fresh 200 after reconnecting.
        let restart = reconnecting && name == "download" && amount == 0 && rate == 0
        guard (amount >= received || restart), !retry || (rate == 0 && amount < length) else { return false }
        switch (phase,next) {
        case (.connecting,.download),(.download,.download): break
        case (.download,.verify),(.verify,.stage):
            guard received == length && amount == length else { return false }
        default: return false
        }
        received=amount; total=length; speed=rate; phase=next; reconnecting=retry
        return true
    }
}

@MainActor final class ReleaseUpdates: NSObject {
    weak var owner: ApplicationController?
    private var entry=NSMenuItem()
    private var meterItem=NSMenuItem()
    private let meter=NSProgressIndicator(frame:NSRect(x:16,y:5,width:198,height:6))
    private var display=UpdateDisplay()
    private var panel: SoftwareUpdatePanel?
    private var timer: Timer?
    private var command:FileHandle?
    private var process:Process?
    private var action=""
    private var requestedBuild=""
    private var manual=false
    private(set) var restarting=false
    private let defaults=UserDefaults.standard
    private let build=Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? ""
    private let app=Bundle.main.bundleURL
    private var available:Bool {
        ZiVoicePaths.isSelfUsePackage && !ZiVoicePaths.isPreviewBuild && ZiVoicePaths.validationRoot == nil &&
        Bundle.main.bundleIdentifier == "com.zivoice.desktop"
    }
    private var previous:(build:String,version:String)? {
        let file=app.deletingLastPathComponent().appendingPathComponent(".ZiVoice-updates/Previous.app/Contents/Info.plist")
        guard let info=NSDictionary(contentsOf:file), let v=info["CFBundleShortVersionString"] as? String,
              let old=info["CFBundleVersion"] as? String,old.count == 12,old < build else { return nil }
        return (old,v)
    }
    var snapshot:[String:Any] {
        var data=display.snapshot
        data["available"]=available
        data["previous"]=previous?.version ?? ""
        return data
    }
    func attach(_ owner:ApplicationController,_ menu:NSMenu) {
        self.owner=owner
        bind(menu)
    }
    func bind(_ menu:NSMenu) {
        entry.target=nil; entry.action=nil
        entry=menu.addItem(withTitle:"软件更新",action:#selector(present),keyEquivalent:"")
        entry.target=self
        meter.removeFromSuperview()
        meter.isIndeterminate=false; meter.minValue=0; meter.maxValue=100; meter.controlSize = .small
        let box=NSView(frame:NSRect(x:0,y:0,width:230,height:16))
        meter.autoresizingMask=[.width]
        box.addSubview(meter)
        meterItem=NSMenuItem(); meterItem.view=box
        menu.addItem(meterItem)
        refresh()
    }
    func schedule() {
        guard available, timer == nil else { return }
        timer=Timer.scheduledTimer(withTimeInterval:3600,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.check(manual:false) }
        }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds:15_000_000_000)
            self?.check(manual:false)
        }
    }
    func activityChanged() {
        if panel?.window.isVisible == true { refresh() }
    }
    func refresh() {
        renderMenu(display)
        panel?.render(display, current:owner?.appVersion ?? "", previous:previous?.version, available:available,
                      activeTask:owner?.phase != "idle")
    }
    func renderMenu(_ value:UpdateDisplay) {
        let title=value.phase == .failed ? "更新未完成 · 查看详情" : value.title
        if entry.title != title { entry.title=title }
        if meterItem.isHidden != (value.phase != .download) { meterItem.isHidden = value.phase != .download }
        meter.doubleValue=Double(value.percent)
        meter.setAccessibilityLabel("下载进度 \(value.percent)%")
    }
    private func changed() {
        refresh()
        if owner?.window?.isVisible == true { owner?.emit(["type":"release","release":snapshot]) }
    }
    @objc func present() {
        if panel == nil {
            let view=SoftwareUpdatePanel()
            view.onAction={ [weak self] choice in self?.performUpdate(choice) }
            panel=view
        }
        refresh()
        panel?.show()
        if display.phase == .idle && display.message == "检查更新…" && available { check(manual:true) }
    }
    private func performUpdate(_ choice:SoftwareUpdatePanel.Choice) {
        guard available,!restarting,let owner else { return }
        panel?.hint.stringValue=""
        switch choice {
        case .check: check(manual:true)
        case .later,.skip:
            guard process == nil, let release=display.release else { return }
            if choice == .skip { defaults.set(release.build,forKey:"releaseSkipped") }
            else { defaults.set(Date().addingTimeInterval(86400),forKey:"releaseLater") }
            display=UpdateDisplay(message:choice == .skip ? "已跳过 "+release.version : "明天再提醒")
            changed(); panel?.hide()
        case .download:
            guard let release=display.release, process == nil else { return }
            request("install",target:release.build,digest:release.digest,manual:true)
        case .cancel:
            guard [.connecting,.download].contains(display.phase) else { return }
            display.phase = .cancelling
            try? command?.close(); command=nil
            changed()
        case .commit:
            guard display.phase == .ready else { return }
            commit()
        case .restore:
            guard let previous, process == nil, canRestore(previous.build) else { return }
            guard owner.canSwitchVersion else { explainBusy(); return }
            request("restore",target:previous.build,digest:"",manual:true)
        }
    }
    private func explainBusy() {
        if owner?.accountReadyForUpdate == false {
            panel?.hint.stringValue="请先完成账户操作，或在账户页取消邮件验证。";return
        }
        panel?.hint.stringValue=owner?.switchInputReady == false ? "请先选择可用的麦克风" : "请先结束当前任务并关闭结果卡，再试一次。"
    }
    private func canRestore(_ target:String) -> Bool {
        guard let owner else { return false }
        if DailyRelease.incompatibleShortcuts(target:target,bindings:owner.store.state.preferences.shortcuts) {
            panel?.hint.stringValue="请先改绑或移除旧版不支持的修饰键单键。"
            return false
        }
        return true
    }
    func check(manual:Bool) {
        guard available,process == nil,!restarting else { return }
        if !manual {
            guard panel?.window.isVisible != true, owner?.phase == "idle",owner?.firstRun?.preparing == false,
                  (defaults.object(forKey:"releaseLater") as? Date ?? .distantPast) <= Date() else { return }
        }
        request("check",target:"",digest:"",manual:manual)
    }

    private func request(_ task:String,target:String,digest:String,manual:Bool) {
        let child=Process(), input=Pipe(), output=Pipe()
        child.executableURL=QwenASRModel.python
        child.arguments=["-I","-B","-u",app.appendingPathComponent("Contents/Resources/update_worker.py").path,
                         task,String(getpid()),target,digest]
        child.environment=["HOME":NSHomeDirectory(),"PATH":"/usr/bin:/bin","TMPDIR":NSTemporaryDirectory()]
        child.standardInput=input;child.standardOutput=output;child.standardError=FileHandle.nullDevice
        action=task; self.manual=manual;requestedBuild=target
        display=UpdateDisplay(phase:task=="check" ? .checking : task=="restore" ? .restoring : .connecting,
                              release:task=="install" ? display.release : nil)
        process=child;command=input.fileHandleForWriting
        _ = fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)
        changed()
        do { try child.run() } catch { fail("无法启动更新组件");return }
        try? input.fileHandleForReading.close();try? output.fileHandleForWriting.close()
        Self.readFrames(output.fileHandleForReading) { [weak self] line in self?.receive(line,from:child) }
    }
    nonisolated static func readFrames(_ reader:FileHandle,receive:@escaping @MainActor @Sendable (Data?)->Void) {
        DispatchQueue.global(qos:.utility).async {
            var lines=UpdateLines()
            func deliver(_ line:Data?) {
                // NSMenu tracks events in a nested run loop while the menu is open.
                RunLoop.main.perform(inModes:[.common,.eventTracking,.default]) {
                    MainActor.assumeIsolated { receive(line) }
                }
            }
            defer { try? reader.close();deliver(nil) }
            do {
                while true {
                    let part=reader.availableData
                    if part.isEmpty { break }
                    for line in try lines.append(part) { deliver(line) }
                }
            } catch { return }
        }
    }

    func shutdown() {
        try? command?.close();command=nil;process=nil
    }
    private func fail(_ message:String, retry:DailyRelease?=nil) {
        shutdown()
        display=UpdateDisplay(phase:.failed,release:retry,message:message)
        changed()
    }
    private func receive(_ line:Data?,from child:Process) {
        guard child === process,!restarting else { return }
        if display.phase == .cancelling {
            if line == nil {
                shutdown();display=UpdateDisplay(phase:.offer,release:display.release);changed()
            }
            return
        }
        guard let line else { fail("更新连接已断开，请重新检查");return }
        if action=="check",let release=try? JSONDecoder().decode(DailyRelease.self,from:line),release.size != nil {
            let show=release.offer(current:build,skipped:defaults.string(forKey:"releaseSkipped"),
                                   later:defaults.object(forKey:"releaseLater") as? Date,manual:manual)
            shutdown()
            display=UpdateDisplay(phase:show ? .offer : .idle,release:show ? release : nil,
                                  message:release.build > build ? "已跳过此版本" : "已是最新版本")
            changed();return
        }
        guard let frame=try? JSONDecoder().decode(UpdateFrame.self,from:line) else {
            fail("更新信息不完整，请重试");return
        }
        if let error=frame.error {
            let retry=action=="install" && !error.contains("版本已变化") && !error.contains("签名")
            let release=retry ? display.release : nil
            fail(error,retry:release)
            return
        }
        if frame.prepared == true,frame.phase == nil,child.isRunning {
            if action=="install",display.phase == .stage {
                display.phase = .ready;changed();return
            }
            if action=="restore",display.phase == .restoring { commit();return }
        }
        guard action=="install",display.update(frame) else { fail("更新响应异常，请重新检查");return }
        changed()
    }
    private func commit() {
        guard let owner,let command,process?.isRunning == true else { fail("更新进程已退出，请重试");return }
        if action=="restore" {
            guard let previous,previous.build == requestedBuild,canRestore(previous.build),owner.canSwitchVersion else {
                fail("回退条件已变化，请检查任务和快捷键");return
            }
        }
        guard owner.canSwitchVersion else { explainBusy();return }
        do {
            try owner.store.save()
            restarting=true
            try command.write(contentsOf:Data("commit\n".utf8))
            display.phase = .restarting;changed()
            NSApp.terminate(nil)
        } catch {
            restarting=false;fail("无法保存或切换版本，已保留原版")
        }
    }
}

@MainActor final class SoftwareUpdatePanel: NSObject {
    enum Choice:Int { case check,download,cancel,commit,restore,later,skip }
    var onAction:((Choice)->Void)?
    let window=NSPanel(contentRect:NSRect(x:0,y:0,width:442,height:330),
                       styleMask:[.titled,.closable,.nonactivatingPanel],backing:.buffered,defer:false)
    let hint=NSTextField(labelWithString:"")
    private let version=NSTextField(labelWithString:"")
    private let notes=NSTextField(wrappingLabelWithString:"")
    let status=NSTextField(labelWithString:"")
    let meter=NSProgressIndicator()
    private let details=NSTextField(labelWithString:"")
    private let controls=NSStackView()
    private let secondary=NSStackView()
    private var controlKey=""
    override init() {
        super.init()
        window.title="ZiVoice 软件更新"
        window.isReleasedWhenClosed=false;window.hidesOnDeactivate=false
        window.level = .floating
        window.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary]
        guard let content=window.contentView else { return }
        content.setAccessibilityIdentifier("zv-update-panel")
        version.font = .systemFont(ofSize:17,weight:.semibold)
        notes.textColor = .secondaryLabelColor
        notes.maximumNumberOfLines=6;notes.lineBreakMode = .byTruncatingTail
        status.font = .monospacedDigitSystemFont(ofSize:14,weight:.medium)
        status.lineBreakMode = .byTruncatingTail
        details.font = .monospacedDigitSystemFont(ofSize:12,weight:.regular)
        details.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize:12);hint.textColor = .secondaryLabelColor
        meter.isIndeterminate=false;meter.minValue=0;meter.maxValue=100
        meter.setAccessibilityLabel("下载进度")
        for (item,y,height) in [(version as NSView,282,25),(notes,172,101),(status,144,23),
                                 (meter,124,15),(details,99,19),(hint,77,19),
                                 (controls,37,34),(secondary,6,25)] {
            content.addSubview(item);item.frame=NSRect(x:22,y:y,width:398,height:height)
        }
        for stack in [controls,secondary] {
            stack.orientation = .horizontal;stack.spacing=10
            stack.distribution = .gravityAreas
        }
    }
    func show() {
        if !window.isVisible { window.center() }
        window.orderFrontRegardless()
    }
    @objc func hide() { window.orderOut(nil) }
    @objc private func pressed(_ sender:NSButton) {
        guard let choice=Choice(rawValue:sender.tag) else { return }
        onAction?(choice)

    }
    func render(_ value:UpdateDisplay,current:String,previous:String?,available:Bool,activeTask:Bool=false) {
        var label="ZiVoice "+current
        if let next=value.release {
            label += "  →  "+next.version
            if let size=next.size { label += String(format:"   ·   %.1f MB",Double(size)/1048576) }
        }
        version.stringValue=label
        notes.stringValue=value.notes.isEmpty ? "从 GitHub Releases 获取应用更新。已有模型和口述记录会保留。" : value.notes
        status.stringValue=available ? value.title : "当前构建不支持在线更新"
        meter.isHidden=value.phase != .download;meter.doubleValue=Double(value.percent)
        details.stringValue=value.details
        let key=[value.phase.rawValue,value.release?.build ?? "",previous ?? "",String(available),String(activeTask)].joined(separator:"/")
        guard controlKey != key else { return }
        controlKey=key;hint.stringValue=""
        for stack in [controls,secondary] { stack.views.forEach { $0.removeFromSuperview() } }
        func button(_ title:String,_ choice:Choice?=nil,link:Bool=false) {
            let item=NSButton(title:title,target:self,action:choice == nil ? #selector(hide) : #selector(pressed(_:)))
            item.tag=choice?.rawValue ?? -1
            item.bezelStyle = .rounded
            if link { item.isBordered=false;item.contentTintColor = .linkColor;item.font = .systemFont(ofSize:12) }
            if choice == .commit || choice == .restore { item.isEnabled = !activeTask }
            item.sizeToFit()
            (link ? secondary : controls).addView(item,in:link ? .leading : .trailing)
        }
        guard available else { button("关闭");return }
        switch value.phase {
        case .offer:
            button("稍后提醒",.later);button("下载更新",.download);button("跳过此版本",.skip,link:true)
        case .failed:
            button("关闭");button("重试",value.release == nil ? .check : .download)
            if value.release != nil { button("重新检查",.check,link:true) }
        case .connecting,.download:
            button("取消下载",.cancel);button("后台下载")
        case .ready:
            button("稍后安装");button("安装并重启",.commit)
            hint.stringValue=activeTask ? "当前任务结束后可安装。" : "退出应用后需重新下载。"
        case .idle: button("完成");button("检查更新",.check)
        case .verify,.stage,.checking: button("后台继续")
        case .restoring,.restarting,.cancelling: break
        }
        if [.idle,.offer,.failed].contains(value.phase),let previous {
            button("回退到 "+previous+" 并重启",.restore,link:true)
        }
        window.contentView?.layoutSubtreeIfNeeded()
    }
}
