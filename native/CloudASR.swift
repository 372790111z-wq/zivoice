import Foundation
import AVFoundation
import CryptoKit

enum CloudASR {
    static func isQwen31(_ config: ServiceConfig) -> Bool { config.provider == "remote" && config.model == "qwen-audio-3.1-asr-flash" }
    static func validateAudio(_ url: URL, maxSeconds: Double, maxBytes: Int) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath:url.path)
        guard let size = attrs[.size] as? NSNumber, size.intValue <= maxBytes else { throw ZiError("音频超出所选云端模型的文件限制，未上传。") }
        let file = try AVAudioFile(forReading:url)
        guard file.processingFormat.sampleRate > 0, Double(file.length)/file.processingFormat.sampleRate <= maxSeconds else { throw ZiError("音频超出所选云端模型的时长限制，未上传。") }
    }
}

extension ModelServices {
    func transcribeQwen31(url: URL, config: ServiceConfig, key: String?) async throws -> RecognitionOutput {
        let endpoint = try validatedServiceURL(config,suffix:"services/aigc/multimodal-generation/generation")
        guard key?.isEmpty == false else { throw ZiError("请在应用内填写百炼 API Key；智谱 Coding Plan 凭据不能用于百炼。") }
        try CloudASR.validateAudio(url,maxSeconds:300,maxBytes:18*1024*1024)
        let start = Date(), audio = try Data(contentsOf:url)
        var request = URLRequest(url:endpoint); request.httpMethod = "POST"
        request.setValue("application/json",forHTTPHeaderField:"Content-Type")
        request.setValue("Bearer " + key!,forHTTPHeaderField:"Authorization")
        request.setValue("disable",forHTTPHeaderField:"X-DashScope-SSE")
        let body:[String:Any] = ["model":config.model,"input":["messages":[["role":"user","content":[["type":"input_audio","input_audio":["data":"data:audio/wav;base64," + audio.base64EncodedString()]]]]]],"parameters":["format":"wav","sample_rate":"16000"]]
        request.httpBody = try JSONSerialization.data(withJSONObject:body)
        let object = try await send(request)
        guard let output = object["output"] as? [String:Any],
              let text = output["text"] as? String ?? (((output["output"] as? [String:Any])?["sentence"] as? [String:Any])?["text"] as? String) else { throw ZiError("百炼识别没有返回有效的转写字段。") }
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw NoSpeechDetected() }
        return RecognitionOutput(text:text,run:ModelRun(provider:config.provider,endpoint:endpoint.absoluteString,configuredModel:config.model,requestedModel:config.model,reportedModel:object["model"] as? String,status:"success",elapsedMs:Int(Date().timeIntervalSince(start)*1000)))
    }
}

// One fixed public synthesized greeting. Requires an explicit operator consent
// flag. No user recordings/history are read and the credential is never printed.
@MainActor func runPublicCloudASRProbe() async throws {
    guard ProcessInfo.processInfo.environment["ZIVOICE_PUBLIC_CLOUD_ASR_APPROVED"] == "1" else { throw ZiError("未取得本次公开音频云端测试授权，未读取密钥或发请求。") }
    let root = URL(fileURLWithPath:"\(FileManager.default.currentDirectoryPath)/build/turbo-evaluation-20261029")
    let manifest = try JSONSerialization.jsonObject(with:Data(contentsOf:root.appendingPathComponent("fixtures.json"))) as! [String:Any]
    let fixture = (manifest["fixtures"] as! [[String:Any]]).first { $0["name"] as? String == "greeting" }!
    let audio = URL(fileURLWithPath:fixture["wav"] as! String)
    guard SHA256.hash(data:try Data(contentsOf:audio)).map({String(format:"%02x",$0)}).joined() == fixture["sha256"] as? String else { throw ZiError("公开合成样本校验失败。") }
    let credentials = SessionCredentials(reader:Credentials.read)
    guard let key = await credentials.read("text"), !key.isEmpty else { throw ZiError("未找到应用自己已保存的智谱凭据。") }
    let config = ServiceConfig(provider:"remote",endpoint:"https://open.bigmodel.cn/api/paas/v4",model:"glm-asr-2512",allowRemote:true)
    let services = ModelServices(); defer { services.cancel() }
    let result = try await services.transcribe(url:audio,config:config,key:key,terms:[])
    let report:[String:Any] = ["scope":"One public synthesized greeting to standard Zhipu ASR; no microphone, history, target input or credential export","text":result.text,"run":jsonObject(result.run)]
    print(String(decoding:try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self))
}
