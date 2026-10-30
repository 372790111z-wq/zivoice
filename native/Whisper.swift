import Foundation
import AVFoundation
import CryptoKit

enum WhisperInput {
    static var vadModel: URL { FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("ZiVoice/Models/ggml-silero-v6.2.0.bin") }
    static func validatedVAD(_ url: URL = vadModel) throws -> URL {
        guard let data = try? Data(contentsOf:url), data.count == 885098,
              SHA256.hash(data:data).map({ String(format:"%02x",$0) }).joined() == "2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987" else {
            throw ZiError("本机语音活动检测模型缺失或校验失败，未继续识别；请恢复已授权的 ggml-silero-v6.2.0.bin。")
        }
        return url
    }
    // This rejects digital silence only. It is not VAD or music/noise removal;
    // do not discard quiet speech based on an arbitrary amplitude threshold.
    static func containsNonzeroPCM(_ url: URL) throws -> Bool {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192) else { throw ZiError("无法读取本机识别音频。") }
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer)
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            for channel in 0..<Int(buffer.format.channelCount) {
                for i in 0..<Int(buffer.frameLength) where channels[channel][i].isFinite && channels[channel][i] != 0 { return true }
            }
        }
        return false
    }
}

extension ModelServices {
    static var whisperExecutable: URL {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/whisper-cli")
        return FileManager.default.isExecutableFile(atPath:bundled.path) ? bundled : URL(fileURLWithPath:"/opt/homebrew/bin/whisper-cli")
    }
    static func validateWhisper(_ config: ServiceConfig) throws -> URL {
        guard FileManager.default.isExecutableFile(atPath: whisperExecutable.path) else { throw ZiError("本机 whisper-cli 不可用；应用不会自动安装。") }
        guard config.endpoint.hasPrefix("/"), !config.endpoint.contains("\n") else { throw ZiError("请选择完整的本地 GGML 模型文件路径。") }
        let file = URL(fileURLWithPath: config.endpoint).standardizedFileURL
        guard file.pathExtension == "bin", let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size]) as? NSNumber, size.int64Value > 10_000_000 else { throw ZiError("模型文件不存在或不是完整权重；for-tests 空模型不能用于识别。") }
        guard !config.model.isEmpty else { throw ZiError("请填写模型显示名称，例如 Whisper base。") }
        _ = try WhisperInput.validatedVAD()
        return file
    }
    @MainActor func transcribeWhisperCLI(url: URL, config: ServiceConfig, locale: String) async throws -> RecognitionOutput {
        let model = try Self.validateWhisper(config), start = Date(), requestID = UUID()
        try Task.checkCancellation()
        guard try WhisperInput.containsNonzeroPCM(url) else { throw NoSpeechDetected() }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("ZiVoice-Whisper-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let stem = scratch.appendingPathComponent("result")
        let process = Process(); process.executableURL = Self.whisperExecutable
        let language = locale.hasPrefix("zh") ? "zh" : locale.hasPrefix("ja") ? "ja" : locale.hasPrefix("en") ? "en" : "auto"
        // The installed runtime chooses its available backend. Forcing -ng
        // bypassed Metal on the user's M5 and added avoidable recognition time.
        process.arguments = ["-m", model.path, "-f", url.path, "-l", language, "-oj", "-of", stem.path, "-np", "-nt", "-t", "4", "--vad", "--vad-model", WhisperInput.vadModel.path, "--vad-speech-pad-ms", "150"]
        process.standardOutput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        let data: Data = try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                cliContinuation = continuation; cliProcess = process; cliRequestID = requestID
                process.terminationHandler = { [weak self] finished in
                    DispatchQueue.main.async {
                        guard let self, self.cliRequestID == requestID, let pending = self.cliContinuation else { return }
                        self.cliContinuation = nil; self.cliProcess = nil
                        guard finished.terminationStatus == 0 else { pending.resume(throwing: ZiError("本地 Whisper 运行失败（退出码 \(finished.terminationStatus)），请检查模型与音频。")); return }
                        do { pending.resume(returning: try Data(contentsOf: stem.appendingPathExtension("json"))) }
                        catch { pending.resume(throwing: ZiError("本地识别未生成有效结果文件。")) }
                    }
                }
                do { try process.run() }
                catch { cliContinuation = nil; cliProcess = nil; continuation.resume(throwing: ZiError("无法启动本地 whisper-cli。")) }
            }
        }, onCancel: { DispatchQueue.main.async { if self.cliRequestID == requestID { self.cancel() } } })
        try Task.checkCancellation()
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let segments = object["transcription"] as? [[String: Any]] else { throw ZiError("本地 Whisper 结果结构无效。") }
        let text = segments.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw NoSpeechDetected() }
        let reported = (object["model"] as? [String: Any])?["type"] as? String
        let normalized = AmountNormalization.normalize(text)
        return RecognitionOutput(text: normalized, run: ModelRun(provider: "whisper", endpoint: model.path, configuredModel: config.model, requestedModel: model.lastPathComponent, reportedModel: reported.map { "whisper.cpp / " + $0 }, status: "success", elapsedMs: Int(Date().timeIntervalSince(start) * 1000)), sourceText: normalized == text ? nil : text)
    }
}

extension ModelServices {
    @MainActor func warmWhisper(_ config: ServiceConfig) {
        guard config.provider == "whisper", let model = try? Self.validateWhisper(config) else { return }
        if whisperRuntime == nil { whisperRuntime = LocalSpeechRuntime() }
        whisperRuntime?.warm(model:model)
    }
    @MainActor func transcribeWhisper(url: URL, config: ServiceConfig, locale: String) async throws -> RecognitionOutput {
        let start = Date(), model = try Self.validateWhisper(config)
        let (pcm, signal) = try await Task.detached(priority:.userInitiated) { try WhisperInput.pcm(url) }.value
        try Task.checkCancellation()
        guard (signal["peak"] ?? 0) > 0 else { throw NoSpeechDetected() }
        if whisperRuntime == nil { whisperRuntime = LocalSpeechRuntime() }
        guard let runtime = whisperRuntime else { throw ZiError("无法准备本机识别。") }
        let requestID = UUID(); whisperRequestID = requestID
        defer { if whisperRequestID == requestID { whisperRequestID = nil } }
        let language: UInt32 = locale.hasPrefix("zh") ? 1 : locale.hasPrefix("ja") ? 2 : locale.hasPrefix("en") ? 3 : 0
        let result = try await withTaskCancellationHandler(operation: {
            try await runtime.transcribe(pcm:pcm,language:language,model:model)
        }, onCancel: { Task { @MainActor in if self.whisperRequestID == requestID { runtime.stop() } } })
        try Task.checkCancellation()
        if result["status"] as? String == "no_speech" { throw NoSpeechDetected() }
        guard result["status"] as? String == "ok", let raw = result["text"] as? String else { throw ZiError("本机识别运行失败，未交给整理模型或自动输入。") }
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { throw NoSpeechDetected() }
        let normalized = AmountNormalization.normalize(text)
        var run = ModelRun(provider:"whisper",endpoint:model.path,configuredModel:config.model,requestedModel:model.lastPathComponent,reportedModel:(result["modelType"] as? String).map { "whisper.cpp 1.9.1 / " + $0 },status:"success",elapsedMs:Int(Date().timeIntervalSince(start)*1000),transport:"owned-private-pipe")
        run.audioSignal = signal; run.inferenceMs = result["inferenceMs"] as? Int
        run.recognitionProfile = "full-utterance-vad-zh-numeric-bias3-v1"
        return RecognitionOutput(text:normalized,run:run,sourceText:normalized == text ? nil : text)
    }
}
