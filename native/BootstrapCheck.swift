import Foundation

/// Integration check using the real first-run coordinator and an explicitly isolated profile.
/// It never starts AppKit windows, requests permissions, opens a microphone, or inserts text.
@MainActor func runBootstrapCheck() async throws {
    guard ZiVoicePaths.isSelfUsePackage, ZiVoicePaths.validationRoot != nil else { throw ZiError("首次准备核验只允许使用自用包与明确的独立测试目录。") }
    let store = try StateStore()
    guard store.state.records.isEmpty, store.state.needsAutomaticLocalSetup == true else { throw ZiError("核验要求全新独立测试配置，已有数据已保留。") }
    let owner = try ApplicationController(store:store,credentialReader:{_ in nil})
    let setup = FirstRunSetup(owner:owner); owner.firstRun = setup
    var phases:[String] = []
    setup.onChange = { if phases.last != setup.phase { phases.append(setup.phase) } }
    defer { setup.stop(); owner.services.cancel(); owner.localText.stop() }
    let started = Date(); setup.start()
    while Date().timeIntervalSince(started) < 180 {
        if setup.modelsReady {
            guard store.state.needsAutomaticLocalSetup == false, store.state.preferences.asr.provider == "qwen3",store.state.preferences.localDictation == true else { throw ZiError("全新本机默认配置未落盘。") }
            let disk = try StateStore(directory:store.directory)
            guard disk.state.preferences.asr.provider == "qwen3",disk.state.preferences.localDictation == true else { throw ZiError("默认配置回读失败。") }
            let value:[String:Any] = ["passed":true,"phases":phases,"elapsedMs":Int(Date().timeIntervalSince(started)*1000),"fullLocalRefinement":true,"freshDefaultsReadBack":true,"permissions":setup.permissions,"scope":"Real signed runtime integrity, model cache/download checks, ASR load/silence rejection, complete local refinement and fresh-state persistence. No GUI, permission requests, microphone, human speech or editor acceptance."]
            print(String(decoding:try JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys]),as:UTF8.self));return
        }
        if setup.phase == "error" { throw ZiError(setup.message) }
        try await Task.sleep(nanoseconds:100_000_000)
    }
    throw ZiError("首次准备核验超时。")
}
