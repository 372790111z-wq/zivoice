import Foundation
import NaturalLanguage

extension RefinementPlan {
    /// A shorter version constructed solely from neighbouring spans in the
    /// source. Every proposition outside the repeated span stays byte-for-byte.
    var checkedSpokenDraft: String? {
        guard level == .natural, allowsContextualEditing, protectedSpeechRanges.isEmpty,
              source.count <= 1500 else { return nil }
        let edited = NaturalSpokenEdits.removingRestarts(in: source)
        return edited == source ? nil : edited
    }
}

enum NaturalSpokenEdits {
    // If a resultative predicate is immediately repeated as the same
    // conditional antecedent ("能收好…，收得好的话…"), retain its original
    // subject, object, modal and every consequent, including a negative arm.
    private static let conditional = try! NSRegularExpression(pattern:
        #"(^|[。！？；])((?:如果|要是)(?:(?!不|没|无|假如|如果|要是|或者|除非|只要|但|且|又|才|还|和|或|能)\p{Han}){0,14}能(\p{Han}{1,3}?)(到|好|完|清|动|开|懂|来|过)(?:(?!不|没|无|如果|要是|还是|或者|但|且|又|和|或|才|说|问)\p{Han}){0,10})([，,])\3得?\4的话[，,]?(?=咱们|我们|你们|他们|她们|我|你|他|她|就|才|先|今天|明天|后天)"#)

    // A hanging first-person temporal topic may be resumed immediately by
    // the identical time phrase. Strip the editorial preface only when both
    // the topic and a real continuation are present, preserving uncertainty.
    private static let timeTopic = try! NSRegularExpression(pattern:
        #"^(?:我(?:其实|主要)?想说的是[，,]?)?((?:我们|我)(?:(?!不|没|但|如果|要是|才|只|和|或|说|问)\p{Han}){1,10}?(那会儿|的时候|那时候|那天|那一阵))([，,])\2(?:是(?=先))?(?=先|正|已经|还在|经常|通常|每天|曾经|正在|要去|会去)"#)
    // Only remove a hanging topic when the very next clause repeats the full
    // wording and continues with a predicate. A noun prefix ("票" in "票价")
    // or a complete assertion mentioned again is insufficient evidence.
    private static func resumesTopic(_ topic: String, in continuation: String) -> Bool {
        guard (2...30).contains(topic.count), continuation.hasPrefix(topic),
              continuation.count > topic.count,
              topic.range(of: #"^[\p{Han}]+$"#, options: .regularExpression) != nil
        else { return false }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = continuation
        tagger.setLanguage(.simplifiedChinese, range: continuation.startIndex..<continuation.endIndex)
        let boundary = continuation.index(continuation.startIndex, offsetBy: topic.count)
        let (tag, word) = tagger.tag(at: boundary, unit: .word, scheme: .lexicalClass)
        guard word.lowerBound == boundary else { return false }
        let token = String(continuation[word])
        let rest = continuation[boundary...]
        if isBareTimeAdjunct(topic) { return true }
        // For a noun topic require a finite continuation. Activity nouns
        // joined to another noun (通行证/通行证申请表) do not pass this check.
        let predicate = tag == .adverb ||
            (tag == .verb && ["有", "在", "是"].contains(token)) ||
            rest.hasPrefix("能不能") || rest.hasPrefix("怎么")
        guard predicate else { return false }
        let (last, lastRange) = tagger.tag(at: continuation.index(before: boundary), unit: .word, scheme: .lexicalClass)
        guard last == .noun, lastRange.upperBound == boundary else { return false }
        // A bare noun may address a person. Require a demonstrative and an
        // object classifier, then a noun phrase, never a whole assertion.
        guard topic.range(of: #"^[这那](?:张|份|台|本|块|辆|把|盏|扇|箱|套|幅)"#, options: .regularExpression) != nil else { return false }
        // Prove the whole noun phrase. A final noun after 的 can also be
        // the object of a complete assertion such as “这本书属于叔叔的朋友”.
        return isSingleWord(String(topic.dropFirst(2)), tagged: [.noun])

    }

    private static let clause = try! NSRegularExpression(pattern: #"([^，,。.!！?？；;：:\n]+)([，,。.!！?？；;：:\n]*)"#)
    private static let clauseBreaks = CharacterSet(charactersIn: "，,")
    /// A bare action followed by 的时候 is a time adjunct. A main verb may
    /// instead take the whole time phrase as an object ("错过了开票那一天").
    static func isBareTimeAdjunct(_ text: String) -> Bool {
        guard text.hasSuffix("的时候") else { return false }
        var action = String(text.dropLast(3))
        for prefix in ["上次", "这次", "那次", "昨天", "今天", "上周", "刚才"] where action.hasPrefix(prefix) {
            action.removeFirst(prefix.count)
            break
        }
        return isSingleWord(action, tagged: [.verb])
    }

    private static func isSingleWord(_ text: String, tagged tags: [NLTag]) -> Bool {
        guard !text.isEmpty else { return false }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        tagger.setLanguage(.simplifiedChinese, range: text.startIndex..<text.endIndex)
        let (tag, range) = tagger.tag(at: text.startIndex, unit: .word, scheme: .lexicalClass)
        return range == text.startIndex..<text.endIndex && tag.map(tags.contains) == true
    }

    static func verifiedDeletions(in text: String) -> [NSRange] {
        guard !text.contains("重复一遍"), !text.contains("说两遍"), !text.contains("再说一遍"),
              !text.contains("我强调"), !text.contains("原话"), !text.contains("逐字"),
              text.range(of: #"前一?(?:句|遍)|后一?(?:句|遍)|第[一二两](?:句|遍|次)|两次"#, options: .regularExpression) == nil else { return [] }
        let ns = text as NSString
        let matches = clause.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var cuts = [NSRange]()
        var consumedFrom = ns.length
        for (index, left) in matches.enumerated().reversed() where index + 1 < matches.count {
            var right = matches[index + 1]
            // Allow one explicitly delimited hesitation at the restart. An
            // interjection with substantive words may carry independent facts.
            if index + 2 < matches.count,
               ["嗯", "呃", "怎么说呢", "怎么讲呢", "我是说"].contains(ns.substring(with: right.range(at: 1))),
               ["，", ","].contains(ns.substring(with: right.range(at: 2))) {
                right = matches[index + 2]
            }
            guard left.range(at: 2).length == 1,
                  clauseBreaks.contains(ns.substring(with: left.range(at: 2)).unicodeScalars.first!),
                  NSMaxRange(left.range) == matches[index + 1].range.location,
                  NSMaxRange(right.range(at: 1)) <= consumedFrom else { continue }
            let first = ns.substring(with: left.range(at: 1))
            let second = ns.substring(with: right.range(at: 1))
            let topic = first
            let atSentenceStart = left.range.location == 0 ||
                "。！？；!?;\n".contains(ns.substring(with: NSRange(location: left.range.location - 1, length: 1)))
            if atSentenceStart, resumesTopic(topic, in: second) {
                cuts.append(NSRange(location: left.range.location, length: right.range.location - left.range.location))
                consumedFrom = left.range.location
                continue
            }
            // Repeat of the *same* completed condition before its consequence.
            // Retain the entire first antecedent, the consequence and later arms.
            if let suffix = second.range(of: "的话"), suffix.lowerBound != second.startIndex,
               second[suffix.upperBound...].range(of: #"^(?:咱们|我们|你们|我|你|就|先|直接)"#, options: .regularExpression) != nil,
               ["如果", "要是", "假如"].contains(where: first.hasPrefix) {
                let repeated = String(second[..<suffix.lowerBound])
                guard (2...6).contains(repeated.count), repeated.hasSuffix("了"),
                      first.hasSuffix(repeated),
                      isSingleWord(String(repeated.dropLast()), tagged: [.verb, .adjective]) else { continue }
                // A single nominal subject plus the repeated predicate rules
                // out reported beliefs and a second, different condition.
                let prefix = first.dropFirst(2).dropLast(repeated.count)
                let subject = String(prefix.hasSuffix("已经") ? prefix.dropLast(2) : prefix)
                guard isSingleWord(subject, tagged: [.noun, .pronoun]) else { continue }
                let length = String(second[..<suffix.upperBound]).utf16.count
                cuts.append(NSRange(location: right.range.location, length: length))
                consumedFrom = left.range.location
            }
        }
        return cuts.reversed()
    }

    static func removingRestarts(in source: String) -> String {
        let first = conditional.stringByReplacingMatches(in: source, range: NSRange(source.startIndex..., in: source), withTemplate: "$1$2$5")
        let timed = timeTopic.stringByReplacingMatches(in: first, range: NSRange(first.startIndex..., in: first), withTemplate: "$1$3")
        let cuts = verifiedDeletions(in: timed)
        guard !cuts.isEmpty else { return timed }
        let result = NSMutableString(string: timed)
        for cut in cuts.reversed() { result.deleteCharacters(in: cut) }
        return result as String
    }
}
