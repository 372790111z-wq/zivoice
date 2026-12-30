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
               skipped:@escaping @MainActor (String)->Void = { _ in },
               judge:@escaping Judge, commit:@escaping @MainActor (DictionaryCorrection) -> Void) {
        stop()
        let changed="原输入框已变化，未自动添加。"
        guard valid() else { skipped(changed);return }
        guard let sample=DictionaryLearningSample(before:before,after:after) else {
            skipped("未找到明确的单个专名纠正。")
            return
        }
        let ticket=epoch
        task=Task { @MainActor [weak self] in
            do {
                try Task.checkCancellation()
                guard valid() else { skipped(changed);return }
                let result=try await judge(sample)
                try Task.checkCancellation()
                guard let self,self.epoch == ticket else { return }
                guard valid() else { skipped(changed);return }
                guard let edit=result else { skipped("本机未能确认是同一专名的纠正。");return }
                commit(edit)
            } catch {
                if !Task.isCancelled, self?.epoch==ticket { skipped("本机判词未完成，可手动补录。") }
            }
        }
    }
}
