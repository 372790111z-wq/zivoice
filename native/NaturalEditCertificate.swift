import Foundation

/// Compare ordered, source-grounded clauses. A transformation can change how an
/// event is expressed, but its actors, complements and qualifications remain text
/// in the comparison; an unmatched token never earns credit by appearing elsewhere.
enum NaturalEditCertificate {
    struct Rule {
        let regex: NSRegularExpression
        let replacement: String
        init(_ pattern: String, _ replacement: String) {
            regex = try! NSRegularExpression(pattern: pattern)
            self.replacement = replacement
        }
        func apply(_ value: String) -> String {
            regex.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value),
                                           withTemplate: replacement)
        }
    }

    struct Clause: Equatable {
        var text: String
        var question: Bool
        var joinsNext: Bool = false
        var guardedBreak = false
        var markedQuestion = false
        /// Set when a first-person question frame was removed in front of
        /// this direct question. A candidate may drop such a frame, but may
        /// not introduce one the source lacked ("想问他…" names an addressee).
        var framed = false
        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.text == rhs.text && lhs.question == rhs.question && lhs.guardedBreak == rhs.guardedBreak
        }
    }
    // Do not regularize numbers, identifiers, quotations, deliberate repetitions,
    // or text that talks about its own wording.
    private static let literal = #"[“”‘’「」『』《》\x22\x27\x60<>【】\[\]]|一字不|一字也|原样|逐字|字面|台词|用词|原话|强调|反复|(?:说|念|读|拨|敲).{0,7}(?:两遍|三遍|几遍|两次|三次|几次)|字眼|这几个字|口号|意思相反|标题|叫做|名称"#
    private static let breaks = Set("，,。；;！？!?：:\n")
    // Each rewrite is directional into a shared spelling of the *same* operator.
    // Prefixes, subjects, negation, time and all arguments remain in place.
    private static let rules = [
        Rule(#"(?:以前|之前)(?=再|先|记得|要|请|别|就|还|我|你|他|她|咱|我们|$)"#, "之前"),
        Rule(#"(?:以后|之后)(?=再|才能|才|还|就|我|你|他|她|咱|我们|能|可以|$)"#, "之后"),
        Rule(#"的时候|的时侯"#, "时"),
        Rule(#"那会儿|那时候"#, "那时"),
        Rule(#"要是|假如"#, "如果"),
        Rule(#"总是(?=往|会|在|要|有|掉|响|停|动|亮|忘)"#, "总"),
        Rule(#"^不要(?=把|让|再|替|帮|碰|动|开|拿|关|放|发|改|急|给|往)"#, "别"),
        Rule(#"不(?:是)?(?:特别|太)确定"#, "不太确定"),
        Rule(#"没有(?=看到|看见|听到|听见|闻到|摸到|感觉到|想过|决定|答应|收到|找到|准备好)"#, "没"),
        Rule(#"(我刚|我才|我没|他没|她没|没有|刚刚)看见"#, "$1看到"),
        Rule(#"(我刚|我才|我没|他没|她没|没有|刚刚)听见"#, "$1听到"),
        Rule(#"(帮我|麻烦你|请你|有空|你再)看(?:一下|一眼)"#, "$1看一下"),
        Rule(#"(?<=靠)([\p{Han}]{1,6})的(那[个把张]|这[个把张])"#, "$1$2"),
        Rule(#"(看|听|闻|摸|尝)了(?:一?下)"#, "$1了下"), Rule(#"看了一眼"#, "看了下"),
        Rule(#"看了看"#, "看了下"), Rule(#"摸了摸"#, "摸了下"),
        Rule(#"摸上去|摸起来"#, "摸着"), Rule(#"闻起来|闻上去"#, "闻着"),
        Rule(#"有一点(?=像|重|轻|大|小|紧|松|湿|潮|冷|热|酸|甜|苦|涩)"#, "有点"),
        Rule(#"(看着|听着|闻着|尝着|摸着|感觉|好)像是"#, "$1像"),
        Rule(#"有空时(?=再?帮我|再?看一眼|再?看一下)"#, "有空"),
        Rule(#"(?<=在)哪儿|(?<=在)哪里"#, "哪里"),
        Rule(#"(?<=要)弄明白|(?<=想)弄明白"#, "弄清楚"),
        Rule(#"^(?:实际上|事实上|其实)"#, "其实"),
        Rule(#"^可是(?=我|你|他|她|这|那)|^但是(?=我|你|他|她|这|那)"#, "但"),
        Rule(#"^(如果.{1,28})(?:的话)$"#, "$1"),
        Rule(#"^(?:我呢|至于我)(?=自己|觉得|认为|想|打算)"#, "我"),
        Rule(#"^(我也?不太确定)(?:到底)?是不是$"#, "$1"),
        Rule(#"^(我也?不太确定)到底是不是(.+)$"#, "$1是不是$2"),
        Rule(#"(?:^我想(?:弄清楚|知道|问)的是|^我主要想问的是)$"#, "我想问"),
        Rule(#"^我纠结的就是这俩$"#, "我纠结的是这两个问题"),
        Rule(#"(边角|边缘|角落|底部|口子|开口|边上)(如果)?(已经|都|还)?裂开了"#, "$1$2$3裂了"),
        Rule(#"(?<=有点)搞不清楚|(?<=有点)弄不清楚"#, "弄不清楚"),
        Rule(#"^(?:怎么说呢|怎么说好呢|怎么讲好呢)$"#, "怎么说呢"),
        Rule(#"^麻烦你(?=把|先|再|有空|帮我|给我|看|拿|收|寄|送|放|订|查|找|别|不要)"#, "请你"),
        // Rescheduling verbs share one reading only before an explicit time target.
        Rule(#"(?:挪|调|换|改)(?:到|成)(?="# + NaturalEditCertificate.timePoint + #")"#, "改到")
    ]
    static let timePoint = #"(?:今天|明天|后天|大后天|今晚|明晚|明早|下周[一二三四五六日天]?|这周[一二三四五六日天]|周[一二三四五六日天末]|星期[一二三四五六日天]|礼拜[一二三四五六日天]|[0-9一二三四五六七八九十]{1,3}[号日])(?:早上|上午|中午|下午|傍晚|晚上)?(?:[0-9一二三四五六七八九十]{1,3}点半?)?"#

    private static let filler = Set(["怎么说呢", "怎么讲呢", "该怎么说呢", "这个怎么说呢"])
    static let qword = #"吗$|么$|哪[个里儿天]|多少|几点|多久|什么时候|要不要|能不能|有没有|是不是|可不可以|谁|怎么"#
    static let reported = #"没问|不问|问过|问了|告诉|不知道|还不知道|还没定|还没决定|不清楚|不确定|也行|都行|不管|无论|随便|谁都|谁也|怎么都|怎么也|哪里都|哪里也|没说|他问|她问|你问|说过|听说|有人说|他说|她说|曾经|我记得|我以为"#

    static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    static func capture(_ text: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let match = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))
        else { return nil }
        return (1..<match.numberOfRanges).map {
            if let range = Range(match.range(at: $0), in: text) { return String(text[range]) }
            return ""
        }
    }

    private static let timeFront = Rule(#"^(我|你|他|她|咱们|我们|你们|他们|她们)(昨天|今天|明天|前天|后天|当时|刚才|后来|今早|明早|今晚|昨晚|刚刚)(?=把|要|能|会|先|得|没|不|在|才|就|去|来|想|准|正|拿|放|收|寄|送|打|走|看|听|等|到|买|吃|回|坐|做|说|跟|发现|忘了)"#, "$2$1")
    private static func normalized(_ text: String) -> String {
        let base = rules.reduce(text) { $1.apply($0) }
        return timeFront.apply(base)
    }

    // 把 + object + action + directional complement and action + object +
    // directional complement share the same predicate and object. Keep all actor,
    // modality and time prefixes. Excluding additional verbs prevents promoting an
    // embedded object to the main one (e.g. 拿去送客人的东西).
    private static func movedObject(_ words: String) -> String {
        let prefix = #"^((?:(?:请|麻烦)?[我你他她您]|咱们|我们|你们)?(?:先别|先|要|得|再|别|不要|已经|还没|才|就|可以|能)?)(?:把|将)(.+?)(拿|送|放|带|搬|寄|交|递|收|抬)(上去|下来|过来|过去|回来|回去|进去|出来|起来|走|回原处|回原位)(了|吧|吗)?$"#
        let active = #"^((?:(?:请|麻烦)?[我你他她您]|咱们|我们|你们)?(?:先别|先|要|得|再|别|不要|已经|还没|才|就|可以|能)?)(拿|送|放|带|搬|寄|交|递|收|抬)(.+?)(上去|下来|过来|过去|回来|回去|进去|出来|起来|走|回原处|回原位)(了|吧|吗)?$"#
        var actor: String, object: String, action: String, complement: String, ending: String
        if let a=capture(words,prefix) { (actor,object,action,complement,ending)=(a[0],a[1],a[2],a[3],a[4]) }
        else if let a=capture(words,active) { (actor,action,object,complement,ending)=(a[0],a[1],a[2],a[3],a[4]) }
        else { return words }
        guard object.count <= 15, !matches(object,#"[^\p{Han}]|想|要|能|够|管|动|走|没|不|别|拿|送|放|带|搬|寄|交|递|收|抬|就|才|再|去|来|该|应该|得|叫|让|给|代|替|等|跟|和|说|先|被|用|过|之前|以后"#) else { return words }
        return "⟦"+[actor,object,action,complement,ending].joined(separator:"¦")+"⟧"
    }

    private static func clauses(_ text: String, readingScope: Bool = false) -> [Clause]? {
        let wordInquiry = matches(text,#"翻译|措辞|怎么表达|怎么读|教我|告诉我怎么|写下来|用什么词|想怎么说|不知道怎么说|该说什么|怎么开口|怎样表达"#)
        var parts: [Clause] = []
        var buffer = ""
        func append(_ end: Character?) -> Bool {
            let raw = buffer.trimmingCharacters(in: .whitespaces)
            buffer = ""
            if raw.isEmpty { return parts.isEmpty || end == nil || end == "\n" }
            if !wordInquiry && filler.contains(raw) && end.map({ "，,".contains($0) }) == true { return true }
            let words = movedObject(normalized(raw))
            // A plain "好？" or a reported question with a new "？" can turn
            // approval or reporting into a request for confirmation.
            let asked = end == "?" || end == "？"
            let explicitlyAsked = matches(words, qword) && !matches(words, reported)
            parts.append(Clause(text: words, question: asked && !explicitlyAsked,
                                joinsNext: end.map { "，,".contains($0) || (readingScope && "：:".contains($0)) } == true,
                                markedQuestion: asked))
            return true
        }
        // For the delivery veto, read a run as one boundary. A mixed ?! is a
        // question and a comma next to a full stop cannot reopen its sentence.
        // Admission itself keeps its stricter punctuation parser.
        var scopeText = ""
        if readingScope {
            var boundary: Character?
            func strength(_ mark: Character) -> Int {
                if "？?".contains(mark) { return 3 }
                if "，,：:".contains(mark) { return 1 }
                return 2
            }
            for ch in text {
                if breaks.contains(ch) {
                    if boundary.map({ strength(ch) > strength($0) }) ?? true { boundary = ch }
                } else {
                    if let mark = boundary { scopeText.append(mark); boundary = nil }
                    scopeText.append(ch)
                }
            }
            if let mark = boundary { scopeText.append(mark) }
        }
        for c in readingScope ? scopeText : text {
            if breaks.contains(c) { if !append(c) { return nil } }
            else { buffer.append(c) }
        }
        guard append(nil), !parts.isEmpty, parts.count <= 32 else { return nil }
        // Capture the scope *through every following clause*, not only at the
        // first comma. Otherwise a later full stop can move a second instruction
        // outside the condition, or turn the rest of a quotation into one's own.
        let governs = #"如果|一旦|万一|若是|倘若|假使|假设|要不是|即使|即便|哪怕|除非|只要|只有|尽管|虽然|因为|由于|当且仅当|之前|之后|以前|以后|的时候|听说|据说|转述|解释说|说过|交代|嘱咐|转告|按.{0,10}规定|照.{0,10}约定|(?:我|他|她|你|别人|有人)说|表示|认为|前提是"#
        var inScope = false
        for i in parts.indices where i+1 < parts.count {
            if matches(parts[i].text, governs) ||
               (i > 0 && parts[i-1].joinsNext && matches(parts[i].text, #"^(?:那就|就把|就让|才把|才能)"#)) {
                inScope = true
            }
            let next = parts[i+1].text
            let commentsOnWording = matches(next,#"^这(?:句话|句|几个字)(?:要说|要念|要读|要重复|不能删|要保留)"#)
            let beginsAnotherCondition = matches(next,#"^(?:如果|除非|只有|只要)|^[^想要说问不没才就怕但让在以为若如听等]{1,8}如果"#)
            let explainsHere = matches(next,#"^(?:因为|由于|前提是|也就是说)"#)
            if !parts[i].joinsNext {
                if !commentsOnWording && ((inScope && !beginsAnotherCondition) || explainsHere) {
                    parts[i].guardedBreak = true
                }
                inScope = false
            }
        }
        return parts
    }

    private static let questionFrame = #"^我(?:现在|目前|其实)?(?:主要|就)?(?:想问|想知道|想确认|想弄清楚)(?:的)?(?:就是|是)?$"#
    private static let questionTail = #"^我(?:要|想|主要想|就是想)?(?:问|知道|确认|弄清楚)(?:的)?(?:大概)?(?:就是|是)?这(?:两件事|两个(?:问题)?|两点)$"#
    private static func directQuestions(_ input: [Clause]) -> [Clause] {
        let questions = input.filter { matches($0.text, qword) && !matches($0.text, reported) }
        guard questions.count >= 2, !input.contains(where: { matches($0.text, reported) }) else { return input }
        var parts = input
        if let head = parts.first, matches(head.text, questionFrame) { parts.removeFirst() }
        if let tail = parts.last, matches(tail.text, questionTail) { parts.removeLast() }
        if !parts.isEmpty, let match = capture(parts[0].text, #"^我(?:就|主要)?想(?:问|知道|确认|弄清楚)(?:的就是|的是|一下|下)?(.+)$"#),
           matches(match[0], qword) { parts[0].text = match[0] }
        var result: [Clause] = []
        for (i, var part) in parts.enumerated() {
            if i > 0 && i + 1 < parts.count,
               ["一个是这个","这个是一个","这是一个","这算一件"].contains(part.text),
               matches(parts[i-1].text, qword) && matches(parts[i+1].text, qword) { continue }
            if i > 0 && matches(part.text, qword) {
                for prefix in ["再有就是","还有就是","还有","另外一个是","另一个是"] where part.text.hasPrefix(prefix) {
                    part.text = String(part.text.dropFirst(prefix.count)); break
                }
            }
            result.append(part)
        }
        return result
    }

    private static func strippedDiscourse(_ input: [Clause]) -> [Clause] {
        guard input.count >= 2 else { return input }
        var parts = input
        if let start = parts.first, ["我想说的是","那我想说的是","就是这么个事"].contains(start.text),
           !parts.dropFirst().contains(where: { matches($0.text, #"想说|他说|她说|没说|不是说|说法|他说的是|重点|话题|没有开口|没开口|没讲|不敢讲|没敢|不敢说|本来想|后来改|一直没|最终没"#) }) {
            parts.removeFirst()
        }
        // Deictic pronouns in a request can identify a different object. Remove
        // a topic restart only when the head reappears immediately and literally.
        for i in parts.indices.reversed() where i + 1 < parts.count {
            let head = parts[i].text
            if head.count >= 2, head.count <= 15, !parts[i].question, parts[i].joinsNext,
               !matches(head,#"不|别|要|会|已|时|够|刚|又|都|[一二三四五六七八九十0-9]|我|你|他|她|说|先|再|才|后|前|请|怕|是|如果|除了|然后|只是|名字|现在|程度|绝对|真的|一定"#),
               parts[i+1].text.hasPrefix(head), parts[i+1].text.count > head.count {
                // Avoid interpreting e.g. "放心，放心不下" as a repeated noun.
                let suffix = String(parts[i+1].text.dropFirst(head.count))
                if matches(suffix,#"^(?:是谁|在哪|的[上下面背边盖]|上面|下面|里面|外面|底下|旁边|得要|得先|要先|先别|得用)"#) {
                    parts.remove(at:i)
                }
            }
        }
        return parts
    }

    // Evidence for A→B and B←A is compared as an ordered pair. This permits
    // moving a *marked* cause after its effect, never generic sentence shuffling.
    private static func markedCause(_ a: String, _ b: String) -> (String,String)? {
        guard !matches(a+b,#"不是因为|不只是|并非|即使|不论|哪怕|如果|除非|听说|有人说|觉得|怀疑|不知道|问|[？?]"#) else { return nil }
        if let cause = capture(a,#"^因为(.+)$"#), let effect = capture(b,#"^所以(.+)$"#) {
            return (cause[0],effect[0])
        }
        if let cause = capture(b,#"^(?:那是因为|这是因为|是因为|因为)(.+)$"#) {
            return (cause[0],a)
        }
        return nil
    }

    private static func sensoryReport(_ input: [Clause]) -> [Clause] {
        // An isolated topical object followed by an explicit sensory predicate
        // may also be written after that same verb. Keep the sense, object,
        // assessment and any following caveat as separate ordered arguments.
        var result: [Clause] = []
        var index = 0
        while index < input.count {
            let current = input[index]
            if index + 1 < input.count, !current.question, !input[index+1].question,
               !matches(current.text,#"谁|多久|什么时候|[不没]|以为|认为|觉得|说|问|一定|可以|想要"#) {
                let next = input[index+1].text
                let topic = #"^(?:那个|这个)?(.{2,32}的(?:东西|物件|地方|声音|味道|部分|位置|地方))$"#
                if let obj=capture(current.text,topic),
                   let v=capture(next,#"^(摸|看|听|闻|尝)了下([摸看听闻尝])着(像.+)$"#), v[0]==v[1] {
                    result += [Clause(text:v[0]+"了下"+obj[0],question:false),
                               Clause(text:v[0]+"着"+v[2],question:false)]
                    index += 2; continue
                }
            }
            result.append(current)
            index += 1
        }
        return result
    }

    private static func requestWithRestatedObject(_ input: [Clause]) -> [Clause] {
        guard input.count >= 3, !input.contains(where: \.question),
              let intro = capture(input[0].text,#"^([那这][个份把张根件套条封本盒][\p{Han}]{1,9})我想麻烦你(.+)$"#),
              input[1].text.hasSuffix(intro[0]), input[1].text != intro[0],
              !matches(input[1].text,#"据说|不是|不用|只有|如果|没|换成|想要|说|叫|看过|丢|找不到|送出|要用|不能"#),
              let tail = capture(input.last!.text,#"^你(有空|方便时|回家后|到家后)(.+)$"#),
              tail[1] == intro[1] || tail[1] == intro[1] + "就好"
        else { return input }
        var parts = Array(input.dropFirst())
        parts[parts.count-1].text = "请你" + tail[0] + "帮我" + tail[1]
        return parts
    }

    /// Split a stated condition from its consequent at an explicit 就/才. A
    /// repeated affirmative "能用" after an instruction to continue using the
    /// thing adds no new permission only when the identical condition is named.
    private static func conditionClauses(_ input: [Clause]) -> [Clause] {
        var output: [Clause] = []
        var index = 0
        while index < input.count {
            let part = input[index]
            if !part.question,
               let split = capture(part.text,#"^(.{0,18}如果[^就才之]{1,30})(就|才)(.{1,38})$"#),
               !matches(split[0],#"除了|不是如果|说如果|还是|无论|问|想知道|以为|假设过|希望|为什么|因为"#) {
                output.append(Clause(text:split[0],question:false))
                output.append(Clause(text:split[1]+split[2],question:false, joinsNext:part.joinsNext,guardedBreak:part.guardedBreak))
            } else { output.append(part) }
            index += 1
        }
        var result: [Clause] = []
        for (i, var part) in output.enumerated() {
            if part.text.hasPrefix("就继续用来"), i > 0, output[i-1].text.contains("如果") {
                part.text = "就继续" + String(part.text.dropFirst("就继续用来".count))
            }
            if i >= 2, !part.question, output[i-1].text.hasPrefix("就继续"),
               let cond = capture(output[i-2].text,#"^.{0,18}如果(.+)$"#),
               part.text == cond[0]+"的可以用", !matches(cond[0],#"谁|怎么|可能|也许|只要|说"#) {
                continue
            }
            result.append(part)
        }
        return result
    }

    private static func canonical(_ text: String) -> [Clause]? {
        guard var parts = clauses(text) else { return nil }
        parts = conditionClauses(sensoryReport(requestWithRestatedObject(strippedDiscourse(directQuestions(parts)))))
        // A "那天/当天" in the next clause stays literal. Dropping it from the
        // canonical form let a draft omit the time of that event, so such a
        // draft now fails the comparison instead.
        parts = bookedTopic(polarQuestions(questionFrames(parts)))
        if parts.count == 2, !parts.contains(where: \.question),
           let pair = markedCause(parts[0].text, parts[1].text) {
            parts = [Clause(text:"\u{F8FE}"+pair.0,question:false), Clause(text:pair.1,question:false)]
        }
        return parts
    }

    private static let interrogative = try! NSRegularExpression(pattern:
        #"谁|怎么|如何|为什么|为何|什么时候|何时|多久|多少|几点|几(?:个|次|天|位|份|张)|哪(?:些|位|个|天|里|儿)|能不能|要不要|有没有|可不可以|是不是|是否|能否|可否|该不该"#)
    private static let listed = #"列(?:着|出|了|明)|写(?:着|明)|标(?:着|出|明|注)|记载|记录着|讲解|说明了|描述了"#
    private static let indirect = #"知道|清楚|明白|了解|懂得|学会|学过|记得|忘了|记不清|没弄懂|不确定|决定|取决于|研究过|教会|告诉|转述|提到过"#

    private struct QuestionUse {
        let indirect: Bool
        let marked: Bool
    }

    // A mention such as “学会怎么做” contains question words but is itself
    // an assertion. Match the embedded predicate even if a proposed rewrite
    // drops a list connector or the introducing phrase.
    private static func questionUses(_ parts: [Clause]) -> [String: [QuestionUse]] {
        var uses: [String: [QuestionUse]] = [:]
        let introduction = #"^(?:(?:那么|另外|还有就是|那))?(?:请问|我(?:现在|还|主要|也)?想(?:问|知道|弄清楚|确认)|(?:请|麻烦)(?:你)?(?:告诉我|说说)|你(?:们)?(?:能|可以)告诉我)"#
        var listing = false
        var asking = false
        for part in parts {
            let words = part.text as NSString
            if let wh = interrogative.firstMatch(in: part.text, range: NSRange(location: 0, length: words.length)) {
                let prefix = words.substring(to: wh.range.location)
                let body = words.substring(from: wh.range.location)
                // A knowledge verb inside a noun modifier is not the main
                // predicate: “你知道的那家店在哪里” asks for the location.
                let matrix = prefix.replacingOccurrences(
                    of: #"(?:知道|了解|记得|学会|列着|写着|标明|提到)(?:过)?的(?=[这那][家个位份所件种张本名]|人|老师|同事)"#,
                    with: "", options: .regularExpression)
                let polar = #"知不知道|清不清楚|明不明白|记不记得|了不了解|是(?:不是|否)知道|想不想知道"#
                let asksDirectly = asking || matches(part.text, introduction) || matches(matrix, polar) ||
                    matches(part.text, #"[吗么]$"#)
                let assertedAfter = matches(body, #"(?:心里有数|我(?:已经|很|都|也)?(?:知道|清楚|明白)|还(?:要|得)等通知|还没公布|才会公布)$"#)
                let embedded = assertedAfter || (!asksDirectly &&
                    (listing || matches(matrix, listed) || matches(matrix, indirect)))
                uses[body, default: []].append(QuestionUse(indirect: embedded, marked: part.markedQuestion))
            }
            asking = part.joinsNext && (asking || matches(part.text, introduction + #"(?:一下|下|的是)?$"#))
            listing = part.joinsNext && (listing || matches(part.text, listed))
        }
        return uses
    }

    private static func changesIndirectQuestion(_ original: [Clause], _ rewritten: [Clause]) -> Bool {
        guard rewritten.contains(where: \.markedQuestion) else { return false }
        let after = questionUses(rewritten)
        for (body, before) in questionUses(original) {
            guard let proposed = after[body], before.contains(where: { $0.indirect && !$0.marked }) else { continue }
            if before.count == proposed.count {
                if zip(before, proposed).contains(where: { $0.indirect && !$0.marked && $1.marked }) { return true }
            } else if before.allSatisfy({ $0.indirect && !$0.marked }) && proposed.contains(where: \.marked) {
                return true
            }
        }
        return false
    }

    // An identical seam may occur under several different conditions or
    // speakers. Align equally numerous occurrences in source order. If edits
    // removed a copy, extend the match into its surrounding clauses before
    // deciding which occurrence the candidate retained.
    private struct Seam: Hashable {
        let left: String
        let right: String
    }

    private static func seams(_ clauses: [Clause]) -> [Seam: [Int]] {
        var groups: [Seam: [Int]] = [:]
        for i in clauses.indices.dropLast() {
            groups[Seam(left: clauses[i].text, right: clauses[i+1].text), default: []].append(i)
        }
        return groups
    }

    private static func contextLength(_ a: [Clause], at i: Int, _ b: [Clause], at j: Int) -> Int {
        var left = 0, right = 0
        while i > left, j > left, a[i-left-1].text == b[j-left-1].text { left += 1 }
        while i+right+2 < a.count, j+right+2 < b.count, a[i+right+2].text == b[j+right+2].text { right += 1 }
        return left + right
    }

    static func changesScope(source: String, candidate: String) -> Bool {
        guard source != candidate, source.count <= 900, candidate.count <= 900,
              let a = clauses(source, readingScope: true), let b = clauses(candidate, readingScope: true)
        else { return false }
        if changesIndirectQuestion(a, b) { return true }
        guard (a+b).contains(where: \.guardedBreak) else { return false }
        let before = seams(a), after = seams(b)
        func changed(_ i: Int, _ j: Int) -> Bool {
            a[i].guardedBreak != b[j].guardedBreak && a[i].joinsNext != b[j].joinsNext
        }
        for (key, sources) in before {
            guard let targets = after[key] else { continue }
            if sources.count == targets.count {
                if zip(sources, targets).contains(where: changed) { return true }
            } else {
                for j in targets {
                    let scores = sources.map { contextLength(a, at: $0, b, at: j) }
                    let best = scores.max()
                    let possible = zip(sources, scores).filter { $0.1 == best }
                    if possible.allSatisfy({ changed($0.0, j) }) { return true }
                }
            }
        }
        return false
    }

    static func permits(source: String, candidate: String) -> Bool {
        proof(source: source, candidate: candidate) != nil
    }

    /// The reason names the proof that admitted the draft; nil rejects it.
    /// Ordered clause equality comes first. A draft whose clauses changed their
    /// surface needs a whole-draft alignment of every clause instead.
    static func proof(source: String, candidate: String) -> String? {
        guard !NaturalNamedData.changed(in: source, proposal: candidate),
              source != candidate, (5...900).contains(source.count), (3...900).contains(candidate.count),
              !source.contains("\u{F8FE}"), !candidate.contains("\u{F8FE}"),
              !matches(source+candidate,"[⟦⟧¦]"),
              !matches(source,literal), !matches(candidate,literal),
              let original=canonical(source), let rewritten=canonical(candidate) else { return nil }
        let asks = #"我(?:就|主要)?想(?:知道|弄清楚|问|确认)"#
        if matches(source,asks), !matches(candidate,asks), !candidate.contains("？") && !candidate.contains("?") { return nil }
        guard !source.contains("\u{F8FD}"), !candidate.contains("\u{F8FD}") else { return nil }
        if original == rewritten {
            return zip(original, rewritten).contains { !$0.framed && $1.framed } ? nil : "ordered_edits_checked"
        }
        return NaturalPropositionAlignment.aligns(original, rewritten) ? "proposition_alignment_checked" : nil
    }
}

// Source-grounded paraphrase operations. Each maps two surface forms of the
// *same* proposition to one canonical clause; every argument (subject, verb,
// object, time, polarity, question force) stays literal inside the canonical
// text, so a changed role or value still fails the ordered comparison.
extension NaturalEditCertificate {
    static let otherQuestion = #"谁|怎么|如何|为什么|为何|什么|哪|几|多少|多久|还是|吗|呢|吧"#
    private static let standaloneFrame = #"^我?(?:就|主要|其实|也|还)?想(?:问|请问|确认)(?:一下|下)?$"#
    private static let prefixFrame = #"^我?(?:就|主要|其实|也|还)?想(?:问|请问|确认)(?:一下|下)?(?=\p{Han})"#

    private static func directlyAsked(_ part: Clause) -> Bool {
        part.markedQuestion && matches(part.text, qword) && !matches(part.text, reported)
    }

    /// "我就想问一下，X？" / "想问X？" / "X？" ask the same direct question X.
    /// The removed frame is recorded so a candidate cannot add one.
    private static func questionFrames(_ input: [Clause]) -> [Clause] {
        var result: [Clause] = []
        var index = 0
        while index < input.count {
            var part = input[index]
            if part.joinsNext, !part.markedQuestion, matches(part.text, standaloneFrame),
               index + 1 < input.count, directlyAsked(input[index+1]) {
                var next = input[index+1]
                next.framed = true
                result.append(next)
                index += 2
                continue
            }
            if part.markedQuestion, let r = part.text.range(of: prefixFrame, options: .regularExpression) {
                let rest = String(part.text[r.upperBound...])
                var probe = part; probe.text = rest
                if rest.count >= 2, directlyAsked(probe) { part.text = rest; part.framed = true }
            }
            result.append(part)
            index += 1
        }
        return result
    }

    /// A marked A-not-A question and its 吗 form share head, polarity and
    /// arguments. Unmarked, embedded or multi-interrogative clauses stay literal.
    private static func polarQuestions(_ input: [Clause]) -> [Clause] {
        let heads = ["能不能":"能","要不要":"要","会不会":"会","可不可以":"可以","有没有":"有","是不是":"是",
                     "该不该":"该","用不用":"用","需不需要":"需要","需要不需要":"需要"]
        return input.map { part in
            guard part.markedQuestion, !matches(part.text, reported),
                  let m = capture(part.text, #"^(.{0,30}?)(能不能|要不要|会不会|可不可以|有没有|是不是|该不该|用不用|需不需要|需要不需要)(.{1,30})$"#),
                  let head = heads[m[1]],
                  !matches(m[0] + m[2], otherQuestion), !matches(m[2], #"^(?:不|没)"#),
                  !matches(m[0] + m[2], #"能不能|要不要|会不会|可不可以|有没有|是不是|该不该|用不用|需不需要"#)
            else { return part }
            var out = part
            out.text = m[0] + head + m[2] + "吗"
            return out
        }
    }

    /// "我约的那个场是周三晚上的" and "我约了周三晚上的场" state the same
    /// booking. Subject, booking verb, object and time remain separate fields.
    private static func bookedTopic(_ input: [Clause]) -> [Clause] {
        let subject = #"(我|你|他|她|我们|你们|他们|她们|咱们)"#
        let verb = #"(订|约|报|买|租|定|预约|预订|报名|挂|抢|选)"#
        let object = #"([\p{Han}]{1,8}?)"#
        let time = "(" + timePoint + ")"
        let relative = "^" + subject + verb + #"的(?:那个|那块|那间|那张|那节|那门|那场|那家|那趟|那班|这个|那)?"# + object + "是" + time + "的$"
        let attributive = "^" + subject + verb + "了" + time + "的" + object + "$"
        return input.map { part in
            guard !part.markedQuestion else { return part }
            var fields: [String]?
            if let m = capture(part.text, relative) { fields = [m[0], m[1], m[2], m[3]] }
            else if let m = capture(part.text, attributive) { fields = [m[0], m[1], m[3], m[2]] }
            guard let f = fields, !matches(f[2], #"的|不|没|了|是|那|这|个"#) else { return part }
            var out = part
            out.text = "\u{F8FD}" + f.joined(separator: "|")
            return out
        }
    }
}
