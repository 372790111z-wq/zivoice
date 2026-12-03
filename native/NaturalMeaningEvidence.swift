import Foundation
import NaturalLanguage

/// Compare each clause's ordered content and speech act. Only specific, source-witnessed
/// discourse operations are optional. No edit distance or similarity score grants approval.
enum NaturalMeaningEvidence {
    private struct Clause {
        let words: String
        let ending: Character?
    }

    private static let punctuation = Set("，,。；;！？!?\n")
    private static let pairedSpeech = #"[“”‘’「」『』《》\x22\x27\x60\[\]【】{}<>：:]"#
    private static let interrogative = #"吗$|呢$|谁|哪儿|哪里|哪[个种位天几]|何时|几[点天张份个次号月]|多少|怎么|如何|为什么|多久|多长|多远|什么|能不能|要不要|可不可以|是不是|有没有|会不会|还是"#
    private static let embedded = #"都行|都可以|都一样|也行|也一样|谁也|怎么也|无论|不管|不论|哪怕|随便|什么都|一点也|没有什么|没什么|什么也|(?:我|你|他|她|有人|对方|小.)说|(?:我|你|他|她|有人|对方|小.)(?:想|要|来)?问|知道|清楚|明白|确定|记得|理解|了解|决定|取决于|无所谓|的问题|的办法|也不是|不等于|问过|询问|问我|问他|问她|告诉|转述|写成"#
    private static let metalinguistic = #"逐字|原样|原话|这[一二三四五六七八九十0-9]+个字|一个字|字面|台词|栏目名|别删|说两遍|照着念|一字不差"#
    private static let linked = #"先|再|然后|以后|之前|之后|接着|最后|第[一二三]|前者|后者|另[一外]|上[一句个条次]|下[一句个条次]|那|这|该|此|其|刚才|刚刚|前面|上面|其[中余]|因此|所以|否则|如果|要是|只有|他|她|它|也|又|都|还是|这[边里]|那里|同时|另外|还有|接下来"#

    private static func matches(_ text: String, _ expression: String) -> Bool {
        text.range(of: expression, options: .regularExpression) != nil
    }
    private static func trimPrefix(_ text: String, _ choices: [String]) -> String? {
        for choice in choices where text.hasPrefix(choice) && text.count > choice.count {
            return String(text.dropFirst(choice.count))
        }
        return nil
    }
    private static func question(_ words: String) -> Bool {
        matches(words, interrogative) && !matches(words, embedded)
    }
    private static func clauses(_ text: String) -> [Clause] {
        var result: [Clause] = [], word = ""
        for c in text {
            if punctuation.contains(c) {
                result.append(Clause(words: word, ending: c))
                word = ""
            } else {
                word.append(c)
            }
        }
        if !word.isEmpty { result.append(Clause(words: word, ending: nil)) }
        return result
    }
    private static func questionEnd(_ end: Character?) -> Bool { end == "？" || end == "?" }
    private static func comma(_ end: Character?) -> Bool { end == "，" || end == "," }

    /// A pause before the alternative in a single choice question may be omitted.
    private static func joinAlternatives(_ parts: [Clause]) -> [Clause] {
        var joined: [Clause] = []
        for part in parts {
            if part.words.hasPrefix("还是"), questionEnd(part.ending),
               let before = joined.last, comma(before.ending),
               !matches(before.words, embedded), !matches(part.words, embedded),
               parallelChoice(first: before.words, second: String(part.words.dropFirst(2))) {
                joined.removeLast()
                joined.append(Clause(words: before.words + part.words, ending: part.ending))
            } else { joined.append(part) }
        }
        return joined
    }

    private static func parallelChoice(first: String, second: String) -> Bool {
        if first.contains("是按"), second.hasPrefix("按") || second.hasPrefix("从") && second.contains("算") {
            return !matches(first, #"吧$|呢$|了$|的$|先按|别按|请按"#)
        }
        return ["去","选","买","坐","带","订","用","从"].contains {
            first.contains("是" + $0) && second.hasPrefix($0)
        }
    }

    static func assess(source: String, candidate: String) -> (accepted: Bool, reason: String) {
        guard source != candidate, !source.isEmpty, !candidate.isEmpty,
              source.utf16.count <= 1500, candidate.utf16.count <= 1500 else {
            return (false, "meaning_unchanged_or_unsupported")
        }
        // A punctuation or attribution inside quoted text can be part of the literal.
        guard !matches(source, pairedSpeech), !matches(candidate, pairedSpeech), !matches(source, metalinguistic) else {
            return (false, "meaning_literal_scope")
        }
        let original = joinAlternatives(clauses(source)), draft = joinAlternatives(clauses(candidate))
        guard !original.isEmpty, !draft.isEmpty, original.count <= 36, draft.count <= 36,
              !original.contains(where: { $0.words.isEmpty }), !draft.contains(where: { $0.words.isEmpty })
        else { return (false, "meaning_unsupported_boundaries") }

        if witnessedForm(original,source:source,candidate:candidate) { return (true,"meaning_source_roles_preserved") }
        if permitsIndependentReorder(original, draft) { return (true, "meaning_same_independent_questions") }

        let inQuestionPair = draft.filter { questionEnd($0.ending) && question($0.words) }.count == 2
        let pairSource = inQuestionPair && original.contains { p in
            matches(p.words, #"两件事|两个问题|这两个|这两点|这是一个|这算一件|这个是一个|再有一个|另外一个|还有一个|还有就是"#) ||
            p.words.contains("我关心的就是")
        }
        var variants: [[String]] = original.map { [$0.words] }
        var optional = Set<Int>()
        let trailing = original.count - 1
        let questionFrames = ["我刚才想问的是","其实我想问的是","我主要想问的是","我想确认的是","我想弄清楚的是","我想知道的是","我想问的是","我想问","我想知道","我想确认"]
        let neutralFrames = ["那我想说的是","其实我想说的是","我其实想说的是","我主要想说的是","我想说的就是","我想说的是"]
        // "我想说的是西门，他想说的是东门" contrasts two speakers.
        // Even an unchanged noun is not equivalent once its attribution disappears.
        let otherSpeech = original.dropFirst().contains {
            matches($0.words, #"说|讲|话|意见|立场|表态|观点|转述|答复|发言|回答"#)
        }
        for (i,part) in original.enumerated() {
            let w = part.words
            if i == 0 {
                if let core = trimPrefix(w, questionFrames), question(core),
                   draft.contains(where: { questionEnd($0.ending) && $0.words == core }) {
                    variants[i].append(core)
                }
                if !otherSpeech, let core = trimPrefix(w, neutralFrames),
                   !matches(core, #"^(?:不是|否|不是不是|非|谁|什么字|哪[句段])"#) { variants[i].append(core) }
                if !otherSpeech, comma(part.ending), ["我想说的是","那我想说的是","就是这么个事","怎么说呢","我主要想说的是"].contains(w) { optional.insert(i) }
                if comma(part.ending), questionFrames.contains(w) || w == "我就想问" {
                    if let next = draft.first, question(next.words), questionEnd(next.ending) { optional.insert(i) }
                }
            }
            if pairSource {
                if let core = trimPrefix(w, ["再有一个是","再有一个","另外一个是","另外我想问的是","另外就是","还有一个是","还有就是","第二个是","还有","另外"]),
                   question(core) { variants[i].append(core) }
                if ["这是一个","这个是一个","这算一件","这个算一件"].contains(w), i > 0, i < trailing,
                   question(original[i - 1].words) { optional.insert(i) }
                if i == trailing && matches(w, #"^我(?:没弄明白|(?:主要|其实)?(?:想|是想)(?:问|确认|知道|弄清楚)|问|关心)(?:的)?(?:就是|是)?这(?:两个(?:问题)?|两件事|两点)$"#) { optional.insert(i) }
                if i == trailing, let topics = trimPrefix(w, ["我关心的就是","我想问的就是","我想确认的是","我关心的是"]) {
                    let names = topics.components(separatedBy: "和")
                    let qs = draft.filter { questionEnd($0.ending) && question($0.words) }
                    if names.count == 2, names[0] != names[1],
                       names.allSatisfy({ (2...6).contains($0.count) && matches($0, #"^[\p{Han}]+$"#) }),
                       qs.count == 2, qs[0].words.contains(names[0]), qs[1].words.contains(names[1]) { optional.insert(i) }
                }
            }
            // A detached repeat of a hedge is licensed only alongside the same
            // epistemic cue and a following first-person admission of uncertainty.
            if i > 0, i < trailing, ["有点像","有点像是","好像是"].contains(w),
               matches(original[i-1].words, #"^(?:好像是|像是有点|有点像是?).+"#),
               matches(original[i+1].words, #"^我(?:也)?(?:说不[好准]|不确定|没看清|没听清)$"#) { optional.insert(i) }
            if i == 0 && original.contains(where: { matches($0.words, #"^我(?:也)?(?:说不[好准]|不确定|没看清|没听清)$"#) }),
               !matches(source, #"他|她|对方|有人|别人|大家|你|咱们|我们|听说|转述"#),
               let location = w.range(of: #"^(?:我|[\p{Han}]{0,6}[台门窗楼间室厅墙梯场外里盆柜地床池灶屋车路街口厂房店园桥顶院站角](?:那边|这边|上面|下面|那里|这里)我)(?=闻到|看到|听到|摸到)"#, options: .regularExpression) {
                var core = w; core.remove(at: w.index(before: location.upperBound)); variants[i].append(core)
            }
        }
        // A topic restart followed by its demonstrative ("X，我想说的是X，这个…")
        // can become a single clause. The topic and every predicate must still match.
        var restart: (String, Character?)?
        if original.count >= 3, comma(original[0].ending), comma(original[1].ending),
           let topic = trimPrefix(original[1].words, neutralFrames),
           (2...12).contains(topic.count), matches(topic, #"^[\p{Han}]+$"#),
           !matches(topic, #"我|你|他|她|的|不|没|别|才|只|要|能|给|和|或|一|第"#),
           original[0].words == topic || removingOneDe(original[0].words, gives: topic),
           let predicate = trimPrefix(original[2].words, ["这个","这件事"]),
           question(predicate), questionEnd(original[2].ending) {
            restart = (topic + predicate, original[2].ending)
        }
        // Keep literal strings and clause order. Omitting a neighbouring marker may
        // change the boundary only for a demonstrably direct, matched question.
        func endingOK(_ i: Int, _ to: Character?, _ words: String) -> Bool {
            let from = original[i].ending
            if from == to { return true }
            if pairSource && questionEnd(to) && comma(from) && question(words) {
                if matches(words, #"未必|不一定|哪能|才怪|谁都|那叫|有好几|没几个|有的是|就是这么|(?:我|他|她)也不|怎么都|多多少少|没办法|也没|哪有|不知|记不清"#) { return false }
                let framing = #"^(?:我(?:就|是|主要|其实)?想(?:问|知道|确认|弄清楚)|再有一个|还有|另[外一]|第二个|这(?:个是|是|算))"#
                return words.hasSuffix("吗") || matches(original[i].words, framing) ||
                    i > 0 && matches(original[i-1].words, framing) ||
                    i + 1 < original.count && matches(original[i+1].words, framing)
            }
            return false
        }
        var reachable: Set<Int> = [0]
        for i in original.indices {
            let prev = reachable
            reachable.removeAll(keepingCapacity: true)
            if optional.contains(i) { reachable.formUnion(prev) }
            for j in prev where j < draft.count {
                let d = draft[j]
                if variants[i].contains(d.words) && endingOK(i,d.ending,d.words) { reachable.insert(j+1) }
            }
            if i == 2, let restart, restart.0 == draft[0].words && restart.1 == draft[0].ending { reachable.insert(1) }
            if reachable.isEmpty && !(i < 2 && restart != nil) { break }
        }
        if reachable.contains(draft.count) { return (true, "meaning_clause_evidence") }
        return (false, diagnostic(source: source, candidate: candidate))
    }

    private static func removingOneDe(_ original: String, gives topic: String) -> Bool {
        guard original.count == topic.count + 1, original.filter({ $0 == "的" }).count == 1,
              !original.hasPrefix("的"), !original.hasSuffix("的") else { return false }
        return original.replacingOccurrences(of: "的", with: "") == topic
    }

    /// Only reorder two already complete standalone questions with independent heads.
    /// Temporal ordering, anaphora, alternatives and shared turn-management remain ordered.
    private static func permitsIndependentReorder(_ a: [Clause], _ b: [Clause]) -> Bool {
        guard a.count == 2, b.count == 2, a[0].words != a[1].words,
              a[0].words == b[1].words, a[1].words == b[0].words else { return false }
        return (a+b).allSatisfy { questionEnd($0.ending) && question($0.words) &&
            !matches($0.words, linked) && matches($0.words, #"^[\p{Han}]{2,}(?:几点|多少钱|什么时候|在哪里|在哪儿|要多久)"#) }
    }

    // Logging an offset lets the caller locate the offending source evidence locally
    // without duplicating a user's words in telemetry or failure history.
    private static func diagnostic(source: String, candidate: String) -> String {
        let from = Array(source), to = Array(candidate)
        guard let p = from.indices.first(where: { $0 >= to.count || from[$0] != to[$0] }) else { return "meaning_novel_tail" }
        let guards = [("uncertainty",#"好像|可能|大概|估计|差不多|不确定|没看清|说不好|似乎|未必"#),
                      ("scope",#"只有|只要|如果|要是|除非|除了|否则|必须|不要|别|没有|不能|不是|没|不"#)]
        for (kind,expr) in guards {
            let regex = try! NSRegularExpression(pattern: expr)
            let span = NSRange(source.startIndex...,in:source)
            for m in regex.matches(in:source,range:span) {
                let cue = (source as NSString).substring(with:m.range)
                if !candidate.contains(cue) { return "meaning_\(kind)_at_\(m.range.location)_\(m.range.length)" }
            }
        }
        // Find a missing noun phrase even if a harmless filler was removed earlier.
        // Prefer a phrase immediately adjoining literal material that still matched,
        // so "老地方周末没人收" -> "周末没人收" locates 老地方.
        var removed = Set<Int>()
        for change in to.difference(from: from) {
            if case let .remove(offset, _, _) = change { removed.insert(offset) }
        }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = source
        tagger.setLanguage(.simplifiedChinese, range: source.startIndex..<source.endIndex)
        var choices: [(weight: Int, range: NSRange)] = []
        tagger.enumerateTags(in: source.startIndex..<source.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace,.omitPunctuation]) { tag, range in
            let text = String(source[range])
            guard tag == .noun || tag == .number || tag == .classifier,
                  !candidate.contains(text), !["这件事","件","事","个","我","话","人","下","两","一个","两个"].contains(text)
            else { return true }
            let lo = source.distance(from: source.startIndex, to: range.lowerBound)
            let hi = lo + text.count
            guard (lo..<hi).allSatisfy({ removed.contains($0) }) else { return true }
            var left = lo, right = hi
            while left > 0 && removed.contains(left-1) && from[left-1].isLetter && lo-left < 6 { left -= 1 }
            while right < from.count && removed.contains(right) && from[right].isLetter && right-hi < 6 { right += 1 }
            var kept = 0, pos = right
            while pos < from.count && !removed.contains(pos) && !punctuation.contains(from[pos]) && kept < 10 { kept += 1; pos += 1 }
            let length = right-left
            let weight = min(5,text.count)*2 + min(8,kept) - max(0,length-6)
            choices.append((weight,NSRange(location: String(from.prefix(left)).utf16.count, length: String(from[left..<right]).utf16.count)))
            return true
        }
        if let best = choices.max(by: { $0.weight < $1.weight }) { return "meaning_missing_object_at_\(best.range.location)_\(best.range.length)" }
        let offset = String(from.prefix(p)).utf16.count
        if from.count == to.count && from.sorted() == to.sorted() { return "meaning_order_or_role_at_\(offset)" }
        return "meaning_unaligned_clause_at_\(offset)"
    }
}

extension NaturalMeaningEvidence {
    private static func fields(_ pattern: String, _ string: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in:string,range:NSRange(string.startIndex...,in:string)) else { return nil }
        let text = string as NSString
        return (0..<m.numberOfRanges).map {
            let r=m.range(at:$0)
            return r.location == NSNotFound ? "" : text.substring(with:r)
        }
    }

    /// Replacing the object after an explicit self-correction is safe only when
    /// the speaker repeats the same governing modal and verb, and independently
    /// says what to do about the first object. Keep time, agency and beneficiary.
    static func correctedInstruction(source: String) -> String? {
        guard source.utf16.count <= 600, !matches(source,pairedSpeech), !matches(source,metalinguistic) else { return nil }
        let a=clauses(source)
        guard a.count == 4, a.prefix(3).allSatisfy({ comma($0.ending) }),
              matches(a[1].words,#"^(?:啊|哦|不对)?我(?:刚才)?(?:说|讲)(?:反|错)了$"#),
              let changed = fields(#"^(?:是|我(?:是说|说的是)|应该是)([\p{Han}]{2,8}?)(先不用|先别|先不要|暂时不用|暂时别|暂时不要|先不)(订|买|寄|退|发|取|送|换|拆|搬|交|印|留|签|装|洗)$"#,a[2].words),
              let retained=fields(#"^([\p{Han}]{2,8}?)(?:还是|仍然|仍|则)(?:按(?:之前|原来|原先|原定)的(?:来|办)|照旧|照常)$"#,a[3].words) else { return nil }
        let old=retained[1], new=changed[1], modal=changed[2], verb=changed[3]
        // Humans/recipients may be a subject of the fronted correction. Only
        // matched inanimate object classes, distinguished by a simple modifier,
        // can inherit the original syntactic role. All other repairs stay literal.
        let peerHeads=["饭","餐","票","单","件","袋","箱","盒","灯","纸","表","卡","册","瓶","椅","柜","杯"]
        guard old != new, old.count == new.count, old.count >= 2,
              peerHeads.contains(where:{ old.hasSuffix($0) && new.hasSuffix($0) }),
              !matches(old+new,#"的|给|寄|我|你|他|她|们|的|别|不|用|先|和|与|再|还|叫|让"#),
              a[0].words.hasSuffix(verb+old),
              let lastModal = a[0].words.range(of:modal,options:.backwards) else { return nil }
        let tail=String(a[0].words[lastModal.upperBound...])
        guard [verb+old,"帮我"+verb+old,"替我"+verb+old,"帮我们"+verb+old,"替我们"+verb+old].contains(tail) else { return nil }
        let head=String(a[0].words[..<lastModal.lowerBound])
        guard matches(head,#"^(?:(?:今天|明天|后天|今晚|明早|这次|这回|本周|下周|这个月|下个月|周[一二三四五六日天])(?:早上|上午|中午|下午|晚上)?[你您]?|[你您]?)$"#),
              a[3].ending == nil || a[3].ending == "。" else { return nil }
        return String(a[0].words.dropLast(old.count)) + new + "，" + a[3].words + (a[3].ending.map(String.init) ?? "")
    }

    /// Two framed direct questions license removal of the first-person
    /// introduction and its recap. Each question's remaining words must match.
    private static func yesNoForms(_ text: String) -> [String] {
        guard !matches(text,embedded), !matches(text,#"先|再|接着|后来|之后|以后|之前|下一步|依次|[他她它]|据说|说过|分别"#) else { return [] }
        if text.hasSuffix("吗") { return [text] }
        if let m=fields(#"^(.{1,45}?)(能|可)([\p{Han}]{1,6})不$"#,text), !matches(m[3],#"不|没|和|也|才|再|还"#) {
            return [m[1]+m[2]+m[3]+"吗"]
        }
        if let m=fields(#"^(.{0,40}?)(能不能|是不是|可不可以|会不会|要不要)(.{1,30})$"#,text) {
            let heads=["能不能":"能","是不是":"是","可不可以":"可以","会不会":"会","要不要":"要"]
            guard let head=heads[m[2]], !matches(m[3],#"能不能|是不是|可不可以|会不会|要不要"#) else { return [] }
            return [text,m[1]+head+m[3]+"吗"]
        }
        return []
    }
    private static func framedQuestions(_ a: [Clause]) -> [[String]] {
        guard a.count == 4, comma(a[0].ending), comma(a[1].ending) || questionEnd(a[1].ending),
              comma(a[2].ending) || questionEnd(a[2].ending),
              a[3].ending == nil || a[3].ending == "。",
              matches(a[0].words,#"^我(?:现在|其实|目前)?(?:主要|就|最)?想(?:知道|问|确认|弄清楚|搞清楚)的(?:就是|是)$"#),
              matches(a[3].words,#"^我(?:想(?:知道|问|确认|弄清楚|搞清楚)|关心)的(?:大概)?(?:就是|是)这(?:两点|两件事|两个问题)$"#),
              let right=trimPrefix(a[2].words,["然后","另外一个是","还有一个是","另外","还有"]),
              !matches(right,#"^(?:先|再|后来|他们|她们|这个|那个|它|这时|那时)"#) else { return [] }
        let first=yesNoForms(a[1].words), second=yesNoForms(right)
        guard !first.isEmpty, !second.isEmpty else { return [] }
        return [first,second]
    }

    /// A literal disfluency before an uncertainty clause may be removed. The
    /// synonym does not license a change of perceived object, time or speaker.
    private static func sensoryVariants(_ a: [Clause]) -> [String] {
        guard a.count >= 4, comma(a[0].ending), comma(a[1].ending), comma(a[2].ending),
              ["怎么说","怎么说呢","怎么讲呢"].contains(a[1].words),
              matches(a[0].words,#"^(?:我(?:说|听见|听到|闻到|发现)的(?:那个|那股|这个|那种)?).{0,14}(?:声|声音|香味|气味|味道|味)$"#),
              let cue=fields(#"^(我(?:也|还)?)(说不上来|说不准|拿不准|不确定)(是不是)(在|从)?(楼上|楼下|隔壁|东边|西边|南边|北边|楼梯间|门外|外面|里面|对面)$"#,a[2].words),
              a.dropFirst(3).contains(where:{ matches($0.words,#"我(?:又|还)?(?:听见|听到|闻到)"#) }),
              !a.contains(where:{ matches($0.words,#"明明知道|不想说|不能告诉|故意不说|不方便说"#) }) else { return [] }
        let left=a[0].words+(a[0].ending.map(String.init) ?? ""), right=a.dropFirst(3).map{$0.words+($0.ending.map(String.init) ?? "")}.joined()
        let stop=a[2].ending.map(String.init) ?? ""
        let positions=cue[4].isEmpty ? ["","在"] : [cue[4]]
        let qualifiers=[cue[2],"不知道","不确定"]
        return qualifiers.flatMap { qualifier in positions.map { pos in left+cue[1]+qualifier+cue[3]+pos+cue[5]+stop+right } }
    }

    /// Distinguish starting an operation successfully from failing after it has
    /// run for a while. Never infer a result from trying an arbitrary verb.
    private static func operationReport(_ a:[Clause]) -> [String] {
        guard a.count == 5, a.prefix(4).allSatisfy({comma($0.ending)}),
              ["怎么说呢","怎么讲呢","该怎么说呢"].contains(a[1].words),
              ["我说的是这个问题","我说的就是这个问题","我指的就是这个问题","这是我遇到的问题"].contains(a[4].words),
              let failure=fields(#"^(它|这台机器|这东西)(不是)(充不上|转不起来|亮不起来|启动不了|开不了机)$"#,a[2].words),
              let issue=trimPrefix(a[3].words,["就是","是","而是"]),
              let positive=fields(#"^(充|转|亮|启动|开机)(?:了)?(?:一会儿|一会|几秒钟?|几分钟)(?:自己|自动)?就(?:停|灭|断|关)(?:了|掉了|下来了)$"#,issue),
              ["充不上":"充","转不起来":"转","亮不起来":"亮","启动不了":"启动","开不了机":"开机"][failure[3]] == positive[1],
              !matches(a[0].words,#"可能|假如|如果|听说|以为|猜|试试看|要是|声称|声称|不确定|是不是"#),
              a[4].ending == nil || a[4].ending == "。" else { return [] }
        let stop=a[4].ending.map(String.init) ?? ""
        let lead=a[0].words + (a[0].ending.map(String.init) ?? "，")
        return [lead+a[2].words+"，"+issue+stop,lead+issue+stop]
    }

    static func evidencedRewrite(source:String) -> String? {
        guard (8...600).contains(source.utf16.count),!matches(source,pairedSpeech), !matches(source,metalinguistic) else { return nil }
        if let fixed=correctedInstruction(source:source) { return fixed }
        let a=clauses(source)
        let pair=framedQuestions(a)
        if pair.count==2 { return pair[0][0]+"？"+pair[1][0]+"？" }
        return sensoryVariants(a).first ?? operationReport(a).first
    }

    private static func witnessedForm(_ a:[Clause], source:String, candidate:String) -> Bool {
        if correctedInstruction(source:source) == candidate || operationReport(a).contains(candidate) || sensoryVariants(a).contains(candidate) { return true }
        let pair=framedQuestions(a), d=clauses(candidate)
        return pair.count==2 && d.count==2 && questionEnd(d[0].ending) && questionEnd(d[1].ending) &&
            pair[0].contains(d[0].words) && pair[1].contains(d[1].words)
    }
}
