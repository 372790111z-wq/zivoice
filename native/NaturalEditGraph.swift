import Foundation
import NaturalLanguage

/// A small source transducer. An edge replaces a contiguous set of original
/// clauses with one licensed reading. Witnesses include entire grammatical
/// slots, not a score for two strings sharing many characters.
enum NaturalEditGraph {
    private struct Token {
        let words: String
        let tag: NLTag?
    }

    private struct Clause {
        let body: String
        let stop: String
        var original: String { body + stop }
    }

    private struct Edge {
        let end: Int
        let output: String
        let gain: Int
    }

    private static let commas = ["，", ","]
    private static let questionOrExclamation = ["？","?","！","!"]
    private static func disputed(_ clauses: [Clause], after end: Int) -> Bool {
        guard end < clauses.count else { return false }
        return matches(clauses[end].body, #"^(?:或者|还是|也可能|也许是|我(?:也|还)?(?:说不准|不确定|没确定|没看清|没确认)|别当真|不敢确认|也不对)"#)
    }
    private static let protectedWording = #"[“”「」‘’『』《》\x22\x60<>\[\]【】\n]|逐字|照抄|原话|这句话|这几个字|原样|前半句|后半句|两遍|两次|一字不差|重复一遍|强调|转述|念给|台词|题目|截图|复述"#

    static func rewrite(_ source: String) -> String? {
        guard (14...800).contains(source.count), !matches(source, protectedWording),
              let clauses = parse(source), (2...40).contains(clauses.count) else { return nil }
        let count = clauses.count
        var paths = [Int](repeating: 0, count: count + 1)
        var choice = [Edge?](repeating: nil, count: count)
        for i in (0..<count).reversed() {
            paths[i] = paths[i+1]
            var offers: [Edge] = []
            // A later relative or correction could still be inside a previous
            // speaker's or condition's scope. Only open a new operation at an
            // utterance boundary; conditional echoes inspect their antecedent.
            if i == 0 || ["。","！","；"].contains(clauses[i-1].stop) {
                if let e = clarifiedConstituent(clauses, at: i) { offers.append(e) }
                if let e = repeatedPredicate(clauses, at: i) { offers.append(e) }
                if let e = relativeObject(clauses, at: i) { offers.append(e) }
                if let e = observation(clauses, at: i) { offers.append(e) }
                if let e = conditionalEcho(clauses, at: i) { offers.append(e) }
                if let e = explicitCorrection(clauses, at: i) { offers.append(e) }
            }
            for e in offers where paths[e.end] + e.gain > paths[i] {
                paths[i] = paths[e.end] + e.gain
                choice[i] = e
            }
        }
        guard paths[0] > 0 else { return nil }
        var result = "", at = 0
        while at < count {
            if let edge = choice[at] { result += edge.output; at = edge.end }
            else { result += clauses[at].original; at += 1 }
        }
        return result != source ? result : nil
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }
    private static func parse(_ text: String) -> [Clause]? {
        var parts: [Clause] = [], word = ""
        for c in text {
            if "，,；;。！？!?".contains(c) {
                guard !word.isEmpty else { return nil }
                parts.append(Clause(body: word, stop: String(c))); word = ""
            } else { word.append(c) }
        }
        if !word.isEmpty { parts.append(Clause(body: word, stop: "")) }
        return parts
    }
    private static func tokens(_ text: String) -> [Token] {
        guard !text.isEmpty else { return [] }
        let t = NLTagger(tagSchemes: [.lexicalClass])
        t.string = text
        let range = text.startIndex..<text.endIndex
        t.setLanguage(.simplifiedChinese, range: range)
        var result: [Token] = []
        t.enumerateTags(in: range, unit:.word, scheme:.lexicalClass, options:[]) { tag, r in
            result.append(Token(words:String(text[r]), tag:tag))
            return true
        }
        return result
    }
    private static func capture(_ text: String, _ pattern: String) -> [String]? {
        // Regexes describe closed grammatical frames. The unmatched topics,
        // modifiers, objects and predicates all come from the speaker's input.
        guard let re = try? NSRegularExpression(pattern:pattern),
              let m = re.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) else { return nil }
        let s = text as NSString
        return (0..<m.numberOfRanges).map { m.range(at:$0).location == NSNotFound ? "" : s.substring(with:m.range(at:$0)) }
    }

    private static func restatement(_ c: [Clause], after i: Int, cues: [String]) -> (text:String, end:Int)? {
        guard i+1 < c.count, commas.contains(c[i].stop) else { return nil }
        let following = c[i+1]
        for cue in cues {
            if following.body == cue, i+2 < c.count, commas.contains(following.stop) {
                return (c[i+2].body, i+3)
            }
            if following.body.hasPrefix(cue), following.body.count > cue.count {
                return (String(following.body.dropFirst(cue.count)),i+2)
            }
        }
        return nil
    }

    /// A speaker supplies a more specific version of the same demonstrative
    /// noun phrase. Locate the full earlier phrase at a token boundary; replace
    /// it in its grammatical slot and leave the complete subject and predicate
    /// around it in place. This does not infer a referent from a shared noun.
    private static func clarifiedConstituent(_ c:[Clause], at i:Int) -> Edge? {
        guard i+1 < c.count, commas.contains(c[i].stop),
              let later = restatement(c, after:i,cues:["我指的是","我是说","我的意思是","就是指","说得具体点就是","就是"]),
              !questionOrExclamation.contains(c[later.end-1].stop), !disputed(c, after:later.end),
              let repair = capture(later.text,#"^(.{2,28}的)([这那](?:把|个|份|台|件|辆|张|条|本|扇|支|枚|盏|面|盒|包|块|双|根))([\p{Han}]{1,6})$"#),
              !matches(c[i].body,#"还以为|要不是|不是说|没说|谁说|听说|据说|转述|记不清|我忘了|我不知道|或者|另外一|他(?:说|问)|她(?:说|问)|前者|后者"#),
              !matches(repair[1],#"据|传闻|谁说|听说|以为|都不|或者|并不是|另外一|如果|原话|即使|为了|所谓|听见.{1,6}说"#),
              tokens(repair[3]).count == 1, let headTag = tokens(repair[3]).first?.tag,
              [.noun,.otherWord].contains(headTag), !matches(repair[3],#"^[之上下内外后前并或而如果与才都只没又再]$"#) else { return nil }
        let nominal = repair[2] + repair[3]
        guard let match = c[i].body.range(of:nominal),
              c[i].body.range(of:nominal,range:match.upperBound..<c[i].body.endIndex) == nil else { return nil }
        let left = String(c[i].body[..<match.lowerBound]), right = String(c[i].body[match.upperBound...])
        let prep = String(repair[1].dropLast())
        let roles = tokens(prep)
        // The added words must form one modifier; two separate main verbs
        // (e.g. “我看到了已经熄灭的…”) can assert a new observation.
        guard (1...18).contains(prep.count), !roles.isEmpty,
              roles.indices.filter({ i in
                  guard roles[i].tag == .verb else { return false }
                  return i == 0 || roles[i-1].tag != .verb || !["来","去","出","回","到","过"].contains(roles[i].words)
              }).count <= 1,
              !matches(prep,#"问|说|认为|觉得|看到|发现|听见|怀疑|猜|以为|需要|希望"#),
              // Reject compound heads and NP complements. Leaving this exact
              // boundary in place is what keeps 文件 from becoming 文件夹.
              right.isEmpty || matches(right,#"^(?:我|你|您|咱们|我们|请|麻烦|先|别|吧$|啊$|呀$|怎么|要不要|能不能|可以|需要|该|放|摆|留|寄|还|给)"#),
              !left.isEmpty || !right.isEmpty else { return nil }
        let anchored = tokens(c[i].body)
        var boundaries = Set([0]), offset = 0
        for token in anchored { offset += token.words.count; boundaries.insert(offset) }
        guard boundaries.contains(left.count), boundaries.contains(left.count+nominal.count) else { return nil }
        return Edge(end:later.end, output:left + repair[1] + nominal + right + c[later.end-1].stop, gain:4)
    }

    /// Compare complete token sequences around an explicitly announced recap.
    /// The second clause must be the same proposition, optionally without its
    /// overt pronoun. No noun, modality, circumstance or aspect may disappear.
    private static func repeatedPredicate(_ c:[Clause], at i:Int) -> Edge? {
        guard i+1 < c.count, commas.contains(c[i].stop),
              let later = restatement(c,after:i,cues:["换句话说","也就是说","我是说","就是说"]), (3...40).contains(later.text.count),
              !questionOrExclamation.contains(c[later.end-1].stop), !disputed(c, after:later.end),
              !matches(c[i].body,#"据说|听说|转述|以为|说的|问的|说过|问过|他(?:说|问)|她(?:说|问)|别再|请重复|原句"#) else { return nil }
        let left = tokens(c[i].body)
        let right = tokens(later.text)
        guard right.count >= 2, right.contains(where:{ $0.tag == .verb || $0.tag == .adjective }),
              left.count >= right.count, left.count <= right.count+1,
              left.suffix(right.count).map(\.words) == right.map(\.words) else { return nil }
        if left.count != right.count {
            guard ["我","我们","你","您","你们","他","她","他们","她们"].contains(left[0].words),
                  right.first?.tag != .pronoun else { return nil }
        }
        return Edge(end:later.end,output:c[i].body + c[later.end-1].stop,gain:2)
    }

    // Noun head + afterthought modifier ending in the *same classifier*.
    // Link e.g. 那把N ... 就是放在…那把 without consuming another request
    // made to a different person or interpreted against another object.
    private static func relativeObject(_ c: [Clause], at i: Int) -> Edge? {
        guard i+1 < c.count, commas.contains(c[i].stop),
              let a = capture(c[i].body,#"^(.{0,10}?)([这那](?:把|个|份|台|件|辆|张|条|本|扇|支|枚|盏|面|盒|包|块|双|根))([\p{Han}]{1,8}?)(我(?:想|希望)?(?:你|您)帮我|(?:麻烦|请)(?:你|您)(?:帮我)?)(.{1,14})$"#),
              !matches(a[1],#"不|没|如果|问|说|想|看见|有|只|另|从|比|让|给|拿|要|讲|听|[你他她]"#),
              !questionOrExclamation.contains(c[i+1].stop), !disputed(c, after:i+2),
              !matches(a[1],#"早|晚|夜|午|当时|先前|之前|原先|以前|时候|那时|当天|上周|往年|昨|明天|当初"#),
              a[1].isEmpty || matches(a[1],#"(?:里|上|下|边|旁|处|口|内|外|用的)$"#),
              tokens(a[3]).count == 1, tokens(a[3]).first?.tag == .noun,
              !matches(a[5],#"而|和|或|让|说|问|[他她你]|再帮|再请|不对"#),
              let b = capture(c[i+1].body,#"^就是(.+?)(?:的)?([这那](?:把|个|份|台|件|辆|张|条|本|扇|支|枚|盏|面|盒|包|块|双|根))$"#),
              b[2] == a[2], (2...20).contains(b[1].count),
              matches(b[1],#"^(?:放在|摆在|靠在|挂在|贴在|装在|位于|位在|搁在|在|挨着|靠着|面朝|面向)"#),
              !matches(b[1],#"说|问|[他她你我]|曾经|以前|原来|刚才说|不|没|还要|但是|或者|另外|可能|听说|认为|以为|想要|如果"#) else { return nil }
        let modifier = b[1].hasSuffix("的") ? b[1] : b[1] + "的"
        let topic = a[1] + a[2] + modifier + a[3]
        var request = a[4]
        var end = i+2, tail = ""
        // A courtesy echo is redundant only when the original action,
        // recipient and prospective actor are the same. Keep the politeness.
        for j in (i+2)..<min(i+4,c.count) {
            let bridge = j == i+2 ? nil : c[j-1]
            if let bridge, (!commas.contains(c[j-2].stop) || !commas.contains(bridge.stop) ||
                !matches(bridge.body,#"^(?:带到|带来|带去|送到|拿到|送来|送去|交到|放到).{1,14}(?:就好|就行)$"#) ||
                matches(bridge.body,#"叫|让|他|她|你|别人|如果|除非|得|再给"#)) { break }
            if c[j].body == "麻烦你" + a[5], a[4].hasSuffix("你帮我"), commas.contains(c[i+1].stop) {
                if !request.contains("麻烦"), let r = request.range(of:"你帮我") { request.replaceSubrange(r, with:"麻烦你帮我") }
                if let bridge { tail = "，" + bridge.body }
                end = j+1
                break
            }
        }
        let text = topic + "，" + request + a[5] + tail + c[end-1].stop
        return Edge(end:end,output:text,gain:4)
    }

    // Bind a detailed observation to the speaker who explicitly restates that
    // same percept. The detailed statement must be a location + an exact
    // unchanged percept + an optional measurement, without another predicate.
    private static func observation(_ c:[Clause], at i:Int) -> Edge? {
        guard i+2 < c.count, commas.contains(c[i].stop), commas.contains(c[i+1].stop),
              !questionOrExclamation.contains(c[i+2].stop),
              !c.dropFirst(i+3).contains(where: { matches($0.body,#"大小|尺寸|范围|面积|数量|几圈|多大|只是猜|估出来|只是估|听别人|听说|没看见|没听见|没亲眼|没亲耳|(?:圈|片|层|滴).{0,5}(?:猜|估|说的|告诉我)"#) }),
              let encounter = capture(c[i].body,#"^我(?:刚才|刚刚|刚|方才)?(看|听|闻|摸)了(?:一)?(?:眼|下|会儿|阵)(.+)$"#),
              !matches(encounter[2],#"他|她|说|问|消息|讲|听说|别人|让|假设|似乎|可能"#),
              let restated = capture(c[i+2].body,#"^(?:我的意思是|我是说|也就是说|就是说)我(看见|看到|听见|听到|闻到|摸到)(.+)$"#),
              restated[1].hasPrefix(encounter[1]),
              let core = capture(restated[2],#"^((?:这|那)(?:儿|里|边))(.{1,4}?)(了)?$"#),
              !matches(core[2],#"像|似|可能|不|没|说|猜|想|才|也|有点"#),
              tokens(core[2]).count == 1,
              let cls = tokens(core[2]).first?.tag, [.adjective,.verb,.noun].contains(cls),
              let raw = c[i+1].body.range(of:restated[2]),
              c[i+1].body[raw.upperBound...].range(of:#"^(?:|一(?:小|大|整)?[圈片块层点滴团道条撮滩])$"#,options:.regularExpression) != nil else { return nil }
        let place = String(c[i+1].body[..<raw.lowerBound])
        guard (1...6).contains(place.count), tokens(place).allSatisfy({ [.noun,.adjective,.particle].contains($0.tag) }),
              !matches(place,#"据|传|称|好像|似乎|也许|看|听|闻|摸|说|问|不|没|竟|才"#) else { return nil }
        let post = i+3 < c.count ? c[i+3].body : ""
        let punct = commas.contains(c[i+2].stop) && matches(post,#"^.{0,9}(?:是不是|会不会|能不能).{0,18}我(?:不敢|不能|还不|不清楚|不确定)"#) ? "。" : c[i+2].stop
        return Edge(end:i+3, output:c[i].original + restated[1] + c[i+1].body + punct, gain:4)
    }

    // Compare the *antecedent / 再 / action* slots separately. A shorter
    // restatement may omit the explicit onset of an action. The entire first
    // statement, including the onset, remains; a different actor, timing,
    // polarity or object prevents the fold.
    private static func conditionalEcho(_ c:[Clause], at i:Int) -> Edge? {
        guard i+2 < c.count, commas.contains(c[i].stop), commas.contains(c[i+1].stop),
              matches(c[i].body,#"^(?:如果|要是|一旦).+"#),
              let a = capture(c[i+1].body,#"^(就等|那就等|先等)(.{2,22}?)再(.{1,15})$"#),
              let b = capture(c[i+2].body,#"^(.{2,22}?)再(.{1,15})$"#), a[2] == b[1],
              !matches(a[2],#"还是|否则|谁|有人说|他们说|另|或者|先别|再说"#),
              !matches(b[2],#"说|再|还|不|只有|没|才|另外|哪|谁|\d|[甲乙丙]"#),
              a[3] == b[2] || a[3] == "开始" + b[2] ||
                (a[3] == "开" + b[2] && ["吃","练","跑","讲","打","播","唱","演"].contains(b[2])),
              ["；",";","。",""].contains(c[i+2].stop) else { return nil }
        return Edge(end:i+3,output:c[i].original + c[i+1].body + c[i+2].stop,gain:3)
    }

    // The speaker explicitly reports a past error, repeats that same speaker
    // and speech verb with the old value, then supplies the replacement.
    // Move the temporal modifier onto the original speaker and retain both
    // values, including an uncertainty or exception after the corrected one.
    private static func explicitCorrection(_ c:[Clause], at i:Int) -> Edge? {
        guard i+2 < c.count, commas.contains(c[i].stop), commas.contains(c[i+1].stop),
              let a = capture(c[i].body,#"^(.{2,32}?)(我|我们)(说|讲|记|写|报|念)错了$"#),
              let b = capture(c[i+1].body,#"^(我|我们)(刚才|刚刚|刚|之前|先前)(说|讲|记|写|报|念)的(?:就是|是)(.+)$"#), a[2] == b[1], a[3] == b[3],
              let corrected = capture(c[i+2].body,#"^(其实|实际|实际上|准确地说)(?:应该)?是(.+)$"#),
              corrected[2] != b[4], !matches(a[1],#"说|问|让|希望|竟|反问|责怪|怪|质疑|是不是|以为|知道|指责|否认|不承认|如果|假如|这并非|[他她]|[？?]"#),
              let head = tokens(a[1]).last, head.tag == .noun,
              !matches(b[4],#"不是|其实|不对|[？?]|有人说|据说|听说|我以为|或者|也许"#) else { return nil }
        let text = a[1] + "，" + a[2] + b[2] + "误" + a[3] + "成了" + b[4] + "。" + c[i+2].original
        return Edge(end:i+3,output:text,gain:3)
    }
}
