import Foundation
import Security

struct ServiceConfig: Codable, Equatable {
    var provider = "none"
    var endpoint = ""
    var model = ""
    var allowRemote = false
}
struct Preferences: Codable {
    var asr = ServiceConfig()
    var text = ServiceConfig()
    // Optional so old state files retain their existing routing.
    var localDictation: Bool? = nil
    // Missing on disk means legacy routing; only a new StateStore seeds natural.
    var refinementLevel: String? = nil
    var locale = "zh-CN"
    var targetLanguages = ["English"]
    var translationTarget = "English"
    var translationMode: String? // nil preserves legacy profile information until explicitly selected
    var microphone = "auto"
    var preferBuiltIn = true
    var sound = false
    var muteWhileRecording = false
    var audioNoiseSuppression: Bool? = nil
    var audioAutomaticGain: Bool? = nil
    var audioEchoCancellation: Bool? = nil
    var audioMicrophoneMonitoring: Bool? = nil
    var theme = "light"
    var showDock = true
    var audioRetention = "discard"
    var useDictionary = false
    var learnDictionary: Bool? = nil
    var learnStyle: Bool? = nil
    var shortcuts: [String: [String]] = ["dictation": ["Fn"], "translation": ["Fn + Left Shift"], "ask": ["Fn + Space"], "command": ["Cmd + Shift + K"]]
    var recognitionAudio: RecognitionAudioOptions {
        RecognitionAudioOptions(suppress:audioNoiseSuppression==true, limit:audioAutomaticGain==true)
    }
    mutating func applyMusicProtection() {
        asr=QwenASRModel.config; text=ServiceConfig(); localDictation=true
        sound=false; muteWhileRecording=false
        audioEchoCancellation=false; audioMicrophoneMonitoring=false
    }
    var styleLearningEnabled: Bool { learnStyle == true }
}
struct ModelRun: Codable {
    var provider: String
    var endpoint: String
    var configuredModel: String
    var requestedModel: String
    var reportedModel: String?
    var status: String
    var elapsedMs: Int?
    var responseHeaderMs: Int?
    var firstContentMs: Int?
    var transport: String?
    var inferenceMs: Int?
    var audioSignal: [String:Double]?
    var recognitionProfile: String?
    var network: ServiceNetworkTiming?
    var inputTokens: Int?
    var outputTokens: Int?
    var reasoningTokens: Int?
}
struct AudioOutputState: Codable {
    var deviceID: UInt32; var name: String; var sampleRate: Double?; var volume: Float?; var muted: Bool?
}
struct AudioCaptureInfo: Codable {
    var inputDeviceID: UInt32; var inputName: String; var bluetoothInput: Bool; var sampleRate: Double; var channels: UInt32
    var outputBefore: AudioOutputState?; var outputDuring: AudioOutputState?; var outputAfter: AudioOutputState?
    var temporaryMute: OutputMuteResult?
    var frameIntegrity: AudioFrameIntegrity?
    var conversionIntegrity: AudioConversionIntegrity?
    var incompleteReason: String?
}
struct VoiceRecord: Codable, Identifiable {
    var id = UUID().uuidString
    var createdAt = Date()
    var mode = "dictation"
    var rawText = ""
    var finalText = ""
    var duration: Double = 0
    var status = "starting"
    var error = ""
    var audioPath: String?
    var audioRetention: String?
    var recognitionAudioLabel: String?
    var audioCapture: AudioCaptureInfo?
    var asrRun: ModelRun?
    var textRun: ModelRun?
    var processingNote: String?
    var asrSourceText: String?
    var recognitionNote: String?
    var audioFinalizeMs: Int?
    var credentialWaitMs: Int?
    var localModelWaitMs: Int?
    var asrComparisonMs: Int?
    var publicSampleMs: Int?
    var deliveryMs: Int?
    var postStopElapsedMs: Int?
    var timingMs: [String:Int]?
    var translation: TranslationRoute?
    var delivery = "pending"
    var dictionaryApplied = false
    var dictionaryCorrections: [DictionaryCorrection]?
    var deleted = false
    var targetApplication = ""
    var targetMetadata: [String: String]?
    var deliveryRun: TextDeliveryResult?
    var startSource: String?
    var endSource: String?
    var cancelSource: String?
    var refinementLevel: String?
    var refinement: RefinementEvidence?
    var refinementAttempts: [RefinementEvidence]?
}
struct Term: Codable, Identifiable, Equatable {
    var id = UUID().uuidString; var text: String; var deleted = false
    var source: String? = nil
    var aliases: [String]? = nil
    var modified:Date?
    var origin:UUID?
    mutating func touched(){ modified=Date();origin=nil }
}
protocol StatePersistence:AnyObject {
    var url:URL {get}
    func read() throws ->DiskState?
    func write(_ state:DiskState,changed:String?)throws
    func backup(_ data:Data,key:String)throws
}
struct DiskState: Codable { var syncLedger:Data? = nil; var inactiveProfile:Data? = nil; var m5ShadowV1: ExpressionMemory? = nil; var preferences = Preferences(); var records: [VoiceRecord] = []; var terms: [Term] = []; var styleProfile: LocalStyleProfile? = nil; var needsAutomaticLocalSetup: Bool? }
struct ZiError: LocalizedError { var message: String; var errorDescription: String? { message }; init(_ message: String) { self.message = message } }
struct NoSpeechDetected: LocalizedError { var errorDescription: String? { "未听到有效语音，请重试。" } }

// Only the serial writer touches encoded rows. Each transaction still replaces
// a complete, backwards-readable snapshot. An out-of-band edit invalidates all rows.
private final class HistoryWriter: @unchecked Sendable {
    let queue = DispatchQueue(label:"com.zivoice.history", qos:.utility)
    private var rows = [String:Data]()
    private var revision: UInt64?
    func encode(_ snapshot:DiskState, revision:UInt64, changed:String?) throws -> Data {
        dispatchPrecondition(condition:.onQueue(queue))
        if self.revision != revision { rows.removeAll(); self.revision = revision }
        if let changed { rows.removeValue(forKey:changed) }
        let encoder = JSONEncoder()
        var header = snapshot
        header.records = []
        let data = try encoder.encode(header)
        let marker = Data(#""records":[]"#.utf8)
        guard let match = data.range(of:marker),
              data.range(of:marker,in:match.upperBound..<data.endIndex) == nil,
              Set(snapshot.records.map(\.id)).count == snapshot.records.count else {
            rows.removeAll()
            return try encoder.encode(snapshot)
        }
        var output = Data()
        output.reserveCapacity(data.count + rows.values.reduce(0){ $0 + $1.count + 1 })
        output.append(data[..<(match.upperBound-1)])
        for (i,row) in snapshot.records.enumerated() {
            if i > 0 { output.append(44) }
            if let bytes = rows[row.id] { output.append(bytes) }
            else {
                let bytes = try encoder.encode(row)
                rows[row.id] = bytes
                output.append(bytes)
            }
        }
        output.append(data[(match.upperBound-1)...])
        return output
    }
    func write(_ snapshot:DiskState, revision:UInt64, changed:String?, to file:URL) throws {
        try encode(snapshot,revision:revision,changed:changed).write(to:file,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600], ofItemAtPath:file.path)
    }
}

final class StateStore {
    let directory: URL
    let file: URL
    private let writer = HistoryWriter()
    let database:StatePersistence?
    var onSyncChange:(()->Void)?
    private var lastTerms:[Term]=[]
    private var revision:UInt64 = 0
    private var editingRow = false
    var state: DiskState { didSet { if !editingRow { revision &+= 1 } } }
    init(directory: URL? = nil, database:StatePersistence?=nil) throws {
        self.database=database
        self.directory = directory ?? ZiVoicePaths.support
        let legacy = self.directory.appendingPathComponent("state.json")
        file=database?.url ?? legacy
        try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let existing=try database?.read()
        if let existing {state=existing}
        else if FileManager.default.fileExists(atPath: legacy.path) {
            do { state = try JSONDecoder().decode(DiskState.self, from: Data(contentsOf: legacy)) }
            catch { throw ZiError("本地数据读取失败。原文件已保留，请先备份后检查；应用不会覆盖损坏的数据。") }
        } else { state = DiskState(); state.preferences.refinementLevel = RefinementLevel.natural.rawValue; if ZiVoicePaths.isSelfUsePackage { state.needsAutomaticLocalSetup = true } }
        if existing==nil,let database {
            // The legacy app rewrites JSON without account fields. Reattach
            // its private workspace only on migration, with sync paused.
            let resume=self.directory.appendingPathComponent(".sync-resume-v1")
            if FileManager.default.fileExists(atPath:resume.path) {
                guard FileManager.default.fileExists(atPath:legacy.path),
                      (try? FileManager.default.destinationOfSymbolicLink(atPath:resume.path)) == nil else {
                    throw ZiError("回退资料不完整，请核对本机备份。")
                }
                let saved=try JSONDecoder().decode([String:Data].self,from:Data(contentsOf:resume))
                if let ledger=saved["syncLedger"] {
                    var owner=try JSONDecoder().decode(SyncOwner.self,from:ledger)
                    owner.paused=true
                    state.syncLedger=try JSONEncoder().encode(owner)
                    state.inactiveProfile=saved["inactiveProfile"]
                }
            }
            try database.write(state,changed:nil)
            let canonical=JSONEncoder()
            canonical.outputFormatting = [.sortedKeys]
            guard let restored=try database.read(),try canonical.encode(restored)==canonical.encode(state) else {
                throw ZiError("本机数据库迁移核对失败，旧文件保留。")
            }
        }
        lastTerms=state.terms
        state.m5ShadowV1?.migrateAudit()
        if ZiVoicePaths.isPreviewBuild {
            state.preferences.applyMusicProtection()
            state.needsAutomaticLocalSetup=false
        }
    }
    func primeHistory() {
        guard database==nil else{return}
        let snapshot = state, token = revision
        writer.queue.async { [writer] in _ = try? writer.encode(snapshot,revision:token,changed:nil) }
    }
    func save() throws { try persist(changed:nil) }
    func saveProfile()throws {try persist(changed:database==nil ? nil : "")}
    private func persist(changed:String?) throws {
        let snapshot = state, token = revision
        try writer.queue.sync {
            if let database { try database.write(snapshot,changed:changed) }
            else { try writer.write(snapshot,revision:token,changed:changed,to:file) }
        }
        if (changed==nil || changed==""),lastTerms != state.terms {lastTerms=state.terms;onSyncChange?()}
    }
    func withBackups<T>(_ work:(LocalDatabase)throws->T)throws->T {
        guard let db=database as? LocalDatabase else {throw ProfileMerge.invalid}
        return try writer.queue.sync {try work(db)}
    }
    func retainOriginal(_ data:Data,key:String)throws {
        guard let database else {throw ZiError("本机数据库未就绪。")}
        try writer.queue.sync {try database.backup(data,key:key)}
    }
    // Called only after the packaged models have actually loaded. Legacy profiles stay untouched.
    func finishAutomaticLocalSetup() throws {
        guard state.needsAutomaticLocalSetup == true else { return }
        let previous = state
        var config = ServiceConfig(); config.provider = "qwen3"; config.endpoint = QwenASRModel.directory.path; config.model = QwenASRModel.name
        state.preferences.asr = config; state.preferences.localDictation = true; state.preferences.locale = "zh-CN"
        state.needsAutomaticLocalSetup = false
        do { try save() } catch { state = previous; throw error }
    }
    private func stage(_ record:VoiceRecord) {
        editingRow = true
        defer { editingRow = false }
        if let i = state.records.firstIndex(where: { $0.id == record.id }) { state.records[i] = record }
        else { state.records.insert(record, at: 0) }
    }
    // In-flight progress only. Terminal saves, cancellation and user edits
    // synchronously drain earlier snapshots and always win over queued progress.
    func checkpoint(_ record:VoiceRecord, failure:@escaping @MainActor (Error)->Void) {
        stage(record)
        let snapshot = state, token = revision
        writer.queue.async { [writer,file,database] in
            do {
                if let database {try database.write(snapshot,changed:record.id)}
                else {try writer.write(snapshot,revision:token,changed:record.id,to:file)}
            }
            catch { DispatchQueue.main.async { failure(error) } }
        }
    }
    func upsert(_ record: VoiceRecord,observation:ExpressionEvent?=nil,collectSpeech:Bool=false,discovery:OpenExpressions.Input?=nil) throws {
        let oldMemory=state.m5ShadowV1
        if let observation {
            var next=memory;next.remember(observation)
            // One final transaction for a fresh dictation only. Never reprocess
            // a history row, a model rewrite or the text of an external editor.
            if collectSpeech, state.preferences.styleLearningEnabled,
               record.mode=="dictation",record.status=="completed",!record.deleted,
               !record.rawText.isEmpty {
                var spoken=next.spoken ?? SpokenPreferences()
                spoken.record(raw:record.rawText)
                next.spoken=spoken
                if let discovery {
                    var learned=next.discovered ?? OpenExpressions()
                    learned.hear(raw:record.rawText,input:discovery)
                    next.discovered=learned
                }
                next.spokenCount=(next.spokenCount ?? 0)+1
            }
            editingRow=true;state.m5ShadowV1=next;editingRow=false
        }
        let previous = state.records
        stage(record)
        do { try persist(changed:record.id) } catch { state.records = previous;state.m5ShadowV1=oldMemory; throw error }
    }
    func addTerm(_ text: String, aliases: [String] = [], source: String = "manual") throws {
        let term = try validatedTerm(text)
        try validateAliases(aliases,term:term,manual:source=="manual")
        let previous = state.terms; state.terms.append(Term(text: term,source:source,aliases:aliases,modified:Date())); do { try saveProfile() } catch { state.terms = previous; throw error }
    }
    private func validateAliases(_ aliases:[String],term:String,manual:Bool=false) throws {
        guard aliases.count <= 8 else { throw ZiError("常见误识别最多填写 8 行。") }
        for (i,alias) in aliases.enumerated() {
            guard alias != term else { throw ZiError("第 \(i+1) 条误识别与词条相同。") }
            guard DictionaryPolicy.explicitPair(alias,term,manual:manual) else {
                throw ZiError("第 \(i+1) 条误识别无法安全纠正。请填写 2–40 字的专名或读法，保留版本数字，避开金额、时间和否定语义。")
            }
        }
    }
    func learnAutomaticTerm(_ edit:DictionaryCorrection) throws -> String? {
        func same(_ a:String,_ b:String) -> Bool {
            a.compare(b,options:[.caseInsensitive,.diacriticInsensitive]) == .orderedSame
        }
        // Existing terms are untouched. Tombstones also suppress their learned
        // aliases, so undo/delete cannot immediately recreate the correction.
        guard !state.terms.contains(where:{ term in
            same(term.text,edit.replacement) ||
                (term.deleted && same(term.text,edit.original)) ||
                (term.aliases ?? []).contains(where:{same($0,edit.original) || same($0,edit.replacement)})
        }) else {return nil}
        return try learnTerm(edit,automatic:true)
    }
    func learnTerm(_ edit:DictionaryCorrection, automatic:Bool) throws -> String {
        try validateAliases([edit.original],term:edit.replacement)
        if state.terms.contains(where: { $0.deleted && $0.text.compare(edit.replacement,options:[.caseInsensitive,.diacriticInsensitive]) == .orderedSame }) { throw ZiError("该词曾被删除，请在词典中手动恢复。") }
        let previous=state.terms
        if let i=state.terms.firstIndex(where: { !$0.deleted && $0.text.compare(edit.replacement,options:[.caseInsensitive,.diacriticInsensitive]) == .orderedSame }) {
            guard !(state.terms[i].aliases ?? []).contains(edit.original) else { return state.terms[i].id }
            let aliases=(state.terms[i].aliases ?? []) + [edit.original]; try validateAliases(aliases,term:edit.replacement)
            state.terms[i].aliases=aliases;state.terms[i].touched()
            do { try saveProfile() } catch { state.terms=previous; throw error }; return state.terms[i].id
        }
        try addTerm(edit.replacement,aliases:[edit.original],source:automatic ? "auto" : "manual")
        return state.terms.last!.id
    }
    func setTermsDeleted(ids:[String],deleted:Bool) throws {
        guard !ids.isEmpty,Set(ids).count == ids.count,ids.count <= 500,
              ids.allSatisfy({ id in state.terms.contains(where: { $0.id == id }) }) else { throw ZiError("所选词条已变化，请重新选择。") }
        let previous=state.terms
        do {
            for id in ids {
                let index=state.terms.firstIndex(where:{$0.id == id})!
                if !deleted { _ = try validatedTerm(state.terms[index].text,excluding:id) }
                state.terms[index].deleted=deleted;state.terms[index].touched()
            }
            try saveProfile()
        } catch { state.terms=previous; throw error }
    }
    private func validatedTerm(_ text: String, excluding id: String? = nil) throws -> String {
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !term.isEmpty, term.count <= 200 else { throw ZiError("词条须为 1–200 个字符。") }
        guard !state.terms.contains(where: { $0.id != id && !$0.deleted && $0.text.compare(term, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) else { throw ZiError("词条已存在。") }
        return term
    }
    func updateTerm(id: String, text: String, aliases: [String] = []) throws {
        guard let index = state.terms.firstIndex(where: { $0.id == id && !$0.deleted }) else { throw ZiError("词条不存在或已删除。") }
        let value = try validatedTerm(text, excluding: id), previous = state.terms
        try validateAliases(aliases,term:value,manual:true)
        if state.terms[index].text != value || (state.terms[index].aliases ?? []) != aliases { state.terms[index].source="manual";state.terms[index].touched() }
        state.terms[index].text = value; state.terms[index].aliases=aliases
        do { try saveProfile() } catch { state.terms = previous; throw error }
    }
    func setTermDeleted(id: String, deleted: Bool) throws {
        guard let index = state.terms.firstIndex(where: { $0.id == id }) else { throw ZiError("词条不存在。") }
        if !deleted { _ = try validatedTerm(state.terms[index].text, excluding: id) }
        let previous = state.terms; state.terms[index].deleted = deleted;state.terms[index].touched()
        do { try saveProfile() } catch { state.terms = previous; throw error }
    }
    var effectiveStyleProfile: LocalStyleProfile { state.styleProfile ?? LocalStyleProfile() }
    func recordStyleObservation(scenario: StyleScenario, dimension: StyleDimension, direction: StyleDirection) throws {
        let previous = state.styleProfile
        var profile = state.styleProfile ?? LocalStyleProfile()
        profile.record(scenario: scenario, dimension: dimension, direction: direction)
        state.styleProfile = profile
        do { try save() } catch { state.styleProfile = previous; throw error }
    }
    var memory:ExpressionMemory { state.m5ShadowV1 ?? ExpressionMemory() }
    // No second full history write for no-change or abandoned observations.
    // A diagnostic change without evidence is checkpointed at the next normal save.
    func stageDiagnostics(_ value:ExpressionMemory) {
        editingRow=true
        state.m5ShadowV1=value
        editingRow=false
    }
    func controlSpoken(id:String,action:String) throws {
        var next=memory
        guard action != "approve" || state.preferences.styleLearningEnabled else {
            throw ZiError("请先开启个性化学习。")
        }
        let handled = id.hasPrefix("open-")
            ? next.discovered?.control(id:id,action:action)
            : next.spoken?.control(id:id,action:action)
        guard handled == true else {
            throw ZiError("这项表达已变化或样本不足，请刷新后重试。")
        }
        try commitMemory(next,notifySync:false)
    }
    func commitMemory(_ value:ExpressionMemory,notifySync:Bool=true) throws {
        let previous=state.m5ShadowV1
        // Header only. Preserve cached history rows.
        editingRow=true
        defer { editingRow=false }
        state.m5ShadowV1=value
        do {try saveProfile();if notifySync { onSyncChange?() }} catch {state.m5ShadowV1=previous;throw error}
    }
    func resetStyleProfile() throws {
        let oldMemory=state.m5ShadowV1
        state.m5ShadowV1=ExpressionMemory()
        let previous = state.styleProfile
        state.styleProfile = LocalStyleProfile()
        do { try save() } catch { state.m5ShadowV1=oldMemory; state.styleProfile = previous; throw error }
    }
}

enum Credentials {
    static let service = ZiVoicePaths.isPreviewBuild ? "local.zivoice.b3.audio.trial.credentials" : "com.zivoice.desktop.credentials"
    static func has(_ account: String) -> Bool {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecMatchLimit as String: kSecMatchLimitOne]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }
    static func read(_ account: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?; let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func readForUpdate(_ account: String) throws -> String? {
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:account,kSecReturnData as String:true,kSecMatchLimit as String:kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary,&result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data:data,encoding:.utf8) else { throw ZiError("钥匙串读取未获允许；设置和密钥均未更新。") }
        return value
    }
    static func removeNewTransactionItem(_ account: String) throws {
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:account]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ZiError("无法撤销本次新增凭据。") }
    }
    static func write(_ value: String, account: String) throws {
        guard !value.isEmpty else { return }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        let attributes: [String: Any] = [kSecValueData as String: Data(value.utf8)]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = query; item.merge(attributes) { _, new in new }; item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw ZiError("无法把凭据保存到系统钥匙串。") }
        } else if status != errSecSuccess { throw ZiError("无法更新系统钥匙串凭据。") }
    }
}

func jsonObject<T: Encodable>(_ value: T) -> Any {
    let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(value), let object = try? JSONSerialization.jsonObject(with: data) else { return NSNull() }; return object
}
func validatedServiceURL(_ config: ServiceConfig, suffix: String) throws -> URL {
    guard let url = URL(string: config.endpoint), let components = URLComponents(url: url, resolvingAgainstBaseURL: false), let scheme = components.scheme, ["http", "https"].contains(scheme), let host = components.host, components.user == nil, components.password == nil, components.query == nil, components.fragment == nil else { throw ZiError("请输入不含账号、令牌和查询参数的 HTTP(S) 服务根地址。") }
    let loopback = ["127.0.0.1", "localhost", "::1"].contains(host)
    if config.provider == "local" && !loopback { throw ZiError("本地服务地址必须使用 localhost 或环回 IP。") }
    if !loopback && scheme != "https" { throw ZiError("远程服务必须使用 HTTPS。") }
    if !loopback && !config.allowRemote { throw ZiError("尚未授权向此远程服务发送录音或文字，请先在模型设置确认。") }
    guard !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ZiError("请填写模型名称 / ID。") }
    return url.appendingPathComponent(suffix)
}
