import Foundation

struct ChatStreamDecoder {
    private(set) var text = ""
    private(set) var model: String?
    private(set) var finished = false
    var loopDetector: NaturalLoopDetector?
    mutating func consume(_ payload: String) throws {
        guard !finished else { return }
        guard payload != "[DONE]" else { throw ZiError("文本流提前结束，未收到完整结果；未自动输入。") }
        guard let data = payload.data(using: .utf8), data.count <= 1_048_576,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ZiError("文本流格式无效，未自动输入。") }
        if let error = object["error"] as? [String: Any] {
            let code = (error["code"] as? String) ?? (error["code"] as? NSNumber)?.stringValue ?? ""
            let safe = code.range(of: "^[0-9]{1,8}$", options: .regularExpression) != nil ? code : "未知"
            throw ZiError("文本流返回服务错误（代码 \(safe)），未自动输入。")
        }
        if let reported = object["model"] as? String {
            guard model == nil || model == reported else { throw ZiError("文本流模型标识发生变化，未自动输入。") }
            model = reported
        }
        guard let choices = object["choices"] as? [[String: Any]] else { throw ZiError("文本流缺少有效 choices。") }
        for choice in choices where (choice["index"] as? Int ?? 0) == 0 {
            if let delta = choice["delta"] as? [String: Any], let content = delta["content"] as? String { try loopDetector?.consume(content); text += content }
            guard text.utf8.count <= 8_388_608 else { throw ZiError("文本结果超出处理容量，未自动输入。") }
            // reasoning_content is intentionally neither stored nor delivered.
            if let reason = choice["finish_reason"] as? String {
                guard reason == "stop", !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ZiError("文本生成未正常完成，未自动输入。") }
                finished = true
            }
        }
    }
}

struct ChatStreamReply {
    var text: String
    var model: String?
    var responseHeaderMs: Int
    var firstContentMs: Int?
    var transport: String
}

extension ModelServices {
    func sendChatStream(_ request: URLRequest, observer: ServiceRequestObserver? = nil, monitoredSource: String? = nil) async throws -> ChatStreamReply {
        do { return try await receiveChatStream(request, observer: observer, monitoredSource: monitoredSource) }
        catch let error as URLError { throw ZiError("文本服务网络请求失败（网络代码 \(error.code.rawValue)），未自动输入。") }
    }
    private func receiveChatStream(_ request: URLRequest, observer: ServiceRequestObserver?, monitoredSource: String?) async throws -> ChatStreamReply {
        let started = Date()
        let (bytes, response) = try await session.bytes(for: request, delegate: observer)
        defer { bytes.task.cancel() }
        let headersMs = Int(Date().timeIntervalSince(started) * 1000)
        guard let http = response as? HTTPURLResponse else { throw ZiError("文本服务没有返回HTTP响应。") }
        guard (200..<300).contains(http.statusCode) else {
            var data = Data()
            for try await byte in bytes { if data.count >= 65_536 { break }; data.append(byte) }
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let error = object?["error"] as? [String: Any]
            let candidate = error?["code"] as? String ?? (error?["code"] as? NSNumber)?.stringValue ?? ""
            let code = candidate.range(of: "^[0-9]{1,8}$", options: .regularExpression) != nil ? candidate : ""
            let hint = code == "1113" ? "请核对该端点对应的账号、套餐与额度。" : code == "1305" ? "当前服务繁忙。" : "请核对服务状态。"
            throw ZiError("文本服务请求失败（HTTP \(http.statusCode)\(code.isEmpty ? "" : "，代码 " + code)）。\(hint)")
        }
        guard http.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("text/event-stream") == true else {
            var data = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < 8_388_608 else { throw ZiError("文本响应超出处理容量。") }; data.append(byte)
            }
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = object["choices"] as? [[String: Any]], let choice = choices.first,
                  let message = choice["message"] as? [String: Any], let content = message["content"] as? String, !content.isEmpty else { throw ZiError("文本服务没有返回完整正文。") }
            if let monitoredSource {
                var detector = NaturalLoopDetector(source: monitoredSource)
                try detector.consume(content)
                guard choice["finish_reason"] as? String == "stop" else { throw ZiError("整理服务未回报完整结束状态，未自动交付。") }
            } else if choice["finish_reason"] != nil && choice["finish_reason"] as? String != "stop" {
                throw ZiError("文本服务没有返回完整正文。")
            }
            return ChatStreamReply(text: content, model: object["model"] as? String, responseHeaderMs: headersMs, firstContentMs: nil, transport: "json-fallback")
        }
        var decoder = ChatStreamDecoder(loopDetector: monitoredSource.map(NaturalLoopDetector.init(source:))), event: [String] = []
        var firstContentMs: Int?
        var eventBytes = 0, totalBytes = 0, lineBytes = Data()
        func consumeLine(_ line: String) throws -> Bool {
            if line.isEmpty {
                if !event.isEmpty {
                    try decoder.consume(event.joined(separator: "\n")); event.removeAll(keepingCapacity: true); eventBytes = 0
                    if firstContentMs == nil, !decoder.text.isEmpty { firstContentMs = Int(Date().timeIntervalSince(started) * 1000) }
                    if decoder.finished { return true }
                }
            } else if line.hasPrefix("data:") {
                let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                eventBytes += payload.utf8.count
                guard eventBytes <= 1_048_576 else { throw ZiError("文本流事件超出处理容量。") }
                event.append(payload)
            }
            return false
        }
        // AsyncBytes.lines can omit empty lines. SSE uses them to delimit
        // events, so frame raw UTF-8 bytes and retain blank lines and CRLF.
        for try await byte in bytes {
            try Task.checkCancellation(); totalBytes += 1
            guard totalBytes <= 8_388_608, lineBytes.count <= 1_048_576 else { throw ZiError("文本流超出处理容量。") }
            if byte != 10 { lineBytes.append(byte); continue }
            if lineBytes.last == 13 { lineBytes.removeLast() }
            guard let line = String(data: lineBytes, encoding: .utf8) else { throw ZiError("文本流编码无效。") }
            lineBytes.removeAll(keepingCapacity: true)
            if try consumeLine(line) { return ChatStreamReply(text: decoder.text, model: decoder.model, responseHeaderMs: headersMs, firstContentMs: firstContentMs, transport: "sse-final") }
        }
        if !lineBytes.isEmpty { guard let line = String(data: lineBytes, encoding: .utf8) else { throw ZiError("文本流编码无效。") }; _ = try consumeLine(line) }
        if !event.isEmpty { try decoder.consume(event.joined(separator: "\n")) }
        guard decoder.finished else { throw ZiError("文本流中断，未收到完整最终结果；未自动输入。") }
        return ChatStreamReply(text: decoder.text, model: decoder.model, responseHeaderMs: headersMs, firstContentMs: firstContentMs, transport: "sse-final")
    }
}
