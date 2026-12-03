import Foundation
import NaturalLanguage

/// Composes a clean version from the speaker's clauses. Content comes from
/// the source; only closed grammatical frames may be rewritten. Each rule
/// retains its subject, modifiers and complement unless the complement is
/// repeated verbatim by the speaker.
enum NaturalSourceComposition {
    private struct Clause {
        var words: String
        var stop: String
    }

    private static let separators = Set("，,。！？；!?;")
    private static let commas = ["，", ","]
    private static let literal = try! NSRegularExpression(pattern:
        #"[“”‘’「」『』《》〈〉"'<>/\x5c@{}\[\x5d`\n]|逐字|照原样|照抄|原话|前一句|后一句|上一句|下一句|前半句|后半句|(?:再|重新)说一遍|(?:说|念|读|写|讲)[了过]?两遍|为了强调"#)

    private static func capture(_ pattern: String, _ value: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let result = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) else { return nil }
        let text = value as NSString
        return (0..<result.numberOfRanges).map {
            result.range(at: $0).location == NSNotFound ? "" : text.substring(with: result.range(at: $0))
        }
    }

    private static func split(_ text: String) -> [Clause]? {
        var result = [Clause](), words = ""
        for char in text {
            if separators.contains(char) {
                guard !words.isEmpty else { return nil }
                result.append(Clause(words: words, stop: String(char)))
                words = ""
            } else { words.append(char) }
        }
        if !words.isEmpty { result.append(Clause(words: words, stop: "")) }
        return result
    }

    static func rewrite(_ source: String) -> String? {
        guard (8...1500).contains(source.count),
              literal.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) == nil,
              var clauses = split(source), (2...64).contains(clauses.count) else { return nil }
        if let list = composeQuestions(clauses) { return list }
        mergeConditional(&clauses)
        clarifyFalseStart(&clauses)
        removeRestarts(&clauses)
        compressRestatement(&clauses)
        editFrames(&clauses)
        let result = clauses.map { $0.words + $0.stop }.joined()
        return result == source || result.isEmpty ? nil : result
    }

    // Two explicit slots and a reference to *those same two* can introduce a
    // list. Retain any opening topic; never turn embedded speech into questions.
    private static func composeQuestions(_ input: [Clause]) -> String? {
        guard (4...9).contains(input.count),
              commas.contains(input[0].stop),
              let introduction = capture(#"^(.{0,24}?)(?:有)?(?:两件事|两个问题|两点)(?:我)?(?:还)?(?:想问(?:一下)?|想确认(?:一下)?|没(?:弄|搞)?明白|不(?:太)?清楚)$"#, input[0].words),
              (input[0].words.hasPrefix("我有") || input[0].words.hasPrefix("我还") ||
               capture(#"(?:两件事|两个问题|两点)我"#, input[0].words) != nil),
              capture(#"说|告诉|提到|听说|以为|假设|写|念|原来|以前|当时|那时|曾经|以为|如果|只要"#, introduction[1]) == nil,
              let closing = input.last,
              capture(#"^(?:我(?:主要|最|还)?(?:没(?:弄|搞)?明白|想(?:问|知道|弄清楚|确认)|不(?:太)?清楚)的(?:就是|是)这(?:两个(?:问题|事)?|两件事|两点)|这(?:就是|是)我想问的两(?:个问题|件事|点))$"#, closing.words) != nil else { return nil }
        var fields = [String](), continuing = ""
        for c in input.dropFirst().dropLast() {
            if ["这是一个","这是第一个","这个是一个","这是第一件事"].contains(c.words) {
                guard fields.isEmpty, !continuing.isEmpty else { return nil }
                fields.append(continuing); continuing = ""; continue
            }
            if let m = capture(#"^(?:再有一个(?:是|就是)|另外一个(?:是|就是)|第二个(?:是|就是)|还有(?:一个(?:是|就是)|就是)?)(.+)$"#, c.words) {
                if !continuing.isEmpty { fields.append(continuing); continuing = "" }
                guard fields.count == 1 else { return nil }
                continuing = m[1]; continue
            }
            // An unmarked extra clause could change how many questions the
            // count refers to. In that case don't remove either frame.
            guard continuing.isEmpty else { return nil }
            continuing = c.words
        }
        if !continuing.isEmpty { fields.append(continuing) }
        guard fields.count == 2, fields.allSatisfy(isDirectQuestion) else { return nil }
        let topic = introduction[1]
        let lead = topic.isEmpty || topic == "我" ? "" : topic + "有两个问题："
        return lead + fields.joined(separator: "？") + "？"
    }

    private static func isDirectQuestion(_ words: String) -> Bool {
        guard capture(#"说|写|问|记得|知道|明白|清楚|确定|要看|取决|由.{0,20}(?:定|选)|随便|不管|无论|谁都|谁也|的办法|的方法|的时候|的地方|的事|了没$|都(?:行|可以)|[：:]"#, words) == nil else { return false }
        return words.hasSuffix("吗") || capture(#"(?:哪(?:儿|里|天|个|位)|几(?:张|天|个|点|次|页)|多少|多久|是谁|给谁|怎么办)$"#, words) != nil
    }

    // “能用就坐电梯上去，能用的话就坐电梯” restates a single decision.
    // Require an identical condition and action; any extra words in the
    // first action must be a directional complement, not another object.
    private static func mergeConditional(_ clauses: inout [Clause]) {
        guard clauses.count >= 2, commas.contains(clauses[0].stop),
              let m = capture(#"^((?:如果|要是)?)(.{1,14}?)(能(?:够)?|可以)([\p{Han}]{1,3}?)(咱们|我们|你们|他们|她们|我|你|他|她)?(就|才)([\p{Han}]{2,20})$"#, clauses[0].words),
              capture(#"不|没|说|听|以为|认为|相信|估计|觉得|知道|猜|希望|但|才|条件|反正|而且"#, m[2]) == nil,
              nominalTopic(m[2]),
              let n = capture(#"^(.+?)的话(就|才)([\p{Han}]{2,20})$"#, clauses[1].words),
              n[1] == m[3] + m[4], n[2] == m[6], m[7].hasPrefix(n[3]),
              ["", "上去", "下来", "上来", "下去", "过去", "过来", "回去", "回来", "出去", "进来"].contains(String(m[7].dropFirst(n[3].count))) else { return }
        let antecedent = m[1].isEmpty ? "如果" : m[1]
        clauses[0] = Clause(words: antecedent + m[2] + m[3] + m[4] + "，" + m[5] + m[6] + m[7], stop: clauses[1].stop)
        clauses.remove(at: 1)
    }

    // The final instruction must be explicitly introduced as a correction.
    // Retain the old action as an acknowledged false start; dropping it could
    // also drop a recipient, deadline, or object that the correction assumes.
    private static func clarifyFalseStart(_ clauses: inout [Clause]) {
        guard clauses.count >= 4, commas.contains(clauses[0].stop),
              ["等下", "等一下", "等等", "等会儿"].contains(clauses[1].words),
              ["说快了","我说快了","我说错了"].contains(clauses[2].words),
              let n = capture(#"^我是想让你(.+)$"#, clauses[3].words),
              let m = capture(#"^(.{1,12}?)((?:麻烦|请你).+)$"#, clauses[0].words),
              nominalTopic(m[1]), commas.contains(clauses[1].stop), commas.contains(clauses[2].stop) else { return }
        let correction = clauses[2].words.contains("错") ? "说错了" : "说快了"
        clauses[0] = Clause(words: m[1] + "的事，刚才" + m[2] + "，是我" + correction, stop: "。")
        clauses[1] = Clause(words: "我的意思是请你" + n[1], stop: clauses[3].stop)
        clauses.removeSubrange(2...3)
    }

    // A sentence ending in a noun can still be a complete assertion (“房契是资产”).
    // For an unqualified head require a single noun. A relative clause is safe
    // only when its whole noun phrase, including its modifiers, resumes next.
    private static func nominalTopic(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 24, capture(#"不|没|才|只|和|或|但|是|属于|被|听说|说过|讲过|觉得|认为|确实|已经|肯定|可能|有|归|仍|依然"#, text) == nil else { return false }
        var head = text
        if let m = capture(#"^[这那](?:个|张|件|台|把|份|支|面|辆|本|块|盏|排|条|扇|批)(.+)$"#, text) {
            head = m[1]
            if let last = head.range(of: "的", options: .backwards) {
                let relative = String(head[..<last.lowerBound])
                // A noun followed by a main verb can be a complete assertion,
                // e.g. 这本书抄了叔叔的小说. Only accept spatial modifiers
                // which start directly after the classifier.
                guard capture(#"^(?:靠|挨|临|在|放在|挂在|贴在|摆在|朝向|面朝|对着|靠近)[\p{Han}]{1,8}$"#, relative) != nil else { return false }
                head = String(head[last.upperBound...])
            }
        }
        guard !head.isEmpty else { return false }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = head
        tagger.setLanguage(.simplifiedChinese, range: head.startIndex..<head.endIndex)
        let (tag, span) = tagger.tag(at: head.startIndex, unit: .word, scheme: .lexicalClass)
        return tag == .noun && span == head.startIndex..<head.endIndex
    }

    private static let topicIntro = #"^我(?:就|先|想)?(?:跟你|和你|给你)(?:说|讲)(?:一下|一下子|说|讲)?(?:啊|呀)?(.+?)(?:那个事|这件事|这个事|的事)?$"#
    private static let restatedTopic = #"^(?:我(?:说|讲)的(?:就是|是)|我是说|我说|我想说的是|我的意思是)(.{2,16}?)[啊呢呀]?$"#
    private static let finiteStart = #"^(?:有|是|要|才|已经|还|昨天|今天|明天|刚才|一直|我(?:昨天|刚才|今天|昨晚|想|打算|已经)|能不能|怎么|别|不能|需要|一定|可能|好像|似乎|先)"#

    private static func isNominalModifier(_ text: String) -> Bool {
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = text
        tagger.setLanguage(.simplifiedChinese, range: text.startIndex..<text.endIndex)
        let (tag, span) = tagger.tag(at: text.startIndex, unit: .word, scheme: .lexicalClass)
        if span == text.startIndex..<text.endIndex, tag == .noun || tag == .verb { return true }
        return ["收件","寄件","发件"].contains(text)
    }

    private static func removeRestarts(_ clauses: inout [Clause]) {
        guard clauses.count > 1 else { return }
        let first = clauses[0].words, second = clauses[1].words
        if commas.contains(clauses[0].stop), let intro = capture(topicIntro, first), (2...24).contains(intro[1].count) {
            let topic = intro[1]
            if nominalTopic(topic), second.hasPrefix(topic), capture(finiteStart, String(second.dropFirst(topic.count))) != nil,
               !first.contains("想"), let head = first.range(of: topic) {
                // Preserve mentions of an earlier speech event or a contrast
                // that depends on the introductory speech frame.
                let whole = clauses.dropFirst().map(\.words).joined()
                if capture(#"我.{0,4}(?:没说|不说|说过|说的|讲过)|你.{0,4}(?:没听|说过)|说了几次|说谎|说|讲|告诉|告知|透露|转告|外传|保密"#, whole) == nil {
                    // Keep the original speaker, addressee and speech verb.
                    // Only move the repeated topic to its full following clause.
                    clauses[0].words = String(first[..<head.lowerBound]).replacingOccurrences(
                        of: #"[啊呀]$"#, with: "", options: .regularExpression)
                }
            } else if second == "就是" + topic, clauses.count >= 3, nominalTopic(topic) {
                clauses[0].stop = "："
                clauses.remove(at: 1)
            }
        }

        guard clauses.count >= 3, commas.contains(clauses[0].stop), commas.contains(clauses[1].stop),
              let m = capture(restatedTopic, clauses[1].words) else { return }
        // 的 may be a possessive, so never remove it from the retained wording.
        // Both phrases must name the same topic after the single grammar change.
        let firstTopic = clauses[0].words.replacingOccurrences(of: #"[啊呢呀]$"#, with: "", options: .regularExpression)
        let secondTopic = m[1]
        guard let concrete = capture(#"^(.{1,8}?)(地址|位置|颜色|日期|时间|提醒|通知|名字|名称|型号|尺寸|款式|费用|价格|格式|数量|顺序|材料|流程|方法)$"#, secondTopic),
              firstTopic == secondTopic || firstTopic == concrete[1] + "的" + concrete[2],
              isNominalModifier(concrete[1]) else { return }
        clauses[0] = Clause(words: secondTopic, stop: "，")
        clauses.remove(at: 1)
        if clauses[1].words.hasPrefix("这个"), capture(#"^(?:能不能|可不可以|要不要|是不是)"#, String(clauses[1].words.dropFirst(2))) != nil {
            clauses[1].words = secondTopic + clauses[1].words.dropFirst(2)
            clauses.removeFirst()
        }
    }

    // An explicit restatement may repeat the same complete predicate on a
    // more precise object (“样品我想留着，就是样品的外盒我想留着”).
    // Preserve both noun phrases including genitives. The shared first-person
    // predicate stays on the first clause; the second specifies its object.
    private static func compressRestatement(_ clauses: inout [Clause]) {
        for i in clauses.indices.dropFirst() where commas.contains(clauses[i - 1].stop) {
            let left = clauses[i - 1].words
            guard let a = capture(#"^(.{1,14}?)(我(?:们)?(?:想|希望|打算|要|会|准备|打算|已经)(.{1,12}))$"#, left),
                  nominalTopic(a[1]),
                  let b = capture(#"^(?:就是|我是说|我的意思是)(.+)$"#, clauses[i].words),
                  b[1].hasPrefix(a[1] + "的"), b[1].hasSuffix(a[2]) else { continue }
            let refined = String(b[1].dropLast(a[2].count))
            let modifier = String(refined.dropFirst(a[1].count + 1))
            guard nominalTopic(modifier) else { continue }
            clauses[i].words = "具体是" + refined
        }
    }

    private static func editFrames(_ clauses: inout [Clause]) {
        guard clauses.count >= 2 else { return }
        // Standalone filler is safe only between pieces of the speaker's own
        // turn. A token in quoted or reported speech can be what someone said.
        // Keep the punctuation after removal; don't join two separate sentences.
        let discourse = ["怎么说呢","该怎么说呢","怎么讲呢"]
        if discourse.contains(clauses[0].words), commas.contains(clauses[0].stop),
           !clauses.dropFirst().contains(where: { capture(#"这个词|这句话|这句|这个字|我的回答|答案|写法|这.{0,2}说法|意思|引号"#, $0.words) != nil }) {
            clauses.removeFirst()
        }
        // Remove a delimited hesitation between complete first-person speech,
        // never a reply, a quoted “嗯”, or an instruction about the hesitation.
        if clauses.count >= 3 {
            for i in (1..<(clauses.count - 1)).reversed() {
                if ["怎么说呢","该怎么说呢","怎么讲呢"].contains(clauses[i].words),
                   commas.contains(clauses[i - 1].stop), commas.contains(clauses[i].stop),
                   clauses[i - 1].words.hasPrefix("我"),
                   capture(#"问|说|讲|念|写|答案|回答|听|读|告诉|希望|需要|想知道"#, clauses[i - 1].words) == nil,
                   capture(#"^(?:我|就是我|反正我|其实我|总之我)"#, clauses[i + 1].words) != nil,
                   capture(#"原词|这个词|这句话|这个字|我的回答|答案|写法|意思|引号"#, clauses[i + 1].words) == nil {
                    clauses.remove(at: i)
                }
            }
        }
        guard clauses.count >= 2 else { return }
        for i in clauses.indices.dropFirst() where commas.contains(clauses[i - 1].stop) {
            let before = clauses[i - 1].words, now = clauses[i].words
            if i + 1 < clauses.count, commas.contains(clauses[i].stop),
               let m = capture(#"^(我(?:刚才)?(?:说|讲)的)(.{2,12}?)[啊呢呀]?$"#, now),
               before.hasSuffix(m[2]), clauses[i + 1].words.hasPrefix("是"),
               capture(#"^是(?:指|说|让|要|.{1,8}先(?:别|不))"#, clauses[i + 1].words) != nil {
                // The definition remains attached to its original term and
                // speaker. Only the repeated topic and the copula change form.
                clauses[i].words = m[1] + m[2] + (clauses[i + 1].words.hasPrefix("是指") ? "是" : "是指")
                clauses[i].stop = ""
                clauses[i + 1].words.removeFirst()
            }
            // Keep both independent qualifications. In particular, plain
            // “像” can be a different predicate; only fold an explicitly
            // repeated hedge, next to an explicit expression of uncertainty.
            if i + 1 < clauses.count, ["有点像","有一点像"].contains(now),
               capture(#"^(?:像是(?:有点|有一点)|有点像|有一点像)[\p{Han}]{1,12}$"#, before) != nil,
               capture(#"不|没|别|却|但|某种|谁|什么|哪个|不是"#, before) == nil,
               capture(#"^我(?:也|还)?(?:说不好|说不准|不确定|没法确定)$"#, clauses[i + 1].words) != nil {
                clauses[i].words = ""
                clauses[i].stop = ""
            }
        }
        // A late new topic, after an explicitly closed aside, is its own
        // sentence. Both clauses keep their complete spoken content.
        for i in clauses.indices.dropFirst() where commas.contains(clauses[i - 1].stop) {
            if capture(#"^我(?:也|还)?(?:说不好|说不准|不确定|没法确定)$"#, clauses[i - 1].words) != nil,
               capture(#"^(?:至于|另外|隔壁|另一|旁边|至于|而且|除此之外)"#, clauses[i].words) != nil {
                clauses[i - 1].stop = "。"
            }
        }
    }
}
