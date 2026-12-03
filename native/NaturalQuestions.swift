import Foundation
import NaturalLanguage

/// A proof for changes to directly spoken questions. Unlike prose similarity,
/// every content span must still occur in its original question and order.
struct NaturalQuestions {
    private struct Item {
        var raw: String
        let key: String
        let display: String
        let terminal: String
    }
    private struct Reading {
        var items: [Item] = []
        var tail = ""
        var uncertainBoundary = false
    }
    private let original: Reading
    private let frame: String
    private let closing: String

    private static let opening = try! NSRegularExpression(pattern:
        #"^我(?:现在)?(?:主要)?(?:就想问(?:一下)?|是想打听一下|想问(?:一下)?(?:的是)?|想知道)(?!的(?:人|事|东西|问题))"#)
    private static let query = try! NSRegularExpression(pattern:
        #"谁|为什么|为何|什么时候|何时|怎么|如何|多少|多久|几点|哪(?:一天|天|个|位|里|儿)|是否|要不要|能不能|可不可以|[吗么]$"#)
    private static let ambiguous = try! NSRegularExpression(pattern:
        #"逐字|原样记录|原话|[#“”‘’「」『』《》〈〉\"'<>/\\@%{}\[\]`]|(?:[A-Za-z0-9_][,?;][A-Za-z0-9_])|谁都|谁也|谁就|谁便|不管|无论|不论|随便|不知道|不清楚|别问|不想问|不是问|告诉(?:我|你|他|她)|他问|她问|听说|据说"#)
    private static let whWord = try! NSRegularExpression(pattern: #"谁|为何|为什么|何时|什么时候|怎么|如何"#)
    private static let splitters = Set("，,。？?；;！!\n")
    private static let closingForCount = [
        2: ["我想问的是这两个", "我想问的是这两件事", "我想问的是这两个问题", "我想弄清楚的是这两件事", "我想弄清楚的是这两个事", "这两个问题我想弄清楚"],
        3: ["我想问的是这三个", "我想问的是这三个问题", "我想弄清楚的是这三件事", "我想弄清楚的是这三个事", "这三个问题我想弄清楚"]
    ]
    private static func found(_ pattern: NSRegularExpression, in text: String) -> Bool {
        pattern.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    // Timing plus “它” doesn't establish what the pronoun refers to. The
    // overt second question can establish a boundary, while the original
    // first subject, time clause and pronoun must all survive comparison.
    private static let questionDuringOperation = try! NSRegularExpression(pattern:
        #"^[这那](?:个|项)\s*[A-Za-z][A-Za-z0-9_ -]{0,40}\s*的(\p{Han}{1,4})[，,](?:就是)?\1的时候[，,]它为什么[^，,。！？；]{1,12}[，,]我还想(?:知道|问)"#)

    init?(_ source: String) {
        guard source.count <= 1500, Self.found(Self.query, in: source) || source.contains("吗"),
              !Self.found(Self.ambiguous, in: source) else { return nil }
        let ns = source as NSString
        let match = Self.opening.firstMatch(in: source, range: NSRange(location: 0, length: ns.length))
        frame = match.map { ns.substring(with: $0.range) } ?? ""
        var reading = Self.read(source, frame: frame, foldSpokenTopic: true)
        guard !reading.uncertainBoundary, (1...12).contains(reading.items.count) else { return nil }
        if frame.isEmpty && !source.contains("？") && !source.contains("?") {
            guard Self.found(Self.questionDuringOperation, in: source) || Self.parallelTopics(reading) else { return nil }
        }
        closing = Self.trim(reading.tail)
        if !closing.isEmpty {
            let confirmation = !frame.isEmpty && reading.items.count >= 2 && closing == "我想确认清楚"
            guard confirmation || Self.closingForCount[reading.items.count]?.contains(closing) == true else { return nil }
            reading.items[reading.items.count - 1].raw += reading.tail
        }
        original = reading
    }

    /// Two different named topics with the same wh-predicate, e.g.
    /// 字幕怎么调整，音量怎么调整, corroborate one another even without an
    /// outer ask or punctuation. Two bare occurrences of 谁 do not.
    private static func parallelTopics(_ reading: Reading) -> Bool {
        guard reading.items.count >= 2, trim(reading.tail).isEmpty else { return false }
        var topics = Set<String>(), predicate: String?
        for item in reading.items {
            let field = item.display as NSString
            guard !item.display.contains("，"),
                  let mark = whWord.firstMatch(in: item.display, range: NSRange(location: 0, length: field.length)),
                  mark.range.location > 0, field.substring(with: mark.range) != "谁" else { return false }
            let head = field.substring(to: mark.range.location)
            let rest = field.substring(from: mark.range.location)
            guard topics.insert(head).inserted, predicate == nil || predicate == rest else { return false }
            predicate = rest
        }
        return true
    }

    /// Strip only a known outer question frame. Embedded quotations,
    /// commands, uncertain reports and technical punctuation fail closed.
    private static func trim(_ string: String) -> String {
        string.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,。？?；;！!")))
    }
    /// Punctuation alone cannot turn a statement containing a wh-word into a
    /// question. For an unmarked fragment recognize only [nominal topic] +
    /// [wh-word] + [simple predicate], e.g. 图纸/谁/复核. The entire predicate
    /// must be accounted for; an embedded question followed by a statement
    /// (谁来签字/由小王决定) is outside this grammar.
    private static let venueQuestion = try! NSRegularExpression(pattern:
        #"^((?:(?!我|他|她|你|问|说|不|无|知道|考虑|认为|确定|提醒|猜|发现|决定|记得|清楚|听|取决|明白|看|管|是)\p{Han}){1,8})(?:是)?(?:到|在)(?:哪里|哪儿)(?:领|领取|取|取货|取票|办理)$"#)
    private static let classifierTopic = try! NSRegularExpression(pattern:
        #"^[这那](?:份|张|本|批|件|台|项)(?:(?!是|要|说|问|知道|负责|决定|由|不|需|能|可能|认为|谁)\p{Han}){1,7}$"#)
    private static let directSlots = [
        // Both noun and predicate remain in the comparison key. Restrict the
        // source to a question slot; “谁负责由经理决定” is a statement.
        #"^(?:(?:(?!我|你|他|她|谁|问|说|不)\p{Han}){1,6}(?:完(?:了)?|完(?:了)?以后|完(?:了)?之后|之后|以后))?(?:发|交|寄|送|转|递|还)给谁$"#,
        #"^(?:(?!我|他|她|你|问|说|不|无|知道|考虑|认为|确定|提醒|猜|发现|决定|记得|清楚|听|取决|明白|看|管|是)\p{Han}){1,8}几点(?:开始|结束|开门|关门|开放|打烊|出发|到站|发车|起飞|降落|集合|开场|入场|开馆|闭馆)$"#,
        #"^(?:(?:(?!如果|要是|问|知道|考虑|不确定|说|猜|不|没)\p{Han}){1,6}(?:之后|以后))?(?:我们|你们|我|你)?(?:要不要|能不能|可不可以)(?:重新|再|先)?(?:上传|下载|导出|导入|提交|登记|填写|付款|排队|预约|选文件|提供材料)$"#
    ].map { try! NSRegularExpression(pattern: $0) } + [venueQuestion]
    private static func isDirect(_ text: String) -> Bool {
        if text.hasSuffix("吗") { return true }
        if directSlots.contains(where: { found($0, in: text) }) { return true }
        let ns = text as NSString
        let marks = whWord.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard marks.count == 1, let mark = marks.first else { return false }
        var left = ns.substring(to: mark.range.location).trimmingCharacters(in: .whitespaces)
        left = left.replacingOccurrences(of: #"^(?:最后|最终|到底|究竟|具体|然后)"#, with: "", options: .regularExpression)
        if ns.substring(with: mark.range) == "谁", left.hasSuffix("由") || left.hasSuffix("是") { left.removeLast() }
        var right = ns.substring(from: NSMaxRange(mark.range)).trimmingCharacters(in: .whitespaces)
        guard right.count <= 12, left.count <= 32, !right.isEmpty else { return false }
        for aux in ["负责", "可以", "应该", "需要", "来", "能", "会"] where right.hasPrefix(aux) && right.count > aux.count {
            right = String(right.dropFirst(aux.count))
            break
        }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        func words(_ field: String) -> [(String, NLTag?)] {
            guard !field.isEmpty else { return [] }
            tagger.string = field
            let range = field.startIndex..<field.endIndex
            tagger.setLanguage(.simplifiedChinese, range: range)
            return tagger.tags(in: range, unit: .word, scheme: .lexicalClass, options: [.omitWhitespace]).map { (String(field[$1]), $0) }
        }
        let topic = words(left)
        // "产品的导入为什么会停" has a nominalized action before 为什么.
        // A finite verb elsewhere in the topic ("某人知道为什么…") is a
        // different construction and must not become a question boundary.
        let reason = ["为什么", "为何"].contains(ns.substring(with: mark.range))
        let nominalAction = reason && topic.count >= 3 && topic[topic.count-2].0 == "的" && topic.last?.1 == .verb
        let nominal = nominalAction ? topic.dropLast(2) : topic[...]
        guard (reason && left == "它") || found(classifierTopic, in: left) || nominal.allSatisfy({ word, tag in
            tag == .noun || tag == .number || ["这","那","这个","那个","该","份","个","项","批","张","件","次","的"].contains(word)
        }) else { return false }
        let verb = words(right)
        guard (1...2).contains(verb.count), verb.first?.1 == .verb else { return false }
        return verb.count == 1 || verb[1].1 == .noun || ["出","好","完","到","给"].contains(verb[1].0)
    }

    private static func read(_ text: String, frame: String, foldSpokenTopic: Bool = false) -> Reading {
        var answer = Reading()
        var pending = "", body = "", fields: [String] = []
        var display: [String] = []
        var pendingHardStop = false
        var afterFrame = false, afterConnector = false
        var pendingTopic: String?
        func finish(_ separator: String) {
            pending += body + separator
            var content = body.trimmingCharacters(in: .whitespacesAndNewlines)
            body = ""
            if !frame.isEmpty, answer.items.isEmpty, fields.isEmpty, !afterFrame, content.hasPrefix(frame) {
                content = String(content.dropFirst(frame.count)).trimmingCharacters(in: .whitespaces)
                afterFrame = true
            }
            if let topic = pendingTopic {
                // Only a complete repeated subject in the input licenses a
                // deletion. A prefix of another subject may be a separate
                // object (e.g. 通行证 / 通行证申请表).
                let range = NSRange(content.startIndex..., in: content)
                let slot = venueQuestion.firstMatch(in: content, range: range)
                if slot.map({ (content as NSString).substring(with: $0.range(at: 1)) }) != topic {
                    answer.uncertainBoundary = true
                }
                pendingTopic = nil
            }
            if foldSpokenTopic, !answer.items.isEmpty, fields.isEmpty, content.hasPrefix("还有那个"),
               content.count > 4, content.count <= 12, !found(query, in: content) {
                pendingTopic = String(content.dropFirst(4))
                return
            }
            if !answer.items.isEmpty, fields.isEmpty {
                for connector in ["我还想知道", "我还想问"] where content.hasPrefix(connector) {
                    let remainder = String(content.dropFirst(connector.count))
                    if isDirect(remainder) { content = remainder }
                    break
                }
            }
            // A standalone 还有 only connects two items. Never remove 还有谁,
            // 还有哪些 or a modal 就是 inside the question itself.
            if !answer.items.isEmpty, fields.isEmpty, content == "还有" {
                afterConnector = true
                return
            }
            if afterFrame, (frame.hasSuffix("的是") || frame == "我是想打听一下"), fields.isEmpty, content.hasPrefix("就是这"), found(query, in: content) {
                content = String(content.dropFirst(2))
            } else if afterConnector, content == "就是" {
                return
            }
            guard !content.isEmpty else { return }
            fields.append(fieldKey(content))
            display.append(content)
            guard found(query, in: content) else {
                if !separator.isEmpty && separator != "，" && separator != "," { pendingHardStop = true }
                return
            }
            // A clause that has punctuation as its only interrogative marker
            // cannot borrow a later question word. It remains subject to the
            // ordinary whole-utterance validation.
            let marked = separator == "？" || separator == "?"
            if pendingHardStop || (!marked && !isDirect(content)) { answer.uncertainBoundary = true }
            answer.items.append(Item(raw: pending, key: fields.joined(separator: "，"),
                                     display: display.joined(separator: "，"), terminal: separator))
            pendingHardStop = false; display = []
            pending = ""; fields = []; afterFrame = false; afterConnector = false
        }
        for character in text {
            if splitters.contains(character) { finish(String(character)) }
            else { body.append(character) }
        }
        finish("")
        answer.tail = pending
        return answer
    }

    /// Use the speaker's words, separately from the comparison keys. Only
    /// direct co-ordinated questions can acquire new question boundaries.
    var draft: String? {
        guard original.items.count >= 2 else { return nil }
        let result = original.items.map { $0.display + "？" }.joined()
        return accepts(result) ? result : nil
    }

    private static func fieldKey(_ field: String) -> String {
        // Whitespace within identifiers/English word sequences is significant.
        var key = field.replacingOccurrences(of: #"(?<=\p{Han}) +| +(?=\p{Han})"#, with: "", options: .regularExpression)
        if found(venueQuestion, in: field) {
            key = key.replacingOccurrences(of: #"(?:是)?(?:到|在)(?:哪里|哪儿)(?=(?:领|领取|取|取货|取票|办理)$)"#, with: "在哪里", options: .regularExpression)
        }
        key = key.replacingOccurrences(of: #"(?<=为什么会)停止$"#, with: "停", options: .regularExpression)
        key = key.replacingOccurrences(of: #"重新选择(?=\p{Han})"#, with: "重新选", options: .regularExpression)
        key = key.replacingOccurrences(of: #"完(?:了)?(?:以|之)?后"#, with: "完后", options: .regularExpression)
        // Only an explicit agent at the beginning has no preceding noun to
        // consume. E.g. 案由谁来复核 must never lose 由 from 案由.
        key = key.replacingOccurrences(of: #"^(最后|最终)?(?:是|由)谁来"#, with: "$1谁来", options: .regularExpression)
        return key
    }

    /// An optional positive agent marker may be *inserted* before the
    /// original 谁来. Never drop a source character from a topical noun.
    private static func matches(_ source: Item, _ target: Item) -> Bool {
        if source.key == target.key { return true }
        guard let who = source.key.range(of: "谁来"),
              who.lowerBound != source.key.startIndex, source.key[..<who.lowerBound].last != "由" else { return false }
        var explicit = source.key
        explicit.insert("由", at: who.lowerBound)
        return explicit == target.key
    }

    private func candidate(_ text: String) -> Reading? {
        guard !text.isEmpty, text.count <= 1500, !Self.found(Self.ambiguous, in: text),
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && !$0.properties.isWhitespace }) else { return nil }
        let parsed = Self.read(text, frame: frame)
        guard !parsed.uncertainBoundary else { return nil }
        return parsed
    }

    func accepts(_ text: String) -> Bool {
        guard let proposal = candidate(text), proposal.items.count == original.items.count,
              zip(original.items, proposal.items).allSatisfy({ Self.matches($0, $1) }) else { return false }
        // An explicit assertion stop cannot replace a source question/pause
        // just because both clauses contain a question word.
        if zip(original.items, proposal.items).contains(where: { before, after in
            ["。", ".", "!", "！"].contains(after.terminal) && before.terminal != after.terminal
        }) { return false }
        let hasQuestionMark: (Item) -> Bool = { $0.terminal == "？" || $0.terminal == "?" }
        if original.items.filter(hasQuestionMark).count >= 2, !proposal.items.contains(where: hasQuestionMark) { return false }
        let tail = Self.trim(proposal.tail)
        return tail.isEmpty || tail == closing
    }

    /// Punctuation alone can turn a statement into a question, even if the
    /// total number of question marks is unchanged. Locate every mark at
    /// the same character offset in the two sets of original words.
    static func reinterpretsUnmarkedClause(_ source: String, _ candidate: String) -> Bool {
        guard source != candidate, source.contains(where: isQuestionMark) || candidate.contains(where: isQuestionMark),
              source.range(of: #"\p{Han}"#, options: .regularExpression) != nil,
              source.range(of: #"[“”‘’「」『』《》〈〉"'<>/\\@#%{}\[\]`]|[A-Za-z0-9_][?][A-Za-z0-9_]"#, options: .regularExpression) == nil else { return false }

        func projection(_ text: String) -> (words: String, clauses: [Int: String], marks: Set<Int>) {
            var words = "", clause = "", clauses: [Int: String] = [:], marks = Set<Int>(), offset = 0
            for ch in text {
                if splitters.contains(ch) || ch == "." {
                    if !clause.isEmpty { clauses[offset] = clause; clause = "" }
                    if isQuestionMark(ch) { marks.insert(offset) }
                } else if !ch.isWhitespace {
                    words.append(ch); clause.append(ch); offset += 1
                }
            }
            if !clause.isEmpty { clauses[offset] = clause }
            return (words, clauses, marks)
        }
        let before = projection(source), after = projection(candidate)
        guard before.words == after.words, before.marks != after.marks else { return false }
        if !before.marks.isSubset(of: after.marks) { return true }
        return after.marks.subtracting(before.marks).contains { location in
            guard let clause = before.clauses[location], !found(ambiguous, in: clause) else { return true }
            if isDirect(clause) { return false }
            let range = NSRange(clause.startIndex..., in: clause)
            guard let frame = opening.firstMatch(in: clause, range: range) else { return true }
            return !isDirect((clause as NSString).substring(from: NSMaxRange(frame.range)))
        }
    }

    private static func isQuestionMark(_ character: Character) -> Bool {
        character == "?" || character == "？"
    }

    /// The legacy lattice ignores punctuation. It must not independently
    /// authorize reinterpreting an unframed relative clause as several
    /// questions, or removing their boundaries, solely because words match.
    static func requiresBoundaryProof(_ source: String, _ candidate: String) -> Bool {
        let marks: (String) -> Int = { $0.reduce(0) { $0 + ($1 == "？" || $1 == "?" ? 1 : 0) } }
        guard marks(source) != marks(candidate),
              whWord.numberOfMatches(in: source, range: NSRange(source.startIndex..., in: source)) >= 2 else { return false }
        let words: (String) -> String = { String($0.filter { !splitters.contains($0) && !$0.isWhitespace }) }
        return words(source) == words(candidate)
    }

    /// Without a boundary between two overt questions, a repetition such as
    /// 谁复核谁签字 can instead assert that the same person does both jobs.
    func collapsesQuestions(_ text: String) -> Bool {
        guard original.items.count > 1 else { return false }
        let proposal = Self.read(text, frame: frame)
        guard proposal.items.count < original.items.count || proposal.uncertainBoundary else { return false }
        let source = original.items.map(\.raw).joined()
        let textOnly: (String) -> String = { String($0.filter { !Self.splitters.contains($0) && !$0.isWhitespace }) }
        return textOnly(source) == textOnly(text)
    }

    /// Only borrow complete, independently certified questions. Rebuild in
    /// source order. Missing, answered or changed items remain source text.
    func recovering(_ text: String) -> (text: String, restored: Int)? {
        guard original.items.count >= 2, let proposal = candidate(text), !proposal.items.isEmpty,
              Set(original.items.map(\.key)).count == original.items.count else { return nil }
        var fragments: [String] = [], lastPosition = -1, restored = 0, adopted = false
        for (index, item) in original.items.enumerated() {
            let positions = proposal.items.indices.filter { Self.matches(item, proposal.items[$0]) }
            if positions.count == 1, let position = positions.first {
                guard position > lastPosition else { return nil }
                let piece = proposal.items[position]
                // A comma is a usable boundary only when followed by another
                // independently recognized question in the candidate.
                let leadsToAnotherQuestion = position + 1 < proposal.items.count && (piece.terminal == "，" || piece.terminal == ",")
                if piece.terminal == "？" || piece.terminal == "?" || leadsToAnotherQuestion {
                    var raw = piece.raw
                    if index == original.items.count - 1, !closing.isEmpty, Self.trim(proposal.tail) == closing { raw += proposal.tail }
                    fragments.append(raw)
                    adopted = adopted || raw != item.raw
                    lastPosition = position
                    continue
                }
            }
            fragments.append(item.raw); restored += 1
        }
        guard adopted, restored > 0 else { return nil }
        let result = fragments.joined()
        guard accepts(result) else { return nil }
        return (result, restored)
    }
}
