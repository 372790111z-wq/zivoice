import Foundation
import Darwin
import AVFoundation

// Private test harness, not a retention preference. Each capture requires a
// distinct public-test gesture and a persisted reservation for that record ID.
// Ordinary dictation and the disabled legacy time-window collector never enter.
@MainActor final class PublicASRPairProbe {
    static let source = "public_pair_shortcut"
    static let originalSource = "public_source_pair_shortcut"
    static let shortcut = "Cmd + Ctrl + Alt + Shift + D"
    struct Ledger: Codable {
        var schema = 1
        let createdAt: Date
        var reserved: [String] = []
        var samples: [PublicASRCorpus.Sample] = []
        var retainsOriginal: Bool?
        var originals: [Original]?
    }
    struct Original: Codable {
        let recordID: String
        let file: String
        let sha256: String
        let frames: Int64
        let sampleRate: Double
        let channels: UInt32
    }
    let directory: URL
    let retainsOriginal: Bool
    var sourceName: String { retainsOriginal ? Self.originalSource : Self.source }
    private var ledger: Ledger
    var count: Int { ledger.reserved.count }
    init(directory: URL, now: Date = Date(), retainsOriginal: Bool = false) throws {
        guard directory.isFileURL, directory.standardizedFileURL.path == directory.path,
              directory.path == directory.resolvingSymlinksInPath().path,
              directory.lastPathComponent.hasPrefix("PublicASR-Pair-"),
              UUID(uuidString:String(directory.lastPathComponent.dropFirst("PublicASR-Pair-".count))) != nil else { throw ZiError("公开双样本目录无效。") }
        self.directory = directory
        self.retainsOriginal = retainsOriginal
        let existed = FileManager.default.fileExists(atPath:directory.path)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let attributes = try FileManager.default.attributesOfItem(atPath:directory.path)
        guard (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(), (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { throw ZiError("公开样本目录必须仅本人可访问。") }
        ledger = Ledger(createdAt:now)
        if retainsOriginal { ledger.schema = 2; ledger.retainsOriginal = true; ledger.originals = [] }
        try locked { try reload(required:existed); try save() }
    }
    private func locked<T>(_ body: () throws -> T) throws -> T {
        guard directory.path == directory.resolvingSymlinksInPath().path else { throw ZiError("公开双样本目录发生变化。") }
        let fd = open(directory.appendingPathComponent(".pair.lock").path,O_CREAT|O_RDWR|O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw ZiError("公开双样本名额锁不可用。") }
        defer { close(fd) }
        guard flock(fd,LOCK_EX|LOCK_NB) == 0 else { throw ZiError("公开双样本正在由另一进程使用。") }
        defer { flock(fd,LOCK_UN) }
        return try body()
    }
    private func reload(required:Bool = true) throws {
        let file = directory.appendingPathComponent("pair-manifest.json")
        if FileManager.default.fileExists(atPath:file.path) {
            guard file == file.resolvingSymlinksInPath(),
                  let size = (try file.resourceValues(forKeys:[.fileSizeKey])).fileSize, size <= 262_144 else { throw ZiError("公开双样本清单无效。") }
            ledger = try JSONDecoder().decode(Ledger.self,from:Data(contentsOf:file))
        } else if required { throw ZiError("公开双样本清单缺失，未重置名额。") }
        guard ledger.schema == (retainsOriginal ? 2 : 1), (ledger.retainsOriginal ?? false) == retainsOriginal, ledger.reserved.count <= 2,
              ledger.reserved.allSatisfy({UUID(uuidString:$0) != nil}),
              Set(ledger.reserved).count == ledger.reserved.count,
              Set(ledger.samples.map(\.recordID)).count == ledger.samples.count,
              ledger.samples.allSatisfy({ledger.reserved.contains($0.recordID) && $0.file == $0.recordID+".wav" && $0.seconds > 0 && $0.seconds <= 20}) else { throw ZiError("公开双样本名额或记录无效。") }
        if retainsOriginal {
            guard let originals = ledger.originals, originals.count == ledger.samples.count,
                  Set(originals.map(\.recordID)) == Set(ledger.samples.map(\.recordID)),
                  originals.allSatisfy({ $0.file == $0.recordID+".caf" && $0.frames > 0 && $0.sampleRate == 48000 && $0.channels == 1 && Double($0.frames)/$0.sampleRate <= 20 }) else { throw ZiError("公开原音对照清单不完整。") }
        } else if ledger.originals != nil { throw ZiError("旧公开样本不能隐式启用原音留存。") }
    }
    func canReserve(now: Date = Date()) -> Bool {
        count < 2 && now >= ledger.createdAt && now.timeIntervalSince(ledger.createdAt) < 1200
    }
    func reserve(id: String, source: String, now: Date = Date()) throws -> Bool {
        // A stale second process must reload under the same lock before it
        // can spend a quota. An app restart never creates two fresh slots.
        try locked {
            try reload()
            guard source == sourceName, UUID(uuidString:id) != nil,
                  canReserve(now:now), !ledger.reserved.contains(id) else { return false }
            ledger.reserved.append(id)
            do { try save() } catch { ledger.reserved.removeLast(); throw error }
            return true
        }
    }
    @discardableResult func capture(_ source: URL, original: URL? = nil, record: VoiceRecord) throws -> Bool {
        try locked { try reload(); return try captureReserved(source,original:original,record:record) }
    }
    private func captureReserved(_ source: URL, original: URL?, record: VoiceRecord) throws -> Bool {
        guard record.startSource == sourceName, record.mode == "dictation",
              ledger.reserved.contains(record.id), !ledger.samples.contains(where:{$0.recordID == record.id}),
              (retainsOriginal || (record.asrRun?.provider == "qwen3" && record.asrRun?.status == "success" && !record.rawText.isEmpty)), source.lastPathComponent == record.id+".wav",
              source == source.resolvingSymlinksInPath(), directory.path == directory.resolvingSymlinksInPath().path else { return false }
        let stats = try ASRComparison.audioStatistics(source)
        guard let seconds = stats["duration"] as? Double, seconds > 0, seconds <= 20,
              let size = (try source.resourceValues(forKeys:[.fileSizeKey])).fileSize, size <= 8_000_000 else { return false }
        let data = try Data(contentsOf:source)
        guard data.count <= 8_000_000 else { return false }
        var originalData: Data?, originalEntry: Original?
        if retainsOriginal {
            guard let original, original == original.resolvingSymlinksInPath(),
                  original.deletingPathExtension() == source.deletingPathExtension(), original.pathExtension == "caf",
                  let size = (try original.resourceValues(forKeys:[.fileSizeKey])).fileSize, size <= 4_000_000 else { return false }
            let file = try AVAudioFile(forReading:original)
            guard file.processingFormat.sampleRate == 48000, file.processingFormat.channelCount == 1,
                  file.length > 0, Double(file.length)/48000 <= 20,
                  abs(Double(file.length)/48000-seconds) <= 1.0/16000 else { return false }
            let bytes = try Data(contentsOf:original); guard bytes.count <= 4_000_000 else { return false }
            originalData = bytes
            originalEntry = Original(recordID:record.id,file:record.id+".caf",sha256:PublicASRCorpus.digest(bytes),frames:file.length,sampleRate:48000,channels:1)
        }
        // Validate both files before creating either copy; never replace an
        // existing/orphaned file to turn a partial save into a reported success.
        let destination = directory.appendingPathComponent(record.id+".wav")
        guard !FileManager.default.fileExists(atPath:destination.path),
              originalEntry == nil || !FileManager.default.fileExists(atPath:directory.appendingPathComponent(record.id+".caf").path) else { throw ZiError("公开样本目标文件已存在，已保留原文件。") }
        if let originalData, let originalEntry {
            let originalDestination = directory.appendingPathComponent(originalEntry.file)
            try originalData.write(to:originalDestination,options:.withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:originalDestination.path)
        }
        try data.write(to:destination,options:.withoutOverwriting)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:destination.path)
        ledger.samples.append(.init(recordID:record.id,file:record.id+".wav",sha256:PublicASRCorpus.digest(data),seconds:seconds,rawText:record.rawText,asrRun:record.asrRun))
        if let originalEntry { ledger.originals?.append(originalEntry) }
        try save()
        return true
    }
    @discardableResult func updateASR(_ record:VoiceRecord) throws -> Bool {
        try locked {
            try reload()
            guard retainsOriginal, record.startSource == sourceName, record.mode == "dictation",
                  record.asrRun?.provider == "qwen3", record.asrRun?.status == "success", !record.rawText.isEmpty,
                  let index = ledger.samples.firstIndex(where:{$0.recordID == record.id}), ledger.samples[index].asrRun == nil else { return false }
            let sample = ledger.samples[index]
            ledger.samples[index] = .init(recordID:sample.recordID,file:sample.file,sha256:sample.sha256,seconds:sample.seconds,rawText:record.rawText,asrRun:record.asrRun,reference:sample.reference,referenceConfirmed:sample.referenceConfirmed)
            try save(); return true
        }
    }
    private func save() throws {
        guard directory.path == directory.resolvingSymlinksInPath().path else { throw ZiError("公开双样本目录发生变化。") }
        let file = directory.appendingPathComponent("pair-manifest.json")
        guard file == file.resolvingSymlinksInPath() else { throw ZiError("公开双样本清单链接无效。") }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        try encoder.encode(ledger).write(to:file,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
    }
}
