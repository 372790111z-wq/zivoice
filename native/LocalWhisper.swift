import Foundation
import AVFoundation
import Darwin

/// One owned child and two anonymous pipes. Audio never crosses a socket or disk
/// boundary beyond the existing recording. No previous-utterance prompting.
@MainActor final class LocalSpeechRuntime {
    enum Backend { case whisper, qwen3 }
    private let backend: Backend
    init(backend: Backend = .whisper) { self.backend = backend }
    private var host: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var modelPath: String?
    private var preparation: Task<Void, Error>?
    var onChange: (() -> Void)?
    var stateDescription: String { ready && host?.isRunning == true ? "已就绪 · 仅本机" : preparation != nil ? "正在预加载本机识别…" : "未启动" }
    private var ready = false
    private var busy = false
    var reusableAfterCaptureCancel: Bool {
        backend == .qwen3 && ready && !busy && preparation == nil && host?.isRunning == true
    }
    private var epoch = UUID()
    static var executable: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/zivoice-asr-worker") }

    func warm(model: URL) {
        guard modelPath != model.path || (preparation == nil && !(ready && host?.isRunning == true)) else { return }
        let ticket = epoch
        Task { if ticket == epoch { try? await prepare(model:model) } }
    }
    func ensureReady(model: URL) async throws { try await prepare(model:model) }
    func stop() {
        epoch = UUID(); ready = false; busy = false
        preparation?.cancel(); preparation = nil
        let process = host; host = nil; modelPath = nil
        try? input?.close(); input = nil; output = nil
        onChange?()
        if let process, process.isRunning {
            process.terminate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        }
    }
    private func prepare(model: URL) async throws {
        try Task.checkCancellation()
        if modelPath == model.path {
            if ready && host?.isRunning == true { return }
            if let preparation { return try await preparation.value }
        }
        stop(); modelPath = model.path
        let ticket = epoch
        let task = Task { @MainActor [self] in
            guard FileManager.default.isExecutableFile(atPath: Self.executable.path) else { throw ZiError("本机识别宿主缺失，请恢复完整 ZiVoice 应用包。") }
            let process = Process(), incoming = Pipe(), outgoing = Pipe()
            guard fcntl(incoming.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { throw ZiError("无法安全准备本机识别管道。") }
            if backend == .whisper {
                process.executableURL = Self.executable
                process.arguments = [String(ProcessInfo.processInfo.processIdentifier), model.path, WhisperInput.vadModel.path]
            } else {
                guard FileManager.default.isExecutableFile(atPath:QwenASRModel.python.path), FileManager.default.fileExists(atPath:QwenASRModel.worker.path) else { throw ZiError("本机Qwen3语音识别运行环境缺失，请恢复已授权的安装。") }
                process.executableURL = QwenASRModel.python
                process.arguments = ["-I","-B","-u",QwenASRModel.worker.path,String(ProcessInfo.processInfo.processIdentifier),model.path,Self.executable.path,WhisperInput.vadModel.path]
            }
            process.environment = ["HOME":NSHomeDirectory(),"PATH":"/usr/bin:/bin","TMPDIR":NSTemporaryDirectory()]
            if backend == .qwen3 {
                process.environment?["HF_HOME"] = QwenASRModel.runtime.appendingPathComponent("cache/huggingface").path
                process.environment?["HF_HUB_OFFLINE"] = "1"
                process.environment?["TRANSFORMERS_OFFLINE"] = "1"
                process.environment?["HF_HUB_DISABLE_TELEMETRY"] = "1"
                process.environment?["DO_NOT_TRACK"] = "1"
                process.environment?["TOKENIZERS_PARALLELISM"] = "false"
                if ZiVoicePaths.validationRoot != nil { process.environment?["ZIVOICE_VALIDATION_MODEL_ROOT"] = QwenASRModel.directory.path }
            }
            process.standardInput = incoming; process.standardOutput = outgoing; process.standardError = FileHandle.nullDevice
            try process.run()
            // Parent must not retain the child's pipe ends: EOF must be observable
            // when the child dies, including during model loading or a failed decode.
            try incoming.fileHandleForReading.close(); try outgoing.fileHandleForWriting.close()
            self.host = process; self.input = incoming.fileHandleForWriting; self.output = outgoing.fileHandleForReading
            let timeout = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds:30_000_000_000)
                guard !Task.isCancelled, let self, self.epoch == ticket else { return }; self.stop()
            }
            defer { timeout.cancel() }
            let response = try await Task.detached(priority:.utility) { try Self.readReply(outgoing.fileHandleForReading) }.value
            try Task.checkCancellation()
            let expectedVersion = backend == .whisper ? "1.9.1" : QwenASRModel.protocolVersion
            guard ticket == self.epoch, process.isRunning, response["status"] as? String == "ready", response["version"] as? String == expectedVersion else { throw ZiError(backend == .whisper ? "本机识别模型未就绪，请检查已安装的 whisper.cpp 1.9.1 与模型。" : "本机Qwen3识别模型未就绪，请检查已授权的隔离环境与固定模型文件。") }
            self.ready = true; self.onChange?()
        }
        preparation = task; onChange?()
        do { try await task.value; if ticket == epoch { preparation = nil } }
        catch { if ticket == epoch { stop() }; throw error }
    }
    func transcribe(pcm: Data, language: UInt32, model: URL, hotwords:[String] = []) async throws -> [String:Any] {
        guard language <= (backend == .qwen3 ? 7 : 3) else { throw ZiError("无效的本机识别请求选项。") }
        guard hotwords.isEmpty || backend == .qwen3 else { throw ZiError("该识别引擎尚不支持词典提示。") }
        let glossary = try JSONSerialization.data(withJSONObject:hotwords)
        guard glossary.count <= 16384 else { throw ZiError("词典提示过长。") }
        try await prepare(model:model); try Task.checkCancellation()
        guard !busy, let input, let output, let process = host, process.isRunning else { throw ZiError("本机识别正在运行，请等待本次结束。") }
        guard !pcm.isEmpty, pcm.count % 4 == 0, pcm.count / 4 <= 16000 * 1800 else { throw ZiError("本机识别音频无效或超过30分钟；未截断录音。") }
        busy = true; let ticket = epoch
        defer { if epoch == ticket { busy = false } }
        let timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds:120_000_000_000)
            guard !Task.isCancelled, let self, self.epoch == ticket else { return }; self.stop()
        }
        defer { timeout.cancel() }
        do {
            let result = try await withTaskCancellationHandler(operation: {
                try await Task.detached(priority:.userInitiated) {
                    var count = UInt32(pcm.count/4).bigEndian, language = (language | (hotwords.isEmpty ? 0 : 8)).bigEndian
                    var frame = withUnsafeBytes(of:&count) { Data($0) }
                    frame.append(withUnsafeBytes(of:&language) { Data($0) })
                    if !hotwords.isEmpty { var size=UInt32(glossary.count).bigEndian; frame.append(withUnsafeBytes(of:&size) { Data($0) }); frame.append(glossary) }
                    frame.append(pcm)
                    try input.write(contentsOf:frame)
                    return try Self.readReply(output)
                }.value
            }, onCancel: { Task { @MainActor [weak self] in if self?.epoch == ticket { self?.stop() } } })
            try Task.checkCancellation()
            guard ticket == epoch, process.isRunning else { throw ZiError("本机识别进程已停止，请重试。") }
            return result
        } catch { if ticket == epoch { stop() }; try Task.checkCancellation(); throw error }
    }
    nonisolated static func readReply(_ file: FileHandle) throws -> [String:Any] {
        func exact(_ count:Int) throws -> Data {
            var data = Data()
            while data.count < count {
                guard let chunk = try file.read(upToCount:count-data.count), !chunk.isEmpty else { throw ZiError("本机识别进程连接已结束；没有返回有效结果。") }
                data.append(chunk)
            }
            return data
        }
        let header = try exact(4)
        let length = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length > 0, length <= 1_048_576 else { throw ZiError("本机识别返回的结果长度无效。") }
        guard let value = try JSONSerialization.jsonObject(with:exact(Int(length))) as? [String:Any] else { throw ZiError("本机识别结果格式无效。") }
        return value
    }
}

extension WhisperInput {
    static func pcm(_ url:URL, audio:RecognitionAudioOptions = .init()) throws -> (Data, [String:Double]) {
        let file = try AVAudioFile(forReading:url,commonFormat:.pcmFormatFloat32,interleaved:false)
        guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1, file.length > 0, file.length <= 16000 * 1800 else { throw ZiError("本机识别需要完整的16kHz单声道录音，最多30分钟；未继续识别。") }
        guard let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:8192) else { throw ZiError("无法读取录音。") }
        let processor=ZiVoiceAudioDSP(sampleRate:16000,noiseSuppression:audio.suppress,automaticGain:audio.limit)
        var data = Data(), squares = 0.0, peak = 0.0, clipped = 0, count = 0
        while file.framePosition < file.length {
            try Task.checkCancellation(); try file.read(into:buffer)
            guard buffer.frameLength > 0, let samples = buffer.floatChannelData?[0] else { throw ZiError("录音读取不完整。") }
            for i in 0..<Int(buffer.frameLength) {
                let x = Double(samples[i]); guard x.isFinite, abs(x) <= 1.01 else { throw ZiError("录音包含无效采样。") }
                squares += x*x; peak = max(peak,abs(x)); if abs(x) >= 0.999 { clipped += 1 }; count += 1
            }
            // Measure the source, then process only the transient decoder input.
            processor.process(samples,count:Int(buffer.frameLength))
            data.append(UnsafeBufferPointer(start:samples,count:Int(buffer.frameLength)))
        }
        guard count == file.length else { throw ZiError("录音帧数不完整。") }
        return (data,["samples":Double(count),"rms":sqrt(squares/Double(count)),"peak":peak,"clippedFraction":Double(clipped)/Double(count)])
    }
}
