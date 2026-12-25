import Foundation
import AVFoundation
import AppKit
import WebKit
import Speech

private extension InputStream {
    func readAllFixtureData() throws -> Data {
        open(); defer { close() }
        var data = Data(), bytes = [UInt8](repeating:0,count:4096)
        while true {
            let count = read(&bytes,maxLength:bytes.count)
            if count < 0 { throw ZiError("测试请求体读取失败。") }
            if count == 0 { return data }
            data.append(contentsOf:bytes.prefix(count))
        }
    }
}

final class FixtureCredentialReader {
    private let lock = NSLock()
    private var calls = 0
    func read(_ account: String) -> String? { lock.lock(); defer { lock.unlock() }; calls += 1; return "fixture-memory-key-\(calls)" }
}

final class FixtureProtocol: URLProtocol {
    static var route = "success"
    static var paths: [String] = []
    static var loopRequestBodies: [[String:Any]] = []
    static var lastRequest: URLRequest?
    static var translationMessages = [[String:String]]()
    private var work: DispatchWorkItem?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lastRequest = request
        Self.paths.append(request.url!.path)
        if Self.route == "timeout" { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
        let operation = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let path = self.request.url!.path
            if Self.route == "sse" || Self.route.hasPrefix("natural-loop") {
                var chunks: [[String: Any]] = [
                    ["model":"fixture-stream", "choices":[["index":0,"delta":["reasoning_content":"must-never-be-output"],"finish_reason":NSNull()]]],
                    ["model":"fixture-stream", "choices":[["index":0,"delta":["content":"今天上午"],"finish_reason":NSNull()]]],
                    ["model":"fixture-stream", "choices":[["index":0,"delta":["content":"10点开会。"],"finish_reason":"stop"]]]
                ]
                if Self.route.hasPrefix("natural-loop") {
                    let data = self.request.httpBody ?? (try? self.request.httpBodyStream?.readAllFixtureData()) ?? Data()
                    Self.loopRequestBodies.append((try? JSONSerialization.jsonObject(with: data)) as? [String:Any] ?? [:])
                    let bad = Self.loopRequestBodies.count == 1 || Self.route == "natural-loop-twice"
                    let parts = bad ? Array(repeating: "重复生成这句话。", count: 18) : ["今天用 TestApp 开会。"]
                    if Self.route == "natural-loop-json", bad {
                        let object: [String:Any] = ["model":LocalTextModel.alias,"choices":[["message":["content":parts.joined()],"finish_reason":"length"]]]
                        let response = HTTPURLResponse(url:self.request.url!,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"application/json"])!
                        self.client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
                        self.client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:object))
                        self.client?.urlProtocolDidFinishLoading(self)
                        return
                    }
                    chunks = parts.map { ["model":LocalTextModel.alias, "choices":[["index":0,"delta":["content":$0],"finish_reason":NSNull()]]] }
                    chunks.append(["model":LocalTextModel.alias, "choices":[["index":0,"delta":[:],"finish_reason":"stop"]]])
                }
                let body = chunks.map { "data: " + String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) + "\r\n\r\n" }.joined() + "data: [DONE]\r\n\r\n"
                let response = HTTPURLResponse(url: self.request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type":"text/event-stream"])!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                let data = Data(body.utf8); let split = data.count / 2
                self.client?.urlProtocol(self, didLoad: data.prefix(split)); self.client?.urlProtocol(self, didLoad: data.suffix(from: split)); self.client?.urlProtocolDidFinishLoading(self)
                return
            }
            let status = Self.route == "http-error" ? 401 : Self.route == "balance-error" ? 429 : Self.route == "models-unsupported" && path.hasSuffix("models") ? 404 : 200
            let object: [String: Any]
            if Self.route == "qwen-asr" { object = ["output":["text":"云端契约转写"],"model":"fixture-qwen-reported"] }
            else if Self.route == "qwen-empty" { object = ["output":["text":"  "]] }
            else if Self.route == "balance-error" { object = ["error": ["code": "1113", "message": "fixture-secret-must-not-appear"]] }
            else if Self.route == "invalid" { object = ["unexpected": true] }
            else if path.hasSuffix("audio/transcriptions") { object = ["text": Self.route == "empty-asr" ? " \n" : "契约测试文字", "model": "fixture-reported-asr"] }
            else if Self.route == "translation" {
                let data = self.request.httpBody ?? (try? self.request.httpBodyStream?.readAllFixtureData()) ?? Data()
                let json = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any]
                Self.translationMessages = json?["messages"] as? [[String:String]] ?? []
                let english = Self.translationMessages.first?["content"]?.contains("into English") == true
                object = ["model":"translation-fixture","choices":[["message":["content":english ? "How is the weather today?" : "今天天气怎么样？"],"finish_reason":"stop"]]]
            }
            else if Self.route == "no-finish" { object = ["model":"fixture-reported-text","choices":[["message":["content":"今天上午10点开会。"]]]] }
            else if path.hasSuffix("chat/completions") {
                let local = Self.route.hasPrefix("local-")
                object = ["model": local && Self.route != "local-mismatch" ? LocalTextModel.alias : "fixture-reported-text", "choices": [["finish_reason": Self.route == "truncated" ? "length" : "stop", "message": ["content": Self.route == "dictation-expansion" ? "上午吃点东西，然后开会。" : Self.route == "dictation-format" || local ? "今天上午10点开会。" : "契约测试处理结果"]]]]
            }
            else { object = ["data": [["id": "fixture-requested-asr"]]] }
            let response = HTTPURLResponse(url: self.request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: object)); self.client?.urlProtocolDidFinishLoading(self)
        }
        work = operation
        DispatchQueue.global().asyncAfter(deadline: .now() + (Self.route == "slow" ? 3 : 0.01), execute: operation)
    }
    override func stopLoading() { work?.cancel(); work = nil }
}

@MainActor func historyPersistenceChecks() async throws -> [String] {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("zivoice-history-" + UUID().uuidString)
    let store = try StateStore(directory: dir)
    defer { try? fm.removeItem(at:dir) }
    var passed = [String]()
    func check(_ ok:Bool,_ label:String) throws {
        guard ok else { throw ZiError("历史写入测试失败 " + label) }
        passed.append(label)
    }
    func roundtrip(_ label:String) throws {
        let decoded = try JSONDecoder().decode(DiskState.self, from:Data(contentsOf:store.file))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try check(try encoder.encode(decoded) == encoder.encode(store.state),label)
    }
    try store.save()
    try roundtrip("empty-history")
    var row = VoiceRecord()
    row.rawText = #"引号 "records":[] 和 emoji 🎧"#
    try store.upsert(row)
    var second = VoiceRecord()
    second.audioRetention = "keep"
    try store.upsert(second)
    try roundtrip("special-characters")
    store.primeHistory()
    var failed = false
    for n in 0..<32 {
        row.status = "recording"
        row.timingMs = ["test":n]
        store.checkpoint(row) { _ in failed = true }
        if n == 10 { try store.addTerm("ZiVoice") }
    }
    row.status = "cancelled"
    try store.upsert(row)
    await Task.yield()
    try check(!failed && store.state.records.last?.timingMs?["test"] == 31, "queued-write-drain")
    try roundtrip("cancellation-wins")
    store.state.records[0].deleted = true
    store.state.records[0].rawText = "直接修改"
    try store.upsert(row)
    try roundtrip("external-edit-invalidates-cache")
    let mode = try fm.attributesOfItem(atPath:store.file.path)[.posixPermissions] as? NSNumber
    try check(mode?.intValue == 0o600,"owner-only")
    var duplicate = row
    duplicate.rawText = "同编号的历史记录也要保留"
    store.state.records.append(duplicate)
    try store.save()
    try roundtrip("duplicate-id-fallback")
    store.state.records.removeLast()
    try store.save()
    var invalid = row
    invalid.duration = .nan
    var rejected = false
    do { try store.upsert(invalid) } catch { rejected = true }
    try check(rejected && store.state.records.last?.duration.isFinite == true,"failed-save-rollback")
    try roundtrip("failed-save-on-disk")
    try store.upsert(second)
    try roundtrip("failed-save-cache-recovery")
    return passed
}

@MainActor func runSelfTests() async throws {
    var passed: [String] = try refinementPolicyTests()
    passed += try await historyPersistenceChecks()
    passed += try fnGateChecks()
    passed += try dictionaryChecks()
    passed += try await dictionaryDeliveryObserverChecks()
    passed += try await dictionaryLearningJudgeChecks()
    passed += try settingsIntegrationTests()
    passed += try smartDictationChecks()
    passed += try await runTextDeliveryChecks()
    passed += try runPublicASRCorpusChecks()
    passed += try audioIntegrityChecks()
    passed += try captureBufferQueueChecks()
    func check(_ condition: @autoclosure () -> Bool, _ name: String) throws { guard condition() else { throw ZiError("断言失败：" + name) }; passed.append(name); if ProcessInfo.processInfo.environment["ZIVOICE_TEST_TRACE"] == "1" { fputs("PASS \(name)\n", stderr) } }
    try check(FocusTarget.retryableFocusError(.noValue) && FocusTarget.retryableFocusError(.cannotComplete),"original-target-temporary-no-value-uses-existing-bounded-focus-retry")
    try check(![AXError.success,.apiDisabled,.invalidUIElement,.attributeUnsupported,.illegalArgument].contains(where:FocusTarget.retryableFocusError),"permission-invalid-element-and-unsupported-focus-errors-never-become-retryable-or-confirmed")
    try check(FocusTarget.shouldProbeDocument(role:"AXTextArea",selection:NSRange(location:0,length:0),value:"可疑的原始显示值"), "native-textarea-without-webarea-ancestor-still-probes-independent-document")
    try check(!FocusTarget.shouldProbeDocument(role:"AXGroup",selection:NSRange(location:0,length:0),value:"聊天选择"), "document-probe-does-not-expand-to-chat-groups")
    try check(!FocusTarget.shouldProbeDocument(role:"AXTextArea",selection:NSRange(location:2,length:0),value:"真实草稿"), "document-probe-requires-caret-within-possible-empty-paragraph")
    let metricStart = Date(timeIntervalSince1970: 100)
    try check(ServiceRequestObserver.milliseconds(metricStart, metricStart.addingTimeInterval(0.125)) == 125 && ServiceRequestObserver.milliseconds(nil,metricStart) == nil && ServiceRequestObserver.milliseconds(metricStart,metricStart.addingTimeInterval(-1)) == nil, "network-metrics-keep-missing-and-invalid-timestamps-unknown")
    let moneyCases = [("¥123四角五分", "¥123.45"),("¥3002一角", "¥3002.10"),("804元零六分", "804.06元"),("7块8角9分", "7.89块"),("¥-12三角", "¥-12.30"),("¥0零五分", "¥0.05"),("总额21元1角，退款8元2分", "总额21.10元，退款8.02元")]
    try check(moneyCases.allSatisfy { AmountNormalization.normalize($0.0) == $0.1 }, "amount-normalization-converts-only-explicit-unit-evidence-with-unseen-values")
    let unchangedMoney = ["132.495", "金额132.495元", "单价0.5678元每度", "版本3.4.5", "账号12345", "一百二十三元四角五分", "123元4.5分", "¥123十二角", "¥123四角五十分", "¥123四角五分六厘", "123元五分之一", "请不要转账"]
    try check(unchangedMoney.allSatisfy { AmountNormalization.normalize($0) == $0 }, "amount-normalization-does-not-guess-bare-decimals-rates-accounts-or-ambiguous-units")
    let readerFixture = FixtureCredentialReader()
    let cache = SessionCredentials(reader: readerFixture.read)
    cache.prepare("text"); let cachedOne = await cache.read("text"); let cachedTwo = await cache.read("text")
    try check(cachedOne == "fixture-memory-key-1" && cachedTwo == cachedOne, "credential-read-is-asynchronous-and-reusable-without-persistent-copy")
    cache.invalidate("text"); let cachedThree = await cache.read("text")
    try check(cachedThree == "fixture-memory-key-2", "credential-update-invalidates-session-cache")
    var incomplete = ChatStreamDecoder()
    try incomplete.consume("{\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"secret-thought\"},\"finish_reason\":null}]}")
    try check(incomplete.text.isEmpty && !incomplete.finished, "stream-reasoning-is-never-treated-as-output")
    do { try incomplete.consume("[DONE]"); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("stream-missing-final-marker-is-rejected") }
    var truncated = ChatStreamDecoder()
    do { try truncated.consume("{\"choices\":[{\"delta\":{\"content\":\"partial\"},\"finish_reason\":\"length\"}]}"); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("stream-truncated-generation-is-not-delivered") }
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("zivoice-selftest-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try StateStore(directory: root.appendingPathComponent("state"))
    try check(store.state.records.isEmpty && store.state.terms.isEmpty, "fresh-store-no-demo-data")
    try check(store.state.preferences.refinementLevel == "natural", "new-profile-defaults-to-natural-without-touching-legacy-decode")
    try store.addTerm("ZiVoice")
    do { try store.addTerm(" zivoice "); throw NSError(domain: "assert", code: 1) } catch is ZiError { passed.append("dictionary-normalization-and-duplicate-rejection") }
    var record = VoiceRecord(); record.rawText = "本地持久化测试"; record.status = "completed"
    try store.upsert(record); record.finalText = "处理结果"; try store.upsert(record)
    let restored = try StateStore(directory: root.appendingPathComponent("state"))
    try check(restored.state.records.count == 1 && restored.state.records[0].finalText == "处理结果", "record-upsert-and-reload")
    restored.state.records[0].deleted = true; try restored.save(); let deletedStore = try StateStore(directory: root.appendingPathComponent("state")); try check(deletedStore.state.records[0].deleted, "soft-delete-preserved-on-restart")
    let broken = try StateStore(directory: root.appendingPathComponent("broken"))
    try FileManager.default.createDirectory(at: broken.file, withIntermediateDirectories: true)
    do { try broken.upsert(VoiceRecord()); throw NSError(domain:"assert",code:1) } catch { try check(broken.state.records.isEmpty, "failed-write-does-not-mutate-record-list") }
    let editStore = try StateStore(directory: root.appendingPathComponent("term-edit"))
    let learningStore = try StateStore(directory:root.appendingPathComponent("dictionary-learning"))
    let learned=DictionaryCorrection(original:"Coddex",replacement:"Codex")
    let learnedID=try learningStore.learnTerm(learned,automatic:false)
    _ = try learningStore.learnTerm(learned,automatic:false)
    try check(learningStore.state.terms.count == 1 && learningStore.state.terms[0].aliases == ["Coddex"],"learning-repeat-is-idempotent")
    try learningStore.setTermsDeleted(ids:[learnedID],deleted:true)
    do { _ = try learningStore.learnTerm(learned,automatic:true);throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("learning-does-not-revive-deleted-term") }
    do { try learningStore.setTermsDeleted(ids:[learnedID,"missing"],deleted:false);throw NSError(domain:"assert",code:1) } catch is ZiError { try check(learningStore.state.terms[0].deleted,"batch-mutation-validates-all-ids-before-write") }
    try learningStore.setTermsDeleted(ids:[learnedID],deleted:false)
    let learnedReload=try StateStore(directory:learningStore.directory)
    try check(learnedReload.state.terms[0].aliases == ["Coddex"] && learnedReload.state.preferences.learnDictionary == nil,"learning-alias-persists-with-opt-in-default")
    try editStore.addTerm("Original"); try editStore.addTerm("Other")
    let editID = editStore.state.terms[0].id
    try editStore.updateTerm(id: editID, text: "  Cafe\u{301}  ")
    let editReload = try StateStore(directory: editStore.directory)
    try check(editReload.state.terms[0].id == editID && editReload.state.terms[0].text == "Café", "word-edit-normalizes-and-preserves-identity-on-reload")
    do { try editStore.updateTerm(id: editID, text: "OTHER"); throw NSError(domain:"assert",code:1) } catch is ZiError { try check(editStore.state.terms[0].text == "Café", "word-edit-duplicate-does-not-overwrite") }
    try editStore.setTermDeleted(id: editID, deleted: true); try editStore.addTerm("Cafe")
    do { try editStore.setTermDeleted(id: editID, deleted: false); throw NSError(domain:"assert",code:1) } catch is ZiError { try check(editStore.state.terms[0].deleted, "word-restore-cannot-create-active-duplicate") }
    broken.state.terms = [Term(text: "Keep")]
    do { try broken.updateTerm(id: broken.state.terms[0].id, text: "Lost"); throw NSError(domain:"assert",code:1) } catch { try check(broken.state.terms[0].text == "Keep", "word-edit-write-failure-rolls-back") }
    do { try broken.setTermDeleted(id: broken.state.terms[0].id, deleted: true); throw NSError(domain:"assert",code:1) } catch { try check(!broken.state.terms[0].deleted, "word-delete-write-failure-rolls-back") }
    let automaticStore=try StateStore(directory:root.appendingPathComponent("automatic-dictionary"))
    let automaticID=try automaticStore.learnAutomaticTerm(DictionaryCorrection(original:"Codeex",replacement:"Codex"))
    let automaticReload=try StateStore(directory:automaticStore.directory)
    try check(automaticID != nil && automaticReload.state.terms.first?.source == "auto","automatic-learning-is-atomically-persisted")
    let duplicateAutomatic=try automaticStore.learnAutomaticTerm(DictionaryCorrection(original:"Coddex",replacement:"CODEX"))
    try check(duplicateAutomatic == nil && automaticStore.state.terms.first?.aliases == ["Codeex"],"automatic-learning-does-not-mutate-existing-canonical-word")
    try automaticStore.setTermDeleted(id:automaticID!,deleted:true)
    let suppressedAutomatic=try automaticStore.learnAutomaticTerm(DictionaryCorrection(original:"Codeex",replacement:"Codexx"))
    try check(suppressedAutomatic == nil && automaticStore.state.terms.count == 1,"deleted-alias-suppresses-automatic-relearning-under-new-spelling")
    let beforeAutomaticFailure=broken.state.terms
    var automaticFailed=false
    do { _ = try broken.learnAutomaticTerm(DictionaryCorrection(original:"Codeex",replacement:"Codex")) } catch { automaticFailed=true }
    try check(automaticFailed && broken.state.terms.map(\.id) == beforeAutomaticFailure.map(\.id),"automatic-learning-write-failure-rolls-back-without-fake-addition")
    var unsafeQwenASR = QwenASRModel.config; unsafeQwenASR.allowRemote = true
    do { _ = try QwenASRModel.validate(unsafeQwenASR); throw NSError(domain:"assert",code:1) }
    catch is ZiError { passed.append("qwen-asr-local-model-refuses-remote-send-consent-without-reading-a-key") }
    unsafeQwenASR = QwenASRModel.config; unsafeQwenASR.endpoint = "/unapproved/model/path"
    do { _ = try QwenASRModel.validate(unsafeQwenASR); throw NSError(domain:"assert",code:1) }
    catch is ZiError { passed.append("qwen-asr-only-loads-the-explicitly-approved-fixed-local-model") }
    let alignedReply:[String:Any] = ["audioPrefixSamples":80,"recognitionProfile":"qwen3-asr-0.6b-8bit-silero-vad-half-hop-guard-v3","selectedAudioPrefixSamples":80,"asrAttempts":1]
    try check(QwenASRModel.acceptsInputProfile(alignedReply,language:1,numericContext:false),"qwen-asr-chinese-reply-declares-actual-alignment")
    for (total,round,selected) in [(2,1,80),(3,2,80),(3,2,0),(4,2,0)] {
        var recovered=alignedReply;recovered["glossaryRecovery"]=true;recovered["asrAttempts"]=total;recovered["selectedRoundAttempts"]=round;recovered["selectedAudioPrefixSamples"]=selected
        try check(QwenASRModel.acceptsInputProfile(recovered,language:1,numericContext:false),"qwen-glossary-recovery-profile-\(total)-\(round)-\(selected)")
    }
    for (total,round,selected) in [(1,1,80),(5,2,0),(2,2,0),(3,1,0)] {
        var invalid=alignedReply;invalid["glossaryRecovery"]=true;invalid["asrAttempts"]=total;invalid["selectedRoundAttempts"]=round;invalid["selectedAudioPrefixSamples"]=selected
        try check(!QwenASRModel.acceptsInputProfile(invalid,language:1,numericContext:false),"qwen-glossary-invalid-profile-\(total)-\(round)-\(selected)")
    }
    for (language,numeric) in [(UInt32(0),false),(UInt32(2),false),(UInt32(3),false),(UInt32(1),true)] {
        let profile=QwenASRModel.inputProfile(language:language,numericContext:numeric)
        var recovered:[String:Any] = ["audioPrefixSamples":0,"recognitionProfile":profile.name,"selectedAudioPrefixSamples":0,"asrAttempts":2,"selectedRoundAttempts":1,"glossaryRecovery":true]
        try check(QwenASRModel.acceptsInputProfile(recovered,language:language,numericContext:numeric),"qwen-glossary-zero-prefix-recovery-\(language)-\(numeric)")
        recovered["asrAttempts"]=3
        try check(!QwenASRModel.acceptsInputProfile(recovered,language:language,numericContext:numeric),"qwen-glossary-zero-prefix-rejects-impossible-count-\(language)-\(numeric)")
    }
    for value in ["true" as Any,1 as Any] {
        var malformed=alignedReply;malformed["glossaryRecovery"]=value
        try check(!QwenASRModel.acceptsInputProfile(malformed,language:1,numericContext:false),"qwen-glossary-rejects-nonboolean-flag-\(value)")
    }
    for value in ["1" as Any,true as Any] {
        var malformed=alignedReply;malformed["selectedRoundAttempts"]=value
        try check(!QwenASRModel.acceptsInputProfile(malformed,language:1,numericContext:false),"qwen-glossary-rejects-invalid-round-count-\(value)")
    }
    try check(!QwenASRModel.acceptsInputProfile(alignedReply,language:0,numericContext:false) && !QwenASRModel.acceptsInputProfile(alignedReply,language:2,numericContext:false) && !QwenASRModel.acceptsInputProfile(alignedReply,language:3,numericContext:false),"qwen-asr-alignment-does-not-silently-extend-to-untested-languages")
    try check(!QwenASRModel.acceptsInputProfile(alignedReply,language:1,numericContext:true),"qwen-asr-numeric-diagnostic-keeps-distinct-input-contract")
    for (key,value) in [("audioPrefixSamples",0 as Any),("audioPrefixSamples",79 as Any),("recognitionProfile","qwen3-asr-0.6b-8bit-silero-vad-v1" as Any)] {
        var wrong = alignedReply; wrong[key] = value
        try check(!QwenASRModel.acceptsInputProfile(wrong,language:1,numericContext:false),"qwen-asr-refuses-wrong-preprocessing-\(key)-\(value)")
    }
    try check(!QwenASRModel.acceptsInputProfile([:],language:1,numericContext:false),"qwen-asr-old-worker-cannot-masquerade-as-aligned-result")
    for mutation in [["selectedAudioPrefixSamples":0,"asrAttempts":1],["selectedAudioPrefixSamples":80,"asrAttempts":0],["selectedAudioPrefixSamples":80,"asrAttempts":3],["selectedAudioPrefixSamples":79,"asrAttempts":2]] {
        var wrong=alignedReply;for (key,value) in mutation {wrong[key]=value}
        try check(!QwenASRModel.acceptsInputProfile(wrong,language:1,numericContext:false),"qwen-asr-refuses-inconsistent-replay-\(mutation["selectedAudioPrefixSamples"]!)-\(mutation["asrAttempts"]!)")
    }
    var replayedReply=alignedReply;replayedReply["selectedAudioPrefixSamples"]=0;replayedReply["asrAttempts"]=2
    try check(QwenASRModel.acceptsInputProfile(replayedReply,language:1,numericContext:false),"qwen-asr-comma-replay-is-explicit-not-a-hidden-model-switch")
    var emptyModel = ServiceConfig(); emptyModel.provider = "whisper"; emptyModel.endpoint = "/opt/homebrew/share/whisper-cpp/for-tests-ggml-tiny.bin"; emptyModel.model = "empty-test-only"
    do { _ = try ModelServices.validateWhisper(emptyModel); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("empty-whisper-test-weights-rejected") }
    let preferences = Preferences(); try check(preferences.audioRetention == "discard", "confirmed-audio-retention-default")
    for globalPolicy in ["discard", "keep"] {
        let policyStore = try StateStore(directory: root.appendingPathComponent("retention-" + globalPolicy))
        policyStore.state.preferences.audioRetention = globalPolicy
        var temporary = VoiceRecord(); temporary.audioRetention = "discard"; temporary.status = "processing_asr"
        var retained = VoiceRecord(); retained.audioRetention = "keep"; retained.status = "recording"
        let directory = policyStore.directory.appendingPathComponent("Recordings")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporaryURL = directory.appendingPathComponent(temporary.id + ".wav"), retainedURL = directory.appendingPathComponent(retained.id + ".caf")
        try Data([1]).write(to: temporaryURL); try Data([2]).write(to: retainedURL)
        temporary.audioPath = temporaryURL.path; retained.audioPath = retainedURL.path
        try policyStore.upsert(temporary); try policyStore.upsert(retained)
        _ = try ApplicationController(store: policyStore)
        let reload = try StateStore(directory: policyStore.directory)
        try check(!FileManager.default.fileExists(atPath: temporaryURL.path) && FileManager.default.fileExists(atPath: retainedURL.path) && reload.state.records.allSatisfy { $0.status == "interrupted" } && reload.state.records.first(where: { $0.id == temporary.id })?.audioPath == nil && reload.state.records.first(where: { $0.id == retained.id })?.audioPath == retainedURL.path, "record-retention-survives-global-policy-change-to-" + globalPolicy)
    }
    passed += try fnKeyInputChecks()
    try ShortcutMonitor.validate(preferences.shortcuts); passed.append("default-shortcuts-valid")
    try check(ShortcutMonitor.canonical("Shift+Cmd+k") == "Cmd + Shift + K", "shortcut-modifier-order-and-case-normalized")
    var duplicate = preferences.shortcuts; duplicate["ask"] = ["Fn"]
    do { try ShortcutMonitor.validate(duplicate); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("shortcut-conflicts-rejected") }
    var unsupported = preferences.shortcuts; unsupported["ask"] = ["Fn + K"]
    do { try ShortcutMonitor.validate(unsupported); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("unimplemented-shortcuts-rejected") }
    unsupported["ask"] = ["Cmd + Cmd + K"]
    do { try ShortcutMonitor.validate(unsupported); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("duplicate-shortcut-modifiers-cannot-save-an-untriggerable-binding") }
    // These events are consumed directly in memory, never posted to the system.
    func shortcutEvent(_ monitor: ShortcutMonitor, _ type: CGEventType, _ code: CGKeyCode, _ flags: CGEventFlags = [], repeatKey: Bool = false) {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: type != .keyUp)!
        event.type = type; event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: repeatKey ? 1 : 0)
        monitor.handle(type: type, event: event)
    }
    let monitor = ShortcutMonitor(); monitor.bindings = preferences.shortcuts
    monitor.bindings["dictation"] = ["Fn", "Cmd + Shift + D"]
    var triggers: [String] = []; monitor.onTrigger = { triggers.append($0) }
    for _ in 0..<2 {
        shortcutEvent(monitor, .keyDown, 2, [.maskCommand, .maskShift])
        shortcutEvent(monitor, .flagsChanged, 55)
        shortcutEvent(monitor, .keyUp, 2)
    }
    try check(triggers == ["dictation", "dictation"], "global-shortcut-rearms-when-modifiers-release-before-primary-key")
    triggers.removeAll(); monitor.stop()
    shortcutEvent(monitor, .flagsChanged, 63, .maskSecondaryFn)
    shortcutEvent(monitor, .keyDown, 40, .maskSecondaryFn)
    shortcutEvent(monitor, .keyUp, 40, .maskSecondaryFn)
    shortcutEvent(monitor, .flagsChanged, 63)
    try check(triggers.isEmpty, "unsupported-fn-letter-does-not-fall-back-to-dictation")
    for flags: CGEventFlags in [[.maskSecondaryFn, .maskCommand], [.maskSecondaryFn, .maskControl], [.maskSecondaryFn, .maskAlternate]] {
        monitor.resetPressedKeys(); shortcutEvent(monitor, .flagsChanged, 63, flags); shortcutEvent(monitor, .flagsChanged, 63)
    }
    try check(triggers.isEmpty, "unsupported-fn-modifiers-never-trigger-dictation")
    monitor.resetPressedKeys()
    shortcutEvent(monitor, .flagsChanged, 63, .maskSecondaryFn)
    shortcutEvent(monitor, .flagsChanged, 56, [.maskSecondaryFn, .maskShift])
    shortcutEvent(monitor, .keyDown, 49, [.maskSecondaryFn, .maskShift])
    shortcutEvent(monitor, .flagsChanged, 63)
    try check(triggers.isEmpty, "fn-shift-space-is-rejected-instead-of-changing-modes")
    for preheld in [false, true] {
        monitor.resetPressedKeys()
        if preheld { shortcutEvent(monitor, .flagsChanged, 60, .maskShift) }
        shortcutEvent(monitor, .flagsChanged, 63, preheld ? [.maskSecondaryFn, .maskShift] : .maskSecondaryFn)
        if !preheld { shortcutEvent(monitor, .flagsChanged, 60, [.maskSecondaryFn, .maskShift]) }
        shortcutEvent(monitor, .flagsChanged, 63, .maskShift)
        shortcutEvent(monitor, .flagsChanged, 60)
    }
    try check(triggers.isEmpty, "fn-right-shift-is-not-treated-as-left-shift")
    monitor.resetPressedKeys()
    for mode in ["dictation", "translation", "ask"] {
        shortcutEvent(monitor, .flagsChanged, 63, .maskSecondaryFn)
        if mode == "translation" { shortcutEvent(monitor, .flagsChanged, 56, [.maskSecondaryFn, .maskShift]); shortcutEvent(monitor, .flagsChanged, 56, .maskSecondaryFn) }
        if mode == "ask" { shortcutEvent(monitor, .keyDown, 49, .maskSecondaryFn); shortcutEvent(monitor, .keyDown, 49, .maskSecondaryFn, repeatKey: true); shortcutEvent(monitor, .keyUp, 49, .maskSecondaryFn) }
        shortcutEvent(monitor, .flagsChanged, 63)
    }
    try check(triggers == ["dictation", "translation", "ask"], "supported-fn-gestures-trigger-once-and-rearm-after-release")
    triggers.removeAll(); monitor.resetPressedKeys()
    shortcutEvent(monitor, .keyDown, 2, [.maskCommand, .maskShift])
    shortcutEvent(monitor, .keyDown, 2, [.maskCommand, .maskShift], repeatKey: true)
    shortcutEvent(monitor, .keyDown, 2, [.maskCommand, .maskShift])
    shortcutEvent(monitor, .keyUp, 2, [.maskCommand])
    shortcutEvent(monitor, .keyDown, 2, [.maskCommand, .maskShift])
    try check(triggers.count == 2, "held-primary-key-and-autorepeat-do-not-double-trigger")
    triggers.removeAll(); monitor.resetPressedKeys()
    shortcutEvent(monitor, .flagsChanged, 63, .maskSecondaryFn); monitor.resetPressedKeys(); shortcutEvent(monitor, .flagsChanged, 63)
    shortcutEvent(monitor, .keyDown, 123, .maskSecondaryFn); shortcutEvent(monitor, .flagsChanged, 56, .maskSecondaryFn); shortcutEvent(monitor, .flagsChanged, 63)
    try check(triggers.isEmpty, "listener-reset-and-unarmed-fn-flags-do-not-trigger")
    var config = ServiceConfig(); config.provider = "local"; config.endpoint = "http://127.0.0.1:43210/v1"; config.model = "fixture-requested-asr"
    let endpoint = try validatedServiceURL(config, suffix: "audio/transcriptions")
    try check(endpoint.path == "/v1/audio/transcriptions", "endpoint-root-and-suffix")
    var unsafe = config; unsafe.endpoint = "https://example.com/v1"
    do { _ = try validatedServiceURL(unsafe, suffix: "models"); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("local-provider-cannot-send-to-remote-host") }
    unsafe.provider = "remote"
    do { _ = try validatedServiceURL(unsafe, suffix:"models"); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("remote-data-consent-required") }
    unsafe.allowRemote = true; unsafe.endpoint = "https://example.com/v1?token=fixture"
    do { _ = try validatedServiceURL(unsafe, suffix:"models"); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("credential-query-rejected") }
    let source = root.appendingPathComponent("tone.caf"), wav = root.appendingPathComponent("tone.wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
    var sourceFile: AVAudioFile? = try AVAudioFile(forWriting: source, settings: format.settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 24000)!; buffer.frameLength = 24000
    for channel in 0..<2 { for i in 0..<24000 { buffer.floatChannelData![channel][i] = Float(sin(Double(i) * 2 * Double.pi * 440 / 48000) * 0.1) } }
    try sourceFile!.write(from: buffer); sourceFile = nil
    let conversion = try Recorder.convert(source: source, output: wav, expectedSourceFrames:24000)
    try check(conversion.sourceFrames == 24000 && abs(Double(conversion.outputFrames)-conversion.expectedOutputFrames) <= 1,"recording-frame-count-is-validated-before-and-after-production-conversion")
    let rejectedOutput = root.appendingPathComponent("mismatched-frame-count.wav")
    do { try Recorder.convert(source:source,output:rejectedOutput,expectedSourceFrames:23999);throw NSError(domain:"assert",code:1) }
    catch is ZiError { try check(!FileManager.default.fileExists(atPath:rejectedOutput.path),"incomplete-captured-file-is-rejected-before-creating-asr-wave") }
    let result = try AVAudioFile(forReading: wav)
    try check(result.fileFormat.sampleRate == 16000 && result.fileFormat.channelCount == 1 && abs(result.length - 8000) <= 4, "real-audio-resampling-48k-stereo-to-16k-mono(rate=\(result.fileFormat.sampleRate),channels=\(result.fileFormat.channelCount),frames=\(result.length))")
    let header = try Data(contentsOf: wav); try check(String(data: header.prefix(4), encoding: .ascii) == "RIFF", "pcm-wav-file-produced")
    let toneHasPCM = try WhisperInput.containsNonzeroPCM(wav)
    try check(toneHasPCM, "whisper-signal-precheck-retains-nonzero-audio-without-claiming-vad")
    let quietFormat = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
    let quiet = AVAudioPCMBuffer(pcmFormat:quietFormat,frameCapacity:20000)!
    quiet.frameLength = 20000; memset(quiet.floatChannelData![0],0,20000 * MemoryLayout<Float>.size)
    let silenceURL = root.appendingPathComponent("digital-silence.caf")
    do { let file = try AVAudioFile(forWriting:silenceURL,settings:quietFormat.settings); try file.write(from:quiet) }
    let silenceHasPCM = try WhisperInput.containsNonzeroPCM(silenceURL)
    try check(!silenceHasPCM, "whisper-digital-silence-is-rejected-before-hallucinating-a-transcript")
    quiet.floatChannelData![0][19999] = 1e-10
    let faintURL = root.appendingPathComponent("late-faint-signal.caf")
    do { let file = try AVAudioFile(forWriting:faintURL,settings:quietFormat.settings); try file.write(from:quiet) }
    let faintHasPCM = try WhisperInput.containsNonzeroPCM(faintURL)
    try check(faintHasPCM, "whisper-precheck-does-not-truncate-leading-silence-or-threshold-out-quiet-speech")
    let cancelledPCM = Task { try WhisperInput.containsNonzeroPCM(silenceURL) }; cancelledPCM.cancel()
    do { _ = try await cancelledPCM.value; throw ZiError("静音扫描没有响应取消。") }
    catch is CancellationError { passed.append("whisper-pcm-scan-obeys-task-cancellation") }
    let (pcmBytes, pcmStats) = try WhisperInput.pcm(wav)
    try check(pcmBytes.count == Int(result.length) * 4 && pcmStats["peak"]! > 0 && pcmStats["clippedFraction"] == 0,"private-asr-pcm-preserves-frame-count-and-computes-signal-without-gain-writes")
    do { _ = try WhisperInput.pcm(source); throw ZiError("invalid PCM accepted") }
    catch let e as ZiError { try check(e.message.contains("16kHz"),"private-asr-rejects-wrong-sample-rate-and-channel-count-without-truncating") }
    func responseFile(_ bytes: Data) throws -> FileHandle {
        let url = root.appendingPathComponent(UUID().uuidString); try bytes.write(to:url); return try FileHandle(forReadingFrom:url)
    }
    let json = try JSONSerialization.data(withJSONObject:["status":"ok","text":"不是一千零七元八角"])
    var size = UInt32(json.count).bigEndian
    var framed = withUnsafeBytes(of:&size) { Data($0) }; framed.append(json)
    let replyFile = try responseFile(framed); defer { try? replyFile.close() }
    let reply = try LocalSpeechRuntime.readReply(replyFile)
    try check(reply["text"] as? String == "不是一千零七元八角","private-asr-length-frame-decodes-unicode-without-altering-numerals")
    for (name, bytes) in [("oversized",Data([0,32,0,0])),("truncated",framed.dropLast()),("invalid-json",Data([0,0,0,1,255]))] {
        let handle = try responseFile(Data(bytes)); defer { try? handle.close() }
        do { _ = try LocalSpeechRuntime.readReply(handle); throw NSError(domain:"assert",code:1) }
        catch is ZiError { passed.append("private-asr-rejects-" + name + "-response") }
        catch is DecodingError { passed.append("private-asr-rejects-" + name + "-response") }
        catch let error as NSError { guard error.domain != "assert" else { throw error }; passed.append("private-asr-rejects-" + name + "-response") }
    }
    let missingVAD = root.appendingPathComponent("missing-vad.bin")
    do { _ = try WhisperInput.validatedVAD(missingVAD); throw NSError(domain:"assert",code:1) }
    catch let error as ZiError { try check(error.message.contains("校验失败"), "missing-vad-model-is-actionable-and-never-silently-bypassed") }
    let corruptVAD = root.appendingPathComponent("corrupt-vad.bin")
    try Data(repeating:0,count:885098).write(to:corruptVAD)
    do { _ = try WhisperInput.validatedVAD(corruptVAD); throw NSError(domain:"assert",code:1) }
    catch let error as ZiError { try check(error.message.contains("校验失败"), "same-size-corrupt-vad-model-is-rejected-by-sha256") }
    let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [FixtureProtocol.self]
    let services = ModelServices(configuration: configuration)
    var qwen = ServiceConfig(provider:"remote",endpoint:"https://dashscope.aliyuncs.com/api/v1",model:"qwen-audio-3.1-asr-flash",allowRemote:true)
    FixtureProtocol.route = "qwen-asr"
    let cloud = try await services.transcribe(url:wav,config:qwen,key:"fixture-memory-only",terms:[])
    try check(cloud.text == "云端契约转写" && cloud.run.reportedModel == "fixture-qwen-reported" && cloud.run.endpoint.hasSuffix("services/aigc/multimodal-generation/generation"),"qwen31-native-asr-response-is-parsed-without-confusing-it-with-openai-multipart")
    let cloudRequest = FixtureProtocol.lastRequest!
    let cloudBody = try JSONSerialization.jsonObject(with:cloudRequest.httpBody ?? cloudRequest.httpBodyStream!.readAllFixtureData()) as! [String:Any]
    let cloudMessages = (cloudBody["input"] as! [String:Any])["messages"] as! [[String:Any]]
    let cloudAudio = (((cloudMessages[0]["content"] as! [[String:Any]])[0]["input_audio"] as! [String:Any])["data"] as! String)
    let expectedCloudAudio = "data:audio/wav;base64," + (try Data(contentsOf:wav)).base64EncodedString()
    try check(cloudAudio == expectedCloudAudio && cloudRequest.value(forHTTPHeaderField:"X-DashScope-SSE") == "disable", "qwen31-posts-the-actual-public-wav-with-explicit-synchronous-contract")
    FixtureProtocol.route = "qwen-empty"
    do { _ = try await services.transcribe(url:wav,config:qwen,key:"fixture",terms:[]); throw NSError(domain:"assert",code:1) }
    catch is NoSpeechDetected { passed.append("empty-qwen-response-is-no-speech-and-does-not-run-refinement") }
    qwen.allowRemote = false
    let callsBeforeConsent = FixtureProtocol.paths.count
    do { _ = try await services.transcribe(url:wav,config:qwen,key:"fixture",terms:[]); throw NSError(domain:"assert",code:1) }
    catch is ZiError { try check(FixtureProtocol.paths.count == callsBeforeConsent,"cloud-asr-does-not-send-audio-before-service-specific-consent") }
    FixtureProtocol.route = "success"
    let asr = try await services.transcribe(url: wav, config: config, key: "fixture-only-key", terms: [])
    var localQwen = config; localQwen.model = "qwen-audio-3.1-asr-flash"
    let localSameName = try await services.transcribe(url:wav,config:localQwen,key:nil,terms:[])
    try check(localSameName.text == "契约测试文字" && FixtureProtocol.lastRequest?.url?.path == "/v1/audio/transcriptions", "same-named-local-model-keeps-its-existing-compatible-protocol-without-cloud-authentication")
    let glmConfig = ServiceConfig(provider:"remote",endpoint:"https://open.bigmodel.cn/api/paas/v4",model:"glm-asr-2512",allowRemote:true)
    _ = try await services.transcribe(url:wav,config:glmConfig,key:"fixture-memory-only",terms:["测试专名"])
    let glmASRRequest = FixtureProtocol.lastRequest!
    let glmBytes = try glmASRRequest.httpBody ?? glmASRRequest.httpBodyStream!.readAllFixtureData()
    let glmASRBody = String(decoding:glmBytes,as:UTF8.self)
    try check(glmASRBody.contains("name=\"stream\"\r\n\r\nfalse") && glmASRBody.contains("name=\"hotwords\"") && !glmASRBody.contains("response_format"),"glm-asr-uses-its-documented-multipart-fields-and-never-a-coding-endpoint")
    var codingASR = glmConfig; codingASR.endpoint = "https://open.bigmodel.cn/api/coding/paas/v4"
    let beforeCodingASR = FixtureProtocol.paths.count
    do { _ = try await services.transcribe(url:wav,config:codingASR,key:"fixture",terms:[]); throw NSError(domain:"assert",code:1) }
    catch is ZiError { try check(FixtureProtocol.paths.count == beforeCodingASR,"glm-asr-rejects-coding-root-before-sending-any-audio-or-key") }
    let longURL = root.appendingPathComponent("public-long-silence.wav")
    let longFormat = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
    let longBuffer = AVAudioPCMBuffer(pcmFormat:longFormat,frameCapacity:31*16000)!
    longBuffer.frameLength = 31*16000; memset(longBuffer.floatChannelData![0],0,Int(longBuffer.frameLength)*MemoryLayout<Float>.size)
    do { let file = try AVAudioFile(forWriting:longURL,settings:longFormat.settings); try file.write(from:longBuffer) }
    let beforeLongASR = FixtureProtocol.paths.count
    do { _ = try await services.transcribe(url:longURL,config:glmConfig,key:"fixture",terms:[]); throw NSError(domain:"assert",code:1) }
    catch is ZiError { try check(FixtureProtocol.paths.count == beforeLongASR,"glm-asr-enforces-thirty-second-limit-before-upload") }
    if ProcessInfo.processInfo.environment["ZIVOICE_PUBLIC_CLOUD_ASR_APPROVED"] != "1" {
        do { try await runPublicCloudASRProbe(); throw NSError(domain:"assert",code:1) }
        catch let error as ZiError { try check(error.message.contains("授权"),"public-cloud-probe-requires-explicit-consent-before-keychain-or-network") }
    }
    try check(asr.text == "契约测试文字" && asr.run.requestedModel == "fixture-requested-asr" && asr.run.reportedModel == "fixture-reported-asr", "asr-transport-and-model-identity-separation")
    FixtureProtocol.route = "empty-asr"
    do { _ = try await services.transcribe(url:wav,config:config,key:nil,terms:[]); throw NSError(domain:"assert",code:1) }
    catch is NoSpeechDetected { passed.append("empty-asr-content-is-distinguished-from-malformed-service-response") }
    FixtureProtocol.route = "success"
    var textConfig = config; textConfig.model = "fixture-requested-text"
    let processed = try await services.process(text: asr.text, selected: "", mode: "ask", language: "简体中文", config: textConfig, key: nil, terms: [])
    try check(processed.text == "契约测试处理结果" && processed.run.reportedModel == "fixture-reported-text", "text-api-response-consumption")
    FixtureProtocol.route = "dictation-expansion"
    let guarded = try await services.process(text: "上午吃点开会", selected: "", mode: "dictation", language: "简体中文", config: textConfig, key: nil, terms: [])
    try check(guarded.text == "上午吃点开会" && guarded.note != nil && guarded.run.reportedModel == "fixture-reported-text", "dictation-refinement-cannot-invent-food-or-connectives")
    FixtureProtocol.route = "dictation-format"
    let formatted = try await services.process(text: "今天上午10点开会", selected: "", mode: "dictation", language: "简体中文", config: textConfig, key: nil, terms: [])
    try check(formatted.text == "今天上午10点开会。" && formatted.note == nil, "dictation-still-calls-text-model-and-accepts-punctuation")
    FixtureProtocol.route = "truncated"
    do { _ = try await services.process(text: "公开长句", selected: "", mode: "ask", language: "zh-CN", config: textConfig, key: nil, terms: []); throw NSError(domain:"assert",code:1) }
    catch let error as ZiError { try check(error.message.contains("未完整结束"), "json-truncated-completion-is-not-treated-as-success") }
    var routing = preferences; routing.localDictation = true
    try check(LocalTextModel.usesLocal(routing, mode: "dictation") && ["translation","ask","command"].allSatisfy { !LocalTextModel.usesLocal(routing, mode: $0) } && routing.text == preferences.text, "local-dictation-routing-retains-other-mode-service-and-key-config")
    let oldJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(routing)) as! [String:Any]
    var legacyJSON = oldJSON; legacyJSON.removeValue(forKey:"localDictation"); legacyJSON.removeValue(forKey:"refinementLevel")
    let legacyPreferences = try JSONDecoder().decode(Preferences.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
    try check(legacyPreferences.refinementLevel == nil && legacyPreferences.localDictation == nil && !LocalTextModel.usesLocal(legacyPreferences, mode:"dictation"), "pre-local-model-preferences-decode-without-migration-or-route-change")
    let localConfig = LocalTextModel.config(port: 43210)
    FixtureProtocol.route = "local-format"
    let localFormatted = try await services.process(text: "今天上午10点开会", selected: "", mode: "dictation", language: "zh-CN", config: localConfig, key: "fixture-ephemeral-local-key", terms: [])
    try check(localFormatted.text == "今天上午10点开会。" && localFormatted.note == nil && localFormatted.run.provider == "local" && localFormatted.run.reportedModel == LocalTextModel.alias, "local-model-adapter-executes-full-refinement-and-reports-real-identity")
    let localGuarded = try await services.process(text: "不要删除合同金额¥901.02", selected: "", mode:"dictation", language:"zh-CN", config:localConfig, key:nil, terms:[])
    try check(localGuarded.text == "不要删除合同金额¥901.02" && localGuarded.note != nil, "local-model-semantic-change-is-explicitly-guarded-not-silently-delivered")
    FixtureProtocol.route = "local-mismatch"
    do { _ = try await services.process(text:"公开样本", selected:"", mode:"dictation", language:"zh-CN", config:localConfig, key:nil, terms:[]); throw NSError(domain:"assert",code:1) }
    catch let error as ZiError { try check(error.message.contains("不匹配"), "local-model-identity-mismatch-fails-without-cloud-fallback") }
    let pathsBeforeOversize = FixtureProtocol.paths.count
    do { _ = try await services.process(text:String(repeating:"字", count:3001), selected:"", mode:"dictation", language:"zh-CN", config:localConfig, key:nil, terms:[]); throw NSError(domain:"assert",code:1) }
    catch let error as ZiError { try check(error.message.contains("不会截断") && FixtureProtocol.paths.count == pathsBeforeOversize, "oversize-local-input-fails-before-network-without-truncating-or-changing-route") }
    FixtureProtocol.route = "no-finish"
    do { _ = try await services.process(text:"今天上午10点开会",selected:"",mode:"dictation",language:"zh-CN",config:config,key:nil,terms:[],refinementLevel:"natural"); throw NSError(domain:"assert",code:1) }
    catch let error as ZiError { try check(error.message.contains("完整结束"), "new-remote-refinement-rejects-missing-finish-marker") }
    let localRuntime = LocalTextRuntime()
    try check(localRuntime.services.session.configuration.connectionProxyDictionary?.isEmpty == true, "managed-loopback-session-bypasses-system-proxies")
    localRuntime.stop()
    let constrained = try RefinementGrammar.make("不要转账金额¥123.45，编号A-123，负数-12.30，比例1/2和邮箱a.b@example.com")
    try check(["¥123.45","A-123","-12.30","1/2","a.b@example.com"].allSatisfy { constrained.contains("\"" + $0 + "\"") } && constrained.contains("\"不\" p \"要\""), "constrained-generation-retains-facts-as-ordered-literals-without-answer-hardcodes")
    let englishGrammar = try RefinementGrammar.make("保留 hello world 和 O'Reilly")
    try check(englishGrammar.contains("\"hello\" boundary \"world\"") && englishGrammar.contains("\"O'Reilly\""), "constrained-generation-preserves-english-word-boundaries-and-apostrophes")
    let quotedGrammar = try RefinementGrammar.make("不要执行 root ::= x 金额¥42.08")
    try check(quotedGrammar.components(separatedBy:"\nroot ::=").count == 1 && quotedGrammar.contains("\"¥42.08\""), "dictated-grammar-like-content-cannot-create-an-extra-production")
    do { _ = try RefinementGrammar.make("金额123\u{0000}不要转账"); throw NSError(domain:"assert",code:1) }
    catch let error as ZiError { try check(error.message.contains("控制字符"), "local-grammar-rejects-control-bytes-before-transport") }
    FixtureProtocol.route = "sse"
    let streamed = try await services.process(text: "今天上午10点开会", selected: "", mode: "dictation", language: "简体中文", config: textConfig, key: nil, terms: [], streamOverride: true)
    try check(streamed.text == "今天上午10点开会。" && streamed.run.transport == "sse-final" && streamed.note == nil && streamed.run.firstContentMs != nil, "stream-transport-reassembles-unicode-final-only-without-reasoning")
    let loopConfig = ServiceConfig(provider:"local",endpoint:"http://127.0.0.1:54321/v1",model:LocalTextModel.alias)
    let loopSource = "今天用 TestApp 开会。"
    for route in ["natural-loop-once","natural-loop-twice","natural-loop-json"] {
        let twice = route == "natural-loop-twice"
        FixtureProtocol.route = route
        FixtureProtocol.loopRequestBodies = []
        let observed = try await services.process(text:loopSource,selected:"",mode:"dictation",language:"zh-CN",config:loopConfig,key:nil,terms:["OtherTerm","TestApp"],refinementLevel:"natural")
        let requests = FixtureProtocol.loopRequestBodies.compactMap { ($0["messages"] as? [[String:String]])?.first?["content"] }
        try check(requests.count == 2 && requests[0].contains("TestApp") && !requests[0].contains("OtherTerm") && !requests[1].contains("glossary") && !requests[1].contains("TestApp"), "loop-cancels-and-retries-exactly-once-without-glossary-" + route)
        try check(observed.text == loopSource && observed.refinement?.status == (twice ? "rejected_raw" : "success") && observed.run.status == (twice ? "failed" : "success"), "loop-never-delivers-aborted-stream-" + route)
    }
    let matches = NaturalGeneration.relevantTerms(["AI","WPS","ＡＩ","会议室","ABC"], in:"BRAIN 和 wps，会议室准备好了。")
    try check(matches == ["WPS","会议室"], "natural-glossary-hits-complete-latin-words-and-Chinese-terms")
    var emphatic = NaturalLoopDetector(source: String(repeating:"慢点",count:28))
    try emphatic.consume(String(repeating:"慢点，",count:28))
    try check(true, "natural-loop-keeps-source-supported-repetition")
    FixtureProtocol.route = "dictation-expansion"
    let streamedFallback = try await services.process(text: "上午吃点开会", selected: "", mode: "dictation", language: "简体中文", config: textConfig, key: nil, terms: [], streamOverride: true)
    try check(streamedFallback.text == "上午吃点开会" && streamedFallback.note != nil && streamedFallback.run.transport == "json-fallback", "stream-server-json-fallback-still-enforces-content-fidelity")
    try check(!ModelServices.preservesDictationContent(source: "不要转账123元", result: "要转账123元。") && !ModelServices.preservesDictationContent(source: "温度-3度，金额12.3元，比例1/2", result: "温度3度，金额123元，比例12。") && !ModelServices.preservesDictationContent(source: "访问https://example.com，保留foo_bar和a@b.com", result: "访问https://examplecom，保留foobar和abcom。"), "dictation-preserves-negation-numbers-urls-and-identifiers")
    try check(ModelServices.preservesDictationContent(source: "嗯，今天上午10点开会", result: "今天上午10点开会。") && !ModelServices.preservesDictationContent(source: "那个文件不要删除", result: "文件删除。"), "only-delimited-hesitations-can-be-removed-without-semantic-rewrite")
    FixtureProtocol.route = "success"
    var glm = ServiceConfig(); glm.provider = "remote"; glm.endpoint = "https://open.bigmodel.cn/api/coding/paas/v4"; glm.model = "glm-5.3-flash"; glm.allowRemote = true
    let glmRequest = try services.chatRequest(config: glm, key: "fixture-only", messages: [["role":"user", "content":"non-private fixture"]])
    let glmBody = try JSONSerialization.jsonObject(with: glmRequest.httpBody!) as! [String: Any]
    try check(glmRequest.url?.path == "/api/coding/paas/v4/chat/completions" && glmRequest.timeoutInterval == 90 && glmBody["reasoning_effort"] as? String == "low" && (glmBody["thinking"] as? [String:String])?["type"] == "enabled" && glmBody["max_tokens"] == nil && glmBody["model"] as? String == glm.model, "official-glm53-chat-uses-low-thinking-without-changing-model-or-capping-user-output")
    glm.endpoint = "https://example.com/v1"
    let compatible = try services.chatRequest(config: glm, key: nil, messages: [["role":"user", "content":"fixture"]], maxTokens: 1024)
    let compatibleBody = try JSONSerialization.jsonObject(with: compatible.httpBody!) as! [String: Any]
    try check(compatibleBody["thinking"] == nil && compatibleBody["reasoning_effort"] == nil && compatibleBody["max_tokens"] as? Int == 1024, "other-compatible-services-do-not-receive-glm-specific-thinking-fields")
    glm.endpoint = "https://open.bigmodel.cn/api/coding/paas/v4"; glm.model = "glm-4.7"
    let light = try services.chatRequest(config: glm, key: nil, messages: [["role":"user", "content":"fixture"]], lightweight: true)
    let lightBody = try JSONSerialization.jsonObject(with: light.httpBody!) as! [String:Any]
    try check((lightBody["thinking"] as? [String:String])?["type"] == "disabled" && lightBody["model"] as? String == "glm-4.7" && lightBody["reasoning_effort"] == nil, "glm47-simple-editing-can-disable-thinking-without-changing-saved-model")
    FixtureProtocol.route = "timeout"
    do { _ = try await services.probe(config: textConfig, key: nil, stage: "text"); throw NSError(domain:"assert",code:1) } catch let error as ZiError { try check(error.message.contains("超时") && error.message.contains("-1001"), "network-timeout-is-classified-with-safe-numeric-code") }
    FixtureProtocol.route = "success"
    _ = try await services.probe(config: config, key: nil); passed.append("configured-model-list-probe")
    FixtureProtocol.route = "models-unsupported"
    let textProbe = try await services.probe(config: textConfig, key: nil, stage: "text")
    try check(textProbe.contains("短文本调用通过") && FixtureProtocol.paths.last == "/v1/chat/completions", "text-probe-validates-completion-without-requiring-models-endpoint")
    FixtureProtocol.route = "balance-error"
    do { _ = try await services.probe(config: textConfig, key: nil, stage: "text"); throw NSError(domain:"assert",code:1) } catch let error as ZiError { try check(error.message.contains("1113") && error.message.contains("余额") && !error.message.contains("标准 API") && !error.message.contains("fixture-secret"), "business-error-code-is-actionable-without-echoing-provider-body-or-assuming-billing-route") }
    FixtureProtocol.route = "invalid"
    do { _ = try await services.probe(config: textConfig, key: nil, stage: "text"); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("text-probe-empty-or-invalid-response-is-not-success") }
    FixtureProtocol.route = "http-error"
    do { _ = try await services.transcribe(url: wav, config: config, key: nil, terms: []); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("http-failure-not-success") }
    FixtureProtocol.route = "invalid"
    do { _ = try await services.transcribe(url: wav, config: config, key: nil, terms: []); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("missing-transcript-not-demo-fallback") }
    FixtureProtocol.route = "slow"
    let task = Task { try await services.transcribe(url: wav, config: config, key: nil, terms: []) }
    try await Task.sleep(nanoseconds: 80_000_000); task.cancel()
    do { _ = try await task.value; throw NSError(domain:"assert",code:1) } catch is URLError { passed.append("cancelled-network-task-no-result") } catch is CancellationError { passed.append("cancelled-network-task-no-result") }
    NSApplication.shared.setActivationPolicy(.prohibited)
    let capture = ShortcutCapture(); defer { capture.stop() }
    var captured: String? = "unchanged"
    capture.start { captured = $0 }
    let captureKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift], timestamp: 0, windowNumber: 0, context: nil, characters: "D", charactersIgnoringModifiers: "d", isARepeat: false, keyCode: 2)!
    try check(capture.consume(captureKey) == nil && captured == "Cmd + Shift + D" && !capture.isActive, "local-shortcut-capture-consumes-combination-and-stops")
    capture.start { captured = $0 }; captured = "unchanged"
    let unsupportedKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0, windowNumber: 0, context: nil, characters: "A", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)!
    _ = capture.consume(unsupportedKey); let ignoredUnsupported = capture.isActive && captured == "unchanged"
    let escapeKey = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
    _ = capture.consume(escapeKey)
    try check(ignoredUnsupported && captured == nil && !capture.isActive, "local-capture-rejects-unmodified-keys-and-escape-cleans-up")
    capture.start { captured = $0 }
    for (key, flags) in [(CGKeyCode(63), CGEventFlags.maskSecondaryFn), (CGKeyCode(56), CGEventFlags([.maskSecondaryFn, .maskShift])), (CGKeyCode(63), CGEventFlags())] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true)!
        event.type = .flagsChanged; event.flags = flags; _ = capture.consume(NSEvent(cgEvent: event)!)
    }
    try check(captured == "Fn + Left Shift" && !capture.isActive, "fn-shortcut-capture-finishes-on-release-with-synthetic-events")
    capture.start { captured = $0 }; captured = "unchanged"
    for (type, key, flags) in [(CGEventType.flagsChanged, CGKeyCode(63), CGEventFlags.maskSecondaryFn), (.keyDown, 40, .maskSecondaryFn), (.flagsChanged, 63, CGEventFlags())] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true)!
        event.type = type; event.flags = flags; _ = capture.consume(NSEvent(cgEvent: event)!)
    }
    let rejectedFnCapture = capture.isActive && captured == "unchanged"
    _ = capture.consume(captureKey)
    try check(rejectedFnCapture && captured == "Cmd + Shift + D" && !capture.isActive, "local-capture-rejects-unsupported-fn-without-completing-and-accepts-next-valid-key")
    let probeStore = try StateStore(directory: root.appendingPathComponent("probe-state"))
    probeStore.state.preferences.text = textConfig
    let probeConfiguration = URLSessionConfiguration.ephemeral; probeConfiguration.protocolClasses = [FixtureProtocol.self]
    let probeUI = try ApplicationController(store: probeStore, services: ModelServices(configuration: probeConfiguration), credentialReader: { _ in nil })
    FixtureProtocol.route = "slow"
    let oldProbe = Task { try await probeUI.handle("probe", args: ["stage": "text"]) }
    for _ in 0..<50 { if probeUI.connectionStates["text"]?.contains("正在") == true { break }; try await Task.sleep(nanoseconds: 10_000_000) }
    var changedPreferences = probeStore.state.preferences; changedPreferences.text.model = "changed-model"
    _ = try await probeUI.handle("preferences", args: jsonObject(changedPreferences) as! [String: Any])
    do { _ = try await oldProbe.value; throw NSError(domain:"assert",code:1) } catch is ZiError { try check(probeUI.connectionStates["text"] == nil, "late-probe-response-cannot-mark-changed-configuration-as-verified") }
    FixtureProtocol.route = "success"
    _ = try await probeUI.handle("probe", args: ["stage": "text"])
    try check(probeUI.connectionStates["text"]?.contains("短文本调用通过") == true, "application-text-probe-reports-actual-fixture-completion")
    changedPreferences.text.model = "another-model"
    _ = try await probeUI.handle("preferences", args: jsonObject(changedPreferences) as! [String: Any])
    try check(probeUI.connectionStates["text"] == nil, "saving-new-model-invalidates-previous-connection-result")
    if let item = probeUI.statusItem { NSStatusBar.system.removeStatusItem(item) }
    let ui = try ApplicationController(store: restored)
    ui.buildWindow()
    for _ in 0..<200 {
        if (try? await ui.web.evaluateJavaScript("document.querySelector('#boot')?.hidden === true")) as? Bool == true { break }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    let booted = try await ui.web.evaluateJavaScript("document.querySelector('#boot').hidden") as? Bool ?? false
    try check(booted, "native-webview-bridge-boots")
    _ = try await ui.web.evaluateJavaScript("document.querySelector('#nav [data-page=dictionary]').click();document.querySelector('#newWord').click();document.querySelector('#term').value='原生桥接测试词';document.querySelector('#addTerm').click();")
    for _ in 0..<100 { if restored.state.terms.contains(where: { $0.text == "原生桥接测试词" }) { break }; try await Task.sleep(nanoseconds: 20_000_000) }
    try check(restored.state.terms.contains(where: { $0.text == "原生桥接测试词" }), "webview-dictionary-click-persists-through-native")
    for _ in 0..<100 { if (try? await ui.web.evaluateJavaScript("document.querySelector('#termModal').hidden && !document.querySelector('#addTerm').disabled")) as? Bool == true { break }; try await Task.sleep(nanoseconds: 20_000_000) }
    let uiTermID = restored.state.terms.first(where: { $0.text == "原生桥接测试词" })!.id
    _ = try await ui.web.evaluateJavaScript("document.querySelector('[data-edit-term=\"\(uiTermID)\"]').click();document.querySelector('#term').value='已编辑测试词';document.querySelector('#addTerm').click()")
    for _ in 0..<100 { if restored.state.terms.first(where: { $0.id == uiTermID })?.text == "已编辑测试词" { break }; try await Task.sleep(nanoseconds: 20_000_000) }
    let editedUIStore = try StateStore(directory: restored.directory)
    try check(editedUIStore.state.terms.first(where: { $0.id == uiTermID })?.text == "已编辑测试词", "word-modal-edit-through-native-bridge-persists")
    for _ in 0..<100 { if (try? await ui.web.evaluateJavaScript("document.querySelector('#termModal').hidden && !document.querySelector('#addTerm').disabled")) as? Bool == true { break }; try await Task.sleep(nanoseconds: 20_000_000) }
    _ = try await ui.web.evaluateJavaScript("document.querySelector('[data-edit-term=\"\(uiTermID)\"]').click();document.querySelector('#term').value='ZiVoice';document.querySelector('#addTerm').click()")
    for _ in 0..<100 { if (try? await ui.web.evaluateJavaScript("!document.querySelector('#termError').hidden")) as? Bool == true { break }; try await Task.sleep(nanoseconds: 20_000_000) }
    let wordError = try await ui.web.evaluateJavaScript("document.querySelector('#termError').textContent.includes('已存在')") as? Bool ?? false
    try check(wordError && restored.state.terms.first(where: { $0.id == uiTermID })?.text == "已编辑测试词", "word-modal-duplicate-feedback-preserves-saved-value")
    _ = try await ui.web.evaluateJavaScript("document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))")
    _ = try await ui.web.evaluateJavaScript("document.querySelector('button[aria-label=模型与服务]').click()")
    let models = try await ui.web.evaluateJavaScript("document.querySelector('#asrProvider').value==='none' && document.querySelector('#settingsBody').textContent.includes('无真实调用记录')") as? Bool ?? false
    try check(models, "model-configuration-not-faked-as-real-use")
    passed += try await resultCardTests(owner: ui)
    let dictionaryUI = try await ui.web.evaluateJavaScript("(()=>{navigate('dictionary');renderTerms();return document.querySelector('[data-term-source=auto]')?.disabled===false&&!!document.querySelector('#dictionaryLearning')&&document.querySelectorAll('.word-select').length===state.terms.filter(x=>!x.deleted).length})()") as? Bool ?? false
    try check(dictionaryUI,"real-dictionary-source-filter-selection-and-learning-controls")
    _ = try await ui.web.evaluateJavaScript("document.querySelector('[data-term-source=auto]').click()")
    let emptyAutomatic = try await ui.web.evaluateJavaScript("document.querySelectorAll('.word-card').length===state.terms.filter(x=>!x.deleted&&x.source==='auto').length") as? Bool ?? false
    try check(emptyAutomatic,"auto-source-never-labels-manual-legacy-terms-as-learned")
    _ = try await ui.web.evaluateJavaScript("document.querySelector('[data-term-source=all]').click();const pick=document.querySelector('.word-select');pick.checked=true;pick.dispatchEvent(new Event('change',{bubbles:true}));document.querySelector('#deleteSelectedTerms').click()")
    let deleteModal=try await ui.web.evaluateJavaScript("!document.querySelector('#termDeleteModal').hidden&&document.querySelector('#termDeleteSummary').textContent.includes('1')") as? Bool ?? false
    try check(deleteModal,"batch-delete-exposes-count-and-requires-visible-confirmation")
    _ = try await ui.web.evaluateJavaScript("close('#termDeleteModal');document.querySelector('#cancelTermSelection').click()")
    if let folder=ProcessInfo.processInfo.environment["ZIVOICE_UI_SNAPSHOT_DIR"] {
        let url=URL(fileURLWithPath:folder);try FileManager.default.createDirectory(at:url,withIntermediateDirectories:true)
        _ = try await ui.web.evaluateJavaScript("close('#settingsModal');navigate('dictionary')")
        let shot=try await ui.web.takeSnapshot(configuration:nil)
        if let tiff=shot.tiffRepresentation,let bitmap=NSBitmapImageRep(data:tiff),let png=bitmap.representation(using:.png,properties:[:]) { try png.write(to:url.appendingPathComponent("dictionary-native.png")) }
        _ = try await ui.web.evaluateJavaScript("settingsOpen('模型与服务')")
    }
    passed += try await dictionaryAppearanceChecks(ui)
    let qwenForm = try await ui.web.evaluateJavaScript("(()=>{document.querySelector('#asrProvider').value='qwen3';document.querySelector('#asrProvider').dispatchEvent(new Event('change'));return document.querySelector('#asrEndpoint').value===state.qwenASR.directory&&document.querySelector('#asrModel').value===state.qwenASR.name&&document.querySelector('#asrKey').disabled&&!document.querySelector('#asrConsent').checked})()") as? Bool ?? false
    try check(qwenForm,"qwen-asr-selector-uses-installed-model-and-disables-key-and-remote-consent")
    let qwenLocalNote = try await ui.web.evaluateJavaScript("document.querySelector('#asrEndpoint').closest('.model-form').textContent.includes('音频不上传')") as? Bool ?? false
    try check(qwenLocalNote,"qwen-asr-settings-explain-local-audio-without-claiming-a-real-connection")
    _ = try await ui.web.evaluateJavaScript("document.querySelector('#asrProvider').value='local';document.querySelector('#asrProvider').dispatchEvent(new Event('change'));document.querySelector('#asrEndpoint').value='https://example.com/v1';document.querySelector('#asrModel').value='fixture';document.querySelector('#asrModel').dispatchEvent(new Event('change'))")
    for _ in 0..<100 { if (try? await ui.web.evaluateJavaScript("!document.querySelector('#settingsError').hidden")) as? Bool == true { break }; try await Task.sleep(nanoseconds: 20_000_000) }
    try check(restored.state.preferences.asr.provider == "none", "invalid-native-model-settings-not-saved")
    _ = try await ui.web.evaluateJavaScript("close('#settingsModal');settingsOpen('音频')")
    let disabled = try await ui.web.evaluateJavaScript("['echo','noise','agc','monitor'].every(id=>document.getElementById(id).disabled)") as? Bool ?? false
    try check(disabled, "unsupported-audio-processing-disabled")
    _ = try await ui.web.evaluateJavaScript("document.querySelector('[data-settings-tab=设置]').click()")
    let markers = try await ui.web.evaluateJavaScript("['zv-app-navigation','zv-history','zv-dictionary','zv-home-insights','zv-recording-control','zv-shortcuts-preferences'].every(id=>document.querySelector('[data-annotation-id='+id+']'))") as? Bool ?? false
    try check(markers, "native-dom-stable-annotation-targets")
    let lastBindingRemovable = try await ui.web.evaluateJavaScript("!document.querySelector('[data-remove-shortcut=dictation]').disabled && document.querySelectorAll('[data-edit-shortcut=translation] .key').length===2 && [...document.querySelectorAll('#settingsBody h3')].filter(x=>x.textContent==='系统权限').length===1") as? Bool ?? false
    try check(lastBindingRemovable, "shortcut-keycaps-and-last-binding-removable")
    _ = try await ui.web.evaluateJavaScript("document.querySelector('[data-add-shortcut=dictation]').click()")
    for _ in 0..<100 { if (try? await ui.web.evaluateJavaScript("document.querySelector('#shortcutValue')?.readOnly===false")) as? Bool == true { break }; try await Task.sleep(nanoseconds: 20_000_000) }
    _ = try await ui.web.evaluateJavaScript("document.querySelector('#shortcutValue').value='Cmd + Shift + D';document.querySelector('[data-confirm-shortcut]').click()")
    for _ in 0..<100 { if (try? await ui.web.evaluateJavaScript("!document.querySelector('#shortcutValue')")) as? Bool == true { break }; try await Task.sleep(nanoseconds: 20_000_000) }
    for _ in 0..<100 { if restored.state.preferences.shortcuts["dictation"]?.contains("Cmd + Shift + D") == true { break }; try await Task.sleep(nanoseconds: 20_000_000) }
    let savedShortcuts = try StateStore(directory: restored.directory)
    try check(savedShortcuts.state.preferences.shortcuts["dictation"] == ["Fn", "Cmd + Shift + D"], "shortcut-add-through-native-bridge-persists")
    for _ in 0..<100 { if (try? await ui.web.evaluateJavaScript("document.querySelectorAll('[data-edit-shortcut=dictation]').length===2")) as? Bool == true { break }; try await Task.sleep(nanoseconds: 20_000_000) }
    _ = try await ui.web.evaluateJavaScript("document.querySelector('[data-edit-shortcut=ask]').click()")
    for _ in 0..<100 { if (try? await ui.web.evaluateJavaScript("document.querySelector('#shortcutValue')?.readOnly===false")) as? Bool == true { break }; try await Task.sleep(nanoseconds: 20_000_000) }
    _ = try await ui.web.evaluateJavaScript("document.querySelector('#shortcutValue').value='Fn';document.querySelector('[data-confirm-shortcut]').click()")
    for _ in 0..<100 { if (try? await ui.web.evaluateJavaScript("!document.querySelector('#shortcutValue')")) as? Bool == true { break }; try await Task.sleep(nanoseconds: 20_000_000) }
    for _ in 0..<100 { if (try? await ui.web.evaluateJavaScript("!document.querySelector('#settingsError').hidden")) as? Bool == true { break }; try await Task.sleep(nanoseconds: 20_000_000) }
    let duplicateError = try await ui.web.evaluateJavaScript("document.querySelector('#settingsError').textContent.includes('重复')") as? Bool ?? false
    try check(duplicateError && restored.state.preferences.shortcuts["ask"] == ["Fn + Space"], "shortcut-conflict-feedback-does-not-overwrite-valid-settings")
    _ = try await ui.web.evaluateJavaScript("document.querySelector('[data-edit-shortcut=ask]').click();document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))")
    let firstEscape = try await ui.web.evaluateJavaScript("!document.querySelector('#settingsModal').hidden && !document.querySelector('#shortcutValue') && document.querySelector('.shell').inert") as? Bool ?? false
    _ = try await ui.web.evaluateJavaScript("document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))")
    let secondEscape = try await ui.web.evaluateJavaScript("document.querySelector('#settingsModal').hidden && !document.querySelector('.shell').inert") as? Bool ?? false
    try check(firstEscape && secondEscape, "escape-cancels-inline-edit-then-closes-without-save-dialog")
    _ = try await ui.web.evaluateJavaScript("document.querySelector('button[aria-label=设置]').click();document.querySelector('[data-settings-tab=关于]').click();document.querySelector('[data-info=privacy]').click()")
    let nestedBefore = try await ui.web.evaluateJavaScript("document.querySelector('#settingsModal').inert && !document.querySelector('#infoModal').inert && !document.querySelector('#infoModal').hidden") as? Bool ?? false
    _ = try await ui.web.evaluateJavaScript("document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true}))")
    let nestedAfter = try await ui.web.evaluateJavaScript("document.querySelector('#infoModal').hidden && !document.querySelector('#settingsModal').hidden && !document.querySelector('#settingsModal').inert && document.querySelector('.shell').inert && document.activeElement.dataset.info==='privacy'") as? Bool ?? false
    try check(nestedBefore && nestedAfter, "nested-info-dialog-restores-settings-focus-with-background-inert")
    let menu = ui.statusItem.menu!
    try check(ui.statusItem.button?.image?.isTemplate == true && ui.statusItem.button?.image?.size.height == 20, "brand-menu-icon-packaged-vector-template")
    let brandResource = Bundle.main.url(forResource: "ZiVoice", withExtension: "icns")
    try check(brandResource.flatMap { NSImage(contentsOf: $0) } != nil && Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String == "ZiVoice.icns", "brand-application-icon-bundle-reference-loads")
    let microphoneMenu = menu.items.first(where: { $0.title == "选择麦克风" })?.submenu
    try check(menu.items.contains(where: { $0.action == #selector(ApplicationController.addDictionaryTerm) }) && menu.items.contains(where: { $0.action == #selector(ApplicationController.copyLatestTranscription) }) && microphoneMenu?.items.count == Hardware.devices().filter({ $0.input }).count + 1 && menu.items.contains(where: { $0.title == "ZiVoice 0.1.0" }), "native-status-menu-real-actions-version-and-input-devices")
    let fixtureMic = AudioDevice(id: 424242, name: "Fixture microphone", input: true, output: false, builtIn: false, bluetooth: false, isDefaultInput: false, isDefaultOutput: false)
    let originalMic = restored.state.preferences.microphone
    restored.state.preferences.microphone = String(fixtureMic.id)
    ui.populateMicrophoneMenu(microphoneMenu!, devices: [fixtureMic])
    try check(microphoneMenu?.items.count == 2 && microphoneMenu?.items.last?.state == .on, "menu-displays-selected-input-from-current-device-list")
    ui.populateMicrophoneMenu(microphoneMenu!, devices: [])
    try check(microphoneMenu?.items.count == 2 && microphoneMenu?.items.last?.title.contains("不可用") == true && microphoneMenu?.items.last?.isEnabled == false && restored.state.preferences.microphone == String(fixtureMic.id), "disconnected-selected-input-shows-unavailable-without-changing-preference")
    restored.state.preferences.microphone = originalMic; ui.menuNeedsUpdate(microphoneMenu!)
    try check(microphoneMenu?.items.count == Hardware.devices().filter({ $0.input }).count + 1 && microphoneMenu?.delegate === ui && !microphoneMenu!.items.contains(where: { $0.title == fixtureMic.name }), "microphone-submenu-refreshes-on-open-with-real-device-list")
    let micRow = microphoneMenu!.items[0]
    menu.update(); microphoneMenu!.update()
    try check(menu.items.first(where: { $0.title == "选择麦克风" })?.isEnabled == true && micRow.isEnabled, "appkit-menu-validation-keeps-idle-input-submenu-accessible")
    ui.phase = "recording"
    microphoneMenu!.update()
    let busyDisabled = !micRow.isEnabled && !ui.validateMenuItem(micRow)
    do { try ui.saveMicrophoneSelection("auto"); throw NSError(domain:"assert",code:1) } catch is ZiError { try check(busyDisabled && restored.state.preferences.microphone == originalMic, "busy-microphone-selection-is-disabled-and-rejected") }
    ui.phase = "idle"
    do { try ui.saveMicrophoneSelection("not-a-current-input"); throw NSError(domain:"assert",code:1) } catch is ZiError { try check(ui.validateMenuItem(micRow) && restored.state.preferences.microphone == originalMic, "disappeared-input-is-rejected-at-selection-time") }
    let failingMicStore = try StateStore(directory: root.appendingPathComponent("microphone-save-failure"))
    failingMicStore.state.preferences.microphone = "previous-selection"
    let failingMicUI = try ApplicationController(store: failingMicStore)
    try FileManager.default.moveItem(at: failingMicStore.file, to: failingMicStore.directory.appendingPathComponent("state-before.json"))
    try FileManager.default.createDirectory(at: failingMicStore.file, withIntermediateDirectories: false)
    do { try failingMicUI.saveMicrophoneSelection("auto"); throw NSError(domain:"assert",code:1) } catch { try check(failingMicStore.state.preferences.microphone == "previous-selection", "failed-microphone-save-rolls-back-in-memory-selection") }
    // Configure real AUHAL, but never initialize/start hardware in self-tests.
    guard let testInput = Hardware.devices().first(where: { $0.input && $0.builtIn }) else { throw ZiError("纯输入契约检查需要本机内置麦克风。") }
    let outputBeforeCaptureConfiguration = Hardware.outputState()
    let inputOnly = try InputOnlyCapture(deviceID: testInput.id)
    try check(inputOnly.ioEnabled(input: true) && !inputOnly.ioEnabled(input: false) && inputOnly.boundDeviceID == testInput.id, "real-auhal-selected-input-enabled-output-disabled-before-start")
    let outputAfterCaptureConfiguration = Hardware.outputState()
    try check(outputBeforeCaptureConfiguration?.deviceID == outputAfterCaptureConfiguration?.deviceID && outputBeforeCaptureConfiguration?.volume == outputAfterCaptureConfiguration?.volume && inputOnly.format.sampleRate > 0, "auhal-configuration-preserves-default-output-and-volume")
    ui.buildFloating()
    try check(!ui.floating.canBecomeKey && !ui.floating.canBecomeMain && !ui.floating.styleMask.contains(.titled) && !ui.floating.isOpaque, "recording-hud-borderless-transparent-and-cannot-steal-focus")
    let hud = ui.recordingHUD!
    hud.update(phase: "recording", mode: "dictation"); hud.updateLevel(0.75); hud.layoutSubtreeIfNeeded()
    try check(!hud.finishButton.isHidden && !hud.cancelButton.isHidden && hud.levels.last == 0.75 && hud.finishButton.action == #selector(ApplicationController.stopPressed) && hud.cancelButton.action == #selector(ApplicationController.cancelPressed(_:)) && RecordingHUD.pillWidth(for: "recording") == 116, "recording-hud-real-level-and-functional-round-actions")
    hud.update(phase:"processing_asr",mode:"dictation");hud.updateLevel(1);hud.layoutSubtreeIfNeeded()
    try check(hud.finishButton.isHidden && hud.cancelButton.isHidden && !hud.label.isHidden && hud.levels.allSatisfy({$0 == 0}) && RecordingHUD.pillWidth(for:"processing_asr") == 92,"processing-hud-compact-without-fabricated-audio-levels")
    try check(RecordingHUD.pillWidth(for:"starting") == 54 && RecordingHUD.pillHeight(for:"starting") == 12 && hud.label.stringValue == "Thinking","reference-thinking-label-is-fixed-and-starting-remains-distinct")
    try check(hud.processingFraction == 0.25 && hud.processingFill.bounds.height == hud.processingBackground.bounds.height && hud.processingFill.position.x == 0 && hud.processingFill.superlayer === hud.processingBackground.layer && hud.processingBackground.layer?.masksToBounds == true,"progress-fills-whole-capsule-from-left-not-a-separate-bottom-track")
    try check(abs(hud.processingFill.bounds.width-hud.processingBackground.bounds.width*0.25)<0.01,"preparation-complete-is-first-visible-milestone")
    try await Task.sleep(nanoseconds:120_000_000)
    try check(hud.processingFraction == 0.25 && hud.phase == "processing_asr" && RecordingHUD.processingMilestone(for:hud.phase) == 0.25,"elapsed-time-alone-never-advances-verified-progress")
    hud.update(phase:"processing_text",mode:"dictation");hud.layoutSubtreeIfNeeded()
    let transition=hud.processingFill.animation(forKey:"milestone-fill") as? CABasicAnimation
    try check(hud.processingFraction == 0.5 && hud.label.stringValue == "Thinking","recognition-complete-advances-fill-without-changing-label")
    try check(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? transition == nil : (transition?.keyPath == "bounds.size.width" && transition?.autoreverses == false && transition?.repeatCount == 0 && transition?.duration == 1.6),"progress-only-interpolates-real-milestone-once-without-reversing-or-looping")
    let transitionBegin=transition?.beginTime
    let sheen=hud.processingSheen.animation(forKey:"processing-sheen") as? CABasicAnimation
    let sheenBegin=sheen?.beginTime
    try check(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? sheen == nil : (sheen?.keyPath == "transform.translation.x" && sheen?.repeatCount == .infinity && sheen?.autoreverses == false),"busy-sheen-runs-forward-inside-fill-without-claiming-more-completion")
    try check(hud.processingFill.masksToBounds && hud.processingSheen.superlayer === hud.processingFill && hud.processingSheen.bounds.height == hud.processingFill.bounds.height,"busy-sheen-is-clipped-to-verified-filled-region")
    hud.update(phase:"processing_text",mode:"dictation")
    try check(hud.processingFill.animation(forKey:"milestone-fill")?.beginTime == transitionBegin,"duplicate-stage-does-not-restart-fill-transition")
    try check(hud.processingSheen.animation(forKey:"processing-sheen")?.beginTime == sheenBegin,"duplicate-stage-does-not-restart-busy-sheen")
    hud.update(phase:"processing_asr",mode:"dictation")
    try check(hud.processingFraction == 0.5 && hud.processingFill.animation(forKey:"milestone-fill")?.beginTime == transitionBegin,"late-stage-notification-does-not-regress-or-restart-progress")
    hud.update(phase:"delivering",mode:"dictation");hud.layoutSubtreeIfNeeded()
    try check(hud.processingFraction == 0.75 && abs(hud.processingFill.bounds.width-hud.processingBackground.bounds.width*0.75)<0.01 && hud.label.stringValue == "Thinking","text-complete-fills-three-quarters-before-delivery-without-claiming-success")
    try check(hud.processingSheen.animation(forKey:"processing-sheen")?.beginTime == sheenBegin,"real-stage-change-preserves-continuous-busy-sheen")
    try check(abs(hud.label.frame.midX-hud.bounds.midX)<1 && hud.label.font?.pointSize == 14,"thinking-stays-centered-over-full-height-gray-fill")
    if let folder=ProcessInfo.processInfo.environment["ZIVOICE_UI_SNAPSHOT_DIR"],let bitmap=hud.bitmapImageRepForCachingDisplay(in:hud.bounds) {
        hud.cacheDisplay(in:hud.bounds,to:bitmap)
        if let png=bitmap.representation(using:.png,properties:[:]) {try png.write(to:URL(fileURLWithPath:folder).appendingPathComponent("thinking-native.png"))}
    }
    for (index,stage) in ["processing_asr","processing_text","delivering"].enumerated() {
        hud.update(phase:"idle",mode:"dictation");hud.update(phase:stage,mode:"dictation");hud.layoutSubtreeIfNeeded()
        try check(hud.processingFraction == CGFloat(index+1)/4 && (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || (hud.processingFill.animation(forKey:"milestone-fill") as? CABasicAnimation)?.fromValue as? Double == 0),"direct-entry-reflects-known-milestone-without-phantom-stages-"+stage)
        if let folder=ProcessInfo.processInfo.environment["ZIVOICE_UI_SNAPSHOT_DIR"],let bitmap=hud.bitmapImageRepForCachingDisplay(in:hud.bounds) {
            hud.cacheDisplay(in:hud.bounds,to:bitmap)
            if let png=bitmap.representation(using:.png,properties:[:]) {try png.write(to:URL(fileURLWithPath:folder).appendingPathComponent("stage-"+stage+".png"))}
        }
    }
    for mode in ["translation","ask","command"] {
        hud.update(phase:"idle",mode:mode);hud.update(phase:"processing_text",mode:mode)
        try check(hud.label.stringValue == "Thinking" && hud.processingFraction == 0.5,"all-text-modes-use-stable-reference-label-"+mode)
    }
    hud.update(phase:"idle",mode:"dictation")
    try check(hud.processingFraction == 0 && hud.label.isHidden && hud.processingBackground.isHidden && hud.processingFill.animationKeys()?.isEmpty != false && hud.processingSheen.animationKeys()?.isEmpty != false,"completion-hides-and-clears-progress-immediately-without-waiting-to-fill")
    hud.update(phase:"processing_asr",mode:"dictation")
    try check(hud.processingFraction == 0.25 && (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || (hud.processingFill.animation(forKey:"milestone-fill") as? CABasicAnimation)?.fromValue as? Double == 0),"new-task-starts-at-zero-visible-fill-toward-new-milestone")
    hud.showNotice("结果已保存")
    try check(hud.processingFraction == 0 && hud.processingBackground.isHidden && hud.processingFill.animationKeys()?.isEmpty != false,"notice-clears-progress-instead-of-faking-completion")
    hud.update(phase: "recording", mode: "dictation")
    try check(hud.processingBackground.isHidden,"thinking-background-never-overlays-recording-waveform")
    hud.updateLevel(1, now: 100)
    hud.advanceWaveform(deltaTime: 1.0 / 60, now: 100)
    let rising = hud.displayLevels[hud.displayLevels.count / 2]
    try check(rising > 0 && rising < 1 && (NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || hud.displayLevels[0] == 0), "hud-waveform-interpolates-real-energy-with-delayed-outer-bars")
    for _ in 0..<90 { hud.advanceWaveform(deltaTime: 1.0 / 60, now: 102) }
    try check(hud.displayLevels.allSatisfy { $0 < 0.001 }, "hud-waveform-decays-to-silence-without-fabricated-motion")
    do {
    let quietLevel = WaveformMeter.displayLevel(rms: pow(10, -45.0 / 20))
    try check(2.5 + quietLevel * 20 > 8, "waveform-quiet-minus45db-speech-visible-above-eight-points")
    try check(WaveformMeter.displayLevel(rms: pow(10, -55.0 / 20)) < 0.1 && WaveformMeter.displayLevel(rms: pow(10, -60.0 / 20)) == 0, "waveform-low-noise-stays-near-dots-without-auto-normalization")
    try check([0, -1, Double.nan, Double.infinity].allSatisfy { WaveformMeter.displayLevel(rms: $0) == 0 }, "waveform-invalid-energy-never-fills-bars")
    try check(WaveformMeter.displayLevel(rms: 1) == 1 && WaveformMeter.displayLevel(rms: 0.01) < WaveformMeter.displayLevel(rms: 0.05), "waveform-monotonic-and-clamped")
    try check(WaveformMeter.displayLevel(rms:0.1) < WaveformMeter.displayLevel(rms:0.3) && WaveformMeter.displayLevel(rms:0.3) < 1, "louder-syllables-keep-headroom")
    var meter = WaveformMeter()
    let silence = [Float](repeating: 0, count: 480)
    let quiet = [Float](repeating: Float(pow(10, -45.0 / 20)), count: 480)
    func feed(_ values: [Float], _ time: Double) -> Double? { values.withUnsafeBufferPointer { meter.consume($0.baseAddress!, count: $0.count, now: time) } }
    try check(feed(silence, 0) == 0 && feed(quiet, 0.010) == nil && (feed(silence, 0.020) ?? 0) > 0.3, "waveform-ten-ms-syllable-between-refreshes-is-retained")
    try check(feed(silence, 0.040) == 0, "waveform-aggregator-clears-peak-after-delivery")
    var samples = quiet
    let originalSamples = samples
    _ = samples.withUnsafeMutableBufferPointer { meter.consume(UnsafePointer($0.baseAddress!), count:$0.count, now:0.060) }
    try check(samples == originalSamples, "waveform-analysis-never-mutates-recorded-pcm")
    var newMeter = WaveformMeter()
    try check(silence.withUnsafeBufferPointer { newMeter.consume($0.baseAddress!, count:$0.count, now:0.001) } == 0, "waveform-new-recording-does-not-inherit-meter-or-throttle")
    hud.update(phase:"idle",mode:"dictation");hud.update(phase:"recording",mode:"dictation")
    hud.updateLevel(quietLevel,now:200)
    hud.updateLevel(0,now:200.02)
    for i in 1...3 { hud.advanceWaveform(deltaTime:1.0/60,now:200+Double(i)/60) }
    try check(2.5+hud.displayLevels[hud.displayLevels.count / 2]*20 > 7, "waveform-brief-quiet-syllable-remains-visible-through-three-frames")
    let quickRise=hud.displayLevels[hud.displayLevels.count / 2]
    hud.updateLevel(0,now:200.08);hud.advanceWaveform(deltaTime:1.0/60,now:200.08)
    try check(hud.displayLevels[hud.displayLevels.count / 2] > quickRise*0.7 && hud.displayLevels[hud.displayLevels.count / 2] <= quietLevel, "waveform-release-preserves-motion-without-instant-collapse")
    for _ in 0..<6 { hud.advanceWaveform(deltaTime:1.0/60,now:200.10) }
    try check(hud.displayLevels[hud.displayLevels.count / 2] < quickRise*0.7, "waveform-release-settles-promptly-after-inertial-turn")
    var motion=WaveformMotion();motion.advance(target:1,deltaTime:1.0/60)
    try check(motion.value > 0.25 && motion.value < 0.33, "waveform-first-frame-softened-without-delaying-audible-response")
    let beforeVelocity=motion.velocity
    motion.advance(target:0,deltaTime:0.000001)
    try check(abs(motion.velocity-beforeVelocity) < 0.01, "waveform-target-reversal-does-not-snap-velocity")
    for fps in [30,60,120] {
        var rising=WaveformMotion()
        for _ in 0..<(fps/10) { rising.advance(target:quietLevel,deltaTime:1/Double(fps)) }
        try check(abs(rising.value-quietLevel*(1-(1+6.5)*exp(-6.5))) < 0.00001,"waveform-constant-target-independent-of-frame-rate-\(fps)")
    }
    var bounded=WaveformMotion()
    var allReversalsBounded=true
    for i in 0..<1000 {
        bounded.advance(target:i%2 == 0 ? 1 : 0,deltaTime:1.0/60)
        allReversalsBounded = allReversalsBounded && bounded.value.isFinite && (0...1).contains(bounded.value)
    }
    try check(allReversalsBounded,"waveform-thousand-reversals-remain-bounded")
    let unchanged=bounded.value
    bounded.advance(target:1,deltaTime:.nan);bounded.advance(target:1,deltaTime:-1)
    try check(bounded.value == unchanged,"waveform-invalid-frame-time-cannot-corrupt-motion")
    for i in 1...60 { hud.advanceWaveform(deltaTime:1.0/60,now:201+Double(i)/60) }
    try check(hud.displayLevels.allSatisfy { $0 < 0.001 }, "waveform-stalled-level-feed-decays-to-silence")
    hud.update(phase:"idle",mode:"dictation");hud.update(phase:"recording",mode:"dictation")
    try check(hud.displayLevels.allSatisfy { $0 == 0 } && hud.levels.allSatisfy { $0 == 0 }, "waveform-restart-clears-held-peak-and-history")
    let relay=WaveformLevelRelay();var deliveries=[Double]()
    for value in [0.0,quietLevel,0.0,0.0] { relay.submit(value) { deliveries.append($0) } }
    try await Task.sleep(nanoseconds:20_000_000)
    try check(deliveries.count == 1 && deliveries.first == quietLevel, "waveform-ui-backlog-coalesces-without-losing-short-peak")
    }
    if #available(macOS 27.0, *) {
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: false)!
        let reused = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128)!
        reused.frameLength = 128; reused.floatChannelData![0][0] = 0.75
        let owned = AnalyzerAudioFeed.ownedCopy(reused)!
        reused.floatChannelData![0][0] = -0.5
        try check(owned.floatChannelData![0][0] == 0.75 && owned.frameLength == 128, "analyzer-input-owns-samples-before-hal-buffer-is-reused")
        do { _ = try AnalyzerAudioFeed(format: format); throw NSError(domain: "assert", code: 1) }
        catch let error as ZiError { try check(error.message.contains("格式"), "analyzer-rejects-unsupported-output-pcm-before-framework-trap") }
        let analyzerFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!
        let feed = try AnalyzerAudioFeed(format: analyzerFormat, capacity: 1)
        feed.cancel(); feed.append(reused); feed.end()
        do { for try await _ in feed.stream {} ; throw ZiError("取消输入流未报错") }
        catch is CancellationError { passed.append("analyzer-cancelled-input-does-not-accept-late-audio") }
        let endedFeed = try AnalyzerAudioFeed(format: analyzerFormat)
        endedFeed.append(reused); endedFeed.end(); endedFeed.end(); endedFeed.append(reused)
        var endedFrames = 0
        for try await input in endedFeed.stream { endedFrames += Int(input.buffer.frameLength) }
        try check(abs(Double(endedFrames) - 128.0 / 3) <= 1, "analyzer-end-flushes-all-accepted-frames-once-and-rejects-late-input")
        let boundedFeed = try AnalyzerAudioFeed(format: analyzerFormat, capacity: 1)
        for _ in 0..<100 { boundedFeed.append(reused) }; boundedFeed.end()
        do { for try await _ in boundedFeed.stream {}; throw NSError(domain: "assert", code: 1) }
        catch let error as ZiError { try check(error.message.contains("跟不上") || error.message.contains("队列"), "analyzer-overflow-fails-explicitly-instead-of-dropping-audio") }
        let unstarted = AppleAnalyzerSession(analyzer: SpeechAnalyzer(modules: []), feed: try AnalyzerAudioFeed(format: analyzerFormat), locale: "zh_CN")
        do { _ = try await unstarted.finish(timeoutNanoseconds: 2_000_000); throw NSError(domain: "assert", code: 1) }
        catch let error as ZiError { try check(error.message.contains("超时"), "analyzer-final-result-timeout-resumes-waiter") }
        unstarted.cancel()
        let cancelledAnalyzer = AppleAnalyzerSession(analyzer: SpeechAnalyzer(modules: []), feed: try AnalyzerAudioFeed(format: analyzerFormat), locale: "zh_CN")
        let waitingAnalyzer = Task { @MainActor in try await cancelledAnalyzer.finish() }
        await Task.yield(); waitingAnalyzer.cancel()
        do { _ = try await waitingAnalyzer.value; throw NSError(domain: "assert", code: 1) }
        catch is CancellationError { passed.append("analyzer-task-cancellation-resumes-final-wait-without-assets-or-network") }
    }
    let cancelRow = ui.statusItem.menu!.items.first(where: { $0.action == #selector(ApplicationController.cancelPressed(_:)) })!
    ui.phase = "idle"; menu.update(); let idleCancelDisabled = !cancelRow.isEnabled
    ui.phase = "processing_text"; menu.update()
    try check(idleCancelDisabled && cancelRow.isEnabled, "menu-keeps-processing-cancellable-without-duplicate-web-recording-bar")
    let noDuplicateHUD = try await ui.web.evaluateJavaScript("(()=>{state.nativeRecordingHUD=true;state.phase='recording';render();return document.querySelector('#recordBar').hidden})()") as? Bool ?? false
    try check(noDuplicateHUD, "native-recording-hud-replaces-duplicate-web-control")
    let live = AppleSpeechSession(recognizer: nil, locale: "zh-CN", terms: ["ZiVoice"])
    ui.phase = "processing_text"
    do { _ = try await ui.handle("credential", args: ["stage":"text","key":"fixture-must-not-be-written"]); throw NSError(domain:"assert",code:1) }
    catch let error as ZiError { try check(error.message.contains("任务结束"), "active-session-rejects-credential-mutation-before-touching-keychain") }
    ui.phase = "idle"
    try check(live.request.requiresOnDeviceRecognition && live.request.contextualStrings == ["ZiVoice"] && live.request.taskHint == .dictation && live.request.addsPunctuation, "apple-live-request-is-on-device-with-real-dictation-configuration")
    let finalTask = Task { @MainActor in try await live.finish() }
    for _ in 0..<100 where !live.hasEndedAudio { await Task.yield() }
    try check(live.hasEndedAudio, "apple-live-final-wait-starts-after-ending-audio")
    live.receive(text: "fixture partial", final: false, failed: false)
    live.receive(text: "最终契约文字", final: true, failed: false)
    live.receive(text: nil, final: false, failed: true)
    let finalLive = try await finalTask.value
    try check(finalLive.text == "最终契约文字" && finalLive.run.requestedModel.hasSuffix("/live"), "apple-live-delivers-final-only-and-ignores-late-error")
    let cancelledLive = AppleSpeechSession(recognizer: nil, locale: "zh-CN", terms: [])
    let cancelledTask = Task { @MainActor in try await cancelledLive.finish() }
    await Task.yield(); cancelledTask.cancel()
    do { _ = try await cancelledTask.value; throw ZiError("取消未生效") } catch is CancellationError { passed.append("apple-live-cancellation-resumes-pending-final-wait") }
    let stalledLive = AppleSpeechSession(recognizer: nil, locale: "zh-CN", terms: [])
    do { _ = try await stalledLive.finish(timeoutNanoseconds: 2_000_000); throw NSError(domain:"assert",code:1) } catch let error as ZiError { try check(error.message.contains("超时"), "apple-live-missing-final-has-explicit-timeout") }
    hud.update(phase: "idle", mode: "dictation")
    ui.window.orderOut(nil); var emptyRecord = VoiceRecord(); emptyRecord.status = "processing_asr"; ui.current = emptyRecord; ui.phase = "processing_asr"
    ui.failRun(NoSpeechDetected())
    let firstNotice = ui.hudNoticeID!
    try check(!ui.window.isVisible && ui.floating.isVisible && ui.phase == "idle" && hud.phase == "notice" && hud.label.stringValue == "未听到有效语音" && ui.current?.status == "failed" && ui.current?.delivery == "pending", "no-speech-shows-nonactivating-notice-without-opening-main-window-or-faking-delivery")
    ui.showNoSpeechNotice(); let secondNotice = ui.hudNoticeID!
    ui.finishHUDNotice(firstNotice)
    try check(ui.hudNoticeID == secondNotice && ui.floating.isVisible, "old-empty-speech-timer-cannot-dismiss-a-newer-notice")
    ui.phase = "recording"; hud.update(phase:"recording",mode:"dictation"); ui.finishHUDNotice(secondNotice)
    try check(hud.phase == "recording" && ui.floating.isVisible, "empty-speech-timer-cannot-dismiss-a-new-recording")
    ui.phase = "idle"; ui.finishHUDNotice(secondNotice)
    try check(!ui.floating.isVisible && ui.hudNoticeID == nil, "current-empty-speech-notice-dismisses-without-showing-main-window")
    ui.failRun(ZiError("fixture actionable model failure"))
    try check(!ui.window.isVisible && ui.failureRecovery?.window?.isVisible == true && ui.lastMessage.contains("model failure"), "actionable-model-error-shows-persistent-recovery-without-opening-home")
    ui.window.orderOut(nil)
    var external = VoiceRecord(); external.mode = "dictation"; external.startSource = "shortcut"; external.finalText = "公开结果"; external.status = "completed"
    try ui.store.upsert(external)
    ui.presentDelivery(TextDeliveryResult(status:"card",method:"none",reason:"clipboard_unavailable"),record:external)
    try check(!ui.window.isVisible && ui.compactResult?.window?.isVisible == true && ui.store.state.records.contains(where:{$0.id==external.id && $0.finalText=="公开结果"}),"external-paste-failure-preserves-result-without-opening-the-home-window")
    ui.current = external; ui.failRun(ZiError("fixture external failure"))
    try check(!ui.window.isVisible && ui.current?.error.contains("external failure") == true,"external-processing-error-keeps-target-app-and-recovery-history")
    ui.compactResult?.close()
    var unverified = VoiceRecord()
    unverified.mode = "dictation"; unverified.startSource = "shortcut"
    unverified.finalText = "公开的完整转写"; unverified.status = "completed"
    unverified.delivery = "unconfirmed"
    let quietDelivery = TextDeliveryResult(status:"unconfirmed",method:"native_paste",reason:"readback_not_confirmed")
    unverified.deliveryRun = quietDelivery
    try ui.store.upsert(unverified)
    try check(ApplicationController.dictationCopyTitle(quietDelivery, record:unverified) == "请先检查原输入框",
              "unconfirmed-paste-keeps-copy-action")
    let storedUnverified = ui.store.state.records.first { $0.id == unverified.id }
    try check(storedUnverified?.delivery == "unconfirmed" && storedUnverified?.finalText == unverified.finalText && ui.latestTranscription?.id == unverified.id,
              "quiet-paste-preserves-unconfirmed-state-and-complete-latest-copy")
    let copyLatest = NSMenuItem(title:"复制最近转写",action:#selector(ApplicationController.copyLatestTranscription),keyEquivalent:"")
    try check(ui.validateMenuItem(copyLatest), "latest-transcription-menu-enables-for-complete-saved-text")
    ui.phase = "recording"
    try check(!ui.validateMenuItem(copyLatest), "latest-transcription-copy-disabled-during-recording")
    ui.phase = "idle"
    var deletedLatest = unverified
    deletedLatest.id = UUID().uuidString; deletedLatest.createdAt = unverified.createdAt.addingTimeInterval(1); deletedLatest.deleted = true
    try ui.store.upsert(deletedLatest)
    try check(ui.latestTranscription?.id == unverified.id, "latest-copy-skips-deleted-records")
    for reason in ["focus_changed_after_attempt","direct_input_interrupted"] {
        let unsafe = TextDeliveryResult(status:"unconfirmed",method:"native_paste",reason:reason)
        try check(ApplicationController.dictationCopyTitle(unsafe,record:unverified) == "请先检查原输入框", "actual-interruption-offers-direct-copy-" + reason)
    }
    ui.presentDelivery(TextDeliveryResult(status:"unconfirmed",method:"native_paste",reason:"focus_changed_after_attempt"),record:unverified)
    try check(ui.compactResult?.window?.isVisible == true && ui.deliveryRecovery?.window?.isVisible != true, "focus-change-after-paste-shows-direct-copy")
    ui.compactResult?.close(); ui.hideRecordingHUD()
    external.mode = "ask"
    ui.presentDelivery(TextDeliveryResult(status:"card",method:"none",reason:"answer_card"),record:external)
    try check(!ui.window.isVisible && ui.resultCard?.window?.isVisible == true,"explicit-question-mode-presents-detached-card-without-opening-main-window")
    ui.resultCard?.close()
    _ = ui.applicationShouldHandleReopen(NSApp,hasVisibleWindows:false)
    try check(ui.window.isVisible,"explicit-dock-or-finder-reopen-restores-the-window-without-being-a-processing-callback")
    ui.window.orderOut(nil); ui.current = nil
    let retryPreferences = ui.store.state.preferences
    ui.store.state.preferences.localDictation = false
    ui.store.state.preferences.text = ServiceConfig(provider:"none")
    var retryFixture = VoiceRecord()
    retryFixture.status = "failed"
    retryFixture.startSource = "shortcut"
    retryFixture.rawText = "公开恢复样本。"
    retryFixture.asrRun = ModelRun(provider:"fixture",endpoint:"local",configuredModel:"fixture",requestedModel:"fixture",reportedModel:nil,status:"success",elapsedMs:nil)
    try ui.store.upsert(retryFixture)
    let retryArgs = ["id":retryFixture.id]
    let available = ui.snapshot()["retryableRecordIDs"] as? [String]
    try check(available?.contains(retryFixture.id)==true,"native-retry-availability-includes-saved-transcript")
    _ = try await ui.handle("retry",args:retryArgs)
    let retryGeneration = ui.generation
    _ = try await ui.handle("retry",args:retryArgs)
    await ui.activeTask?.value
    _ = try await ui.handle("retry",args:retryArgs)
    let retryResult = ui.store.state.records.first(where:{$0.id==retryFixture.id})
    try check(ui.generation==retryGeneration && retryResult?.status=="completed" && retryResult?.finalText==retryFixture.rawText && retryResult?.deliveryRun?.method=="none" && retryResult?.delivery=="card","retry-duplicates-refresh-one-recovered-result-without-automatic-paste")
    ui.store.state.preferences = retryPreferences
    passed += try await failureRecoveryChecks(owner:ui)
    passed += try await deliveryTargetChecks(owner:ui)
    passed += try await translationChecks(owner:ui)
    ui.current = nil
    let originalASR = restored.state.preferences.asr
    restored.state.preferences.asr = ServiceConfig(provider:"apple",model:"Apple Speech")
    _ = try await ui.handle("prepareASRComparison",args:[:]); try check(ui.asrDiagnosticArmed, "same-audio-comparison-is-explicitly-armed-without-starting-capture")
    _ = try await ui.handle("prepareASRComparison",args:[:]); try check(!ui.asrDiagnosticArmed, "same-audio-comparison-can-be-disarmed-without-capturing-or-saving-audio")
    restored.state.preferences.asr = ServiceConfig(provider:"whisper",endpoint:"/fixture/local-model.bin",model:"fixture")
    _ = try await ui.handle("prepareASRComparison",args:[:]); try check(ui.asrDiagnosticArmed,"same-audio-diagnostic-supports-current-whisper-without-switching-provider-or-starting-capture")
    _ = try await ui.handle("prepareASRComparison",args:[:]); try check(!ui.asrDiagnosticArmed,"whisper-same-audio-diagnostic-can-be-disarmed-without-starting-a-model")
    restored.state.preferences.asr = QwenASRModel.config
    _ = try await ui.handle("prepareASRComparison",args:[:]); try check(ui.asrDiagnosticArmed && ui.phase == "idle" && ui.current == nil,"qwen-same-audio-diagnostic-arms-without-capture-or-changing-production-provider")
    _ = try await ui.handle("prepareASRComparison",args:[:]); try check(!ui.asrDiagnosticArmed,"qwen-single-record-comparison-can-be-disarmed-without-loading-engines")
    ui.phase = "processing_asr"
    var activeDiagnosticRejected = false
    do { _ = try await ui.handle("prepareASRComparison",args:[:]) } catch is ZiError { activeDiagnosticRejected = true }
    try check(activeDiagnosticRejected && !ui.asrDiagnosticArmed,"active-asr-rejects-diagnostic-arming")
    ui.phase = "idle"; restored.state.preferences.asr = ServiceConfig(provider:"remote",endpoint:"https://example.invalid",model:"fixture")
    var remoteDiagnosticRejected = false
    do { _ = try await ui.handle("prepareASRComparison",args:[:]) } catch is ZiError { remoteDiagnosticRejected = true }
    try check(remoteDiagnosticRejected && !ui.asrDiagnosticArmed,"remote-asr-cannot-arm-local-record-comparison")
    restored.state.preferences.asr = QwenASRModel.config
    _ = try await ui.handle("prepareASRComparison",args:[:])
    ui.consumeASRDiagnostic(mode:"translate",provider:"qwen3",recordID:"not-dictation")
    try check(ui.asrDiagnosticArmed && ui.asrDiagnosticRecordID == nil,"non-dictation-does-not-consume-the-next-ordinary-record-diagnostic")
    ui.consumeASRDiagnostic(mode:"dictation",provider:"qwen3",recordID:"first-public-dictation")
    ui.consumeASRDiagnostic(mode:"dictation",provider:"qwen3",recordID:"second-public-dictation")
    try check(!ui.asrDiagnosticArmed && ui.asrDiagnosticRecordID == "first-public-dictation","qwen-diagnostic-is-attached-to-exactly-one-dictation-record")
    ui.asrDiagnosticRecordID = nil
    restored.state.preferences.asr = originalASR
    let zeroFormat = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
    let zeroBuffer = AVAudioPCMBuffer(pcmFormat:zeroFormat,frameCapacity:1600)!; zeroBuffer.frameLength = 1600; memset(zeroBuffer.floatChannelData![0],0,1600*MemoryLayout<Float>.size)
    let zeroURL = root.appendingPathComponent("zero-pcm.wav")
    do { let zeroFile = try AVAudioFile(forWriting:zeroURL,settings:zeroFormat.settings); try zeroFile.write(from:zeroBuffer) }
    let zeroStats = try ASRComparison.audioStatistics(zeroURL)
    try check(zeroStats["rms"] as? Double == 0 && zeroStats["peak"] as? Double == 0 && zeroStats["clippedSamples"] as? Int == 0, "same-audio-signal-statistics-use-real-samples-not-transcript-guesses")
    var cancellationFixture = VoiceRecord(); cancellationFixture.status = "recording"; ui.current = cancellationFixture; ui.phase = "recording"; ui.recorder.frames = 16000; ui.recorder.sampleRate = 16000
    ui.cancelPressed(hud.cancelButton)
    try check(ui.current?.cancelSource == "hud_cancel" && ui.current?.duration == 1 && ui.current?.asrRun == nil,"hud-cancel-source-and-captured-duration-are-recorded-without-faking-recognition")
    cancellationFixture.id = UUID().uuidString; cancellationFixture.status = "processing_text"; ui.current = cancellationFixture; ui.phase = "processing_text"; ui.cancelPressed(NSMenuItem())
    try check(ui.current?.cancelSource == "menu_cancel", "menu-cancellation-is-distinct-from-shortcut-or-hud-finish")
    let unconfirmedUI = try await ui.web.evaluateJavaScript("(()=>{state.records.unshift({id:'delivery-ui-fixture',mode:'dictation',createdAt:new Date().toISOString(),duration:1,status:'completed',delivery:'unconfirmed',rawText:'fixture',finalText:'fixture'});renderResult('delivery-ui-fixture');const pending=document.querySelector('#resultBody').textContent.includes('未能核验')&&!document.querySelector('#resultBody').textContent.includes('已输入目标应用');state.records[0].delivery='inserted';renderResult('delivery-ui-fixture');return pending&&document.querySelector('#resultBody').textContent.includes('旧版的输入标记')})()") as? Bool ?? false
    try check(unconfirmedUI,"delivery-ui-distinguishes-unconfirmed-attempts-and-legacy-unverified-marks")
    passed += try await recordingEscapeChecks(owner:ui)
    passed += try await settingsPageChecks(ui.web)
    passed += try await localStyleChecks(owner:ui)
    ui.floating.close(); ui.web.stopLoading(); ui.window.close(); if let item = ui.statusItem { NSStatusBar.system.removeStatusItem(item) }
    let setupRoot = root.appendingPathComponent("bootstrap-profile")
    let setupStore = try StateStore(directory:setupRoot)
    setupStore.state.needsAutomaticLocalSetup = true
    setupStore.state.preferences.shortcuts["dictation"] = ["Cmd + Shift + D"]
    try setupStore.finishAutomaticLocalSetup()
    let reloadedSetup = try StateStore(directory:setupRoot)
    try check(reloadedSetup.state.needsAutomaticLocalSetup == false && reloadedSetup.state.preferences.asr.provider == "qwen3" && reloadedSetup.state.preferences.localDictation == true, "bootstrap-fresh-profile-persists-full-local-model-defaults")
    try check(reloadedSetup.state.preferences.shortcuts["dictation"] == ["Cmd + Shift + D"], "bootstrap-preserves-shortcuts")
    reloadedSetup.state.preferences.asr.provider = "apple"; reloadedSetup.state.preferences.localDictation = false
    reloadedSetup.state.needsAutomaticLocalSetup = nil
    try reloadedSetup.save()
    let beforeLegacy = try Data(contentsOf:reloadedSetup.file)
    try reloadedSetup.finishAutomaticLocalSetup()
    let afterLegacy = try Data(contentsOf:reloadedSetup.file)
    try check(afterLegacy == beforeLegacy && reloadedSetup.state.preferences.asr.provider == "apple", "bootstrap-legacy-profile-is-not-rewritten")
    let failureStore = try StateStore(directory:root.appendingPathComponent("bootstrap-save-failure"))
    failureStore.state.needsAutomaticLocalSetup = true
    try FileManager.default.createDirectory(at:failureStore.file,withIntermediateDirectories:false)
    do { try failureStore.finishAutomaticLocalSetup(); throw NSError(domain:"assert",code:1) } catch is ZiError { throw ZiError("Expected a filesystem failure") } catch { }
    try check(failureStore.state.needsAutomaticLocalSetup == true && failureStore.state.preferences.asr.provider == "none", "bootstrap-save-failure-restores-in-memory-preferences")
    let invalidRuntime = root.appendingPathComponent("bootstrap-invalid-runtime")
    try FileManager.default.createDirectory(at:invalidRuntime,withIntermediateDirectories:false)
    try Data("{\"schema\":1,\"files\":{},\"links\":{}}".utf8).write(to:invalidRuntime.appendingPathComponent("self-use-runtime.json"))
    do { try FirstRunSetup.validateRuntime(invalidRuntime); throw NSError(domain:"assert",code:1) } catch is ZiError { passed.append("bootstrap-incomplete-bundled-runtime-rejected-before-python-execution") }
    passed += try await backgroundSetupCheck(root:root.appendingPathComponent("background-no-download"))
    let report: [String: Any] = ["passed": passed, "count": passed.count, "scope": "Real persistence/audio conversion and fixture API transport only. No speech quality, microphone, target-app injection or music playback claim.", "network": "URLProtocol in-process fixtures; no remote request", "devicesObserved": Hardware.devices().count]
    let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]); print(String(data:data,encoding:.utf8)!)
}
