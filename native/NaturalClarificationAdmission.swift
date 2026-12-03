import Foundation
import NaturalLanguage

/// Handles removal of two adjacent clarifications about retaining the same item.
enum ClarificationAdmission {
    private static let placementVerbs = [
        "插", "贴", "挂", "装", "安装", "扣", "缝", "绑", "钉", "夹", "套", "拧"
    ]
    private static let recipients = ["我", "你", "他", "她", "我们", "你们", "他们", "她们"]
    private static let deliveryPredicates = ["单独装", "单独装好", "单独包", "单独包好", "单独打包",
                                             "分开装", "分开装好", "分开包", "分开包好", "分开打包"]

    static func permits(source: String, candidate: String) -> Bool {
        if case .faithful = inspect(source: source, candidate: candidate) { return true }
        return false
    }

    /// Returns a targeted repair only when the sole missing fact is the delivery object.
    static func recover(source: String, candidate: String) -> String? {
        guard case let .needsItem(item) = inspect(source: source, candidate: candidate),
              let divider = candidate.firstIndex(where: { $0 == "，" || $0 == "," }),
              let start = candidate[candidate.index(after: divider)...].firstIndex(where: { !$0.isWhitespace })
        else { return nil }
        return String(candidate[..<start]) + "把" + item + String(candidate[start...])
    }

    private enum Result {
        case faithful
        case needsItem(String)
    }

    private static func inspect(source: String, candidate: String) -> Result? {
        guard let original = Sentence(source), let edited = Sentence(candidate),
              original.ending == edited.ending,
              (4...6).contains(original.clauses.count),
              edited.clauses.count == original.clauses.count - 2 else { return nil }
        let s = original.clauses, c = edited.clauses
        guard s[0] == c[0], s.dropFirst(4).elementsEqual(c.dropFirst(2)),
              let item = groups(#"^([\p{Han}]{1,8}?)(?:还是|仍然)(?:要的|需要的|要|需要)(?:啊|呀)?$"#, s[2])?.first,
              isNoun(item, allowCompound: true), let verb = placement(s[0], item: item),
              let delivery = delivery(s[3], item: item),
              let editedDelivery = self.delivery(c[1], item: item),
              delivery.predicate == editedDelivery.predicate,
              clarified(s[1], item: item, recipient: delivery.recipient) else { return nil }

        var tail = Array(s.dropFirst(4))
        if let last = tail.last, ["好吗", "可以吗", "行吗"].contains(last), original.ending == "？" {
            tail.removeLast()
        } else if original.ending == "？" {
            // An unmarked rising tone can question the intention to keep or deliver the item.
            return nil
        }

        if !tail.isEmpty {
            guard tail.count == 1, resolves(tail[0], recipient: delivery.recipient, verb: verb, item: item)
            else { return nil }
        }
        if editedDelivery.explicit {
            return .faithful
        }
        // "The A doesn't need V B" can make A or B salient. Restore the source's
        // explicit retained item instead of assigning that role by noun category.
        return .needsItem(item)
    }

    private struct Sentence {
        let clauses: [String]
        let ending: String

        init?(_ input: String) {
            var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, text.count <= 200 else { return nil }
            switch text.last {
            case "。", ".": text.removeLast(); ending = "。"
            case "？", "?": text.removeLast(); ending = "？"
            case "！", "!": text.removeLast(); ending = "！"
            default: ending = ""
            }
            let pieces = text.components(separatedBy: CharacterSet(charactersIn: "，,"))
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard pieces.allSatisfy({ $0.range(of: #"^[\p{Han}]+$"#, options: .regularExpression) != nil })
            else { return nil }
            clauses = pieces
        }
    }

    private static func placement(_ clause: String, item: String) -> String? {
        guard let split = groups(#"^(.+?)(?:不用|不必)(.+)$"#, clause),
              let verb = placementVerbs.first(where: { $0 + item == split[1] }) else { return nil }
        var host = split[0]
        if let request = groups(#"^(?:请|麻烦)?你(?:跟|和|向)(.+?)(?:说|讲)(?:一下)?(.+)$"#, host) {
            guard isNoun(request[0]) else { return nil }
            host = request[1]
        }
        guard host != item, isNoun(host) else { return nil }
        return verb
    }

    // An unmarked topic or delegate must be a single noun so it cannot absorb
    // reported speech. The item occurs verbatim in three distinct positions.
    private static func isNoun(_ text: String, allowCompound: Bool = false) -> Bool {
        guard (1...8).contains(text.count),
              text.range(of: #"[和与或及、]"#, options: .regularExpression) == nil else { return false }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        let range = text.startIndex..<text.endIndex
        tagger.setLanguage(.simplifiedChinese, range: range)
        let (tag, token) = tagger.tag(at: text.startIndex, unit: .word, scheme: .lexicalClass)
        guard tag == .noun else { return false }
        if token == range { return true }
        guard allowCompound else { return false }
        var nounsOnly = true
        tagger.enumerateTags(in: range, unit: .word, scheme: .lexicalClass) { tag, _ in
            nounsOnly = tag == .noun
            return nounsOnly
        }
        return nounsOnly
    }

    private static func clarified(_ clause: String, item: String, recipient: String) -> Bool {
        let text = ["啊", "呀", "哦"].contains(String(clause.suffix(1))) ? String(clause.dropLast()) : clause
        return ["不是不用给", "不是说不用给"].contains { prefix in
            text == prefix + item || text == prefix + recipient + item
        }
    }

    private struct Delivery {
        let predicate: String
        let recipient: String
        let explicit: Bool
    }

    private static func delivery(_ clause: String, item: String) -> Delivery? {
        guard let recipient = recipients.first(where: { clause.hasSuffix("给" + $0) }) else { return nil }
        let ending = "给" + recipient
        for action in deliveryPredicates {
            let predicate = action + ending
            if clause == predicate {
                return Delivery(predicate: predicate, recipient: recipient, explicit: false)
            }
            if clause == item + predicate || clause == "把" + item + predicate {
                return Delivery(predicate: predicate, recipient: recipient, explicit: true)
            }
        }
        return nil
    }

    private static func resolves(_ clause: String, recipient: String, verb: String, item: String) -> Bool {
        let times = ["", "到地方", "到家", "回家", "回去", "到现场", "到时候"]
        return times.contains { time in
            ["", item].contains { object in
                let action = "自己" + verb + object
                return clause == time + recipient + action || clause == recipient + time + action
            }
        }
    }

    private static func groups(_ pattern: String, _ text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (1..<match.numberOfRanges).compactMap { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
    }
}
