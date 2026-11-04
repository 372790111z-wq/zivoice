import Foundation

// Six public fixture calls at most, same saved Coding service/model. No user
// utterance, selected editor content or credential is printed or changed.
@MainActor func runCloudLatencyDiagnostics() async throws {
    struct PreferencesOnly: Decodable { let text: ServiceConfig }
    struct Configuration: Decodable { let preferences: PreferencesOnly }
    let path = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("ZiVoice/state.json")
    let saved = try JSONDecoder().decode(Configuration.self,from:Data(contentsOf:path)).preferences.text
    guard saved.provider == "remote", saved.allowRemote,
          saved.endpoint.trimmingCharacters(in:CharacterSet(charactersIn:"/")) == "https://open.bigmodel.cn/api/coding/paas/v4",
          saved.model == "glm-5.3-flash" else { throw ZiError("未匹配本次公开诊断的原服务/模型，未发请求。") }
    fputs("Public latency diagnostic: waiting for application Keychain access.\n",stderr)
    let credentials = SessionCredentials(reader:Credentials.read)
    guard let key = await credentials.read("text"), !key.isEmpty else { throw ZiError("请在系统窗口允许应用使用自己的已保存密钥。") }
    let service = ModelServices()
    let fixtures = [
        ("translation", "请不要转账，金额是123.45元，明天下午四点再确认。", ""),
        ("ask", "十七加二十五等于多少？只回答一个数字。", ""),
        ("command", "把选中内容分成三条编号清单，保留原有的字词、金额、时间和否定。", "会议时间：明天下午四点。预算：1008.06元。请不要转账。")
    ]
    var rows: [[String:Any]] = []
    for round in 1...2 {
        for fixture in fixtures {
            fputs("Public latency diagnostic: round \(round), \(fixture.0).\n",stderr)
            let output = try await service.process(text:fixture.1,selected:fixture.2,mode:fixture.0,language:"English",config:saved,key:key,terms:[])
            rows.append(["round":round,"mode":fixture.0,"input":fixture.1,"selected":fixture.2,"output":output.text,"run":jsonObject(output.run)])
        }
    }
    let report: [String:Any] = ["scope":"Six public fixture requests, unchanged saved Coding model/key/root; timings only, no microphone/editor/private history", "results":rows]
    print(String(decoding:try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self))
}

// Explicit CLI acceptance tool. Never exports a key or reads user utterances.
// Only these public fixtures and the already-approved Coding destination are used.
@MainActor func runTextBenchmark() async throws {
    struct TextPreferences: Decodable { let text: ServiceConfig }
    struct SavedConfiguration: Decodable { let preferences: TextPreferences }
    let stateFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ZiVoice/state.json")
    let saved = try JSONDecoder().decode(SavedConfiguration.self, from: Data(contentsOf: stateFile)).preferences.text
    guard saved.provider == "remote", saved.allowRemote,
          saved.endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "https://open.bigmodel.cn/api/coding/paas/v4" else {
        throw ZiError("固定短句对照仅用于当前已授权的智谱Coding根地址；未发起请求。")
    }
    fputs("Benchmark: waiting for application Keychain access.\n", stderr)
    guard let key = Credentials.read("text"), !key.isEmpty else { throw ZiError("请在ZiVoice中确认已保存的文本密钥；未发起请求。") }
    let samples = ["今天上午10点开会请带上会议资料", "嗯，今天不要转账，金额是123.45元。", "上午吃点开会"]
    var results: [[String: Any]] = []
    let services = ModelServices()
    for model in ["glm-5.3-flash", "glm-4.7"] {
        var config = saved; config.model = model
        for (index, text) in samples.enumerated() {
            fputs("Benchmark: \(model), public fixture \(index + 1).\n", stderr)
            do {
                let result = try await services.process(text: text, selected: "", mode: "dictation", language: "简体中文", config: config, key: key, terms: [])
                results.append(["requestedModel": model, "reportedModel": result.run.reportedModel ?? "未回报", "fixture": index + 1, "input": text, "output": result.text, "elapsedMs": result.run.elapsedMs ?? -1, "guardFallback": result.note != nil, "status": "success"])
            } catch {
                results.append(["requestedModel": model, "fixture": index + 1, "status": "failed", "error": (error as? ZiError)?.message ?? "测试未获得有效响应"])
                break // No retries, no probes to additional providers.
            }
        }
    }
    let report: [String: Any] = ["scope": "Fixed public text only; normal application Keychain use, same saved Coding root; no saved config changes, audio or private utterances", "results": results]
    let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    print(String(data: data, encoding: .utf8)!)
}

@MainActor func runStandardFreeTextBenchmark() async throws {
    struct TextPreferences: Decodable { let text: ServiceConfig }
    struct SavedConfiguration: Decodable { let preferences: TextPreferences }
    let path = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ZiVoice/state.json")
    let saved = try JSONDecoder().decode(SavedConfiguration.self, from: Data(contentsOf: path)).preferences.text
    guard saved.provider == "remote", saved.allowRemote, URL(string: saved.endpoint)?.host == "open.bigmodel.cn" else { throw ZiError("未匹配原已授权智谱服务，不发起请求。") }
    let credentials = SessionCredentials(reader: Credentials.read)
    guard let key = await credentials.read("text"), !key.isEmpty else { throw ZiError("应用无法使用自己的已保存密钥。") }
    var config = saved; config.endpoint = "https://open.bigmodel.cn/api/paas/v4"; config.model = "glm-4-flash-250414"
    let services = ModelServices()
    let fixtures = ["今天下午3:30开会请带上会议资料", "请不要转账金额是¥123.45", "退款是¥804.06不是¥840.60"]
    var rows: [[String: Any]] = []
    for (index, text) in fixtures.enumerated() {
        do {
            let output = try await services.process(text: text, selected: "", mode: "dictation", language: "简体中文", config: config, key: key, terms: [], streamOverride: false)
            rows.append(["fixture": index + 1, "input": text, "output": output.text, "guardFallback": output.note != nil, "run": jsonObject(output.run)])
        } catch {
            rows.append(["fixture": index + 1, "status":"failed", "error":(error as? ZiError)?.message ?? "未获得有效结果"])
            break // At most three calls, no paid model fallback or retries.
        }
    }
    print(String(decoding: try JSONSerialization.data(withJSONObject: ["scope":"three fixed public text calls at most; same Zhipu account, officially free glm-4-flash-250414 only; saved config unchanged", "results": rows], options: [.prettyPrinted,.sortedKeys]), as: UTF8.self))
}

@MainActor func runRefinementTransportBenchmark() async throws {
    struct TextPreferences: Decodable { let text: ServiceConfig }
    struct SavedConfiguration: Decodable { let preferences: TextPreferences }
    let path = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ZiVoice/state.json")
    let saved = try JSONDecoder().decode(SavedConfiguration.self, from: Data(contentsOf: path)).preferences.text
    guard saved.provider == "remote", saved.allowRemote, saved.endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == "https://open.bigmodel.cn/api/coding/paas/v4" else { throw ZiError("未匹配原已授权Coding端点，不发起对照。") }
    let credentials = SessionCredentials(reader: Credentials.read)
    guard let key = await credentials.read("text"), !key.isEmpty else { throw ZiError("请在系统窗口确认应用自己的钥匙串访问。") }
    let services = ModelServices()
    let fixtures = ["今天下午3:30开会请带上会议资料", "请不要转账金额是¥123.45", "退款是¥804.06不是¥840.60"]
    var results: [[String: Any]] = []
    for (index, text) in fixtures.enumerated() {
        for streaming in index % 2 == 0 ? [false, true] : [true, false] {
            let output = try await services.process(text: text, selected: "", mode: "dictation", language: "简体中文", config: saved, key: key, terms: [], streamOverride: streaming)
            results.append(["fixture": index + 1, "streamRequested": streaming, "input": text, "output": output.text, "run": jsonObject(output.run), "guardFallback": output.note != nil])
        }
    }
    print(String(decoding: try JSONSerialization.data(withJSONObject: ["scope": "six fixed public text calls; same saved model/key/Coding root; no saved settings changed", "results": results], options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
}
