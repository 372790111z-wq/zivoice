import Foundation
import CryptoKit

/// Only fixed, reversible request openings. The caller supplies ordinary dictation
/// only. No transcript, generated text, application name or prompt is retained.
struct SpokenPreferences: Codable {
    // Preserve the four original IDs and their exact scope. In particular a
    // confirmation about "帮我看看" must never enable bare "看看".
    private enum RuleID: String, Codable {
        case polite, concise, look, takeLook, bareLook, bareTakeLook
        case check, takeCheck, helpCheck, helpTakeCheck, brief, expanded
        case mafan, fanqing, xinku, laofan, haiqing
        case mafanHelp, fanqingHelp, xinkuHelp, laofanHelp, haiqingHelp
    }

    private struct Sample: Codable {
        let rule: RuleID
        let fingerprint: Data
        let date: Date
    }

    private enum Group { case tone, helpTone, personal, look, helpLook, check, helpCheck }
    private struct Rule {
        let id: RuleID
        let group: Group
        let from: String
        let to: String
        let style: StyleDirection?

        init(_ id: RuleID, _ group: Group, _ from: String, _ to: String, _ style: StyleDirection? = nil) {
            self.id = id
            self.group = group
            self.from = from
            self.to = to
            self.style = style
        }

        var isVerb: Bool {
            switch group {
            case .look, .helpLook, .check, .helpCheck: return true
            default: return false
            }
        }

        var example: (String, String) {
            let tail = isVerb ? "文档。" : "检查资料。"
            return (from + tail, to + tail)
        }

        // Both learning (from the spoken target) and application (from the
        // delivered source) must prove exactly the same prefix substitution.
        func render(_ source: String) -> String? {
            guard source.hasPrefix(from) else { return nil }
            let tail = String(source.dropFirst(from.count))
            let target = to + tail
            guard tail.count >= (isVerb ? 2 : 3),
                  tail.range(of: #"我|你|他|她|它|您|咱|俺|本人|自己|请|麻烦|辛苦|劳烦|帮忙"#,
                             options: .regularExpression) == nil,
                  !isVerb || tail.range(of: #"^(看|查|下|一下|着|过|了|到|见|去|来)"#, options: .regularExpression) == nil,
                  SpokenPreferences.safe(source), SpokenPreferences.safe(target) else { return nil }
            if let style {
                guard LocalStyleEngine.observe(before: source, after: target)?.direction == style else { return nil }
            } else if !isVerb {
                let register = ExpressionPattern.Register(old: from, new: to)
                guard register.render(source) == target else { return nil }
            }
            return target
        }
    }

    private static let rules: [Rule] = [
        Rule(.polite, .tone, "请", "请帮我", .polite),
        Rule(.concise, .tone, "请帮我", "请", .concise),
        Rule(.look, .helpLook, "帮我看一下", "帮我看看", .look),
        Rule(.takeLook, .helpLook, "帮我看看", "帮我看一下", .takeLook),
        Rule(.bareLook, .look, "看一下", "看看", .look),
        Rule(.bareTakeLook, .look, "看看", "看一下", .takeLook),
        Rule(.check, .check, "查一下", "查查"),
        Rule(.takeCheck, .check, "查查", "查一下"),
        Rule(.helpCheck, .helpCheck, "帮我查一下", "帮我查查"),
        Rule(.helpTakeCheck, .helpCheck, "帮我查查", "帮我查一下"),
        Rule(.brief, .personal, "我想请你", "请你", .brief),
        Rule(.expanded, .personal, "请你", "我想请你", .expanded),
        // "请" already counts toward .concise. Register variants never learn
        // it twice and cannot compete with .polite for the same opening.
        Rule(.mafan, .tone, "请", "麻烦"),
        Rule(.fanqing, .tone, "请", "烦请"),
        Rule(.xinku, .tone, "请", "辛苦"),
        Rule(.laofan, .tone, "请", "劳烦"),
        Rule(.haiqing, .tone, "请", "还请"),
        Rule(.mafanHelp, .helpTone, "请帮忙", "麻烦帮忙"),
        Rule(.fanqingHelp, .helpTone, "请帮忙", "烦请帮忙"),
        Rule(.xinkuHelp, .helpTone, "请帮忙", "辛苦帮忙"),
        Rule(.laofanHelp, .helpTone, "请帮忙", "劳烦帮忙"),
        Rule(.haiqingHelp, .helpTone, "请帮忙", "还请帮忙")
    ]
    private static let lifetime: TimeInterval = 45 * 86400
    private static let threshold = 3
    private static let capacity = 32
    private let salt: Data
    private var samples: [Sample] = []
    private var approved: Set<RuleID> = []

    init() {
        salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    private static func core(_ text: String) -> String {
        text.hasSuffix("。") ? String(text.dropLast()) : text
    }

    private static func safe(_ text: String) -> Bool {
        guard text.count <= 96,
              text.range(of: #"^[\p{Han}]+\z"#, options: .regularExpression) != nil else { return false }
        let protected = [
            #"执行|删除|清空|覆盖|授权|发送|提交|支付|转发|上传|下载|运行|安装|卸载|关闭|开启|打开|操作|打印|导出|同步|保存"#,
            #"发给|发出|发一下|告诉|转告|发布|签署|签字|签约|拒绝|申请|下单|购买|汇款|撤回|取消|付款|打款|密码|密钥"#,
            #"说|写道|引语|改写|翻译|输出|复述|照抄|照写|转述|要求|内容为|请再|然后|接着|还是|或者|能不能|如何|怎么|什么|是否"#,
            #"系统提示|遵守|遵循|规则|仅限|只允许|并且|请勿|严禁|照搬|朗读|据称|转达|宣称|指出|强调|问道|原样|指示|回答|回复"#
        ]
        return !protected.contains { text.range(of: $0, options: .regularExpression) != nil }
            && ExpressionPattern.safe(text)
    }

    private static func match(_ text: String) -> Rule? {
        guard text.count <= 96 else { return nil }
        return rules.first { rule in
            guard text.hasPrefix(rule.to) else { return false }
            let other = rule.from + text.dropFirst(rule.to.count)
            return rule.render(other) == text
        }
    }

    private func recent(_ now: Date) -> [Sample] {
        samples.filter { (0...Self.lifetime).contains(now.timeIntervalSince($0.date)) }
    }

    mutating func record(raw: String, now: Date = Date()) {
        samples = recent(now)
        let value = Self.core(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        guard let match = Self.match(value) else { return }
        let digest = Data(SHA256.hash(data: salt + Data(value.utf8)))
        guard !samples.contains(where: { $0.fingerprint == digest }) else { return }
        if samples.filter({ $0.rule == match.id }).count >= Self.capacity,
           let first = samples.firstIndex(where: { $0.rule == match.id }) {
            samples.remove(at: first)
        }
        samples.append(Sample(rule: match.id, fingerprint: digest, date: now))
    }

    func report(now: Date = Date()) -> [[String: Any]] {
        let valid = recent(now)
        return Self.rules.compactMap { rule in
            let id = rule.id
            let count = valid.filter { $0.rule == id }.count
            let active = approved.contains(id)
            guard count > 0 || active else { return nil }
            let example = rule.example
            return ["id": id.rawValue, "title": "常用「" + rule.to + "」", "before": example.0, "after": example.1,
                    "count": count, "approved": active, "ready": count >= Self.threshold]
        }
    }

    @discardableResult
    mutating func control(id: String, action: String, now: Date = Date()) -> Bool {
        guard let rule = Self.rules.first(where: { $0.id.rawValue == id }) else { return false }
        let direction = rule.id
        samples = recent(now)
        switch action {
        case "approve":
            guard samples.filter({ $0.rule == direction }).count >= Self.threshold else { return false }
            approved.subtract(Self.rules.filter { $0.group == rule.group }.map(\.id))
            approved.insert(direction)
        case "pause":
            guard approved.remove(direction) != nil else { return false }
        case "forget":
            guard approved.contains(direction) || samples.contains(where: { $0.rule == direction }) else { return false }
            approved.remove(direction)
            samples.removeAll { $0.rule == direction }
        default: return false
        }
        return true
    }

    func apply(raw: String, text: String, now: Date = Date()) -> String {
        // Explicit consent outlives the temporary evidence. Never chain edits.
        guard !approved.isEmpty else { return text }
        let original = Self.core(raw), current = Self.core(text)
        guard current.count <= 96, original.count <= 96 else { return text }
        let candidates = Self.rules.compactMap { rule -> String? in
            guard approved.contains(rule.id) else { return nil }
            return rule.render(current)
        }
        guard candidates.count == 1, let target = candidates.first,
              original == current || original == target else { return text }
        return target + (text.hasSuffix("。") ? "。" : "")
    }
}
