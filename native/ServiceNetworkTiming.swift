import Foundation

// Durations/counts only: never persist request URLs, headers, addresses or bodies.
struct ServiceNetworkTiming: Codable {
    var dnsMs: Int?
    var connectMs: Int?
    var tlsMs: Int?
    var responseWaitMs: Int?
    var responseBodyMs: Int?
    var protocolName: String?
    var reusedConnection: Bool
    var transactionCount: Int
}

final class ServiceRequestObserver: NSObject, URLSessionTaskDelegate {
    private let lock = NSLock()
    private var value: ServiceNetworkTiming?
    var snapshot: ServiceNetworkTiming? { lock.lock(); defer { lock.unlock() }; return value }
    static func milliseconds(_ start: Date?, _ end: Date?) -> Int? {
        guard let start, let end else { return nil }
        let duration = end.timeIntervalSince(start) * 1000
        guard duration.isFinite, duration >= 0, duration < Double(Int.max) else { return nil }
        return Int(duration.rounded())
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // The per-task delegate preserves the no-redirect boundary.
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let transaction = metrics.transactionMetrics.last else { return }
        let timing = ServiceNetworkTiming(dnsMs: Self.milliseconds(transaction.domainLookupStartDate, transaction.domainLookupEndDate),
            connectMs: Self.milliseconds(transaction.connectStartDate, transaction.connectEndDate),
            tlsMs: Self.milliseconds(transaction.secureConnectionStartDate, transaction.secureConnectionEndDate),
            responseWaitMs: Self.milliseconds(transaction.requestEndDate, transaction.responseStartDate),
            responseBodyMs: Self.milliseconds(transaction.responseStartDate, transaction.responseEndDate),
            protocolName: transaction.networkProtocolName, reusedConnection: transaction.isReusedConnection,
            transactionCount: metrics.transactionMetrics.count)
        lock.lock(); value = timing; lock.unlock()
    }
}
