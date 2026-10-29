import Foundation

// Application-private, memory-only cache; invalidated when this app changes a
// key. No new persistent credential store and no credential values in reports.
@MainActor final class SessionCredentials {
    private let reader: (String) -> String?
    private var values: [String: String] = [:]
    private var pending: [String: Task<String?, Never>] = [:]
    private var epochs: [String: Int] = [:]
    init(reader: @escaping (String) -> String?) { self.reader = reader }
    func prepare(_ account: String) {
        guard values[account] == nil, pending[account] == nil else { return }
        let reader = reader
        pending[account] = Task.detached(priority: .userInitiated) { reader(account) }
    }
    func read(_ account: String) async -> String? {
        if let value = values[account] { return value }
        prepare(account)
        let epoch = epochs[account, default: 0]
        let value = await pending[account]?.value
        guard epochs[account, default: 0] == epoch else { return nil }
        pending.removeValue(forKey: account)
        if let value, !value.isEmpty { values[account] = value }
        return value
    }
    func invalidate(_ account: String) {
        epochs[account, default: 0] += 1; values.removeValue(forKey: account)
        pending.removeValue(forKey: account)?.cancel()
    }
}
