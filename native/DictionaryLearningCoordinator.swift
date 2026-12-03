import Foundation

/// Owns only this background request. Cancelling it never invalidates the
/// shared model runtime used by foreground dictation.
@MainActor final class DictionaryLearningCoordinator {
    typealias Judge = @MainActor (DictionaryLearningSample) async throws -> DictionaryCorrection?
    private var task: Task<Void,Never>?
    private var epoch = UUID()
    func stop() { epoch=UUID();task?.cancel();task=nil }
    func waitForCompletion() async { await task?.value }
    func start(before:String, after:String, valid:@escaping @MainActor () -> Bool,
               judge:@escaping Judge, commit:@escaping @MainActor (DictionaryCorrection) -> Void) {
        stop()
        guard valid(), let sample=DictionaryLearningSample(before:before,after:after) else { return }
        let ticket=epoch
        task=Task { @MainActor [weak self] in
            do {
                try Task.checkCancellation()
                guard valid(), let edit=try await judge(sample) else { return }
                try Task.checkCancellation()
                guard let self,self.epoch == ticket,valid() else { return }
                commit(edit)
            } catch { /* Optional learning has no failure popup. */ }
        }
    }
}
