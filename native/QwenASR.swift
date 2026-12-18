import Foundation

enum QwenASRModel {
    static let name = "Qwen3-ASR-0.6B 8bit (MLX)"
    static let repository = "mlx-community/Qwen3-ASR-0.6B-8bit"
    static let revision = "89e96d92ba34aca20b3e29fb10cc284097d1219f"
    static let protocolVersion = "qwen3-asr-mlx-0.6.3-v4"
    static func inputProfile(language:UInt32,numericContext:Bool) -> (prefix:Int,name:String) {
        if numericContext { return (0,"qwen3-asr-0.6b-8bit-numeric-context-diagnostic-v1") }
        if language == 1 { return (80,"qwen3-asr-0.6b-8bit-silero-vad-half-hop-guard-v3") }
        return (0,"qwen3-asr-0.6b-8bit-silero-vad-v1")
    }
    static func acceptsInputProfile(_ reply:[String:Any],language:UInt32,numericContext:Bool) -> Bool {
        let expected = inputProfile(language:language,numericContext:numericContext)
        guard reply["audioPrefixSamples"] as? Int == expected.prefix, reply["recognitionProfile"] as? String == expected.name,
              let selected=reply["selectedAudioPrefixSamples"] as? Int, let attempts=reply["asrAttempts"] as? Int else { return false }
        if let flag=reply["glossaryRecovery"], CFGetTypeID(flag as CFTypeRef) != CFBooleanGetTypeID() { return false }
        let recovered=reply["glossaryRecovery"] as? Bool ?? false
        let round: Int
        if let raw=reply["selectedRoundAttempts"] {
            guard CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID(),let value=raw as? Int else { return false }
            round=value
        } else { round=attempts }
        if recovered {
            guard reply["selectedRoundAttempts"] != nil, (2...4).contains(attempts),
                  (1...2).contains(attempts-round) else { return false }
        } else if attempts != round { return false }
        if expected.prefix == 0 { return selected == 0 && round == 1 && attempts == (recovered ? 2 : 1) }
        return selected == 80 && (round == 1 || round == 2) || selected == 0 && round == 2
    }
    static func review(_ reply:[String:Any],language:UInt32,numericContext:Bool,hasHints:Bool,elapsed:Int) throws -> RecognitionOutput {
        let profile=inputProfile(language:language,numericContext:numericContext)
        guard hasHints, reply["status"] as? String == "review",
              reply["recognitionProfile"] as? String == profile.name,
              reply["audioPrefixSamples"] as? Int == profile.prefix,
              let count=reply["asrAttempts"] as? Int, (2...4).contains(count),
              let reason=reply["reviewReason"] as? String,
              let main=(reply["text"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines), !main.isEmpty,
              let first=(reply["hintedText"] as? String)?.trimmingCharacters(in:.whitespacesAndNewlines), !first.isEmpty,
              reason == "source_changed" ? main != first : main == first else { throw ZiError("词典复核结果不完整，未自动输入。") }
        let note:String
        switch reason {
        case "source_changed": note="两次识别有分歧。当前为无词典稿，可展开对照首次识别。未自动输入。"
        case "truncated","no_speech","runtime_error","boundary_disagreement":
            note="未能确认无词典稿。仅保留首次识别，可能混入词典内容，请核对。未自动输入。"
        default: throw ZiError("无法确认词典复核结果，未自动输入。")
        }
        var run=ModelRun(provider:"qwen3",endpoint:directory.path,configuredModel:name,requestedModel:repository + "@" + revision,reportedModel:nil,status:"review",elapsedMs:elapsed)
        run.recognitionProfile=profile.name+"/glossary-review/"+reason
        return RecognitionOutput(text:main,run:run,note:note,sourceText:reason == "source_changed" ? first : nil)
    }
    static var support: URL { ZiVoicePaths.support }
    static var directory: URL { ZiVoicePaths.models.appendingPathComponent("Qwen3-ASR-0.6B-8bit") }
    static var runtime: URL { support.appendingPathComponent("Runtimes/qwen3-asr") }
    static var python: URL {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Python/bin/python3.12")
        return ZiVoicePaths.isSelfUsePackage ? bundled : runtime.appendingPathComponent("venv/bin/python")
    }
    static var worker: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/qwen_asr_worker.py") }
    static var config: ServiceConfig { ServiceConfig(provider:"qwen3",endpoint:directory.path,model:name) }
    static func validate(_ config: ServiceConfig) throws -> URL {
        guard config.provider == "qwen3", !config.allowRemote, URL(fileURLWithPath:config.endpoint).standardizedFileURL == directory.standardizedFileURL else { throw ZiError("请选择已校验的本机Qwen3-ASR-0.6B模型目录；不会自动下载或发送到云端。") }
        guard !config.model.isEmpty, FileManager.default.isExecutableFile(atPath:python.path),
              let bytes = (try? FileManager.default.attributesOfItem(atPath:directory.appendingPathComponent("model.safetensors").path)[.size]) as? NSNumber, bytes.int64Value == 1_006_229_426 else { throw ZiError("本机Qwen3语音识别模型或隔离环境不完整，请恢复已授权安装。") }
        _ = try WhisperInput.validatedVAD()
        // The private child verifies every pinned model file SHA, dependency
        // version and offline policy before announcing readiness, off the UI thread.
        return directory
    }
    static var available: Bool { (try? validate(config)) != nil }
}

extension ModelServices {
    @MainActor func warmASR(_ config:ServiceConfig) {
        if config.provider == "whisper" { warmWhisper(config); return }
        guard config.provider == "qwen3", let model = try? QwenASRModel.validate(config) else { return }
        if qwenASRRuntime == nil { qwenASRRuntime = LocalSpeechRuntime(backend:.qwen3); qwenASRRuntime?.onChange = { [weak self] in self?.onASRStateChange?() } }
        qwenASRRuntime?.warm(model:model)
    }
    @MainActor func transcribeQwenASR(url:URL,config:ServiceConfig,locale:String,numericContext:Bool = false,terms:[String] = [],audio:RecognitionAudioOptions = .init()) async throws -> RecognitionOutput {
        let started = Date(), model = try QwenASRModel.validate(config)
        let (pcm,signal) = try await Task.detached(priority:.userInitiated) { try WhisperInput.pcm(url, audio:audio) }.value
        try Task.checkCancellation()
        guard (signal["peak"] ?? 0) > 0 else { throw NoSpeechDetected() }
        if qwenASRRuntime == nil { qwenASRRuntime = LocalSpeechRuntime(backend:.qwen3); qwenASRRuntime?.onChange = { [weak self] in self?.onASRStateChange?() } }
        guard let runtime = qwenASRRuntime else { throw ZiError("无法准备本机Qwen3语音识别。") }
        let request = UUID(); qwenASRRequestID = request
        defer { if qwenASRRequestID == request { qwenASRRequestID = nil } }
        let language: UInt32 = locale.hasPrefix("zh") ? 1 : locale.hasPrefix("ja") ? 2 : locale.hasPrefix("en") ? 3 : 0
        let reply = try await withTaskCancellationHandler(operation: {
            try await runtime.transcribe(pcm:pcm,language:language | (numericContext ? 4 : 0),model:model,hotwords:terms)
        }, onCancel: { Task { @MainActor in if self.qwenASRRequestID == request { runtime.stop() } } })
        try Task.checkCancellation()
        if reply["status"] as? String == "review" {
            if reply["reviewReason"] as? String == "runtime_error" { runtime.stop() }
            return try QwenASRModel.review(reply,language:language,numericContext:numericContext,hasHints:!terms.isEmpty || numericContext,elapsed:Int(Date().timeIntervalSince(started)*1000))
        }
        if reply["status"] as? String == "no_speech" { throw NoSpeechDetected() }
        if reply["code"] as? String == "truncated" { throw ZiError("本机语音识别未完整生成文字，录音已保留，本次没有自动输入。请分段重试。") }
        if reply["code"] as? String == "boundary_disagreement" { throw ZiError("识别的数字或运算边界存在分歧，录音已保留，本次没有自动输入。请核对后重试。") }
        if reply["code"] as? String == "glossary_recovery_failed" { throw ZiError("识别结果疑似混入词典提示，无热词重识别未完成，本次没有自动输入。请重试。") }
        guard reply["status"] as? String == "ok", let raw = reply["text"] as? String else { throw ZiError("本机Qwen3语音识别失败，未自动更换引擎或联网。") }
        let profile = QwenASRModel.inputProfile(language:language,numericContext:numericContext)
        guard QwenASRModel.acceptsInputProfile(reply,language:language,numericContext:numericContext) else { throw ZiError("本机语音识别处理配置不一致，本次没有自动输入。") }
        let text = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { throw NoSpeechDetected() }
        let normalized = AmountNormalization.normalize(text)
        var run = ModelRun(provider:"qwen3",endpoint:model.path,configuredModel:config.model,requestedModel:QwenASRModel.repository + "@" + QwenASRModel.revision,reportedModel:reply["modelType"] as? String,status:"success",elapsedMs:Int(Date().timeIntervalSince(started)*1000),transport:"owned-private-pipe/MLX")
        run.inferenceMs = reply["inferenceMs"] as? Int; run.audioSignal = signal; run.recognitionProfile = profile.name
        let recovered=reply["glossaryRecovery"] as? Bool == true
        let round=reply["selectedRoundAttempts"] as? Int ?? (reply["asrAttempts"] as? Int ?? 1)
        if recovered { run.recognitionProfile = profile.name + "/glossary-free-recovery" }
        if round == 2 { run.recognitionProfile = (run.recognitionProfile ?? profile.name) + (reply["selectedAudioPrefixSamples"] as? Int == 0 ? "/baseline-commas" : "/stable-boundary") }
        return RecognitionOutput(text:normalized,run:run,sourceText:normalized == text ? nil : text)
    }
}
