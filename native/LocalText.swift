import Foundation
import CryptoKit
import Darwin

enum LocalTextModel {
    static let name = "Qwen3-4B-Instruct-2507 Q4_K_M · B3"
    static let alias = "zivoice-qwen3-4b-instruct-2507-q4km"
    static let bytes: UInt64 = 2_497_281_120
    static let sha256 = "3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597"
    static var runtime: URL {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/llama-server")
        if ZiVoicePaths.isSelfUsePackage || FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        // Preserve the existing development installation; new packages include
        // their pinned server and do not use a global Homebrew version.
        return URL(fileURLWithPath: "/opt/homebrew/bin/llama-server")
    }
    static var file: URL { ZiVoicePaths.models.appendingPathComponent("Qwen3-4B-Instruct-2507-Q4_K_M.gguf") }
    static var available: Bool {
        FileManager.default.isExecutableFile(atPath: runtime.path) && ((try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.uint64Value == bytes)
    }
    static func validate() throws {
        guard available else { throw ZiError("本机整理模型或 llama.cpp 不完整，请检查模型与服务。不会自动改用云端。") }
        let stream = try FileHandle(forReadingFrom:file)
        defer { try? stream.close() }
        var hash = SHA256()
        while let block = try autoreleasepool(invoking:{ try stream.read(upToCount:4*1024*1024) }), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data:block)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == sha256 else { throw ZiError("本机整理模型校验失败，已停止加载。") }
    }
    static func config(port: Int) -> ServiceConfig { ServiceConfig(provider: "local", endpoint: "http://127.0.0.1:\(port)/v1", model: alias, allowRemote: false) }
    static func usesLocal(_ preferences: Preferences, mode: String) -> Bool { mode == "dictation" && preferences.localDictation == true }
    static func validateText(_ text: String) throws {
        guard text.count <= 3000, text.utf8.count <= 12000 else { throw ZiError("本机整理单次最多支持3000字，请分段口述；原始文字已保留，不会截断输入。") }
    }
    static func freePort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ZiError("无法准备本机模型连接。") }; defer { close(fd) }
        var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET); address.sin_addr.s_addr = inet_addr("127.0.0.1"); address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { throw ZiError("无法分配本机模型端口。") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let read = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        guard read == 0 else { throw ZiError("无法读取本机模型端口。") }
        return Int(UInt16(bigEndian: address.sin_port))
    }
}

/// One private, authenticated loopback runtime. No saved cloud credential enters it.
@MainActor final class LocalTextRuntime {
    struct Connection { let config: ServiceConfig; let key: String }
    private var host: Process?
    private var connection: Connection?
    private var preparation: Task<Connection, Error>?
    private var epoch = UUID()
    private(set) var status = "未启动"
    var onChange: (() -> Void)?
    let services: ModelServices
    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        services = ModelServices(configuration: configuration)
    }
    // At most one fixed, content-free preparation per local model process.
    // Never use the result as text or retain the user's voice or transcript.
    private var prefixWork: Task<Void, Never>?
    private var prefixAttempted = false
    func prepareDictationPrefix(eligible: @escaping @MainActor () -> Bool) {
        guard !prefixAttempted, prefixWork == nil, let connection, host?.isRunning == true else { return }
        let ticket = epoch
        prefixWork = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 240_000_000)
            guard let self, self.epoch == ticket, !Task.isCancelled else { return }
            defer { if self.epoch == ticket { self.prefixWork = nil } }
            guard eligible(), self.host?.isRunning == true, self.connection?.key == connection.key else { return }
            self.prefixAttempted = true
            let messages = [["role":"system","content":ModelServices.b3Instructions],
                            ["role":"user","content":ModelServices.b3Input("",style:[])]]
            guard var request = try? self.services.chatRequest(config:connection.config,key:connection.key,
                                                               messages:messages,maxTokens:1,lightweight:true) else { return }
            request.timeoutInterval = 5
            _ = try? await self.services.send(request)
        }
    }
    func cancelPrefix() {
        prefixWork?.cancel()
        prefixWork = nil
    }
    func warm() {
        guard preparation == nil, host?.isRunning != true else { return }
        let ticket = epoch
        Task { if ticket == epoch { _ = try? await ready() } }
    }
    func ready() async throws -> Connection {
        try Task.checkCancellation()
        if let connection, host?.isRunning == true { return connection }
        if let preparation { return try await preparation.value }
        let ticket = epoch
        let task = Task { @MainActor [self] () throws -> Connection in
            self.status = "正在加载本机模型…"; self.onChange?()
            do {
                try await Task.detached(priority: .utility) { try LocalTextModel.validate() }.value
                try Task.checkCancellation()
                guard ticket == self.epoch else { throw CancellationError() }
                let port = try LocalTextModel.freePort()
                let key = UUID().uuidString + UUID().uuidString
                let connection = Connection(config: LocalTextModel.config(port: port), key: key)
                guard let executable = Bundle.main.executableURL else { throw ZiError("找不到 ZiVoice 模型管理程序。") }
                let process = Process(); process.executableURL = executable
                process.arguments = ["--local-text-host", String(ProcessInfo.processInfo.processIdentifier), String(port)]
                if !ZiVoicePaths.isPreviewBuild, let root = ZiVoicePaths.validationRoot { process.arguments! += ["--validation-data-root", root.path] }
                process.environment = ["HOME": NSHomeDirectory(), "PATH": "/opt/homebrew/bin:/usr/bin:/bin", "TMPDIR": NSTemporaryDirectory(), "LLAMA_API_KEY": key]
                process.standardInput = FileHandle.nullDevice; process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
                process.terminationHandler = { [weak self] process in
                    Task { @MainActor in
                        guard let self, ticket == self.epoch, self.host === process else { return }
                        self.cancelPrefix(); self.prefixAttempted = false
                        self.connection = nil; self.status = "本机模型已停止，下一次口述将重新加载"; self.onChange?()
                    }
                }
                try process.run(); self.host = process
                let started = Date()
                while Date().timeIntervalSince(started) < 45 {
                    try Task.checkCancellation()
                    guard ticket == self.epoch, process.isRunning else { throw ZiError("本机模型启动失败，请检查 llama.cpp 和模型文件。") }
                    var request = URLRequest(url: try validatedServiceURL(connection.config, suffix: "models")); request.timeoutInterval = 1
                    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                    if let reply = try? await self.services.send(request), let models = reply["data"] as? [[String: Any]], models.contains(where: { $0["id"] as? String == LocalTextModel.alias }) {
                        guard ticket == self.epoch, process.isRunning else { throw CancellationError() }
                        self.connection = connection; self.status = "已就绪 · 仅本机"; self.onChange?(); return connection
                    }
                    try await Task.sleep(nanoseconds: 150_000_000)
                }
                throw ZiError("本机模型加载超时，请稍后重试；不会自动改用云端。")
            } catch {
                if ticket == self.epoch { if self.host?.isRunning == true { self.host?.terminate() }; self.host = nil; self.connection = nil; self.status = (error as? ZiError)?.message ?? "本机模型尚未就绪"; self.onChange?() }
                throw error
            }
        }
        preparation = task
        defer { if ticket == epoch { preparation = nil } }
        return try await task.value
    }
    func stop() {
        cancelPrefix(); prefixAttempted = false
        epoch = UUID(); preparation?.cancel(); preparation = nil
        if host?.isRunning == true { host?.terminate() }
        host = nil; connection = nil; status = "未启动"; onChange?()
    }
}

/// A minimal watchdog owns llama-server and releases it if the GUI exits/crashes.
/// This role never loads StateStore, Keychain, AppKit UI or private transcripts.
func runLocalTextHost(parent: pid_t, port: Int) throws -> Never {
    guard parent > 1, getppid() == parent, (1024...65535).contains(port), let key = ProcessInfo.processInfo.environment["LLAMA_API_KEY"], key.count == 72 else { throw ZiError("模型管理进程参数无效。") }
    let child = Process(); child.executableURL = LocalTextModel.runtime
    child.arguments = ["--model", LocalTextModel.file.path, "--host", "127.0.0.1", "--port", String(port), "--alias", LocalTextModel.alias, "--ctx-size", "8192", "--cache-ram", "0", "--parallel", "1", "--gpu-layers", "all", "--no-webui", "--no-slots", "--log-disable", "--threads", "4", "--poll", "0", "--poll-batch", "0", "--temp", "0"]
    // One slot keeps its live prefix. Do not retain extra copies of prior dictations.
    child.environment = ["ZIVOICE_ELASTIC_KV": "1", "HOME": NSHomeDirectory(), "PATH": "/opt/homebrew/bin:/usr/bin:/bin", "TMPDIR": NSTemporaryDirectory(), "LLAMA_API_KEY": key]
    child.standardInput = FileHandle.nullDevice; child.standardOutput = FileHandle.nullDevice; child.standardError = FileHandle.nullDevice
    child.terminationHandler = { process in DispatchQueue.main.async { exit(process.terminationStatus) } }
    var stopping = false
    func stop() {
        guard !stopping else { return }; stopping = true
        guard child.isRunning else { exit(0) }
        child.terminate()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }
    }
    signal(SIGTERM, SIG_IGN); signal(SIGINT, SIG_IGN)
    let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main); termination.setEventHandler { stop() }; termination.resume()
    let interrupt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main); interrupt.setEventHandler { stop() }; interrupt.resume()
    let monitor = DispatchSource.makeTimerSource(queue: .main); monitor.schedule(deadline: .now(), repeating: .milliseconds(250)); monitor.setEventHandler { if getppid() != parent { stop() } }; monitor.resume()
    try child.run()
    withExtendedLifetime((termination, interrupt, monitor)) { dispatchMain() }
}
