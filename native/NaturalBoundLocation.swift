import Foundation

/// One speaker retracts the compass direction of a gate in a single location
/// instruction. Replace that gate alone and keep the withdrawn label explicit.
enum BoundLocation {
    private static let venues = "果园|公园|校园|学校|厂区|园区|农场|营地|大院|会场|场馆|展馆|剧院|商场|医院|车站|市场|仓库|码头|操场|球场|货场|体育馆|图书馆|博物馆|植物园|动物园|停车场|游乐园|训练场|田径场|物流园"
    private static let roles = "师傅|司机|送货员|配送员|快递员|快递小哥|工作人员|志愿者|同事|保安|领队|老师|家长|大家|我们|咱们|你们|他们|她们|我爸|我妈|我|你"
    private static let day = "(?:今早|明早|今晚|明晚|今天|明天|后天|早上|上午|中午|下午|傍晚|晚上|周[一二三四五六日末])(?:一早|早上|上午|中午|下午|傍晚|晚上)?"
    private static let time = "(?:(?:" + day + ")?(?:送|运|搬|取|卸|交|接|领)[\\p{Han}]{1,9}(?:的时候|时)|" + day + ")"
    private static let site = "(?:" + venues + ")"
    private static let role = "(?:" + roles + ")"
    private static let gate = "([东西南北])(侧入口|入口|侧门|大门|门口|门)"
    private static let motion = "(?:停在|停到|等在|到达|前往|去|到|在)"
    private static let afterGate = "(集合|碰头|会合|停车|下车|等候|等|接人|接货|取货)?"
    private static let cue = "(?:(?:哎呀|哎|呃|啊|哦|欸|不对)[，,]?)?我(?:刚才)?把(门的方向|入口的方向|方向|方位|入口|门)(?:说|讲)(?:反了|颠倒了)"
    private static let frame = try! NSRegularExpression(pattern:
        "^((?:" + time + "[，,])?(?:(?:请|麻烦)?让|请|麻烦)?" + role +
        "(?:先)?" + motion + "(" + site + ")(?:的)?)" + gate + afterGate +
        "[，,]" + cue + "[，,](?:是|我说的是)(?:(" + site + ")(?:的)?)?" + gate + "(?=。|$)")
    private static let impossible = try! NSRegularExpression(pattern:
        #"[？?！!：:“”‘’「」『』《》"'\x{0060}\n\r]|转述|引用|台词|原话|照念|复述|听说|据说|假如|假设|如果|倘若|万一|是否|能否|哪(?:个|一侧|扇)门|难道|是不是|吗"#)
    private static let opposites = ["南":"北", "北":"南", "东":"西", "西":"东"]

    // Later directions may still use either gate. Only accept independent
    // physical descriptions and explicit notifications; other continuations may
    // refer back to the correction itself or introduce a second change.
    private static let locationFact = try! NSRegularExpression(pattern:
        #"^(?:(?:那条|这条|那段|这段)路|那边|这边|口|里面|外面|旁边|附近)?(?:(?:今天|现在|还|暂时|临时|正在|已经|正|在){0,3}(?:施工|补坑|修路|铺路|积水|封闭|封路|通车|开放|关着|开着|锁着|检修|堵车)(?:了)?|(?:有|没有)人(?:在那儿|在那里|在门口)?(?:(?:拿|带|推|举|拎)(?:着)?(?:手推车|小推车|推车|车|雨伞|伞|钥匙|牌子|牌|货单))?(?:在)?(?:等着|等候|等车|等人|接应|接人|接货))$"#)
    private static let notify = try! NSRegularExpression(pattern:
        "^(?:(?:你|您)(?:记得)?|请你|麻烦你)?(?:跟|和)" + role + "(?:说|讲)一(?:声|下)$")
    private static let avoid = try! NSRegularExpression(pattern:
        #"^(?:别让|免得|省得)(?:他|她|他们|她们|师傅|司机)(?:白绕|白跑|跑空|绕路|走冤枉路)(?:一趟|一圈)?$"#)

    private static func matches(_ regex: NSRegularExpression, _ s: String) -> Bool {
        regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    private static func supportsTail(_ tail: String, venue: String, gates: [String]) -> Bool {
        if tail.isEmpty || tail == "。" { return true }
        guard tail.first == "。" else { return false }
        let clauses = tail.dropFirst().split(whereSeparator: { "。，,；;".contains($0) })
        guard !clauses.isEmpty, clauses.count <= 6 else { return false }
        let labels = gates + gates.map { venue + $0 } + gates.map { venue + "的" + $0 }
        return clauses.allSatisfy { piece in
            let words = String(piece)
            if matches(notify, words) || matches(avoid, words) { return true }
            return labels.contains { words.hasPrefix($0) && matches(locationFact, String(words.dropFirst($0.count))) }
        }
    }

    static func draft(source: String) -> String? {
        guard (12...600).contains(source.count), !matches(impossible, source),
              let m = frame.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)),
              let span = Range(m.range, in: source) else { return nil }
        func field(_ i: Int) -> String { Range(m.range(at: i), in: source).map { String(source[$0]) } ?? "" }
        let place = field(2), first = field(3), kind = field(4), cueNoun = field(6)
        let repeatedPlace = field(7), second = field(8)
        guard field(9) == kind, opposites[first] == second,
              repeatedPlace.isEmpty || repeatedPlace == place,
              !cueNoun.contains("入口") || kind.contains("入口"),
              !cueNoun.contains("门") || kind.contains("门") else { return nil }
        let old = first + kind, new = second + kind
        let tail = String(source[span.upperBound...])
        guard supportsTail(tail, venue: place, gates: [old, new]) else { return nil }
        return field(1) + new + field(5) + "，不是" + old + tail
    }

    static func permits(source: String, candidate: String) -> Bool {
        source != candidate && draft(source: source) == candidate
    }
}
