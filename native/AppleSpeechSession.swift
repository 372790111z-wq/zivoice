import Foundation
import Speech
import AVFoundation

@MainActor protocol AppleRecognitionSession: AnyObject {
    var audioHandler: (AVAudioPCMBuffer) -> Void { get }
    func endAudio()
    func cancel()
    func finish(timeoutNanoseconds: UInt64) async throws -> RecognitionOutput
}
extension AppleRecognitionSession {
    func finish() async throws -> RecognitionOutput { try await finish(timeoutNanoseconds: 15_000_000_000) }
}

// Recognition runs while AUHAL records. Only the final result may be delivered.
// State/continuations are confined to the main queue. Audio callbacks capture the
// immutable request directly and append PCM, following Apple's live-audio API.
final class AppleSpeechSession: AppleRecognitionSession {
    let request: SFSpeechAudioBufferRecognitionRequest
    private let recognizer: SFSpeechRecognizer?
    private let locale: String
    private var task: SFSpeechRecognitionTask?
    private var completion: Result<String, Error>?
    private var continuation: CheckedContinuation<String, Error>?
    private var ending = false
    private var timeout: Task<Void, Never>?
    var hasEndedAudio: Bool { ending }

    @MainActor var audioHandler: (AVAudioPCMBuffer) -> Void { let request = request; return { request.append($0) } }
    @MainActor static func begin(locale: String, terms: [String]) async throws -> any AppleRecognitionSession {
        try await ModelServices.authorizeAppleSpeech()
        if #available(macOS 27.0, *), let session = try await AppleAnalyzerSession.beginIfInstalled(locale: locale, terms: terms) { return session }
        let recognizer = try await ModelServices.authorizedAppleRecognizer(locale: locale)
        return AppleSpeechSession(recognizer: recognizer, locale: locale, terms: terms)
    }
    @MainActor init(recognizer: SFSpeechRecognizer?, locale: String, terms: [String]) {
        self.recognizer = recognizer; self.locale = locale
        request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true; request.shouldReportPartialResults = false
        request.contextualStrings = terms; request.taskHint = .dictation; request.addsPunctuation = true
        task = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            DispatchQueue.main.async {
                self?.receive(text: result?.bestTranscription.formattedString, final: result?.isFinal == true, failed: error != nil)
            }
        }
    }
    @MainActor func receive(text: String?, final: Bool, failed: Bool) {
        guard completion == nil else { return }
        if final {
            guard ending else { settle(.failure(ZiError("设备端识别提前结束，请结束本次录音后重试。"))); return }
            let text = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            settle(text.isEmpty ? .failure(NoSpeechDetected()) : .success(text))
        } else if failed { settle(.failure(ZiError("设备端实时识别失败；录音可在本次会话内重试。"))) }
    }
    @MainActor func finish(timeoutNanoseconds: UInt64 = 15_000_000_000) async throws -> RecognitionOutput {
        let start = Date(); endAudio()
        let text: String = try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            if let completion { return try completion.get() }
            return try await withCheckedThrowingContinuation { pending in
                continuation = pending
                timeout = Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds: timeoutNanoseconds) } catch { return }
                    self?.settle(.failure(ZiError("设备端实时识别结束等待超时，可重试本次录音。")))
                    self?.task?.cancel()
                }
            }
        }, onCancel: { DispatchQueue.main.async { self.cancel() } })
        try Task.checkCancellation()
        return RecognitionOutput(text: text, run: ModelRun(provider: "apple", endpoint: "on-device", configuredModel: "Apple Speech", requestedModel: "Apple Speech / \(locale) / on-device/live", reportedModel: nil, status: "success", elapsedMs: Int(Date().timeIntervalSince(start) * 1000)))
    }
    @MainActor func endAudio() { if !ending { ending = true; request.endAudio() } }
    @MainActor func cancel() {
        endAudio(); task?.cancel(); settle(.failure(CancellationError()))
    }
    @MainActor private func settle(_ result: Result<String, Error>) {
        guard completion == nil else { return }
        completion = result; timeout?.cancel(); timeout = nil
        if let pending = continuation { continuation = nil; pending.resume(with: result) }
    }
}
