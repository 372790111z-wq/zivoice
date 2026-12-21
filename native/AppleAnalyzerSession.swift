import Foundation
import AVFoundation
import Speech

// The HAL buffer is reused immediately after its callback. Own every submitted
// sample before returning, convert off the capture thread, and fail on overflow.
@available(macOS 27.0, *)
final class AnalyzerAudioFeed {
    let stream: AsyncThrowingStream<AnalyzerInput, Error>
    private let continuation: AsyncThrowingStream<AnalyzerInput, Error>.Continuation
    private let converter: AnalyzerInputConverter
    private let queue = DispatchQueue(label: "com.zivoice.analyzer-input", qos: .userInitiated)
    private let gate = NSLock()
    private let slots: DispatchSemaphore
    private var accepting = true
    private var conversionFailed = false // conversion queue only

    init(format: AVAudioFormat, capacity: Int = 32) throws {
        // AnalyzerInput traps on unsupported PCM, rather than throwing. Restrict
        // converter output to SpeechTranscriber's supported mono Int16 formats.
        guard capacity > 0, format.commonFormat == .pcmFormatInt16,
              format.isInterleaved, format.channelCount == 1,
              [8000.0, 16000.0].contains(format.sampleRate) else { throw ZiError("SpeechTranscriber 输入格式不支持。") }
        let pair = AsyncThrowingStream<AnalyzerInput, Error>.makeStream(bufferingPolicy: .bufferingOldest(capacity))
        stream = pair.stream; continuation = pair.continuation
        converter = AnalyzerInputConverter(analyzerFormat: format)
        slots = DispatchSemaphore(value: capacity)
    }
    static func ownedCopy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0, let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let target = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard source.count == target.count else { return nil }
        for index in source.indices {
            guard let from = source[index].mData, let to = target[index].mData,
                  source[index].mDataByteSize <= target[index].mDataByteSize else { return nil }
            memcpy(to, from, Int(source[index].mDataByteSize))
        }
        return copy
    }
    func append(_ buffer: AVAudioPCMBuffer) {
        gate.lock(); defer { gate.unlock() }
        guard accepting else { return }
        guard slots.wait(timeout: .now()) == .success else {
            accepting = false; continuation.finish(throwing: ZiError("设备端识别处理跟不上录音，已停止识别；请结束后重试。")); return
        }
        guard let copy = Self.ownedCopy(buffer) else {
            slots.signal(); accepting = false; continuation.finish(throwing: ZiError("设备端识别音频复制失败。")); return
        }
        queue.async { [self] in
            defer { slots.signal() }
            guard !conversionFailed else { return }
            do { try emit(converter.convert(copy, at: nil)) }
            catch { conversionFailed = true; continuation.finish(throwing: error) }
        }
    }
    private func emit(_ inputs: [AnalyzerInput]) throws {
        for input in inputs {
            switch continuation.yield(input) {
            case .enqueued: break
            case .dropped: throw ZiError("设备端识别音频队列已满，本次识别未交付；请重试。")
            case .terminated: return
            @unknown default: throw ZiError("设备端识别输入状态异常。")
            }
        }
    }
    func end() {
        gate.lock(); defer { gate.unlock() }
        guard accepting else { return }; accepting = false
        // Same gate as append: flush is queued after every accepted audio frame.
        queue.async { [self] in
            guard !conversionFailed else { return }
            do { try emit(converter.flush()); continuation.finish() }
            catch { conversionFailed = true; continuation.finish(throwing: error) }
        }
    }
    func cancel() {
        gate.lock(); accepting = false; gate.unlock()
        continuation.finish(throwing: CancellationError())
    }
}

@available(macOS 27.0, *)
@MainActor func runInstalledAnalyzerFileProbe() async throws {
    let path = "\(FileManager.default.currentDirectoryPath)/build/e2e-20261027/spoken-test.aiff"
    guard let session = try await AppleAnalyzerSession.beginIfInstalled(locale: "zh-CN", terms: []) else { throw ZiError("中文模型尚未安装；不会下载。") }
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 2048) else { throw ZiError("公开文件缓冲不可用。") }
    let handler = session.audioHandler
    do {
        while file.framePosition < file.length {
            try file.read(into: buffer)
            if buffer.frameLength == 0 { break }
            handler(buffer)
            // Mimic live cadence; not a microphone or speech-quality test.
            try await Task.sleep(nanoseconds: UInt64(Double(buffer.frameLength) / file.processingFormat.sampleRate * 1_000_000_000))
        }
        session.endAudio()
        let output = try await session.finish()
        let report: [String: Any] = ["scope": "public synthesized file paced through production live adapter; not microphone", "text": output.text, "run": jsonObject(output.run), "assetDownloadAttempted": false]
        print(String(decoding: try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]), as: UTF8.self))
    } catch { session.cancel(); throw error }
}

@available(macOS 27.0, *)
enum AnalyzerSelection: Equatable { case automatic, speechOnly, dictationDefault }

@available(macOS 27.0, *)
@MainActor final class AppleAnalyzerSession: AppleRecognitionSession {
    private let analyzer: SpeechAnalyzer
    private let feed: AnalyzerAudioFeed
    private let locale: String
    private let engine: String
    private var inputKind = "live"
    private var worker: Task<Void, Never>?
    private var results: Task<String, Error>?
    private var completion: Result<String, Error>?
    private var continuation: CheckedContinuation<String, Error>?
    private var timeout: Task<Void, Never>?
    private(set) var hasEndedAudio = false
    var audioHandler: (AVAudioPCMBuffer) -> Void { let feed = feed; return { feed.append($0) } }

    static func beginIfInstalled(locale: String, terms: [String], inputFile: URL? = nil, selection: AnalyzerSelection = .automatic) async throws -> AppleAnalyzerSession? {
        let requested = Locale(identifier: locale)
        let module: any SpeechModule
        let collect: @MainActor () async throws -> String
        let engine: String
        let supported: Locale
        if selection != .speechOnly, locale.hasPrefix("zh"), let available = await DictationTranscriber.supportedLocale(equivalentTo: requested), await DictationTranscriber.installedLocales.contains(available) {
            supported = available; engine = "DictationTranscriber"
            // Let the text service punctuate; preserve explicit monetary units.
            let transcriber = DictationTranscriber(locale: supported, contentHints: selection == .dictationDefault ? [] : [.shortForm], transcriptionOptions: [], reportingOptions: [], attributeOptions: [])
            module = transcriber
            collect = {
                var segments: [String] = []
                for try await item in transcriber.results { segments.append(String(item.text.characters)) }
                return segments.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            }
        } else {
            guard selection != .dictationDefault else { return nil }
            guard SpeechTranscriber.isAvailable, let available = await SpeechTranscriber.supportedLocale(equivalentTo: requested), await SpeechTranscriber.installedLocales.contains(available) else { return nil }
            supported = available; engine = "SpeechTranscriber"
            let transcriber = SpeechTranscriber(locale: supported, preset: .transcription)
            module = transcriber
            collect = {
                var segments: [String] = []
                for try await item in transcriber.results { segments.append(String(item.text.characters)) }
                return segments.joined().trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        try Task.checkCancellation()
        let analyzer = SpeechAnalyzer(modules: [module])
        if !terms.isEmpty { let context = AnalysisContext(); context.contextualStrings[.general] = terms; try await analyzer.setContext(context) }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else { throw ZiError("已安装的设备端识别模型没有可用音频格式。") }
        try await analyzer.prepareToAnalyze(in: format)
        try Task.checkCancellation()
        let session = AppleAnalyzerSession(analyzer: analyzer, feed: try AnalyzerAudioFeed(format: format), locale: supported.identifier, engine: engine)
        if inputFile != nil { session.hasEndedAudio = true; session.inputKind = "file" }
        session.start(collect, inputFile: inputFile)
        return session
    }
    init(analyzer: SpeechAnalyzer, feed: AnalyzerAudioFeed, locale: String, engine: String = "SpeechTranscriber") {
        self.analyzer = analyzer; self.feed = feed; self.locale = locale; self.engine = engine
    }
    private func start(_ collect: @escaping @MainActor () async throws -> String, inputFile: URL?) {
        let resultTask = Task { @MainActor in try await collect() }
        results = resultTask
        worker = Task { @MainActor [weak self, analyzer, feed] in
            do {
                if let inputFile { try await analyzer.start(inputAudioFile: AVAudioFile(forReading: inputFile), finishAfterFile: true) }
                else { _ = try await analyzer.analyzeSequence(feed.stream); try await analyzer.finalizeAndFinishThroughEndOfInput() }
                let text = try await resultTask.value
                try Task.checkCancellation()
                self?.settle(text.isEmpty ? .failure(NoSpeechDetected()) : .success(text))
            } catch {
                await analyzer.cancelAndFinishNow(); resultTask.cancel()
                self?.settle(.failure(error is CancellationError ? error : ZiError("SpeechTranscriber 设备端识别失败，可在本次会话内重试。")))
            }
        }
    }
    func endAudio() { guard !hasEndedAudio else { return }; hasEndedAudio = true; feed.end() }
    func finish(timeoutNanoseconds: UInt64) async throws -> RecognitionOutput {
        let started = Date(); endAudio()
        let text: String = try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            if let completion { return try completion.get() }
            return try await withCheckedThrowingContinuation { pending in
                continuation = pending
                timeout = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: timeoutNanoseconds) } catch { return }
                    guard let self else { return }
                    self.settle(.failure(ZiError("SpeechTranscriber 结束等待超时，可重试本次录音。"))); self.stopWork()
                }
            }
        }, onCancel: { Task { @MainActor in self.cancel() } })
        try Task.checkCancellation()
        let normalized = AmountNormalization.normalize(text)
        return RecognitionOutput(text: normalized, run: ModelRun(provider: "apple", endpoint: "on-device", configuredModel: "Apple Speech", requestedModel: "\(engine) / \(locale) / on-device/\(inputKind)", reportedModel: "Apple \(engine)", status: "success", elapsedMs: Int(Date().timeIntervalSince(started) * 1000)), note: normalized == text ? nil : "已按明确的元、角、分单位换算金额；原始识别保留供核对。", sourceText: normalized == text ? nil : text)
    }
    func cancel() { hasEndedAudio = true; settle(.failure(CancellationError())); stopWork() }
    private func stopWork() {
        feed.cancel(); worker?.cancel(); results?.cancel()
        Task { [analyzer] in await analyzer.cancelAndFinishNow() }
    }
    private func settle(_ result: Result<String, Error>) {
        guard completion == nil else { return }; completion = result
        timeout?.cancel(); timeout = nil
        if let pending = continuation { continuation = nil; pending.resume(with: result) }
    }
}

@available(macOS 27.0, *)
@MainActor func runAmountFileProbe() async throws {
    let services = ModelServices()
    var rows: [[String: Any]] = []
    for index in 1...3 {
        let path = "\(FileManager.default.currentDirectoryPath)/build/amount-latency-20261028/amount-\(index).wav"
        let output = try await services.recognizeApple(url: URL(fileURLWithPath: path), locale: "zh-CN", terms: [])
        rows.append(["fixture": index, "sourceText": output.sourceText ?? output.text, "text": output.text, "normalizationApplied": output.sourceText != nil, "run": jsonObject(output.run)])
    }
    print(String(decoding: try JSONSerialization.data(withJSONObject: ["scope":"three public synthesized fixtures through production file/retry adapter; not microphone", "results": rows], options: [.prettyPrinted,.sortedKeys]), as: UTF8.self))
}
