import Foundation
import CryptoKit

// Explicit CLI diagnostic: public synthesized fixtures only. No StateStore,
// Keychain, microphone, target editor or cloud service is accessed.
@MainActor func runWhisperTurboBenchmark() async throws {
    let qwen = CommandLine.arguments.contains("--qwen-asr")
    let directory = CommandLine.arguments.contains("--time-fixtures") ? "time-asr-20261029" : qwen ? "qwen3-asr-20261029" : CommandLine.arguments.contains("--numeric-fixtures") ? "local-numeric-20261029" : CommandLine.arguments.contains("--vad-fixtures") ? "vad-turbo-20261029" : "turbo-evaluation-20261029"
    let root = URL(fileURLWithPath:"\(FileManager.default.currentDirectoryPath)/build/" + directory)
    let manifest = try JSONSerialization.jsonObject(with:Data(contentsOf:root.appendingPathComponent("fixtures.json"))) as! [String:Any]
    let fixtures = manifest["fixtures"] as! [[String:Any]]
    let model = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("ZiVoice/Models/ggml-large-v3-turbo.bin")
    let config = qwen ? QwenASRModel.config : ServiceConfig(provider:"whisper",endpoint:model.path,model:"Whisper large-v3-turbo (multilingual)")
    let services = ModelServices(), runtime = LocalTextRuntime()
    defer { runtime.stop(); services.cancel(); withExtendedLifetime(services) {} }
    let started = Date(), connection = try await runtime.ready()
    let modelStartupMs = Int(Date().timeIntervalSince(started)*1000)
    var rows:[[String:Any]] = []
    for repetition in 1...2 {
        for fixture in fixtures {
            let audio = URL(fileURLWithPath:fixture["wav"] as! String), name = fixture["name"] as! String
            let expectsNoSpeech = fixture["noSpeech"] as? Bool ?? (name == "silence")
            let digest = SHA256.hash(data:try Data(contentsOf:audio)).map { String(format:"%02x",$0) }.joined()
            guard digest == fixture["sha256"] as? String else { throw ZiError("公开样本内容已变化。") }
            let begin = Date()
            do {
                let asr = try await (qwen ? services.transcribeQwenASR(url:audio,config:config,locale:"zh-CN") : services.transcribeWhisper(url:audio,config:config,locale:"zh-CN"))
                guard !expectsNoSpeech else { throw ZiError("非语音样本生成了文字：" + name) }
                let text = try await runtime.services.process(text:asr.text,selected:"",mode:"dictation",language:"简体中文",config:connection.config,key:connection.key,terms:[])
                guard ModelServices.preservesDictationContent(source:asr.text,result:text.text) else { throw ZiError("整理改变了识别字词。") }
                let row:[String:Any] = ["fixture":name,"repetition":repetition,"reference":fixture["text"]!,"sourceText":asr.sourceText ?? asr.text,"normalized":asr.text,"output":text.text,"asrRun":jsonObject(asr.run),"textRun":jsonObject(text.run),"guardFallback":text.note != nil,"pipelineMs":Int(Date().timeIntervalSince(begin)*1000)]
                rows.append(row)
                fputs("ASR public \(name)/\(repetition): ASR\(asr.run.elapsedMs ?? -1)ms, text\(text.run.elapsedMs ?? -1)ms\n",stderr)
            } catch is NoSpeechDetected {
                guard expectsNoSpeech else { throw ZiError("语音样本被误判为静音：" + name) }
                rows.append(["fixture":name,"repetition":repetition,"noSpeech":true,"pipelineMs":Int(Date().timeIntervalSince(begin)*1000)])
            }
        }
    }
    let audio = URL(fileURLWithPath:fixtures[0]["wav"] as! String)
    let cancelled = Task { try await (qwen ? services.transcribeQwenASR(url:audio,config:config,locale:"zh-CN") : services.transcribeWhisper(url:audio,config:config,locale:"zh-CN")) }
    try await Task.sleep(nanoseconds:50_000_000); cancelled.cancel()
    do { _ = try await cancelled.value; throw ZiError("本机识别取消未生效。") }
    catch is CancellationError {}
    let report:[String:Any] = ["scope":"Public synthetic fixtures through actual production ASR and complete local Qwen adapters; no microphone/insertion/music acceptance", "engine":qwen ? "Qwen3-ASR-0.6B-8bit + Silero" : "Whisper + Silero","fixtureCount":fixtures.count,"localModelStartupMs":modelStartupMs,"cancellationPassed":true,"results":rows]
    print(String(decoding:try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self))
}
