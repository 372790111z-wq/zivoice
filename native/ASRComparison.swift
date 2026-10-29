import Foundation
import AVFoundation
import CryptoKit

/// Opt-in, one-record diagnostic. Every adapter reads the same existing WAV;
/// only text/statistics survive the ordinary audio-cleanup point.
@MainActor enum ASRComparison {
    static func bounded(_ operation: @escaping @MainActor () async throws -> RecognitionOutput) async throws -> RecognitionOutput {
        try await withThrowingTaskGroup(of: RecognitionOutput.self) { group in
            group.addTask { try await operation() }
            group.addTask { try await Task.sleep(nanoseconds: 10_000_000_000); throw ZiError("本机对照识别超过10秒，已取消该引擎。") }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }
    static func audioStatistics(_ url: URL) throws -> [String: Any] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        guard format.sampleRate > 0, Double(file.length) / format.sampleRate <= 20,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192) else { throw ZiError("本机同音频对照仅支持20秒内的口述。") }
        var energy = 0.0, peak = 0.0, samples = 0, clipped = 0
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard let channels = buffer.floatChannelData else { throw ZiError("对照信号统计不支持当前PCM格式。") }
            for channel in 0..<Int(format.channelCount) { for i in 0..<Int(buffer.frameLength) {
                let value = abs(Double(channels[channel][i])); energy += value * value; peak = max(peak, value); samples += 1
                if value >= 0.999 { clipped += 1 }
            } }
        }
        return ["sampleRate":format.sampleRate, "channels":format.channelCount, "frames":file.length, "duration":Double(file.length) / format.sampleRate, "rms":samples == 0 ? 0 : sqrt(energy / Double(samples)), "peak":peak, "clippedSamples":clipped, "scope":"Signal levels only; not a measurement of speech accuracy or music/noise separation"]
    }
    // One fresh microphone WAV, no longer retention and no expected answer.
    // This comparison is diagnostic only: it never replaces the production text.
    static func runWhisperFailureComparison(url:URL,record:VoiceRecord,locale:String,terms:[String],directory:URL) async throws -> URL {
        let statistics = try audioStatistics(url), started = Date()
        let digest = SHA256.hash(data:try Data(contentsOf:url)).map { String(format:"%02x",$0) }.joined()
        let baseline = ModelServices()
        defer { baseline.cancel(); withExtendedLifetime(baseline) {} }
        var rows:[[String:Any]] = [["variant":"primary-production", "text":record.rawText,"sourceText":record.asrSourceText ?? record.rawText,"run":record.asrRun.map(jsonObject) ?? NSNull()]]
        func compare(_ variant:String,_ operation:@escaping @MainActor () async throws -> RecognitionOutput) async throws {
            try Task.checkCancellation()
            do {
                let output = try await bounded(operation)
                rows.append(["variant":variant,"text":output.text,"sourceText":output.sourceText ?? output.text,"run":jsonObject(output.run)])
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation(); rows.append(["variant":variant,"status":"failed","error":(error as? ZiError)?.message ?? "本机对照未获得有效结果"]) }
        }
        if let run = record.asrRun {
            let config = ServiceConfig(provider:"whisper",endpoint:run.endpoint,model:run.configuredModel)
            try await compare("same-turbo-old-cli-no-numeric-bias") { try await baseline.transcribeWhisperCLI(url:url,config:config,locale:locale) }
        }
        if #available(macOS 27.0, *) {
            try await compare("installed-Apple-Dictation-file-default-hints") {
                guard let session = try await AppleAnalyzerSession.beginIfInstalled(locale:locale,terms:terms,inputFile:url,selection:.dictationDefault) else { throw ZiError("此设备端语言资产未安装，不会下载。") }
                return try await session.finish()
            }
        }
        try Task.checkCancellation()
        let finalDigest = SHA256.hash(data:try Data(contentsOf:url)).map { String(format:"%02x",$0) }.joined()
        guard digest == finalDigest else { throw ZiError("同音频对照发现输入文件变化，结果不作比较。") }
        let folder = directory.appendingPathComponent("Diagnostics",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let report = folder.appendingPathComponent("asr-" + record.id + ".json")
        let object:[String:Any] = ["recordID":record.id,"scope":"Explicit next-record same-WAV local-only diagnostic; old turbo CLI and installed Apple Dictation; no automatic winner selection, no cloud or audio copy, no longer retention, extra latency excluded from normal speed acceptance","audioSHA256":digest,"audioUnchanged":true,"audioStatistics":statistics,"elapsedMs":Int(Date().timeIntervalSince(started)*1000),"results":rows]
        try JSONSerialization.data(withJSONObject:object,options:[.prettyPrinted,.sortedKeys]).write(to:report,options:.withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:report.path)
        return report
    }
    static func runQwenComparison(url:URL,record:VoiceRecord,locale:String,directory:URL,qwenServices:ModelServices?) async throws -> URL {
        let statistics = try audioStatistics(url), started = Date()
        let digest = SHA256.hash(data:try Data(contentsOf:url)).map { String(format:"%02x",$0) }.joined()
        // Reuse the already-loaded production Qwen worker for a second decode.
        // The fresh owner is only used by an explicit standalone file probe.
        let qwen = qwenServices ?? ModelServices(), whisper = ModelServices()
        defer { if qwenServices == nil { qwen.cancel() }; whisper.cancel(); withExtendedLifetime((qwen,whisper)) {} }
        var rows:[[String:Any]] = [["variant":"primary-production-fixed-language","text":record.rawText,"sourceText":record.asrSourceText ?? record.rawText,"run":record.asrRun.map(jsonObject) ?? NSNull()]]
        func compare(_ variant:String,_ operation:@escaping @MainActor () async throws -> RecognitionOutput) async throws {
            try Task.checkCancellation()
            do {
                let output = try await bounded(operation)
                rows.append(["variant":variant,"text":output.text,"sourceText":output.sourceText ?? output.text,"run":jsonObject(output.run)])
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation(); rows.append(["variant":variant,"status":"failed","error":(error as? ZiError)?.message ?? "本机对照未获得有效结果"]) }
        }
        try await compare("same-Qwen3-automatic-language-no-prompt") { try await qwen.transcribeQwenASR(url:url,config:QwenASRModel.config,locale:"auto") }
        let turbo = QwenASRModel.support.appendingPathComponent("Models/ggml-large-v3-turbo.bin")
        try await compare("installed-Whisper-turbo-file") { try await whisper.transcribeWhisper(url:url,config:ServiceConfig(provider:"whisper",endpoint:turbo.path,model:"Whisper large-v3-turbo (multilingual)"),locale:locale) }
        if #available(macOS 27.0, *) {
            try await compare("installed-Apple-Dictation-file-default-hints") {
                guard let session = try await AppleAnalyzerSession.beginIfInstalled(locale:locale,terms:[],inputFile:url,selection:.dictationDefault) else { throw ZiError("此设备端语言资产未安装，不会下载。") }
                return try await session.finish()
            }
        }
        try Task.checkCancellation()
        let finalDigest = SHA256.hash(data:try Data(contentsOf:url)).map { String(format:"%02x",$0) }.joined()
        guard digest == finalDigest else { throw ZiError("同音频对照发现输入文件变化，结果不作比较。") }
        let folder = directory.appendingPathComponent("Diagnostics",isDirectory:true)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let report = folder.appendingPathComponent("asr-" + record.id + ".json")
        let object:[String:Any] = ["recordID":record.id,"scope":"Explicit one-record same-WAV Qwen fixed/automatic language and installed local engines; no expected answer or hotwords, no winner selection, no cloud or audio copy, ordinary retention unchanged; extra latency is diagnostic only","audioSHA256":digest,"audioUnchanged":true,"audioStatistics":statistics,"elapsedMs":Int(Date().timeIntervalSince(started)*1000),"results":rows]
        try JSONSerialization.data(withJSONObject:object,options:[.prettyPrinted,.sortedKeys]).write(to:report,options:.withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:report.path)
        return report
    }
    static func run(url: URL, record: VoiceRecord, locale: String, terms: [String], directory: URL, whisperModel: URL? = nil, includeLegacy: Bool = true, qwenServices:ModelServices? = nil) async throws -> URL {
        try Task.checkCancellation()
        if record.asrRun?.provider == "qwen3" { return try await runQwenComparison(url:url,record:record,locale:locale,directory:directory,qwenServices:qwenServices) }
        if record.asrRun?.provider == "whisper" { return try await runWhisperFailureComparison(url:url,record:record,locale:locale,terms:terms,directory:directory) }
        let started = Date(), statistics = try audioStatistics(url)
        // The adapters' termination callbacks capture their owner weakly. Keep
        // owners alive through the entire asynchronous comparison, including
        // late process/recognizer callbacks and cancellation.
        let legacyServices = ModelServices(), whisperServices = ModelServices()
        defer { legacyServices.cancel(); whisperServices.cancel(); withExtendedLifetime((legacyServices, whisperServices)) {} }
        let digest = SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
        var rows: [[String: Any]] = [["variant":"primary-production", "sourceText":record.asrSourceText ?? record.rawText, "text":record.rawText, "run":record.asrRun.map(jsonObject) ?? NSNull()]]
        func compare(_ variant: String, operation: @escaping @MainActor () async throws -> RecognitionOutput) async throws {
            try Task.checkCancellation()
            do {
                let output = try await bounded(operation)
                rows.append(["variant":variant, "sourceText":output.sourceText ?? output.text, "text":output.text, "run":jsonObject(output.run)])
            } catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation(); rows.append(["variant":variant, "status":"failed", "error":(error as? ZiError)?.message ?? (error is NoSpeechDetected ? error.localizedDescription : "本机对照未获得有效结果")]) }
        }
        if #available(macOS 27.0, *) {
            for (label, selection) in [("same-production-file", AnalyzerSelection.automatic), ("Dictation-file-default-hints", .dictationDefault), ("SpeechTranscriber-file", .speechOnly)] {
                try await compare(label) {
                    guard let session = try await AppleAnalyzerSession.beginIfInstalled(locale: locale, terms: terms, inputFile: url, selection: selection) else { throw ZiError("此引擎或语言资产未安装，不会下载。") }
                    return try await session.finish()
                }
            }
        }
        if includeLegacy { try await compare("legacy-Apple-file-on-device") { try await legacyServices.recognizeApple(url: url, locale: locale, terms: terms, legacyOnly: true) } }
        else { rows.append(["variant":"legacy-Apple-file-on-device", "status":"skipped", "reason":"Non-GUI CLI cannot prove the legacy Speech permission identity; only test this adapter in the already-authorized GUI application."]) }
        let whisper = ServiceConfig(provider:"whisper", endpoint:(whisperModel ?? directory.appendingPathComponent("Models/ggml-base.bin")).path, model:"Whisper base (multilingual)")
        try await compare("Whisper-base-file") { try await whisperServices.transcribeWhisper(url: url, config: whisper, locale: locale) }
        try Task.checkCancellation()
        let finalDigest = SHA256.hash(data: try Data(contentsOf: url)).map { String(format:"%02x",$0) }.joined()
        guard finalDigest == digest else { throw ZiError("同音频对照发现输入文件变化，结果不作比较。") }
        let folder = directory.appendingPathComponent("Diagnostics", isDirectory:true)
        try FileManager.default.createDirectory(at:folder, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
        let report = folder.appendingPathComponent("asr-" + record.id + ".json")
        let object:[String:Any] = ["recordID":record.id, "scope":"Explicit one-record, same-WAV installed local ASR comparison; no cloud call or audio copy, no longer audio retention; extra diagnostic latency is not normal dictation latency", "audioSHA256":digest, "audioUnchanged":true, "audioStatistics":statistics, "elapsedMs":Int(Date().timeIntervalSince(started)*1000), "results":rows]
        try JSONSerialization.data(withJSONObject:object,options:[.prettyPrinted,.sortedKeys]).write(to:report,options:.withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:report.path)
        return report
    }
}

@MainActor func runASRDiagnosticFileProbe() async throws {
    let whisperPrimary = CommandLine.arguments.contains("--whisper-primary"), qwenPrimary = CommandLine.arguments.contains("--qwen-primary")
    let root = URL(fileURLWithPath:"/Users/muyz/Projects/zivoice/build/" + (qwenPrimary ? "time-asr-20261029" : whisperPrimary ? "live-numeric-focus-20261029" : "same-audio-candidate-20261028"))
    let audio = URL(fileURLWithPath:qwenPrimary ? "/Users/muyz/Projects/zivoice/build/time-asr-20261029/fixtures/tingting-id-time-170.wav" : "/Users/muyz/Projects/zivoice/build/amount-latency-20261028/amount-1.wav")
    let services = ModelServices(); defer { services.cancel(); withExtendedLifetime(services) {} }
    let primary: RecognitionOutput
    if qwenPrimary { primary = try await services.transcribeQwenASR(url:audio,config:QwenASRModel.config,locale:"zh-CN") }
    else if whisperPrimary {
        let model = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("ZiVoice/Models/ggml-large-v3-turbo.bin")
        primary = try await services.transcribeWhisper(url:audio,config:ServiceConfig(provider:"whisper",endpoint:model.path,model:"Whisper large-v3-turbo (multilingual)"),locale:"zh-CN")
    } else { primary = try await services.recognizeApple(url:audio,locale:"zh-CN",terms:[]) }
    var record = VoiceRecord(); record.rawText = primary.text; record.asrRun = primary.run; record.asrSourceText = primary.sourceText
    let model = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("ZiVoice/Models/ggml-base.bin")
    let report = try await ASRComparison.run(url:audio,record:record,locale:"zh-CN",terms:[],directory:root,whisperModel:model,includeLegacy:false,qwenServices:services)
    print(String(decoding:try Data(contentsOf:report),as:UTF8.self))
}

@MainActor func runNoSpeechFileProbe() async throws {
    let root = URL(fileURLWithPath:"/Users/muyz/Projects/zivoice/build/same-audio-candidate-20261028")
    let audio = root.appendingPathComponent("public-silence.wav")
    let format = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
    let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:16000)!
    buffer.frameLength = 16000; memset(buffer.floatChannelData![0],0,16000*MemoryLayout<Float>.size)
    do { let file = try AVAudioFile(forWriting:audio,settings:format.settings); try file.write(from:buffer) }
    do { _ = try await ModelServices().recognizeApple(url:audio,locale:"zh-CN",terms:[]); throw ZiError("纯静音未返回空语音错误。") }
    catch is NoSpeechDetected { print("{\"scope\":\"one-second generated zero PCM through actual installed Apple file adapter; not microphone\",\"noSpeechTypedError\":true}") }
}
