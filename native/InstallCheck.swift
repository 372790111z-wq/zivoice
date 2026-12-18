import Foundation
import AppKit
import AVFoundation

/// Explicit CLI check: no StateStore, microphone, cloud or target editor.
@MainActor func runLocalInstallCheck() async throws {
    let server = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/llama-server")
    guard LocalTextModel.runtime == server, FileManager.default.isExecutableFile(atPath:server.path) else {
        throw ZiError("安装核验要求包内固定文本运行库；不会使用全局替代服务。")
    }
    let model = try QwenASRModel.validate(QwenASRModel.config)
    let speech = LocalSpeechRuntime(backend:.qwen3), text = LocalTextRuntime()
    defer { speech.stop(); text.stop() }
    let began = Date()
    let reply = try await speech.transcribe(pcm:Data(repeating:0,count:16000*4),language:1,model:model)
    guard reply["status"] as? String == "no_speech" else { throw ZiError("安装核验：生成的数字静音未正确拒绝。") }
    let speechWarmMs = Int(Date().timeIntervalSince(began)*1000)
    let connection = try await text.ready()
    let fixture = "明天下午两点开会，预算是一千零八元零六分，请不要转账。"
    let output = try await text.services.dailyDictation(fixture,language:"简体中文",config:connection.config,key:connection.key,terms:[],level:"natural")
    guard output.refinement?.status == "model_direct", output.refinement?.ruleVersion == "b3-direct-20261218", output.run.provider == "local", output.run.status == "success", !output.text.isEmpty else { throw ZiError("安装核验：完整本机整理未通过。") }
    let report: [String:Any] = ["ax":AXIsProcessTrusted(),"post":CGPreflightPostEventAccess(),"input":CGPreflightListenEventAccess(),"microphone":AVCaptureDevice.authorizationStatus(for:.audio) == .authorized,"b3":true,"scope":"Real pinned local ASR warm-up, generated silence rejection and full local text refinement. No microphone, private transcript, cloud or editor. Not target-device dictation acceptance.","passed":true,"ASR":QwenASRModel.name,"ASRWarmAndSilenceMs":speechWarmMs,"refinement":LocalTextModel.name,"refinementMs":output.run.elapsedMs ?? -1,"bundledNativeRuntime":true]
    print(String(decoding:try JSONSerialization.data(withJSONObject:report,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self))
}
