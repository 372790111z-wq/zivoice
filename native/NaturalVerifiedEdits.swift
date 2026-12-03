import Foundation
import NaturalLanguage

/// An optional edit carries a source range and one permitted replacement.
/// Unedited characters, including negation, units, agents and short qualifiers,
/// must match literally between ranges. A candidate cannot supply a new licence.
struct NaturalVerifiedEdits {
    private struct Edit {
        let range: NSRange
        let replacement: String
    }
    private let original: NSString
    private let edits: [Edit]

    init?(_ source: String) {
        guard !source.isEmpty, source.utf16.count <= 1500 else { return nil }
        let text = source as NSString
        var proposals = Self.questionBoundaries(in: source)
        proposals += NaturalSpokenEdits.verifiedDeletions(in: source).map { Edit(range: $0, replacement: "") }
        func remove(_ expression: NSRegularExpression, group: Int = 0) {
            for match in expression.matches(in: source, range: NSRange(location: 0, length: text.length)) {
                proposals.append(Edit(range: match.range(at: group), replacement: ""))
            }
        }
        if let observation = Self.observationEcho.firstMatch(in: source, range: NSRange(location: 0, length: text.length)),
           Self.nominal(text.substring(with: observation.range(at: 4))),
           Self.eventCount.firstMatch(in: source, range: NSRange(location: 0, length: text.length)) == nil {
            proposals.append(Edit(range: observation.range(at: 3), replacement: ""))
        }
        remove(Self.framingPair, group: 3)
        // Subordinate/request frames and negated or quoted speech never grant
        // permissions to a second speaker. Only original source ranges are used.
        proposals.sort { $0.range.location < $1.range.location ||
            ($0.range.location == $1.range.location && $0.range.length > $1.range.length) }
        var ordered: [Edit] = [], end = 0
        for edit in proposals where edit.range.location >= end && edit.range.length > 0 {
            ordered.append(edit)
            end = NSMaxRange(edit.range)
        }
        guard !ordered.isEmpty, ordered.count <= 32 else { return nil }
        original = text
        edits = ordered
    }

    var draft: String {
        applying(edits)
    }

    private func applying(_ selected: [Edit]) -> String {
        let result = NSMutableString(string: original)
        for edit in selected.reversed() {
            result.replaceCharacters(in: edit.range, with: edit.replacement)
        }
        return result as String
    }

    /// A short dynamic program allows any subset without enumerating 2^n drafts.
    func accepts(_ candidate: String) -> Bool {
        guard !candidate.isEmpty, candidate.utf16.count <= original.length + edits.count,
              candidate != original as String else { return false }
        let bytes = Array(candidate.utf8)
        var offsets: Set<Int> = [0]
        var start = 0
        for edit in edits {
            let unchanged = original.substring(with: NSRange(location: start, length: edit.range.location - start)).utf8
            let old = original.substring(with: edit.range).utf8
            var next = Set<Int>()
            for position in offsets where bytes[position...].starts(with: unchanged) {
                let at = position + unchanged.count
                for allowed in [old, edit.replacement.utf8] where bytes[at...].starts(with: allowed) {
                    next.insert(at + allowed.count)
                }
            }
            guard !next.isEmpty else { return false }
            offsets = next
            start = NSMaxRange(edit.range)
        }
        let tail = original.substring(from: start).utf8
        return offsets.contains { bytes[$0...].elementsEqual(tail) }
    }

    /// If the model also changed an unsupported fact, preserve only proved
    /// edits witnessed by their source neighbours. Copy the rest from source.
    func recover(_ candidate: String) -> String? {
        let witnessed = edits.filter { edit in
            let left = original.substring(to: edit.range.location).suffix(6)
            let right = original.substring(from: NSMaxRange(edit.range)).prefix(6)
            let context = String(left) + edit.replacement + String(right)
            return left.count + right.count >= 4 && candidate.contains(context) &&
                !candidate.contains(String(left) + original.substring(with: edit.range) + String(right))
        }
        return witnessed.isEmpty ? nil : applying(witnessed)
    }

    /// A later reference to what was said/meant can make an apparent opening
    /// the first half of a contrast. Keep its attribution across clause cuts.
    static func losesSpeechFrame(_ source: String, _ candidate: String) -> Bool {
        let src = source as NSString
        guard let opening = speechFrame.firstMatch(in: source, range: NSRange(location: 0, length: src.length)),
              !candidate.hasPrefix(src.substring(with: opening.range(at: 1))) else { return false }
        let tail = src.substring(from: NSMaxRange(opening.range))
        return tail.contains("意思") || tail.contains("说") || tail.contains("讲") || tail.contains("表达")
    }
    private static let speechFrame = try! NSRegularExpression(pattern:
        #"^((?:那?我(?:其实|主要)?想(?:说|讲|表达)的(?:就是|是)|我的意思(?:就是|是)))[，,]"#)

    // End-of-utterance echo, licensed by the matching first-person introduction.
    // Retain the preceding clause's final stop even if the user spoke a comma.
    private static let framingPair = try! NSRegularExpression(pattern:
        #"^我(?:是)?想(跟你|和你|对你)(?:说|讲)(?:一下)?([\p{Han}]{1,8})(?:那个事|这件事|这个问题)[，,](?:就是|我是说)\2[，,][^。！？；，,]{3,48}[，,](?:再|然后|也|我|你)[^。！？；，,]{2,40}(?<!是|叫|为|指|说|讲|答|如下|这句|这样|答案|答复)([，,]这(?:就)?是我想\1(?:说|讲)的)(?=[。.]?$)"#)
    // An adjacent visual observation with an explicit result and hedge has
    // one perceiver and one reported finding. A counted or later glance is
    // a new event even if the same short predicate was repeated.
    private static let observationEcho = try! NSRegularExpression(pattern:
        #"^(我|我们)(看|瞧|瞅)了(?:一下|一眼)(?:(?!不|没|又|还|也|再|才|但|和|或|次|遍|说|问|前|后|先|第|另)\p{Han}){1,18}[，,](\1\2了(?:一下|一眼)[，,])([\p{Han}]{1,8}?)(?:好像|似乎|仿佛)[^。，,！？；]{1,18}(?:[，,]我(?:也)?(?:不敢(?:说|断定)|不确定|说不准|没看清)[^。，,！？；]{0,20})?[。.]?$"#)
    private static let eventCount = try! NSRegularExpression(pattern:
        #"再看|又看|又瞧|又瞅|第.{0,3}(?:次|眼|下)|[两二三四五六七八九十0-9].{0,2}(?:次|眼|下|遍)|分别|各自|算上|加上|随后|接着|然后"#)

    private static func nominal(_ words: String) -> Bool {
        guard !words.isEmpty else { return false }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = words
        let range = words.startIndex..<words.endIndex
        tagger.setLanguage(.simplifiedChinese, range: range)
        var hasHead = false, nominalOnly = true
        let permitted: Set<NLTag> = [.noun, .pronoun, .adjective, .number, .otherWord, .particle]
        tagger.enumerateTags(in: range, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace]) { tag, _ in
            guard let tag, permitted.contains(tag) else { nominalOnly = false; return false }
            hasHead = hasHead || tag == .noun || tag == .pronoun
            return true
        }
        return nominalOnly && hasHead
    }

    // An explicit enumeration plus a matching item count gives evidence
    // for changing pauses into separate questions. No individual item is
    // paraphrased; the two edits cover only the linking text and closing.
    private static let enumeratedPair = try! NSRegularExpression(pattern:
        #"^([^，,。！？；?]{2,60})([，,](?:(?:这|那)(?:个)?(?:是|算)(?:第)?一个[，,])?(?:还有就是|还有一个(?:是|就是)|另外一个(?:是|就是)|第二个(?:是|就是)))([^，,。！？；?]{2,60})([，,]我(?:主要)?想(?:问|知道|弄清楚|确认)(?:的)?(?:就是|是)这(?:两件事|两个问题|两点)[。.]?)$"#)
    private static let questionSlot = try! NSRegularExpression(pattern:
        #"怎么|如何|为什么|为何|能(?=.{0,4}几(?:张|页|天|件|次|个|份|小时|分钟|公里)$)|多少钱$|多长时间$|要多久$|有多远$|几点(?=开始|结束|出发)|谁(?=来?(?:收|签|付|接|拿|处理|负责)$)"#)
    private static let circumstance = try! NSRegularExpression(pattern:
        #"^(?:出门|外出|出差|上班|在外|现在|现场)?(?:不用|不接|不插|不带|没有|没带|没接|只用|只带)([\p{Han}]{1,10})$"#)
    private static let embedded = try! NSRegularExpression(pattern:
        #"谁都|谁也|无论|不论|不管|都行|都可以|怎么也|怎么都|都不|知道|清楚|明白|确定|记得|说|问|由.{0,5}决定|无关|无所谓|不重要|的时候|的样子|的办法|的问题|方法|哪怕|要看|取决于|教|告诉|逐字|原样|[“”‘’「」『』《》<>/{}\[\]`]"#)
    private static func independentQuestion(_ text: String) -> Bool {
        let words = text as NSString
        let all = NSRange(location: 0, length: words.length)
        guard embedded.firstMatch(in: text, range: all) == nil else { return false }
        if text.hasSuffix("吗") { return true }
        let slots = questionSlot.matches(in: text, range: all)
        guard slots.count == 1, let slot = slots.first else { return false }
        let head = words.substring(to: slot.range.location)
        if head.isEmpty || nominal(head) { return true }
        guard let place = circumstance.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)) else { return false }
        return nominal((head as NSString).substring(with: place.range(at: 1)))
    }

    private static func questionBoundaries(in source: String) -> [Edit] {
        let text = source as NSString
        guard let match = enumeratedPair.firstMatch(in: source, range: NSRange(location: 0, length: text.length)) else { return [] }
        for group in [1, 3] {
            let field = text.substring(with: match.range(at: group))
            guard independentQuestion(field) else { return [] }
        }
        return [2, 4].map { Edit(range: match.range(at: $0), replacement: "？") }
    }
}

extension RefinementPlan {
    var verifiedSourceEdits: NaturalVerifiedEdits? {
        guard level == .natural, allowsContextualEditing, protectedSpeechRanges.isEmpty,
              corrections.isEmpty, onsetDeletions.isEmpty else { return nil }
        return NaturalVerifiedEdits(source)
    }
}
