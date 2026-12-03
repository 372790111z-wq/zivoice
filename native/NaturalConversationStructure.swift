import Foundation

/// Edit ASR clauses using their relation to their neighbors. Every ordinary
/// clause stays in source order, including the explanation after a set of
/// questions, and a correction must retain the expression it qualifies.
enum NaturalConversationStructure {
    private struct Part {
        var text: String
        var stop: String
    }
    private static let stops = Set("，,。；;！？!?")
    private static let pauses = Set(["，", ","])
    private static let fillers = ["怎么说呢", "怎么讲呢", "怎么说", "该怎么说呢"]
    private static let wording = #"“|”|「|」|『|』|《|》|[‘’"<>\n]|原话|原样|逐字|这个字|这个词|几个字|这句|这段话|读法|引号|念出来|照着读|对话里|重复了|重复两遍|说了两遍|前一句|不是口头禅"#

    private static func match(_ text: String, _ expression: String) -> [String]? {
        guard let m = (try? NSRegularExpression(pattern: expression))?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let ns = text as NSString
        return (0..<m.numberOfRanges).map {
            let r = m.range(at: $0)
            return r.location == NSNotFound ? "" : ns.substring(with: r)
        }
    }

    static func edit(_ source: String) -> String {
        guard (12...1400).contains(source.count), match(source, wording) == nil else { return source }
        var parts = [Part](), words = ""
        for c in source {
            if stops.contains(c) {
                guard !words.isEmpty else { return source }
                parts.append(Part(text: words, stop: String(c))); words = ""
            } else { words.append(c) }
        }
        if !words.isEmpty { parts.append(Part(text: words, stop: "")) }
        guard (2...35).contains(parts.count) else { return source }

        // "如果 X 的话，X 就 Y": the same explicit condition governs Y.
        // Keep the condition and the entire consequent in their own positions.
        for i in 1..<parts.count where pauses.contains(parts[i - 1].stop) {
            guard let cond = match(parts[i - 1].text, #"^(如果|要是|假如|倘若|只有|只要)(.{2,18}?)(?:的话)?$"#),
                  parts[i].text.hasPrefix(cond[2]),
                  match(String(parts[i].text.dropFirst(cond[2].count)), #"^(?:那就|那才|就|才)(?!是说|叫作)"#) != nil else { continue }
            parts[i - 1].text = cond[1] + cond[2]
            parts[i].text.removeFirst(cond[2].count)
        }

        // Preserve the subject of a hesitation. A real "how should I say
        // this?" and speech quoted by another speaker are not optional.
        if parts.count >= 3 {
            for i in (1..<(parts.count - 1)).reversed() {
                let before = parts[i - 1].text, after = parts[i + 1].text
                guard pauses.contains(parts[i-1].stop), pauses.contains(parts[i].stop),
                      fillers.contains(parts[i].text),
                      match(before, #"问|回答|原话|学|教|示范|练习|翻译|读|念|用词|措辞|想知道|不知道|怎么|该说|能说|要说|应该|示意|让我|让你|要我|叫我|写|会说|不能说|不说"#) == nil,
                      match(before, #"^(?:我(?:刚才|上次|昨天|之前|说的|提的)|[这那](?:个|件|张|本|台|段|批|些|位))"#) != nil,
                      match(after, #"^(?:我也(?:不确定|说不准|说不上来|不知道)|[这那它他她]不是|它(?:有|会|还|好像))"#) != nil else { continue }
                parts.remove(at: i)
            }
        }
        if let qs = framedQuestions(parts) { return qs }
        return parts.map { $0.text + $0.stop }.joined()
    }

    /// The speaker explicitly frames two questions. Render each with its own
    /// punctuation, and keep every subsequent real-world purpose or condition.
    private static func framedQuestions(_ parts: [Part]) -> String? {
        guard parts.count >= 3, let intro = match(parts[0].text,
            #"^(.*?)(?:我(?:现在|这次)?(?:主要|就是|就)?(?:有两(?:个|件)(?:事|问题)想问|(?:想知道|想问|想弄清楚|想确认)的(?:就是|是)))$"#),
            pauses.contains(parts[0].stop),
            (intro[1].isEmpty || intro[1].hasPrefix("这次")),
            match(intro[1], #"不|没|问|说|听|假如|要是|如果|告诉|知道|替|代|编|假装|请|让我|以为|觉得|认为"#) == nil,
            match(parts.map(\.text).joined(), #"原样|并不想问|不要问|别问|不用回答|他说|她说|别人问|谁问|有没有问|被问|不是问|不用问|不再问|原来|以前|一度|当时|原本|再说一遍"#) == nil else { return nil }
        // Preserve independent clauses before/after the questions; reposition
        // only the grammatical opening and the two unqualified list markers.
        var questions = [String](), after = [Part]()
        for p in parts.dropFirst() {
            var w = p.text
            if ["这是一个","这是其一","一个是这个","这个是一个","这是第一件","第一是这个"].contains(w), questions.count == 1 { continue }
            if questions.count == 2 {
                if match(w,#"^我(?:主要)?(?:想知道|想问|想确认|想弄清楚)的(?:大概|差不多)?(?:也)?(?:就是|是)这(?:两点|两个问题|两件事)$"#) != nil {
                    guard p.text == parts.last?.text else { return nil }
                    // "大概" can qualify the count even when the facts are exact.
                    // Carry explicit approximation in the introduction.
                    if match(w, #"大概|差不多"#) != nil {
                        after.append(Part(text: "我想知道的大概就是这两点", stop: p.stop))
                    }
                } else { after.append(p) }
                continue
            }
            if questions.count == 1 {
                for connective in ["另外一个是","还有一个是","还有就是","第二个是","再有一个是","然后","另外"] where w.hasPrefix(connective) {
                    w.removeFirst(connective.count);break
                }
            }
            guard match(w,#"知道|明白|不管|无论|取决于|听说|问过|再问|还没问|问我|告诉|有谁都|谁也|什么都|有没有人问|的办法|怎么也|也不知道|说"#) == nil,
                  match(w,#"吗$|(?:能|行|对|好|可|得)不$|能不能|要不要|可不可以|会不会|有没有|是不是|哪(?:里|儿|个|天)|几(?:点|个|张|天)|多少|怎么|为什么|给谁|是谁|多久"#) != nil else { return nil }
            if let m = match(w, #"^(.+?)(能|行|对|好|可|得)不$"#) { w = m[1] + m[2] + "吗" }
            questions.append(w)
        }
        guard questions.count == 2 else { return nil }
        let topic = intro[1].isEmpty ? "" : parts[0].text + "："
        return topic + questions.joined(separator:"？") + "？" + after.map { $0.text + $0.stop }.joined()
    }
}
