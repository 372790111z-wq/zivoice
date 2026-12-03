import Foundation
import NaturalLanguage

/// Repairs a proposal against a source-ordered transcript. Unsupported islands
/// may be put back, but a position match alone never authorizes a word edit.
enum NaturalAlignedDraft {
    private struct Piece {
        var words: String
        var stop: String
    }

    private static let punctuation = Set("，,。；;！？!?")
    private static let soft = ["，", ","]
    private static let metadata = #"[“”‘’「」『』《》<>\x22\x60\n]|逐字|照抄|原文|原话|四个字|几个字|这句话|那个词|这个词|那个字|这个字|台词|翻译|读音|重复一遍|强调|说过两遍|前一句|后一句|问道|回答道|对话|说法|转述"#

    static func recover(source: String, candidate: String) -> String? {
        guard (12...520).contains(source.count), (4...600).contains(candidate.count),
              source != candidate, source.range(of: metadata, options: .regularExpression) == nil,
              candidate.range(of: metadata, options: .regularExpression) == nil,
              let original = pieces(source), original.count >= 2, original.count <= 34 else { return nil }
        let clean = witnessedLayout(original, candidate: candidate)
        let base = clean.map { $0.words + $0.stop }.joined()
        // Restore one or two disputed spans at their original alignment. If a
        // change survives this check it has a complete, whole-utterance proof.
        if let revised = restoringDisputedSpans(source: source, base: base, candidate: candidate) { return revised }
        return base == source ? nil : base
    }

    private static func pieces(_ text: String) -> [Piece]? {
        var pieces: [Piece] = [], words = ""
        for c in text {
            if punctuation.contains(c) {
                guard !words.isEmpty else { return nil }
                pieces.append(Piece(words: words, stop: String(c)))
                words = ""
            } else {
                words.append(c)
            }
        }
        if !words.isEmpty { pieces.append(Piece(words: words, stop: "")) }
        return pieces
    }

    private static func witnessedLayout(_ source: [Piece], candidate: String) -> [Piece] {
        var parts = source
        let sourceText = source.map { $0.words }.joined(separator: "，")
        let dialogue = sourceText.range(of: #"(?<![跟给和对])(?:你|他|她)说|对方|小.{1,2}说|别人|你问|他问|她问|请问|怎么念|怎么读|怎么写|外语|英文|英语|日语|法语|我该|你教|教我|普通话|方言|叫我|问我|告诉我|怎么回答|怎么表达|怎么解释|怎么称呼|发音|用.{0,4}语|念法"#, options: .regularExpression) != nil
        if !dialogue {
            for i in parts.indices.dropFirst().dropLast().reversed() where soft.contains(parts[i-1].stop) && soft.contains(parts[i].stop) {
                let left = parts[i-1].words, turn = parts[i].words, right = parts[i+1].words
                guard ["怎么说呢","该怎么说呢","怎么讲呢","怎么说","怎么讲"].contains(turn),
                      !candidate.contains(turn), let noun = topicHead(left), candidate.contains(noun),
                      noun.range(of: #"(?:词|字|句|音|语|名字|标题|提问|问题|答案|写法)$"#, options: .regularExpression) == nil,
                      right.range(of: #"怎么(?:讲|说|写|念|读|解释|翻译)"#, options: .regularExpression) == nil,
                      !["怎么说","怎么讲"].contains(turn) || right.hasPrefix("我也说不") || right.hasPrefix("我也讲不"),
                      right.range(of: #"^(?:我(?:也|还)?(?:说不|记不|拿不准|不确定|不知道)|[它这那](?:个|件)?(?:不是|并非|好像|可能|似乎))"#, options: .regularExpression) != nil else { continue }
                parts.remove(at: i)
            }
            if parts.count > 2, let tail = parts.last,
               soft.contains(parts[parts.count-2].stop), !candidate.contains(tail.words),
               tail.words.range(of: #"^我(?:想)?说的(?:就是|是)这(?:个问题|件事|个情况)$"#, options: .regularExpression) != nil,
               candidate.contains(parts[parts.count-2].words.suffix(4)),
               !source.dropLast().contains(where: { $0.words.contains("说的") || $0.words.contains("说过") }),
               ["。", ""].contains(tail.stop) {
                parts.removeLast()
                parts[parts.count-1].stop = tail.stop
            }
        }
        if !dialogue { arrangeExplanation(&parts, candidate: candidate) }
        if !dialogue { removeRepeatedObject(&parts, candidate: candidate) }
        if let header = parts.first, soft.contains(header.stop),
           positiveQuestionHeading(header.words),
           !dialogue, let proposed = pieces(candidate.hasPrefix(header.words + "：") || candidate.hasPrefix(header.words + ":") ? String(candidate.dropFirst(header.words.count + 1)) : candidate) {
            // The source establishes a two-question turn and the draft proposes
            // both questions in this order. Keep *all* unpaired source clauses,
            // e.g. a purpose or caveat after the second question.
            let question = proposed.filter { ["？","?"].contains($0.stop) }
            if question.count == 2 {
                var found: [(Int,String)] = []
                for (i, part) in parts.enumerated() where i > 0 && found.count < 2 {
                    var core = part.words
                    let allowed = found.isEmpty ? [""] : ["还有就是","我还想问","还有","然后",""]
                    for prefix in allowed where core.hasPrefix(prefix) {
                        let rest = String(core.dropFirst(prefix.count))
                        if rest == question[found.count].words { core = rest; break }
                    }
                    let c = question[found.count].words
                    let closedFinal = core.hasSuffix("不") && String(core.dropLast()) + "吗" == c && core.contains("能")
                    guard (c == core || closedFinal), (core.hasSuffix("吗") || closedFinal ||
                        core.range(of: #"要不要|能不能|可不可以|有没有|会不会|是不是"#, options: .regularExpression) != nil),
                        core.range(of: #"不知道|不确定|觉得|取决|说不|据说|无论|不管|随便|告诉|想知道"#, options: .regularExpression) == nil
                    else { continue }
                    found.append((i, c))
                }
                let turnMarkers = ["一个是这个","这是一个","这个是一个"]
                if found.count == 2, found[0].0 == 1,
                   parts[(found[0].0+1)..<found[1].0].allSatisfy({ turnMarkers.contains($0.words) }),
                   !parts.dropFirst(found[1].0+1).contains(where: {
                       $0.words.range(of: #"反问|并非|不是问|别当|不要当|只是举例|禁止讨论|复述|截图|例句|念的|题目|答案|我没问|我没有问"#, options: .regularExpression) != nil
                   }) {
                    parts[0].stop = "："
                    for (i, words) in found { parts[i] = Piece(words: words, stop: "？") }
                    let first = found[0].0, second = found[1].0
                    for i in (first+1..<second).reversed() where ["一个是这个","这是一个","这个是一个"].contains(parts[i].words) && !candidate.contains(parts[i].words) {
                        parts.remove(at:i)
                    }
                    // Move a qualified recap into its matching heading. Preserve
                    // “大概/主要” and their scope over the same count of questions.
                    if parts.count == 4, let tail = parts.last, !candidate.contains(tail.words),
                       ["。", ""].contains(tail.stop), parts[0].words.hasSuffix("的是") {
                        for predicate in ["想知道","想弄清楚","想问","想确认","关心"] where parts[0].words.hasSuffix(predicate+"的是") {
                            let prefix = "我"+predicate+"的"
                            guard tail.words.hasPrefix(prefix) else { continue }
                            let recap = String(tail.words.dropFirst(prefix.count))
                            guard recap.range(of: #"^(?:大概|大致|差不多)?(?:就是|是)这(?:两点|两件事|两个问题)$"#, options:.regularExpression) != nil else { continue }
                            parts[0].words = String(parts[0].words.dropLast()) + recap
                            parts.removeLast()
                            break
                        }
                    }
                }
            }
        }
        return parts
    }

    private static func positiveQuestionHeading(_ words: String) -> Bool {
        if words.range(of: #"^我(?:现在|其实|主要|最|就)*想(?:知道|问|弄清楚|确认)的是$"#, options:.regularExpression) != nil { return true }
        // A count alone does not assert a question. The cue itself must be
        // explicit and present-tense; the prefix may only be a topic/time.
        guard let cue = words.range(of: #"我(?:现在|主要)?有两(?:个问题|个事|件事|点)(?:想|要)问(?:一下)?$"#, options:.regularExpression) else { return false }
        let topic = String(words[..<cue.lowerBound])
        return topic.isEmpty || topic.range(of: #"^(?:这次|这回|今天|关于|说到|对于|至于)[\p{Han}]{0,9}$"#, options:.regularExpression) != nil &&
            topic.range(of: #"不|别|他|她|说|听|问|让|如果|可能|当时|以为|假设"#, options:.regularExpression) == nil
    }

    /// Move a spoken explanation prefix before its interrogative complement,
    /// keeping the original reason, all background, and its closing consequence.
    private static func arrangeExplanation(_ parts: inout [Piece], candidate: String) {
        guard parts.count >= 4, soft.contains(parts[0].stop), soft.contains(parts[1].stop),
              parts[0].words.contains("为什么"), !candidate.contains(parts[1].words),
              candidate.contains(parts[0].words.suffix(3)),
              parts[0].words.range(of: #"说|问|听|觉得|但|如果|不懂|不知|不明白|不能确定|猜|可能|因为|的是"#, options: .regularExpression) == nil,
              parts[1].words.range(of: #"^我(?:来)?(?:跟你|给你|和你)(?:说|讲)(?:一下|一讲)(?:啊|呀)?$"#, options: .regularExpression) != nil,
              parts.dropFirst(2).contains(where: { $0.words.hasPrefix("所以") || $0.words.hasPrefix("因为") || $0.words.hasPrefix("原因是") }),
              !parts.dropFirst(2).contains(where: { $0.words.range(of: #"不知道为什么|说不清为什么|也不明白|没有原因|不清楚原因|你说|他说|她说|别人说"#, options: .regularExpression) != nil }) else { return }
        // Prove that the first words are a topic NP, not a matrix
        // clause such as “别研究他为什么…”. Require the closing consequence
        // to repeat the speaker's exact predicate and no intervening topic switch.
        guard let why = parts[0].words.range(of:"为什么") else { return }
        let topic = String(parts[0].words[..<why.lowerBound])
        let proposition = String(parts[0].words[why.upperBound...])
        guard topic.range(of: #"^[那这](?:一)?(?:件|笔|份|项|批|张|台|筐|条|本|趟|次|个|套|袋|单|箱|段)[\p{Han}]{1,8}$"#, options:.regularExpression) != nil,
              topic.range(of: #"想|问|研究|琢磨|说|知道|猜|不|别|没|让|听|弄清|要|必须|好奇|希望|恐怕"#, options:.regularExpression) == nil,
              let speaker = ["我们","我"].first(where:proposition.hasPrefix),
              let last = parts.last, last.words == "所以"+proposition.dropFirst(speaker.count),
              !parts.dropFirst(2).contains(where: { $0.words.range(of: #"顺便|另一|另外|其他|说回|换个|第二件|换话题|至于|我哥|我姐|[他她]们?|别人"#, options:.regularExpression) != nil }) else { return }
        let frame = parts[1].words.replacingOccurrences(of: #"[啊呀]$"#, with:"", options:.regularExpression)
        parts[0] = Piece(words:frame + parts[0].words,stop:"：")
        parts.remove(at:1)
    }

    /// An initial head-final relative NP can be resumed by a demonstrative
    /// copy of the same head. Preserve the entire restrictive phrase, recipient,
    /// and the following actor. This is a local object-topic fold, not a noun
    /// that happens to reappear anywhere else in the paragraph.
    private static func removeRepeatedObject(_ parts: inout [Piece], candidate: String) {
        guard parts.count >= 2, soft.contains(parts[0].stop), let de = parts[0].words.lastIndex(of:"的") else { return }
        let topic = parts[0].words, relative = String(topic[..<de])
        let head = String(topic[topic.index(after:de)...])
        guard (2...6).contains(head.count), (2...18).contains(relative.count), topicHead(head) == head,
              relative.range(of: #"^(?:带|送|拿|发|寄|留|分|交|借|买|租|放|挂|贴|摆|交还|归还)(?:去|来|回|给|到|在|往|自|向)"#, options:.regularExpression) != nil,
              relative.range(of: #"而|又|但|不是|如果|还是|或者"#, options:.regularExpression) == nil else { return }
        for classifier in ["那个","这个","那份","这份","那张","这张","那台","这台","那套","这套","那件","这件"] {
            let prefix = classifier + head
            guard parts[1].words.hasPrefix(prefix) else { continue }
            let tail = String(parts[1].words.dropFirst(prefix.count))
            guard tail.range(of: #"^(?:你|您|咱们|我|我们)(?:帮|请|先|要|得|打算|已经|准备)"#, options:.regularExpression) != nil,
                  !candidate.contains(prefix+tail.prefix(2)), candidate.contains(topic),
                  candidate.contains(tail.prefix(4)) else { return }
            parts[1].words = tail
            return
        }
    }

    private static func topicHead(_ text: String) -> String? {
        // A noun by itself, or a demonstrative noun phrase, may introduce a
        // topic. A preceding assertion/question about language is not a filler.
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        guard !text.isEmpty else { return nil }
        tagger.setLanguage(.simplifiedChinese, range: text.startIndex..<text.endIndex)
        let (tag, span) = tagger.tag(at: text.index(before:text.endIndex), unit:.word, scheme:.lexicalClass)
        guard tag == .noun, span.upperBound == text.endIndex,
              span.lowerBound == text.startIndex || text.range(of: #"的[那这](?:个|台|条|件|张|双|位|家|辆|本|种|只|块|把|扇)"#, options:.regularExpression) != nil else { return nil }
        return String(text[span])
    }

    private struct Island {
        let source, draft: Range<Int>
    }

    private static func restoringDisputedSpans(source: String, base: String, candidate: String) -> String? {
        let a = Array(base), b = Array(candidate)
        let diff = b.difference(from: a)
        var lost = Set<Int>(), new = Set<Int>()
        for change in diff {
            switch change {
            case .insert(let i, _, _): new.insert(i)
            case .remove(let i, _, _): lost.insert(i)
            }
        }
        var ac = 0, bc = 0, endA = 0, endB = 0, islands: [Island] = []
        func consume(to left: Int, _ right: Int) {
            guard endA != left || endB != right else { return }
            islands.append(Island(source:endA..<left, draft:endB..<right))
        }
        while ac < a.count && bc < b.count {
            if lost.contains(ac) { ac += 1; continue }
            if new.contains(bc) { bc += 1; continue }
            let startA = ac, startB = bc
            while ac < a.count && bc < b.count && !lost.contains(ac) && !new.contains(bc) {
                guard a[ac] == b[bc] else { return nil }
                ac += 1
                bc += 1
            }
            // A single shared character between two substitutions cannot pin
            // the source location of a missing fact. Keep that edit as one unit.
            if ac - startA >= 3 {
                consume(to: startA, startB)
                endA = ac
                endB = bc
            }
        }
        consume(to: a.count,b.count)
        guard (2...9).contains(islands.count) else { return nil }
        // Prefer restoring the largest unverified fact, leaving independent
        // editorial changes intact; bound the work on long or dissimilar text.
        let ranked = islands.indices.sorted {
            max(islands[$0].source.count,islands[$0].draft.count) > max(islands[$1].source.count,islands[$1].draft.count)
        }
        let candidates = Array(ranked.prefix(5))
        var trials = candidates.map { [$0] }
        for (i,x) in candidates.enumerated() {
            for y in candidates.dropFirst(i+1) { trials.append([x,y]) }
        }
        for restored in trials where restored.count < islands.count {
            var result = b
            for i in restored.sorted(by: >) {
                result.replaceSubrange(islands[i].draft, with:a[islands[i].source])
            }
            let text = String(result)
            guard text != source && text != base && text != candidate else { continue }
            // Relations, qualifiers, and source order must hold for the final
            // merged string, not merely for a detached clause.
            if NaturalMeaningEvidence.assess(source: base, candidate: text).accepted ||
               NaturalEditCertificate.permits(source: source, candidate: text) ||
               NaturalCorrectionCertificate.permits(source: source, candidate: text) {
                return text
            }
        }
        return nil
    }
}
