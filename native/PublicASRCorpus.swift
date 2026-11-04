import Foundation
import CryptoKit

/// Explicit, bounded public-test collection. Ordinary retention is independent.
@MainActor final class PublicASRCorpus {
    struct Sample: Codable {
        let recordID:String
        let file:String
        let sha256:String
        let seconds:Double
        let rawText:String
        let asrRun:ModelRun?
        var reference:String?
        var referenceConfirmed:Bool = false
    }
    struct Manifest: Codable {
        let schema:Int
        let scope:String
        let createdAt:Date
        var samples:[Sample]
    }
    let directory:URL
    private let expiresAt:Date
    private var manifest:Manifest
    var count:Int { manifest.samples.count }
    static let scope = "Explicitly authorized public microphone test only; maximum six <=20s local clips, expires after 20 minutes; no upload or Git. Candidate text is not ground truth until the speaker confirms it. Retain until acceptance ends, then request cleanup confirmation."
    init(root:URL,now:Date = Date()) throws {
        directory = root.appendingPathComponent("PublicASR-"+UUID().uuidString,isDirectory:true)
        guard root.standardizedFileURL == root.resolvingSymlinksInPath() else { throw ZiError("公开采样目录不能经过符号链接。") }
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        expiresAt = now.addingTimeInterval(1200)
        manifest = Manifest(schema:1,scope:Self.scope,createdAt:now,samples:[])
        try save()
    }
    static func eligible(_ record:VoiceRecord,collected:Int,now:Date,startedAt:Date,expiresAt:Date) -> Bool {
        record.mode == "dictation" && record.startSource == "shortcut" &&
        record.asrRun?.provider == "qwen3" && record.asrRun?.status == "success" &&
        !record.rawText.isEmpty && collected >= 0 && collected < 6 &&
        record.createdAt >= startedAt && record.createdAt <= now && now < expiresAt
    }
    @discardableResult func capture(_ source:URL,record:VoiceRecord,now:Date = Date()) throws -> Bool {
        guard Self.eligible(record,collected:manifest.samples.count,now:now,startedAt:manifest.createdAt,expiresAt:expiresAt),
              !manifest.samples.contains(where:{$0.recordID == record.id}) else { return false }
        guard directory == directory.resolvingSymlinksInPath() else { throw ZiError("公开采样目录链接异常，未保留副本。") }
        guard source.pathExtension.lowercased() == "wav", source == source.resolvingSymlinksInPath() else { throw ZiError("公开采样仅保留本次完整WAV。") }
        let stats = try ASRComparison.audioStatistics(source)
        guard let seconds = stats["duration"] as? Double, seconds > 0, seconds <= 20 else { throw ZiError("公开采样超过20秒，未保留副本。") }
        guard let size = (try FileManager.default.attributesOfItem(atPath:source.path)[.size]) as? NSNumber, size.intValue <= 8_000_000 else { throw ZiError("公开采样文件超过限制，未保留副本。") }
        let bytes = try Data(contentsOf:source)
        guard bytes.count <= 8_000_000 else { throw ZiError("公开采样文件超过限制，未保留副本。") }
        let name = UUID().uuidString+".wav", destination = directory.appendingPathComponent(name)
        try bytes.write(to:destination,options:.withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:destination.path)
        manifest.samples.append(Sample(recordID:record.id,file:name,sha256:Self.digest(bytes),seconds:seconds,rawText:record.rawText,asrRun:record.asrRun))
        try save(); return true
    }
    private func save() throws {
        let url = directory.appendingPathComponent("manifest.json")
        guard !((try? url.resourceValues(forKeys:[.isSymbolicLinkKey]))?.isSymbolicLink ?? false) else { throw ZiError("公开采样清单链接异常。") }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try encoder.encode(manifest).write(to:url,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
    }
    static func digest(_ data:Data) -> String { SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined() }
    static func load(_ root:URL) throws -> Manifest {
        guard root.lastPathComponent.hasPrefix("PublicASR-"), root == root.resolvingSymlinksInPath() else { throw ZiError("不是独立公开采样目录。") }
        let url = root.appendingPathComponent("manifest.json")
        guard url == url.resolvingSymlinksInPath(), let size = (try FileManager.default.attributesOfItem(atPath:url.path)[.size]) as? NSNumber, size.intValue <= 262_144 else { throw ZiError("公开采样清单无效。") }
        let value = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:url))
        guard value.schema == 1, value.scope == scope, value.samples.count <= 6,
              Set(value.samples.map(\.file)).count == value.samples.count,
              Set(value.samples.map(\.recordID)).count == value.samples.count else { throw ZiError("公开采样清单不完整或重复。") }
        for sample in value.samples {
            guard UUID(uuidString:String(sample.file.dropLast(4))) != nil, sample.file.hasSuffix(".wav"), sample.seconds > 0, sample.seconds <= 20 else { throw ZiError("公开采样路径或时长异常。") }
            guard !sample.referenceConfirmed || sample.reference?.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty == false else { throw ZiError("已确认的公开样本缺少原话。") }
            let audio = root.appendingPathComponent(sample.file)
            guard audio == audio.resolvingSymlinksInPath(), let size = (try FileManager.default.attributesOfItem(atPath:audio.path)[.size]) as? NSNumber, size.intValue <= 8_000_000,
                  digest(try Data(contentsOf:audio)) == sample.sha256 else { throw ZiError("公开采样内容校验失败。") }
        }
        return value
    }
}

@MainActor func runPublicASRReplay() async throws {
    guard let index = CommandLine.arguments.firstIndex(of:"--public-asr-replay"), index+1 < CommandLine.arguments.count else { throw ZiError("缺少公开采样目录。") }
    let root = URL(fileURLWithPath:CommandLine.arguments[index+1]).standardizedFileURL
    let manifest = try PublicASRCorpus.load(root)
    guard !manifest.samples.isEmpty else { throw ZiError("尚无公开采样。") }
    let services = ModelServices(), refinement = LocalTextRuntime()
    defer { services.cancel(); refinement.stop(); withExtendedLifetime(services) {} }
    let qwenModel = try QwenASRModel.validate(QwenASRModel.config)
    let whisper = ASRComparison.existingWhisperConfig
    let whisperModel = try ModelServices.validateWhisper(whisper)
    services.qwenASRRuntime = LocalSpeechRuntime(backend:.qwen3); services.whisperRuntime = LocalSpeechRuntime()
    let warm = Date()
    try await services.qwenASRRuntime?.ensureReady(model:qwenModel)
    try await services.whisperRuntime?.ensureReady(model:whisperModel)
    let connection = try await refinement.ready(), startupMs = Int(Date().timeIntervalSince(warm)*1000)
    var rows:[[String:Any]] = []
    for sample in manifest.samples {
        let audio = root.appendingPathComponent(sample.file)
        for variant in ["original-qwen","installed-whisper-turbo"] {
            try Task.checkCancellation()
            do {
                let result = try await (variant == "original-qwen" ? services.transcribeQwenASR(url:audio,config:QwenASRModel.config,locale:"zh-CN") : services.transcribeWhisper(url:audio,config:whisper,locale:"zh-CN"))
                let text = try await refinement.services.process(text:result.text,selected:"",mode:"dictation",language:"zh-CN",config:connection.config,key:connection.key,terms:[],refinementLevel:"natural")
                var row:[String:Any] = ["recordID":sample.recordID,"variant":variant,"rawText":result.text,"finalText":text.text,"asrRun":jsonObject(result.run),"textRun":jsonObject(text.run),"refinement":text.refinement.map(jsonObject) ?? NSNull(),"referenceConfirmed":sample.referenceConfirmed]
                if sample.referenceConfirmed, let reference = sample.reference {
                    row["reference"] = reference
                    // Literal fidelity metric only; Chinese/Arabic numeric
                    // renderings still require explicit semantic inspection.
                    func literal(_ text:String)->String { text.unicodeScalars.filter{!CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)}.map(String.init).joined() }
                    row["literalMatchIgnoringPunctuation"] = literal(reference) == literal(result.text)
                }
                rows.append(row)
                fputs("Public replay \(sample.recordID)/\(variant): ASR \(result.run.elapsedMs ?? -1)ms, full refinement \(text.run.elapsedMs ?? -1)ms\n",stderr)
            } catch is CancellationError { throw CancellationError() }
            catch { rows.append(["recordID":sample.recordID,"variant":variant,"status":"failed","error":(error as? ZiError)?.message ?? "未完成本机识别或整理"]) }
        }
    }
    _ = try PublicASRCorpus.load(root)
    let report:[String:Any] = ["scope":"Authorized fixed public recordings, same-WAV local replay; original Qwen and existing Whisper with full natural refinement. Startup excluded from stage timings; no microphone, insertion, cloud, automatic winner or expected-answer prompt.","startupMs":startupMs,"results":rows]
    print(String(decoding:try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self))
}
