import AppKit

// A global shortcut and a time window cannot prove that the next recording is
// the authorized public sentence. Reject the old collector before creating any
// application, user profile, credential reader or microphone session. Existing
// speaker-confirmed corpora remain available through --public-asr-replay.
if CommandLine.arguments.dropFirst().contains(where: {
    $0 == "--collect-public-asr" || $0.hasPrefix("--collect-public-asr=")
}) {
    fputs("Public recording collection is disabled: a time window cannot establish per-recording consent. No recording or diagnostic copy was started. Existing confirmed recordings may be replayed with --public-asr-replay.\n", stderr)
    exit(64)
}

// Production previews have no diagnostic switches. Only their private local
// model host may supply arguments. In particular, tests cannot reuse the GUI profile.
if ZiVoicePaths.isPreviewBuild {
    let args=Array(CommandLine.arguments.dropFirst())
    let host=args.count == 3 && args[0]=="--local-text-host" && Int32(args[1])==getppid() && UInt16(args[2]) != nil
    guard args.isEmpty || host else { exit(64) }
}
do { try ZiVoicePaths.prepareValidationProfile() } catch { fputs("Invalid validation profile: \(error.localizedDescription)\n", stderr); exit(2) }

if CommandLine.arguments.count >= 4, CommandLine.arguments[1] == "--local-text-host" {
    do {
        guard let parent = Int32(CommandLine.arguments[2]), let port = Int(CommandLine.arguments[3]) else { throw ZiError("无效的模型进程参数。") }
        try runLocalTextHost(parent: parent, port: port)
    } catch { exit(1) }
} else if CommandLine.arguments.contains("--first-run-setup-check") {
    Task { @MainActor in
        do { try await runBootstrapCheck(); exit(0) }
        catch { fputs("First-run integration failed: \(error.localizedDescription)\n",stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--self-use-runtime-check") {
    do { try FirstRunSetup.validateRuntime(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources")); print("{\"passed\":true,\"scope\":\"Bundled runtime integrity only; no model, microphone, Keychain or editor\"}"); exit(0) }
    catch { fputs("Bundled runtime integrity failed: \(error.localizedDescription)\n",stderr); exit(1) }
} else if CommandLine.arguments.contains("--local-install-check") {
    Task { @MainActor in
        do { try await runLocalInstallCheck(); exit(0) }
        catch { fputs("Local install check failed: \(error.localizedDescription)\n",stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--public-cloud-asr-probe") {
    Task { @MainActor in
        do { try await runPublicCloudASRProbe(); exit(0) }
        catch { fputs("Cloud ASR probe failed: \(error.localizedDescription)\n",stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--asr-diagnostic-file-probe") {
    Task { @MainActor in
        do { try await runASRDiagnosticFileProbe(); exit(0) }
        catch { fputs("ASR diagnostic probe failed: \(error.localizedDescription)\n",stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--no-speech-file-probe") {
    Task { @MainActor in
        do { try await runNoSpeechFileProbe(); exit(0) }
        catch { fputs("No speech probe failed: \(error.localizedDescription)\n",stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--whisper-turbo-benchmark") {
    Task { @MainActor in
        do { try await runWhisperTurboBenchmark(); exit(0) }
        catch { fputs("Whisper turbo benchmark failed: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--local-text-benchmark") {
    Task { @MainActor in
        do { try await runLocalTextBenchmark(); exit(0) }
        catch { fputs("Local text benchmark failed: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    RunLoop.main.run()
} else if let index = CommandLine.arguments.firstIndex(of: "--whisper-smoke-test") {
    Task { @MainActor in
        do {
            guard CommandLine.arguments.count == index + 3 else { throw ZiError("用法：--whisper-smoke-test 模型路径 公开英文WAV路径") }
            var config = ServiceConfig(); config.provider = "whisper"; config.endpoint = CommandLine.arguments[index + 1]; config.model = "Whisper base (multilingual)"
            let audio = URL(fileURLWithPath: CommandLine.arguments[index + 2])
            let output = try await ModelServices().transcribeWhisper(url: audio, config: config, locale: "en-US")
            let text = output.text.lowercased()
            guard text.contains("ask not"), text.contains("country"), text.contains("do for you") else { throw ZiError("公开英文样本未得到预期语句，请检查结果。") }
            let report: [String: Any] = ["scope": "Real offline ASR through production adapter on public JFK sample; no microphone or Chinese speech quality claim", "text": output.text, "run": jsonObject(output.run), "audio": audio.path, "passed": true]
            let data = try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            print(String(data: data, encoding: .utf8)!); exit(0)
        } catch { fputs("Whisper smoke test failed: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--apple-installed-file-probe") {
    Task { @MainActor in
        do {
            guard #available(macOS 27.0, *) else { throw ZiError("此探针需要 macOS 27。") }
            try await runInstalledAnalyzerFileProbe(); exit(0)
        } catch { fputs("Installed analyzer probe failed: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--apple-amount-file-probe") {
    Task { @MainActor in
        do { guard #available(macOS 27.0, *) else { throw ZiError("金额探针需要macOS27。") }; try await runAmountFileProbe(); exit(0) }
        catch { fputs("Amount probe failed: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--standard-free-text-benchmark") {
    Task { @MainActor in
        do { try await runStandardFreeTextBenchmark(); exit(0) }
        catch { fputs("Standard free benchmark failed: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--refinement-transport-benchmark") {
    Task { @MainActor in
        do { try await runRefinementTransportBenchmark(); exit(0) }
        catch { fputs("Refinement benchmark failed: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--text-benchmark") {
    Task { @MainActor in
        do { try await runTextBenchmark(); exit(0) }
        catch { fputs("Text benchmark failed: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--refinement-fixtures") {
    Task { @MainActor in
        do { try await runRefinementBenchmark(); exit(0) }
        catch { fputs("Refinement level benchmark failed: \(error.localizedDescription)\n",stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--cloud-latency-public") {
    Task { @MainActor in
        do { try await runCloudLatencyDiagnostics(); exit(0) }
        catch { fputs("Public latency diagnostic failed: \(error.localizedDescription)\n",stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--public-asr-replay") {
    Task { @MainActor in
        do { try await runPublicASRReplay(); exit(0) }
        catch { fputs("Public ASR replay failed: \(error.localizedDescription)\n",stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--public-retry-check") {
    Task { @MainActor in
        do { try await runPublicRetryCheck(); exit(0) } catch { fputs("Public retry check failed: \(error.localizedDescription)\n",stderr); exit(1) }
    }
    RunLoop.main.run()
} else if CommandLine.arguments.contains("--self-test") {
    Task { @MainActor in
        do { try await runSelfTests(); exit(0) } catch { fputs("Self-test failed: \(error.localizedDescription)\n", stderr); exit(1) }
    }
    RunLoop.main.run()
} else {
    MainActor.assumeIsolated {
    let app = NSApplication.shared
    do {
        let store = try StateStore(database:ZiVoicePaths.isPreviewBuild ? nil : LocalDatabase(ZiVoicePaths.support))
        let controller = try ApplicationController(store: store)
        app.delegate = controller
        withExtendedLifetime(controller) { app.run() }
    } catch {
        if ZiVoicePaths.quietUpgrade {
            UpgradeBlock.startup.report()
            if ZiVoicePaths.upgradeMode == .legacy {
                Task { @MainActor in
                    _ = await UpgradeNotice(failure: .startup).present(seconds: 7) { true }
                    exit(1)
                }
                RunLoop.main.run()
            }
            exit(1)
        }
        let alert = NSAlert(); alert.messageText = "ZiVoice 无法启动"; alert.informativeText = error.localizedDescription; alert.runModal()
    }
    }
}
