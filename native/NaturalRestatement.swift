import Foundation
import NaturalLanguage

/// Construct only readings recoverable from matching source spans. Each rule
/// binds an object, actor, modifier or operation before combining two mentions.
enum NaturalRestatement {
    private struct Part {
        let text: String
        let stop: String
        var full: String { text + stop }
    }
    private static let breaks = Set("，,。；;！？!?")
    private static let soft = Set(["，", ","])
    private static let quotes = CharacterSet(charactersIn: "“”‘’「」『』《》\u{22}\u{27}<>【】[]\n\r")
    private static let quotedContext = #"逐字|一字不差|原样|台词|原句|示例|例句|照抄|转述|复述|措辞|字眼|谁说|她说|他说|听说|有人说|告诉我|回答|回复|假如我说|假设我说|让我说|要我说"#
    private static let relation = #"如果|假如|要是|假设|否则|必须|不许|不能|不得|别以为|难道|据说|也许|可能|本来|原本|以为|除了|哪怕|未必|万一|还是谁"#
    private static func capture(_ pattern: String, _ text: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<m.numberOfRanges).map { index in
            Range(m.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }
    private static func contains(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
    private static func parts(_ source: String) -> [Part]? {
        var ps: [Part] = [], current = ""
        for ch in source {
            if breaks.contains(ch) {
                guard !current.isEmpty else { return nil }
                ps.append(Part(text: current, stop: String(ch))); current = ""
            } else { current.append(ch) }
        }
        if !current.isEmpty { ps.append(Part(text: current, stop: "")) }
        return (2...24).contains(ps.count) ? ps : nil
    }
    private static func norm(_ x: String) -> String {
        var s = x.trimmingCharacters(in: .whitespaces)
        if s.hasSuffix("。") { s.removeLast() }
        return s
    }
    private static func singleNoun(_ s: String) -> Bool {
        guard !s.isEmpty, s.count <= 7, !contains(s,#"我|他|她|你|它|谁|也|和|或|都|不|没|得|要|的时候|条件"#) else { return false }
        let t = NLTagger(tagSchemes: [.lexicalClass]); t.string = s
        t.setLanguage(.simplifiedChinese, range: s.startIndex..<s.endIndex)
        let (tag,r) = t.tag(at: s.startIndex, unit: .word, scheme: .lexicalClass)
        return tag == .noun && r == s.startIndex..<s.endIndex
    }

    // "门都锁上了才走，库房那扇没锁，那个得留给送货的人" explicitly
    // states the exception. Keep both its actual status and its obligation.
    private static func statedException(_ a: [Part]) -> String? {
        guard a.count >= 3 else { return nil }
        for i in 0..<(a.count-2) {
            guard let m = capture(#"^([\p{Han}]{1,6})都([\p{Han}])([上下好完紧住齐拢妥]*)了(才[\p{Han}]{1,5})$"#, a[i].text),
                  singleNoun(m[1]), soft.contains(a[i].stop),
                  let exception = capture(#"^([\p{Han}]{1,8}那[扇个包本台片份张封条只把盏箱块件瓶辆组])没(?:有)?(.+)$"#,a[i+1].text),
                  exception[2] == m[2] || exception[2] == m[2]+m[3],
                  // A bare classifier is not an object identity: e.g. "灯都关了，厨房那扇没关".
                  exception[1].contains(m[1]) || (exception[1].hasSuffix("扇") &&
                    ["门","窗","窗户","房门","柜门"].contains(m[1]) && a[..<i].contains(where: { $0.text.contains(m[1]) }) &&
                    !a[..<i].contains(where: { m[1].contains("窗") ? $0.text.contains("门") : $0.text.contains("窗") })) ,
                  soft.contains(a[i+1].stop),
                  let obligation = capture(#"^(?:那个|那一[扇个本台张封条只把盒盏箱块件瓶辆组])((?:得|要|需要|必须).{1,30})$"#, a[i+2].text),
                  i+3 == a.count, !contains(a.map(\.text).joined(),relation),
                  !contains(a.map(\.text).joined(),#"等[我你他她到]|一旦|只在|只有|只要|倘|除非|就算|要不然|要不是|好让|好叫|每当|前提|直到|以前|以后|之前|之后|再说|[的之](?:前|后)|的时候|[时后]才|当.{1,22}时|所说|据.{0,8}说|曾.{0,3}说|规定|说完|假使|谁让"#),
                  !a[..<i].contains(where: { contains($0.text, #"只要|要不是|小时候|别人说|规定|听人讲|禁止|要求|原本是|以前是"#) }),
                  !["？","?","！","!"].contains(a.last!.stop) else { continue }
            let prefix = a[..<i].map(\.full).joined()
            // Do not infer that this particular door/window is in the set of
            // all the others: they could belong to different rooms/buildings.
            return prefix + a[i].full + exception[1] + obligation[1] + "，没" + exception[2] + a.last!.stop
        }
        return nil
    }

    // An explicit request, followed by a relative-clause identification with
    // the same classifier, can take one full nominal object. An exact repeated
    // request at the end is removed only if its complete verb phrase matches.
    private static func qualifiedRequest(_ a: [Part]) -> String? {
        guard a.count >= 3, let first = a.first, let last = a.last, soft.contains(first.stop),
              let h = capture(#"^(.{0,12}?)([这那])([把张本份台盒件盏块条支辆])([\p{Han}]{1,7})我想(?:让)?你帮我([\p{Han}]{1,3}(?:一下|一眼))$"#, first.text),
              singleNoun(h[4]), h[1].isEmpty || contains(h[1], #"^(?:家里|楼上|楼下|屋里|办公室|桌上|柜里|我家|学校|车上|门口)(?:的)?$"#),
              let adj = capture(#"^(?:就|也就)是((?:放在|摆在|挂在|搁在|贴在|装在|靠着|挨着)[\p{Han}]{2,16}?)(?:的)?([这那])([把张本份台盒件盏块条支辆])$"#, a[1].text),
              adj[2] == h[2], adj[3] == h[3], soft.contains(a[1].stop),
              !contains(adj[1], #"不|没|别|或|如果|不是|只有|除了|仿佛|好像|的东西|前一个|后一个"#),
              last.text == "麻烦你"+h[5] || last.text == "请你"+h[5],
              !contains(a.map(\.text).joined(),relation),
              !["？","?","！","!"].contains(last.stop) else { return nil }
        let middle=a.dropFirst(2).dropLast()
        guard middle.count <= 1, middle.allSatisfy({ soft.contains($0.stop) && contains($0.text,#"^(?:顺便)?(?:带到|送到|交到|寄到|放到|拿到|搁到|送来|拿来).{1,22}(?:就好|即可|就行|吧)$"#) && !contains($0.text,#"另一个|另一|再拿|还得|还要|再说|说错|说反|改成|才怪"#) }) else { return nil }
        let object = h[1]+h[2]+h[3]+adj[1]+"的"+h[4]
        let rest=middle.map(\.text).joined(separator:"，")
        let request = last.text.hasPrefix("请你") ? "我想请你帮我" : "我想麻烦你帮我"
        return request+h[5]+object+(rest.isEmpty ? "" : "，"+rest)+last.stop
    }

    /// A repeated noun followed by an explicit required property qualifies the
    /// requested object, not another object. A conditional “要是” is deliberately
    /// excluded; the following clause could be its consequence.
    private static func requestedProperty(_ a:[Part]) -> String? {
        guard let item=capture(#"^((?:请你|麻烦你|帮我|你帮我)(?:从[\p{Han}]{1,12})?(?:找|选|挑|取|买|拿|带|借|准备)(?:一)?[本张把盒件只双台份面支瓶顶套块条])([\p{Han}]{1,8}?)([吧呗]?)$"#,a[0].text),
              singleNoun(item[2]), soft.contains(a[0].stop),
              let property=capture(#"^([\p{Han}]{1,8})(?:必须是|得是|一定要是)([\p{Han}]{1,8})的$"#,a[1].text),
              property[1]==item[2], !contains(property[2],#"不|没|要|还是|或|也|才|像|只|人|我|有|能|应该|可能"#),
              !["？","?","！","!"].contains(a[1].stop) else {return nil}
        let t=NLTagger(tagSchemes:[.lexicalClass]);t.string=property[2]
        t.setLanguage(.simplifiedChinese,range:property[2].startIndex..<property[2].endIndex)
        let (tag,range)=t.tag(at:property[2].startIndex,unit:.word,scheme:.lexicalClass)
        guard (tag == .adjective || tag == .noun), range==property[2].startIndex..<property[2].endIndex else{return nil}
        return item[1]+property[2]+"的"+item[2]+item[3]+a[1].stop+a.dropFirst(2).map(\.full).joined()
    }

    private static func spatialNounPhrase(_ text:String) -> Bool {
        // "前台拿走桌上" and "奶奶卖掉店里" end in a place too, but
        // contain independent actions. Accept a single nominal head plus
        // a closed locative suffix, never an arbitrary string ending in 上/里.
        let bare = text.hasSuffix("的") ? String(text.dropLast()) : text
        let suffixes = ["最底下","最里面","最上面","最下面","最外面","最上层","最底层","顶层","底层","底下","上面","下面","里面","外面","旁边","边上","里边","外边","后面","前面","门口","拐角","入口","上","下","里","内","外","旁","边","口","顶","底"]
        if ["桌上","柜里","墙上","门口","旁边","入口","拐角","屋里","室内","室外","家里","楼下","楼上","外面","里面"].contains(bare) { return true }
        guard let suffix=suffixes.first(where:{bare.hasSuffix($0)}) else{return false}
        let head=String(bare.dropLast(suffix.count))
        return singleNoun(head)
    }

    private static func identifiedObject(_ phrase:String) -> Bool {
        guard let topic=capture(#"^(.*?)(?:那|这)(?:双|扇|本|张|盒|辆|面|封|台|顶|桶|块|套|盏|卷|瓶|支|把|件)([\p{Han}]{1,7})$"#,phrase),
              singleNoun(topic[2]) else {return false}
        let prefix=topic[1]
        return prefix.isEmpty || contains(prefix,#"^(?:我|你|他|她|咱们)(?:的)?$"#) || spatialNounPhrase(prefix)
    }

    /// Bind an independently identified passive topic to the following request
    /// only when its transitive directional verb has an empty object slot.
    private static func topicalRequest(_ a:[Part]) -> String? {
        guard identifiedObject(a[0].text), soft.contains(a[0].stop),
              let request=capture(#"^((?:你帮我|麻烦你帮我|请你帮我))((?:拿|取|搬|收|捡|拎|放|推|提|抬|摆)(?:出来|出去|回来|回去|进来|进去|起来|下去|下来|上去|上来|好))([吧呗]?)$"#,a[1].text),
              !contains(a[0].text,relation) else {return nil}
        var tail=a.dropFirst(2).map(\.full).joined()
        if a.count>=5 {
            for i in 3..<(a.count-1) where a[i].text=="那个" && soft.contains(a[i].stop) && soft.contains(a[i-1].stop) {
                guard let h=capture(#"^([\p{Han}]{1,6})先别"#,a[i-1].text),singleNoun(h[1]),
                      a[i+1].text.hasPrefix("那"),a[i+1].text.prefix(12).contains(h[1]),
                      a[i+1].text.contains("两") || a[i+1].text.contains("一") else {continue}
                tail=a.dropFirst(2).enumerated().filter{$0.offset+2 != i}.map{$0.element.full}.joined()
                break
            }
        }
        return request[1]+"把"+a[0].text+request[2]+request[3]+a[1].stop+tail
    }

    // A speaker identifies an object by pointing to its location and adjective
    // and immediately clarifies the time of a request. The qualifying question
    // and every later deadline are retained; an unmarked assertion is not
    // interchangeable with an explicitly marked timing clarification.
    private static func deicticRequest(_ a:[Part]) -> String? {
        guard a.count>=5, soft.contains(a[0].stop), soft.contains(a[1].stop),soft.contains(a[2].stop),
              let t=capture(#"^([你我他她]的?)(那|这)([把件本条张顶台双只])([\p{Han}]{1,6})$"#,a[0].text),
              singleNoun(t[4]), let m=capture(#"^(?:就是|就)([\p{Han}]{1,10})(那|这)([把件本条张顶台双只])([黑白红黄蓝绿紫灰粉橙棕]|大|小|长|短)的$"#,a[1].text),
              t[2]==m[2],t[3]==m[3],spatialNounPhrase(m[1]),
              !contains(m[1],#"他|你|她|我|没|不|从|走|经过|见过|路过|拿|搬|推|离开|绕过|还是|放过|搬过"#),
              let frame=capture(#"^(?:我是说|我的意思是)(今早|明早|后天|明天|今天|今晚|明晚|后晚|周[一二三四五六日])([\p{Han}])$"#,a[2].text),
              let ask=a.dropFirst(3).firstIndex(where:{$0.text.hasPrefix(frame[1]+"你能不能"+frame[2]+"我")}) else {return nil}
        let untilQuestion=a[3..<ask]
        guard untilQuestion.count <= 1, untilQuestion.allSatisfy({contains($0.text,#"^(?:今晚|今天|明天|现在|这会儿|上午|下午|早上|晚上)我(?:不用|用不着|不急用)$"#) && soft.contains($0.stop)}),
              !untilQuestion.contains(where:{contains($0.text,#"错|改成|还是|是不是|不问|答应|替他|代她|另|不过是|(?:你|他|她)说|那[把件本条张顶台双只]"#)}),
              ["？","?"].contains(a[ask].stop),
              ["","用一下","一下","用用","用一用","一下吗","用一下吗"].contains(String(a[ask].text.dropFirst((frame[1]+"你能不能"+frame[2]+"我").count))),
              !contains(a[ask].text,#"替|代|帮他|帮她|[他她]|别的|另一|这两|那几|吗[^？]"#) else {return nil}
        // Beyond the structurally complete source question allow only an
        // explicit first-person return commitment. An alternative, a report,
        // or retrospective doubt could qualify the earlier time reminder.
        let rest = a.dropFirst(ask+1)
        guard rest.isEmpty || (rest.count == 1 &&
            contains(rest.first!.text,#"^我(?:今天|今晚|明天|明早|明晚|后天|早上|上午|中午|下午|晚上|傍晚|早饭前|午饭前|晚饭前|早饭后|午饭后|晚饭后|下班前|上课前|放学后|周[一二三四五六日])(?:就|再)?还(?:你|给你)?$"#) &&
            ["","。"].contains(rest.first!.stop)) else { return nil }
        let obj=t[1]+t[2]+t[3]+"在"+m[1]+"的"+m[4]+t[4]
        return obj+"，"+untilQuestion.map(\.full).joined()+a[ask...].map(\.full).joined()
    }
    // Two adjacent source instructions genuinely ask for two copies: the
    // operation, complete quotation, and explicit multiplicity must all agree.
    private static func repeatInstruction(_ source:String) -> [String] {
        guard !contains(source, #"逐字|原样|他说|她说|据说|曾说|假设|假如|如果|万一|不要|不是|别|不一定|是不是|问道|居然|其实只|先别|本来|打算|想要|示例|例句|忘了|还没|说过|要求我|告诉我|以为|可能|不想|不必|吗|[？?]"#),
              let m=capture(#"^([^“”「」‘’。！？!?，,；;]{2,32})我来([\p{Han}])，(写|印|贴|抄|打|标)“([^“”「」‘’。！？!?，,；;]{1,28})”，(?:然后)?再(写|印|贴|抄|打|标)一遍“([^“”「」‘’。！？!?，,；;]{1,28})”，(?:对，)?就是要(写|印|贴|抄|打|标)两遍；(你帮我[\p{Han}]{2,22})就好了，([\p{Han}])我自己([\p{Han}])。?$"#, source),
              m[3]==m[5],m[4]==m[6],m[7]==m[3],m[2]==m[9],m[9]==m[10],
              m[1].hasSuffix("的纸") || m[1].hasSuffix("的牌子") || singleNoun(m[1]),
              !contains(m[8],#"再|先|后|等|才|要是|当|另|或者|只要"#) else { return [] }
        // Keep the final self-assignment as said. Its implicit object
        // could refer to the item mentioned in the intervening request.
        let task = m[1]+"我来"+m[2]
        let count=m[3]+"两遍“"+m[4]+"”"
        return [task+"，要"+count+"；"+m[8]+"就好了，"+m[9]+"我自己"+m[10]+"。"]

    }

    private static func forms(_ source:String) -> [String] {
        guard (12...650).contains(source.count) else { return [] }
        if source.rangeOfCharacter(from:quotes) != nil { return repeatInstruction(source) }
        guard !contains(source,quotedContext), let a=parts(source) else { return [] }
        // A mention of a person cannot establish that an earlier pronoun
        // refers to them, and an embedded interrogative does not establish a
        // direct question. These are outside this source-only transducer.
        return [statedException(a),qualifiedRequest(a),requestedProperty(a),topicalRequest(a),deicticRequest(a)].compactMap{$0}
    }
    static func draft(source:String) -> String? { forms(source).first }
    static func permits(source:String,candidate:String) -> Bool {
        guard source != candidate, candidate.count <= 680 else { return false }
        return forms(source).contains{ norm($0)==norm(candidate) }
    }
}
