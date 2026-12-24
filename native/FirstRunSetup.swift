import AppKit
import AVFoundation
import CryptoKit

// The signed bundle is read-only. Only the application's managed data directory is written.
@MainActor final class FirstRunSetup {
    unowned let owner: ApplicationController
    var phase = "checking"
    var visible = true
    var downloaded: Int64 = 0
    var total: Int64 = 2_128_977_068
    var file = ""
    var errorCode = ""
    var message = "正在检查运行环境与本机资源…"
    var modelsReady = false
    private(set) var checkingExisting = false
    var warmingStage = ""
    var warmingRetryUsed = false
    private var child: Process?
    private var task: Task<Void, Never>?
    var preparing: Bool { task != nil }
    private var ticket = UUID()
    let automaticallyRequired: Bool
    var onChange: (() -> Void)?
    init(owner: ApplicationController) { self.owner = owner; visible = owner.store.state.needsAutomaticLocalSetup == true; automaticallyRequired = visible || owner.store.state.preferences.asr.provider == "qwen3" || owner.store.state.preferences.localDictation == true }
    var permissions: [String: Bool] {
        let actual = FnGate.currentPermissions()
        // In-app trial needs only microphone. AX/input monitoring are neither requested nor installed.
        if ZiVoicePaths.isPreviewBuild { return ["microphone": actual["microphone"] == true, "accessibility": true, "inputMonitoring": true] }
        return actual
    }
    var canRecord: Bool { (!automaticallyRequired && !visible) || (modelsReady && permissions.values.allSatisfy { $0 }) }
    var snapshot: [String: Any] {
        ["shortcut":owner.store.state.preferences.shortcuts["dictation"]?.first ?? "", "visible":visible,"phase":phase,"downloaded":downloaded,"total":total,"file":file,
         "message":message,"errorCode":errorCode,"modelsReady":modelsReady,"warmingStage":warmingStage,"warmingRetryUsed":warmingRetryUsed,"permissions":permissions,
         "canContinue":canRecord,"running":task != nil,
         "microphoneUndetermined":AVCaptureDevice.authorizationStatus(for:.audio) == .notDetermined]
    }
    func changed() { onChange?() }
    func refreshPermissions() {
        if modelsReady { phase = canRecord ? "ready" : "permissions"; message = canRecord ? "准备好了，试试第一句口述。" : (ZiVoicePaths.isPreviewBuild ? "请允许试用版录音，结果仅在试用版预览。" : "在系统设置中为 ZiVoice 开启下方权限，返回后会自动检查。") }
        changed()
    }
    func start() {
        if ZiVoicePaths.isPreviewBuild { startExistingOnly(); return }
        guard task == nil else { return }
        checkingExisting = false
        modelsReady = false; phase = "checking"; errorCode = ""; message = "正在检查运行环境与本机资源…"
        let id = UUID(); ticket = id; changed()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let resources = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources")
                try await Task.detached(priority:.utility) { try Self.validateRuntime(resources) }.value
                try Task.checkCancellation()
                guard self.ticket == id else { return }
                let process = Process(), pipe = Pipe()
                process.executableURL = QwenASRModel.python
                process.arguments = ["-I","-B","-u",resources.appendingPathComponent("bootstrap_worker.py").path,
                                     resources.appendingPathComponent("models.lock.json").path,self.owner.store.directory.path,String(getpid())]
                process.environment = ["HOME":NSHomeDirectory(),"PATH":"/usr/bin:/bin","TMPDIR":NSTemporaryDirectory(),"PYTHONDONTWRITEBYTECODE":"1"]
                process.standardInput = FileHandle.nullDevice; process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
                self.child = process; try process.run()
                // Read away from the main actor. Bound each IPC line to prevent unbounded buffers.
                try await Task.detached(priority:.utility) {
                    var buffer = Data()
                    while true {
                        let data = pipe.fileHandleForReading.availableData
                        if data.isEmpty { break }
                        buffer.append(data)
                        guard buffer.count < 131072 else { process.terminate(); throw ZiError("准备进程返回异常。") }
                        while let end = buffer.firstIndex(of:10) {
                            let line = buffer[..<end]; buffer.removeSubrange(...end)
                            if let value = try JSONSerialization.jsonObject(with:Data(line)) as? [String:Any] { await self.receive(value,id:id) }
                        }
                    }
                    process.waitUntilExit()
                }.value
                guard self.ticket == id else { return }
                self.child = nil
                if self.phase == "paused" { self.task = nil; self.changed(); return }
                guard process.terminationStatus == 0, self.phase == "files_ready" else {
                    if self.phase != "error" { self.fail("runtime") }; self.task = nil; self.changed(); return
                }
                self.phase = "warming"; self.message = "正在加载识别与完整整理模型，首次稍久…"; self.changed()
                if self.owner.services.qwenASRRuntime == nil { self.owner.services.qwenASRRuntime = LocalSpeechRuntime(backend:.qwen3) }
                try await self.owner.services.qwenASRRuntime!.ensureReady(model:QwenASRModel.directory)
                let connection = try await self.owner.localText.ready()
                try Task.checkCancellation(); guard self.ticket == id else { return }
                if self.owner.store.state.needsAutomaticLocalSetup == true {
                    let silence = try await self.owner.services.qwenASRRuntime!.transcribe(pcm:Data(repeating:0,count:16000*4),language:1,model:QwenASRModel.directory)
                    guard silence["status"] as? String == "no_speech" else { throw ZiError("静音检测未通过。") }
                    let smoke = try await self.owner.localText.services.process(text:"明天下午两点开会，请不要转账。",selected:"",mode:"dictation",language:"简体中文",config:connection.config,key:connection.key,terms:[])
                    guard smoke.run.status == "success", !smoke.text.isEmpty else { throw ZiError("完整整理检查未通过。") }
                }
                try self.owner.store.finishAutomaticLocalSetup()
                self.modelsReady = true; self.task = nil
                // Existing configured profiles do not get a surprise onboarding window.
                if self.owner.store.state.preferences.asr.provider == "qwen3", self.canRecord { self.phase = "ready" }
                self.refreshPermissions()
            } catch {
                guard self.ticket == id else { return }
                self.child = nil; self.task = nil
                if !Task.isCancelled { self.fail("runtime") }
            }
        }
    }
    // Login launches may warm existing configured models, but must never invoke
    // the download/bootstrap worker or silently change an unfinished profile.
    func startExistingOnly() {
        guard task == nil else { return }
        checkingExisting = true
        let id = UUID(), preferences = owner.store.state.preferences
        ticket = id; modelsReady = false; phase = "checking"; errorCode = ""; warmingStage = ""; warmingRetryUsed = false
        message = "正在离线检查已有本机模型；登录启动不会下载资源。"; changed()
        task = Task { [weak self] in
            guard let self else { return }
            do {
                let resources = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources")
                try await Task.detached(priority:.utility) { try Self.validateRuntime(resources) }.value
                try Task.checkCancellation(); guard self.ticket == id else { return }
                guard self.owner.store.state.needsAutomaticLocalSetup != true else { throw ZiError("请手动打开应用完成首次准备。") }
                self.phase = "warming"; self.changed()
                // 仅 asr/text 预热的可恢复失败自动重试一次；model-check（含 QwenASRModel.validate）
                // 失败、任务取消、首次配置未完成、ticket 过期、配置改变均不重试。
                // 最终失败后 task 已清空，可由后续 UI 再次调用 startExistingOnly 重新预热。
                var stage = "model_check", retriedWarming = false
                warming: while true {
                    do {
                        stage = "model_check"
                        if preferences.asr.provider == "qwen3" {
                            let model = try QwenASRModel.validate(preferences.asr)
                            if self.owner.services.qwenASRRuntime == nil { self.owner.services.qwenASRRuntime = LocalSpeechRuntime(backend:.qwen3) }
                            stage = "warming_asr"; self.warmingStage = stage
                            try await self.owner.services.qwenASRRuntime!.ensureReady(model:model)
                        } else { stage = "warming_asr"; self.warmingStage = stage; self.owner.services.warmASR(preferences.asr) }
                        if preferences.localDictation == true { stage = "warming_text"; self.warmingStage = stage; _ = try await self.owner.localText.ready() }
                        break warming
                    } catch {
                        // 统一走 FnGate 重试策略：仅可恢复的 asr/text 预热失败自动重试一次。
                        guard FnGate.shouldAutoRetryWarming(stage: stage, retryUsed: retriedWarming,
                              cancelled: Task.isCancelled || error is CancellationError,
                              ticketValid: self.ticket == id,
                              configChanged: !(self.owner.store.state.preferences.asr == preferences.asr && self.owner.store.state.preferences.localDictation == preferences.localDictation),
                              setupIncomplete: self.owner.store.state.needsAutomaticLocalSetup == true) else { throw error }
                        retriedWarming = true; self.warmingRetryUsed = true
                        self.message = "模型预热失败，正在自动重试一次；登录启动不会下载资源。"; self.changed()
                    }
                }
                try Task.checkCancellation(); guard self.ticket == id else { return }
                self.warmingStage = ""; self.warmingRetryUsed = false
                guard self.owner.store.state.preferences.asr == preferences.asr,
                      self.owner.store.state.preferences.localDictation == preferences.localDictation else { throw ZiError("配置已更改，请手动检查资源。") }
                self.modelsReady = true; self.task = nil; self.refreshPermissions()
            } catch {
                guard self.ticket == id else { return }
                self.task = nil
                if !Task.isCancelled {
                    self.fail("runtime")
                    self.message = self.owner.store.state.needsAutomaticLocalSetup == true ? "首次准备未完成：请打开 ZiVoice 应用完成配置向导；后台登录启动不会重复重试。" : "登录启动未下载资源；请手动打开应用检查已有模型和运行环境。"
                    self.changed()
                }
            }
        }
    }
    func receive(_ value: [String:Any], id:UUID) {
        guard ticket == id, let next = value["phase"] as? String,
              ["checking","downloading","verifying","files_ready","paused","error"].contains(next) else { return }
        phase = next
        if let size = value["total"] as? Int64 { total = max(1,size) }
        if let size = value["downloaded"] as? Int64 { downloaded = max(0,min(size,total)) }
        file = String((value["file"] as? String ?? "").prefix(180))
        switch next {
        case "downloading": message = "正在下载本机模型，录音不会上传。"
        case "verifying": message = "正在校验已下载的模型…"
        case "files_ready": message = "下载校验完成，正在准备模型…"
        case "error": fail(value["code"] as? String ?? "network"); return
        default: break
        }; changed()
    }
    func fail(_ code:String) {
        visible = true; phase = "error"; errorCode = code
        let messages = ["network":"下载暂时失败。检查网络后重试，已下载内容会保留。", "space":"可用空间不足，请释放空间后重试。", "integrity":"模型校验未通过。重试会重新下载损坏的分片。", "existing":"已有模型文件与锁定版本不符，已保留原文件。请联系维护者处理。", "busy":"另一个 ZiVoice 正在准备资源。请稍后重试。", "runtime":"运行环境检查或模型加载失败。请重新打开安装包重试；原有数据已保留。", "manifest":"安装包资源清单异常，请使用完整安装包。"]
        message = messages[code] ?? messages["runtime"]!; changed()
    }
    func pause() {
        guard let child, child.isRunning, ["checking","downloading","verifying"].contains(phase) else { return }
        // The existing task drains and reaps the child before retry becomes available.
        child.terminate(); phase = "paused"; message = "已暂停。继续时会复用已校验内容。"; changed()
    }
    func stop() { ticket = UUID(); task?.cancel(); if let child, child.isRunning { child.terminate() }; task = nil }
    func complete() throws {
        guard canRecord else { throw ZiError("模型或必要系统授权尚未就绪。") }
        visible = false; owner.shortcutsEnabled = !ZiVoicePaths.isPreviewBuild && owner.shortcuts.start(); changed()
    }
    nonisolated static func validateRuntime(_ inputRoot:URL) throws {
        let root = inputRoot.resolvingSymlinksInPath().standardizedFileURL
        struct Entry: Decodable { let bytes:Int64; let sha256:String }
        struct Manifest: Decodable { let schema:Int; let files:[String:Entry]; let links:[String:String] }
        let value = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:root.appendingPathComponent("self-use-runtime.json")))
        guard value.schema == 1, value.files.count > 100,
              ["Python/bin/python3.12","bootstrap_worker.py","install_support.py","models.lock.json","asr-requirements.lock"].allSatisfy({value.files[$0] != nil}) else { throw ZiError("运行环境清单不完整。") }
        let pythonRoot = root.appendingPathComponent("Python")
        guard let enumerator = FileManager.default.enumerator(at:pythonRoot,includingPropertiesForKeys:[.isRegularFileKey,.isSymbolicLinkKey]) else { throw ZiError("运行环境目录缺失。") }
        var actualFiles = Set<String>(), actualLinks = Set<String>()
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            try autoreleasepool {
                let name = String(url.path.dropFirst(root.path.count+1))
                let attributes = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                if attributes.isSymbolicLink == true {
                    actualLinks.insert(name)
                    guard value.links[name] == (try FileManager.default.destinationOfSymbolicLink(atPath:url.path)), url.resolvingSymlinksInPath().path.hasPrefix(pythonRoot.path+"/") else { throw ZiError("运行环境链接异常。") }
                } else if attributes.isRegularFile == true { actualFiles.insert(name) }
            }
        }
        guard actualFiles == Set(value.files.keys.filter { $0.hasPrefix("Python/") }), actualLinks == Set(value.links.keys) else { throw ZiError("运行环境包含未知或缺失的文件。") }
        let prefix = root.path + "/"
        let hex = Array("0123456789abcdef".utf8)
        for (name,entry) in value.files {
            try Task.checkCancellation()
            try autoreleasepool {
                let url = root.appendingPathComponent(name).standardizedFileURL
                guard !name.hasPrefix("/"), !name.split(separator:"/").contains(".."), url.path.hasPrefix(root.path+"/"), url.resolvingSymlinksInPath().path.hasPrefix(prefix) else { throw ZiError("运行环境路径异常。") }
                let attributes = try FileManager.default.attributesOfItem(atPath:url.path)
                guard (attributes[.size] as? NSNumber)?.int64Value == entry.bytes else { throw ZiError("运行环境文件不完整。") }
                let handle = try FileHandle(forReadingFrom:url); defer { try? handle.close() }
                var hash = SHA256()
                while let data = try handle.read(upToCount:1<<20), !data.isEmpty { hash.update(data:data) }
                var digest = [UInt8]()
                digest.reserveCapacity(64)
                for byte in hash.finalize() {
                    digest.append(hex[Int(byte >> 4)])
                    digest.append(hex[Int(byte & 15)])
                }
                guard entry.sha256.utf8.elementsEqual(digest) else { throw ZiError("运行环境校验失败。") }
            }
        }
    }
}
