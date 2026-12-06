import Foundation
import NaturalLanguage

/// Prove a correction by reconstructing the surviving utterance from source spans.
/// A cue such as "我说错了" identifies the boundary. It does not itself license
/// deleting everything on its left, or treating an arbitrary suffix as a complete repair.
enum NaturalCorrectionCertificate {
    private struct Clause {
        let text: String
        let start: String.Index
        let end: String.Index
    }

    // Colons, quotes and question punctuation convey scope. They must not be
    // treated as comma-equivalent boundaries inside either copy.
    private static let separators = CharacterSet(charactersIn: "，,。；;")
    private static let cue = #"^(?:(?:啊|哦|哎|不对|等下|等等))?(?:我(?:刚才)?|刚才我)(?:说|讲|记)(?:反|错|颠倒)了$"#
    private static let echo = #"^(?:我?刚才(?:说|讲)(?:的)?|我(?:说|讲)的)(.{1,32}?)(?:说得不准|讲得不准|说错了|讲错了|不准确)$"#
    private static let stopWords = Set(["等等", "等下", "等会儿", "等一下", "不对", "哦", "哎"])
    private static let reporting = #"听(?:见|到|说)|听[他她你].{0,6}说|据说|声称|转述|复述|原句|原话|台词|例句|示例|朗读|引用|举例|比方|(?:说|讲)这句话|(?:[他她你]|对方|别人|有人)(?:刚才)?(?:说|讲|问)|对(?:我|他|她|你)说|(?:写着|念作|抄的)|(?:说|问|讲|告诉我)(?:道|过)?[，,：:]|引号"#
    private static let unsafePunctuation = CharacterSet(charactersIn: "“”‘’「」『』《》\"':：？?！!\n\r")

    private static func matches(_ text: String, _ regex: String) -> Bool {
        text.range(of: regex, options: .regularExpression) != nil
    }

    private static func capture(_ text: String, _ regex: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: regex),
              let result = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<result.numberOfRanges).map { index in
            Range(result.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    private static func clauses(_ text: String) -> [Clause] {
        var parts: [Clause] = []
        var start = text.startIndex
        func append(_ end: String.Index) {
            let words = String(text[start..<end]).trimmingCharacters(in: .whitespaces)
            if !words.isEmpty { parts.append(Clause(text: words, start: start, end: end)) }
        }
        for index in text.indices where text[index].unicodeScalars.allSatisfy(separators.contains) {
            append(index)
            start = text.index(after: index)
        }
        append(text.endIndex)
        return parts
    }

    private static func introduced(_ text: String) -> String {
        for prefix in ["我说的是", "我是说", "其实是", "是"] where text.hasPrefix(prefix) {
            return String(text.dropFirst(prefix.count))
        }
        return text
    }

    private struct Slot {
        let key: String
        let range: NSRange
        let value: String
    }

    // These are grammatical dimensions, not project vocabulary. Give clock
    // times and complete ranges precedence over bare numbers. Digits inside
    // arbitrary names or identifiers are never considered replaceable slots.
    // A bare number is a value of a field only where the same clause names that
    // field right before it ("运费是二十", "份数定为三"); elsewhere it stays literal.
    private static let number = #"[零〇一两二三四五六七八九十百千万0-9]+"#
    private static let quantityFields = #"(?:数量|份数|人数|金额|费用|价格|票价|重量|时长|运费|邮费|快递费|手续费|房租|租金|定金|押金|工资|学费|车费|餐费|药费|差价|单价|总价|总额|余额|预算)"#
    private static let namedValue = "(?:" + quantityFields + #"(?:是|为|定为|定在|订在|订为|改到|改为|设为|记为))"#
    // The field a corrected calendar or clock value belongs to. One list names
    // the field before a governed ellipsis and the word a later demonstrative
    // points back at, so the two readings of "time field" never disagree.
    private static let timeFields = #"(?:日期|时间|时刻|开会日|交货日|出发日|开始日|截止日)"#
    private static let slotPattern = try! NSRegularExpression(pattern:
        #"((?:周|星期|礼拜)[一二三四五六日天])|((?:今天|明天|后天|昨天|前天))|((?:凌晨|早上|上午|中午|下午|傍晚|晚上))|((?:[零〇一两二三四五六七八九十百0-9]+)(?:点|时)(?:半|整|一刻|三刻|[零〇一两二三四五六七八九十0-9]+分)?)|((?:[零〇一两二三四五六七八九十百千万0-9]+)(分钟|小时|天|周|个月|年|号|日|份|张|件|个|只|台|箱|盒|套|间|瓶|本|片|节|枚|粒|支|根|包|袋|组|排|座|层|本|册|次|位|人|元|块))|(?<="# + namedValue + #")([零〇一两二三四五六七八九十百千万0-9]+)"#)

    private static func slots(_ text: String) -> [Slot] {
        let range = NSRange(text.startIndex..., in: text)
        return slotPattern.matches(in: text, range: range).compactMap { m in
            guard let s = Range(m.range, in: text) else { return nil }
            let index = (1...7).first { m.range(at: $0).location != NSNotFound }!
            // 7: the governed bare number. It shares the quantity dimension of 5
            // with an empty unit, so "二十" and "十二" match while "二十" and
            // "十二元" do not.
            let unit = index == 5 ? (text as NSString).substring(with: m.range(at: 6)) : ""
            return Slot(key: "\(index == 7 ? 5 : index):\(unit)", range: m.range, value: String(text[s]))
        }
    }

    /// A bare "周五" or "四份" identifies a field only when the surrounding
    /// *source* syntax already names that field and its entire value is the
    /// replaceable span. A date-shaped substring inside a name (周一围),
    /// brand, code, or free object phrase is never a field by itself.
    private static func governedEllipsis(old: String, original: [Slot], proposed: [Slot]) -> Bool {
        guard proposed.count == 1, let replacement = proposed.first,
              let field = original.first(where: { $0.key == replacement.key }),
              let span = Range(field.range, in:old), span.upperBound == old.endIndex else { return false }
        let head = String(old[..<span.lowerBound])
        guard !matches(head,#"姓名|名字|名叫|名为|叫做|叫作|昵称|商标|书名|片名|产品名|品牌|代号|代称|编号|型号|代码|密码|缩写|题名"#) else { return false }
        let category = field.key.hasPrefix("5:") ? "quantity" : "temporal"
        if category == "temporal" {
            // "会议改到周四": a rescheduling verb right before the value names
            // the time field itself, whatever event it moves.
            return matches(head, timeFields + "(?:是|为|定为|定在|订在|订为|改到|改为|设为|记为)$") ||
                matches(head, "(?:改到|改在|改为|挪到|挪至|调到|调至|移到|延到|延至|推迟到|提前到|定在|定到)$")
        }
        return matches(head, quantityFields + "(?:是|为|定为|定在|订在|订为|改到|改为|设为|记为)$")
    }

    // Source order and sentence boundaries of a conditional and its consequent
    // matter. Suppress cross-clause movement where its scope is unresolved.
    private static func conditional(_ text: String) -> Bool {
        matches(text, #"如果|要是|假如|假设|假使|倘若|只要|只有|仅在|只在|除非|万一|一旦|否则|不然|的话|条件|情况下|取决于|前提|视.{0,12}而定|(?<!刚)(?<!方)才|才能|遇到|遇上|要看|[前后]方可|[时后]再|之前|之后|期间"#)
    }

    private static func filledSlots(old: String, repair: String) -> String? {
        let original = slots(old)
        var proposed = slots(repair)
        // "是十二" names no field of its own. The whole of such a repair is the
        // new value only where the withdrawn clause holds one bare number that
        // its own words govern ("运费是二十").
        if proposed.isEmpty, matches(repair, "^" + number + "$"),
           original.count == 1, original[0].key == "5:" {
            proposed = [Slot(key: "5:", range: NSRange(location: 0, length: (repair as NSString).length), value: repair)]
        }
        guard !proposed.isEmpty else { return nil }
        let patched = NSMutableString(string: old)
        var changes: [(NSRange, String)] = []
        for slot in proposed {
            let peers = original.filter { $0.key == slot.key }
            guard peers.count == 1, proposed.filter({ $0.key == slot.key }).count == 1 else { return nil }
            if peers[0].value != slot.value { changes.append((peers[0].range,slot.value)) }
        }
        guard !changes.isEmpty else { return nil }
        for (range,value) in changes.sorted(by: { $0.0.location > $1.0.location }) {
            patched.replaceCharacters(in: range, with: value)
        }
        let result = patched as String
        // A complete repeated proposition supplies its own context. For an
        // elliptical value the speaker must have corrected just the value(s),
        // rather than introduced a new role, possibility, or condition.
        let remainder = NSMutableString(string: repair)
        for slot in proposed.reversed() { remainder.replaceCharacters(in: slot.range, with: "") }
        if result != repair {
            guard remainder.length == 0, result.contains(repair), governedEllipsis(old:old,original:original,proposed:proposed),
                  !matches(old, #"不|没|别|仅|只|除|才|如果|要是|假如|万一|否则|或|到底|还是|以为|认为|说|问|叫|让|吗|呢|能否|可否|哪|几|多少|按.{0,5}算|之前|之后|以前|以后|[前后]才|分之|百分|千分|万分|都|之间|以内|以外|到[零〇一两二三四五六七八九十百0-9]|至[零〇一两二三四五六七八九十百0-9]"#),
                  !matches(old, #"[A-Za-z][0-9]|[0-9][A-Za-z]|[+%％〜～~±–—－-]"#),
                  !changes.contains(where: { change in
                      let (span, _) = change
                      let tail = (old as NSString).substring(from: NSMaxRange(span))
                      return matches(tail, #"^(?:半|刻|整点|分钟|秒|点|分|钟|左右|上下|前|后|多|来|至|到|余|出头|[零〇一两二三四五六七八九十百0-9])"#)
                  }) else { return nil }
        }
        return result
    }

    private static let assignment = #"(寄给|递给|交给|送给|留给|分给|还给|发给|给|放在|摆在|搁在|放到|摆到|搁到|放|摆|搁)([\p{Han}A-Za-z0-9]{1,22})"#
    private static func sameAction(_ before: String, _ after: String) -> Bool {
        before == after || ["放在", "摆在", "搁在"].contains(before) && String(before.dropLast()) == after
    }

    /// The repair states both assignments. The discarded fragment must impose
    /// no other constraint: its old item is specifically named again, and the
    /// first corrected instruction repeats the old action and goal.
    private static func reassignment(old: String, repair: String, following: String?) -> [String] {
        guard let after = following,
              let previous = capture(old, "^把(.{1,20}?)" + assignment + "$"),
              let current = capture(repair, "^(.{1,20}?)" + assignment + "$"),
              sameAction(previous[1], current[1]), previous[2] == current[2],
              let last = capture(after, #"^(.{1,20}?)(?:给|留给|拿给|送给|递给|交给|寄给)([^，。]{1,20})$"#) else { return [] }
        let oldItem = last[0]
        let markedObject = current[0].hasPrefix("把")
        let newItem = markedObject ? String(current[0].dropFirst()) : current[0]
        guard oldItem != newItem, !newItem.hasPrefix("把"), !oldItem.isEmpty,
              [oldItem, newItem].allSatisfy({ matches($0, #"^[\p{Han}A-Za-z0-9]{1,14}$"#) &&
                !matches($0, #"和|或|都|才|先|再|如果|要是|替|帮|请|不|别|没|给|让|被|只要|听说|[我你他她]"#) })
        else { return [] }
        let initialItem = previous[0]
        guard initialItem.hasPrefix(oldItem) else { return [] }
        let classifier = String(initialItem.dropFirst(oldItem.count))
        // "把牛奶那杯放在我这边" is fully accounted for. A modifier such as
        // "没开封的", a count, or a deadline would be silently lost otherwise.
        guard classifier.isEmpty && markedObject ||
              matches(classifier, #"^[这那](?:杯|瓶|袋|盒|箱|包|件|份|本|张|台|把|罐|捆|套|盘|碗|支|根|块)$"#) else { return [] }
        return [repair, "把" + newItem + previous[1] + previous[2]]
    }

    /// A standalone "不是" retracts the trailing value of the clause before it
    /// when the affirmative repair repeats that clause's own completed verb
    /// phrase with one new bare number: "定金我先付了五百，不是，是付了八百".
    /// Units, when present, must be identical on both sides, the predicate
    /// carries no modal or approximative adverb, and the withdrawn number is
    /// not echoed after the repair: such an anaphora keeps the source.
    private static func echoedVerbNumber(_ old: String, _ repair: String, later: String) -> String? {
        let unit = #"(元|块|张|份|个|只|箱|盒|瓶|次|天|小时|分钟|周|月|年|吨|公斤|克|米|公里|页|台|件|套|支|根|包|袋|人|位|名|趟|遍|回|斤|升)?"#
        guard let a = capture(old, #"^([\p{Han}]{1,24}?[了过])("# + number + #")"# + unit + #"$"#),
              let b = capture(repair, #"^是?([\p{Han}]{1,24}?[了过])("# + number + #")"# + unit + #"$"#),
              b[0].count >= 2, a[1] != b[1], a[2] == b[2], a[0].hasSuffix(b[0]),
              !later.contains(a[1]),
              !matches(a[0] + b[0], #"不|没|别|如果|要是|或者|还是|可能|大概|大约|左右|上下|先别|几乎|差点|好像|似乎|快要|将要"#) else { return nil }
        return a[0] + b[1] + b[2]
    }

    private static func echoedSubstitution(old: String, cueText: String, repair: String) -> String? {
        guard let phrase = capture(cueText, echo)?.first, !phrase.isEmpty,
              old.hasSuffix(phrase), old.components(separatedBy: phrase).count == 2,
              let verb = ["寄", "发", "交", "放", "送", "留", "还", "拿", "递", "摆", "搁"].first(where: { phrase.hasPrefix($0) }),
              repair.hasPrefix(verb),
              matches(String(repair.dropFirst(verb.count)), #"^(?:给|在|到|往|向)[\p{Han}A-Za-z0-9]{1,18}$"#),
              !matches(phrase + repair,  #"不|没|是否|才|只要|还是|或者|帮|代|替|转述|先别"#)
        else { return nil }
        return String(old.dropLast(phrase.count)) + repair
    }

    /// Both clauses have the same complete predicate frame and differ in a single
    /// bounded nominal/adjectival argument. Only the latter clause is returned.
    private static func repeatedFrame(_ old: String, _ repair: String) -> Bool {
        let a = Array(old), b = Array(repair)
        guard a.count <= 80, b.count <= 80 else { return false }
        var head = 0
        while head < min(a.count,b.count), a[head] == b[head] { head += 1 }
        var tail = 0
        while tail < min(a.count,b.count) - head, a[a.count - tail - 1] == b[b.count - tail - 1] { tail += 1 }
        guard head + tail >= 3, head + tail < min(a.count,b.count) else { return false }
        let shared = String(a.prefix(head)) + "，" + String(a.suffix(tail))
        guard matches(shared, #"负责|属于|安排|确定|准备|联系|通知|答复|计入|登记|开会|参加|[送发搬放摆拿递交收领送寄换订定拿问去来在给由是找等留带跑骑坐买用到去归]"#) else { return false }
        for value in [String(a[head..<(a.count-tail)]),String(b[head..<(b.count-tail)])] {
            guard (1...10).contains(value.count), matches(value,#"^[\p{Han}]+$"#),
                  !matches(value,#"别|不|没|才|只|却|就|也|都|又|更|另|同|除|或|但|和|及|而|与|给|被|让|若|等|到|先|再|说|问|了|过|还|有|能|可|会|要|应|请|咱|[我你他她它]们|因为|虽然|之后|以前|已|可能|准许|曾经|总是|肯定|刚才|似乎"#) else { return false }
            let tagger = NLTagger(tagSchemes:[.lexicalClass])
            tagger.string = value
            let full = value.startIndex..<value.endIndex
            tagger.setLanguage(.simplifiedChinese,range:full)
            let (tag, span) = tagger.tag(at:value.startIndex,unit:.word,scheme:.lexicalClass)
            if value.count == 1, "东西南北左右前后里外".contains(value), tail > 0 { continue }
            guard span == full, [.noun,.adjective,.pronoun].contains(tag) else { return false }
        }
        return true
    }

    /// A named property, followed by the speaker's old value and its explicit
    /// replacement. Both values must be complete expressions of the property.
    /// Preserve any following uncertainty or exception verbatim.
    private static func propertyCorrection(_ source: String, _ parts: [Clause]) -> String? {
        guard parts.count >= 3,
              let header = capture(parts[0].text, #"^(.{1,40}?(?:时间|时段|日期|日子|数量|金额|费用|价格))我(?:刚才)?(?:说|讲|记)错了$"#),
              let wrong = capture(parts[1].text, #"^我刚才(?:说的是|讲的是|说成了|记成了)(.+)$"#),
              let fix = capture(parts[2].text, #"^(其实是|实际是|正确的是|应该是)(.+)$"#),
              !matches(header[0], #"不|没|如果|假如|假设|假定|假使|只要|万一|除非|倘若|尽管|即使|哪怕|也许|要是|虽然|以为|听|说|问|猜|以前|曾经|当时|难道|谁|肯定|可能|本来|后来|确实|是否|到底"#),
              wrong[0] != fix[1]
        else { return nil }
        let digits = #"[零〇一两二三四五六七八九十百千万0-9]+"#
        let date = #"(?:周|星期|礼拜)[一二三四五六日天]"#
        let part = #"(?:凌晨|早上|上午|中午|下午|傍晚|晚上|午后|夜里)"#
        let day = #"(?:每天|每晚|每周|每个工作日|工作日|周末|今天|明天|昨天|后天|前天|月底|月初)"#
        let clock = digits + #"(?:点|时)(?:半|整|一刻|三刻|"# + digits + #"分)?"#
        let calendar = digits + #"(?:年|月|号|日)"#
        let atom = "(?:" + [date+"(?:到|至)"+date, date, day, part, clock+"(?:到|至)"+clock, clock, calendar].joined(separator:"|") + ")"
        if matches(header[0], #"时间$|时段$|日期$|日子$"#) {
            guard [wrong[0],fix[1]].allSatisfy({ matches($0, "^" + atom + "{1,5}$") }) else { return nil }
        } else {
            // A bare value is complete here because the header names its field.
            let bare = [wrong[0], fix[1]].allSatisfy { matches($0, "^" + number + "$") }
            let before = slots(wrong[0]), after = slots(fix[1])
            guard bare || (before.count == 1 && after.count == 1 && before[0].value == wrong[0] && after[0].value == fix[1] &&
                  before[0].key == after[0].key && before[0].key.hasPrefix("5:")) else { return nil }
        }
        // Remove only the stale value. Keeping the speaker's original attribution
        // avoids attaching a discourse modifier of "said it wrong" to the value.
        return String(source[..<parts[1].start]) + source[parts[2].start...]
    }

    private static let echoedValue = #"^(?:呃|啊|欸|哦|哎|嗯)?我(?:怎么|竟然|怎么会)?(?:又|老是|总是)(?:说|讲|报|念)(?:成|了)?(.{1,20}?)(?:了)?$"#
    private static let bareRetraction = #"^(?:(?:呃|啊|哦|哎|欸)?不对){1,2}$"#
    private static let bareDenial = #"^(?:(?:呃|啊|哦|哎|欸)?不是){1,2}$"#

    // A unit here is a duration. Calendar dates, quantities, units of distance,
    // and rates per unit are not interchangeable with elapsed time.
    private static let digits = #"[零〇一两二三四五六七八九十百千万0-9]+"#
    private static let durationAtom = "(?:" + digits + #"(?:个)?半(?:小时|钟头|星期|月)|半(?:个)?(?:小时|钟头|分钟|秒钟|天|年|月)|"# + digits + #"(?:个)?(?:小时|钟头|分钟|秒钟|秒|天|日|周|星期|月|年)(?:半)?)"#
    private static let duration = "(?:" + durationAtom + "){1,3}"
    private static let fromOrigin = #"^从([\p{Han}A-Za-z0-9]{1,16}?)(开始计时|开始算|开始计|来算|算起|起算|起计|算)$"#
    private static let unmeasured = #"没|不|未|别|差|多|少|至少|至多|仅|只|才|能|要|须|必|可能|应该|估|大约|大概|近|以内|超过|顶多|起码|将|正好|足足|扣|减|另|约|左右|假如|如果|倘若|万一|除非|声称|以为|认为|听说|是不是|或|规定|上限|下限|[零〇一两二三四五六七八九十百千万0-9]"#

    /// The speaker names the erroneous measurement origin, repeats a new
    /// origin with the same governing operation and exact duration, and leaves
    /// every other part of the original event in place.
    private static func correctedOrigin(_ source: String, _ parts: [Clause], at i: Int, echo: String) -> [String] {
        let old = parts[i-1], new = parts[i+1]
        guard let before = capture(echo, fromOrigin), old.text.components(separatedBy:echo).count == 2,
              let site = old.text.range(of:echo), !matches(String(old.text[..<site.lowerBound]),unmeasured),
              !matches(before[0],#"如果|要是|除非|或者|不|没|未|可能|大概|至少|必须|仅在|只要|另起|扣除"#) else { return [] }
        let operatorText = NSRegularExpression.escapedPattern(for:before[1])
        let pattern = "^从([\\p{Han}A-Za-z0-9]{1,16}?)" + operatorText + "(.+)$"
        guard let after = capture(introduced(new.text),pattern), before[0] != after[0],
              !matches(after[0],#"如果|要是|除非|或者|不|没|未|可能|大概|至少|必须|仅在|只要|另起|扣除"#) else { return [] }
        // Parsing both full tails prevents e.g. "十一小时" from being treated
        // as a copy of "一小时" on account of a matching suffix.
        let tail = "^([\\p{Han}]{0,12}?)(" + duration + ")$"
        guard let a = capture(String(old.text[site.upperBound...]),tail), let b = capture(after[1],tail),
              a[1] == b[1], (b[0].isEmpty || a[0] == b[0]),
              !matches(a[0]+b[0],unmeasured) else { return [] }
        let base = String(source[..<old.start]) + old.text[..<site.lowerBound] + "从" + after[0] + before[1] + old.text[site.upperBound...]
        let suffix = String(source[new.end...])
        let plain = String(base) + suffix
        // The hard stop may also be a comma only in this specifically
        // witnessed two-phase construction. Both phase durations and the
        // explicit exclusion of the second from the first remain verbatim.
        guard i+4 == parts.count, suffix.hasPrefix("。"),
              let later = capture(parts[i+2].text,"^[\\p{Han}]{1,12}(?:以后|之后)([\\p{Han}]{0,20}?)(" + duration + ")$"),
              a[1] != later[1],
              !matches(parts[i+2].text,#"如果|要是|倘若|假如|可能|只要|只有|除非|才会"#),
              matches(parts[i+3].text,"^那" + NSRegularExpression.escapedPattern(for:later[1]) + "(?:没|没有|不)(?:算进|算入|计入|计进|包括在|包含在)(?:这|前面这|刚才这)?" + NSRegularExpression.escapedPattern(for:a[1]) + "(?:里|里面|内)?$") else { return [plain] }
        return [plain, String(base) + "，" + suffix.dropFirst()]
    }

    /// A scalar interval ("周三午休") may annotate the previous complete event.
    /// Keep the location and participant phrase untouched; moving an adjunct
    /// across a negation, modal, nested event, or another time is unsupported.
    private static func timeEcho(_ source: String, _ parts: [Clause], at i: Int) -> [String] {
        guard i > 0, i + 1 < parts.count,
              let echo = capture(parts[i].text, echoedValue)?.first else { return [] }
        if capture(echo,fromOrigin) != nil { return correctedOrigin(source,parts,at:i,echo:echo) }
        let old = parts[i-1], next = parts[i+1], new = introduced(next.text)
        guard slots(old.text).filter({ $0.value == echo }).count == 1,
              !new.contains(echo), let fixed = filledSlots(old: old.text,repair:new), !fixed.contains(echo), fixed == new ||
              (slots(new).count == 1 && slots(new)[0].value == new) else { return [] }
        let plain = String(source[..<old.start]) + fixed + source[next.end...]
        if conditional(source) { return [plain] }
        guard i >= 2, (source[parts[i-2].end..<old.start]).allSatisfy({ "，, ".contains($0) }),
              let time = capture(fixed,#"^((?:周|星期|礼拜)[一二三四五六日天]|今天|明天|后天|昨天|前天)(早上|上午|午休|中午|下午|傍晚|晚上|夜里)?$"#),
              !time.isEmpty,
              let phrase = capture(parts[i-2].text,#"^([\p{Han}]{1,10}?)?(我们|你们|我|你)(放|送|拿|交|寄|发|带|取|还|去|来)([\p{Han}A-Za-z0-9]{1,22}?)(?:啊|呀)?$"#),
              !matches(parts[i-2].text, #"不|没|先|再|别|才|想|可能|可以|要是|如果|之后|以前|只要|因为|才能|又|请|让|应该|找我|替我"#),
              slots(parts[i-2].text).isEmpty else { return [plain] }
        if !phrase[0].isEmpty && !phrase[0].hasSuffix("的") {
            let topic = phrase[0]
            let tagger = NLTagger(tagSchemes:[.lexicalClass])
            tagger.string = topic
            let full = topic.startIndex..<topic.endIndex
            tagger.setLanguage(.simplifiedChinese, range:full)
            let (tag,span) = tagger.tag(at:topic.startIndex,unit:.word,scheme:.lexicalClass)
            guard tag == .noun && span == full else { return [plain] }
        }
        let merged = String(source[..<parts[i-2].start]) + phrase[0] + phrase[1] + fixed + phrase[2] + phrase[3] + source[next.end...]
        return [merged, plain]
    }

    /// Distinguish amount to take from contents per unit. The denominator,
    /// numerator measure, and polarity all match; only the numeric value is
    /// corrected. Do not turn the single "一盒" into a universal "每盒".
    private static func changedRate(_ old: String, _ repair: String) -> Bool {
        let pattern = #"^((?:每一|每|一)[\p{Han}]{1,3}?)(是|有|含|装有|装|含有|包含)?([零〇一两二三四五六七八九十百千万0-9]+)([\p{Han}]{1,3})$"#
        guard let a = capture(old,pattern), let b = capture(repair,pattern),
              a[0] == b[0], a[3] == b[3], a[2] != b[2],
              (a[1] == b[1] || (a[1].isEmpty && b[1] == "是") || (a[1] == "是" && b[1].isEmpty)),
              slots(a[2]+a[3]).first?.value == a[2]+a[3],
              !matches(a[0],#"替|给|不|没|别|少|多|或|和|之前|之后|假|才|只|共|都"#)
        else { return false }
        return true
    }

    private static func amountsWithExplanation(_ source: String, _ parts: [Clause], at i: Int) -> [String] {
        guard !conditional(source), i > 0, i + 2 < parts.count else { return [] }
        let old = parts[i-1], evidence = parts[i+1], next = parts[i+2]
        let repair = introduced(next.text)
        // An intervening sentence about a different product ("另外那盒…") is
        // not evidence for retracting the old product's measurement.
        guard matches(evidence.text,#"^(?:其实)?(?:我(?:刚才|刚刚|刚|方才)|(?:刚才|刚刚|方才)我)(?:看|读|查|抄|听|量|念|翻|认)(?:见|到|着|过)?(?:的是|的其实是|成了|错了|的是从).{1,40}$"#),
              !matches(evidence.text,#"如果|要是|假如|只有|还没|不确定|另一(?:盒|瓶|种|款)|另一种|另一款|下一[个种]|换成了"#),
              changedRate(old.text,repair) else { return [] }

        let prefix = String(source[..<old.start])
        let suffix = String(source[next.end...])
        let clue = capture(evidence.text,#"^(其实)?(?:我(?:刚才|刚刚|刚|方才)|(?:刚才|刚刚|方才)我)(.+)$"#)
        guard let clue else { return [] }
        let attributed = clue[0] + "我刚才说错了，" + clue[1]
        let kept = prefix + attributed + "，" + repair + suffix
        let moved = prefix + repair + "。" + attributed + suffix
        // A final "反正就 + same command/quantity" can be folded into the
        // explicit sufficiency condition already attached to that command.
        guard i == 2, i + 4 == parts.count,
              let recap = capture(parts[i+3].text,#"^(?:反正就|总之就)((?:带|拿|取|买|订|备|准备|交|印)[零〇一两二三四五六七八九十百千万0-9]+[\p{Han}]{1,2})$"#)?.first,
              parts[0].text.hasPrefix(recap), matches(parts[0].text,#"(?:就行|就好|就够了)$"#),
              !matches(parts[0].text,#"不|别|没|才|只要|如果|或者|只有|另外|再加|再带|并且|同时|加上"#)
        else {
            // The next clause may explain when or to whom the new rate applies.
            // Keep that whole run adjacent to the corrected rate. With other
            // unclassified prefix clauses, retain the transcript.
            if i != 1 { return [] }
            if i + 3 < parts.count { return [attributed + "。" + repair + suffix] }
            return [kept, moved]
        }
        let end = String(source[parts[i+3].end...])
        return [prefix + repair + "。" + attributed + end, kept, moved]
    }

    private static func changedAgent(_ source: String, _ parts: [Clause], at i: Int) -> [String] {
        guard !conditional(source), i > 0, i + 2 < parts.count,
              let slot = capture(parts[i-1].text,#"^([\p{Han}]{1,8}?)(?:的那个人|的人|的那位)是(我|你|他|她|我们|你们|他们|她们)$"#) else { return [] }
        let act = slot[0], oldAgent = slot[1], reason = parts[i+1].text
        guard reason.hasPrefix(oldAgent), matches(reason,#"(?:走不开|抽不开身|赶不及|赶不上|来不及|回不来|到不了|来不了|去不了|不在本地|不在那儿|脱不开身)$"#),
              !matches(reason,#"如果|要是|假如|不是|没说|只要|未必|不一定|并非|以后再"#),
              !matches(act,#"别|不|没|先|再|说|或者|也许"#) else { return [] }
        for j in (i+2)...min(i+3,parts.count-1) {
            let instruction = parts[j].text
            guard let agent = capture(instruction,#"^(?:让|请)([\p{Han}]{1,10}?)(?:来|去)([\p{Han}]{1,8})$"#),
                  agent[0] != oldAgent, agent[1] == act,
                  !matches(agent[0],#"们和|或|如果|要是|不|没|别|找|说|替|告诉"#) else { continue }
            var prefix = String(source[..<parts[i-1].start])
            let tail = String(source[parts[j].end...])
            let plain = prefix + source[parts[i+1].start...]
            if j == i+2 { return [String(plain)] }
            // If another clause intervenes, admit it only as an explicit
            // confirmation of the original instruction. "Still send it to the
            // office" cannot turn "my office" into a different person's office.
            guard i == 2, let repeated = capture(parts[i+2].text,#"^([\p{Han}]{1,3})还是\1([\p{Han}]{1,14})$"#),
                  let start = capture(parts[0].text,#"^([\p{Han}]{1,12}?)就([\p{Han}]{1,3}?)([\p{Han}]{1,15}?)(吧|啊|呀)?$"#),
                  start[1] == repeated[0], [repeated[1],"我"+repeated[1],"我们"+repeated[1],"你"+repeated[1],"他"+repeated[1],"她"+repeated[1]].contains(start[2]),
                  !matches(start[0]+start[2],#"不|没|或者|只有|如果|别|再|先|又|才"#)
            else { continue }
            prefix = start[0] + "还是" + start[1] + start[2] + start[3]
            return [prefix + "。" + reason + "，" + instruction + tail, String(plain)]
        }
        return []
    }

    // A correction supersedes a value only for the event being corrected.
    // A later comparison, instruction to keep both versions, ordinal, or
    // deictic reference can make the old value live again. In that case
    // preserve the original correction in context, including its attribution.
    // The resulting check is shared by both candidate admission and fallback.
    private static let backReference = #"前者|后者|二者|两者|双方|各方|它们|两边|分别|一前一后|一新一旧|对比|对照|差值|差价|差数|价差|差几|差多少|相差|差额|比较|两笔|两版|两套|两种|两个|两项|两次|两份|两天都|两组|两档|两条|两张|两人|两位|两个都|这[几两俩]|那[几两俩]|这俩|那俩|二选一|其一|其二|[前后]一个|前面(?:的|那个|那笔|提|说)|后面(?:的|那个|那笔|提|说)|(?:第[一二12]|头一|后一|前一|后面一|前面一)(?:[个位项种条次天笔份套版组档张只处码人名]|个?是)|(?:原定|原来|原先|最初|最早|旧的|旧版|旧数|老方案|原价|原数|原数额|原日期|改前|改后|更正前|更正后|之前那|刚才那|先前那|先说的|后说的|上一个|上一笔|上一版|上一档|最先说的|先报的|后报的|留底|留档|保留原)|(?:那一?|该|同一)(?:天|号码|金额|数|价格|日期)|(?:一起|一并|都要|都得|都给|都留|都写|都记|都标|都列|各自|同时保留|照常|照旧|依旧|前后(?:两?[个数值]|都)|旧(?:数|值)|刚才那[个笔])|(?:别|不要|不用|不必|不能|不可|不许)只(?:留|记|写|存|发|用|贴|填|报|放|取)(?:改(?:好|后|过|正)的?|新的?)"#

    // A demonstrative before a bare classifier ("那个", "那两个", "那笔")
    // points at the withdrawn value when it stands alone ("那个作废", "那两
    // 个都留") or when the next word names the corrected field, which a noun
    // tag also reads as a noun ("那个时间也记进备忘录" — the time is the very
    // value being corrected). Field class and a later keep-both dependency are
    // positive evidence and are read before the tag. Before another noun with
    // neither it names that object ("那个指示牌也换一下") and the correction
    // stands on its own. A continuation whose class is unknown keeps the
    // protection.
    private static let classifierReference = try! NSRegularExpression(pattern: #"(?:那一?|该|同一)(?:个人|笔|批|次|份|位|个|项|档|版|种|组|条)"#)
    private static let valueHead = "^(?:" + timeFields + "|数|金额|价格|价钱|号码|价|值)"

    private static func namesWithdrawnValue(_ later: String) -> Bool {
        if matches(later, backReference) { return true }
        let ns = later as NSString
        let found = classifierReference.matches(in: later, range: NSRange(location: 0, length: ns.length))
        guard !found.isEmpty else { return false }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = later
        tagger.setLanguage(.simplifiedChinese, range: later.startIndex..<later.endIndex)
        for m in found {
            let head = NSMaxRange(m.range)
            let rest = ns.substring(from: head)
            if head >= ns.length || matches(String(rest.prefix(1)), #"^[\s，,。；;！？!?]"#) { return true } // stands alone
            if matches(rest, valueHead) { return true } // counted into the value
            guard let index = Range(NSRange(location: head, length: 0), in: later)?.lowerBound else { return true }
            let (tag, word) = tagger.tag(at: index, unit: .word, scheme: .lexicalClass)
            // Another noun head names another object; a pronoun use or an
            // unknown class keeps the old value live.
            if tag != .noun || word.lowerBound != index { return true }
        }
        return false
    }

    /// A comma or full stop does not make its following clause independent.
    /// Only inspect material after the complete replacement. A distribution
    /// correction proves both assignments together, for example.
    private static func liveCorrection(_ source: String) -> String? {
        guard source.utf16.count <= 1500,
              source.rangeOfCharacter(from:CharacterSet(charactersIn:"错反颠准又")) != nil ||
              source.contains("不对") || source.contains("总是") || source.contains("老是") ||
              source.contains("不是") else { return nil }
        let parts = clauses(source)
        guard parts.count >= 3 else { return nil }
        for i in parts.indices {
            let text = parts[i].text
            var start: Int
            var finish: Int
            if i + 2 < parts.count && matches(text,#"我(?:刚才)?(?:说|讲|记)错了$"#) &&
               matches(parts[i+1].text,#"^我刚才(?:说的是|讲的是|说成了|记成了)"#) {
                start = i
                finish = i + 2
            } else {
                guard i > 0, i + 1 < parts.count,
                      matches(text,cue) || matches(text,echo) || matches(text,echoedValue) || matches(text,bareRetraction) ||
                      matches(text,bareDenial) else { continue }
                start = i-1
                if start > 0 && stopWords.contains(parts[start].text) { start -= 1 }
                finish = i+1
                if finish + 1 < parts.count {
                    let next = introduced(parts[finish].text)
                    if !reassignment(old:parts[start].text,repair:next,following:parts[finish+1].text).isEmpty ||
                       changedRate(parts[start].text,introduced(parts[finish+1].text)) { finish += 1 }
                }
            }
            guard finish + 1 < parts.count else { continue }
            let later = String(source[parts[finish+1].start...])
            // Literal re-use is also a dependency when the expression explicitly
            // names the old but not the new date/amount, even with no pronoun.
            let originalValues = Set(parts[start..<finish].flatMap { slots($0.text).map(\.value) })
            let currentValues = Set(slots(parts[finish].text).map(\.value))
            let laterValues = Set(slots(later).map(\.value))
            let repeatsOld = !originalValues.subtracting(currentValues).isDisjoint(with:laterValues)
            // The first value can still belong to the measured package or
            // class named in the explanation when the new value is restricted
            // to a different class. Keeping the old value prevents an
            // unwarranted global replacement across those entities.
            let restrictedRate = finish > i+1 &&
                changedRate(parts[start].text,introduced(parts[finish].text)) &&
                matches(parts[i+1].text,#"看|读|查|抄|听|认|量|翻|念"#) &&
                matches(later,#"(?:只|仅|仅仅|单)(?:适用于?|用于|针对|对.{1,14}生效|限于?|算在|属于)|(?:仅限|限于).{1,15}"#)
            let oldOrigin = capture(text,echoedValue)?.first.flatMap { capture($0,fromOrigin)?.first }
            let refersToOldOrigin = oldOrigin.map { origin in
                later.contains(origin) || matches(later,#"原(?:先的?)?(?:起点|基准|口径|算法)|旧(?:的)?(?:起点|基准|口径|算法)|起点差|中间差了|先说的那段|前一段|前一截|这两段|那两段"#)
            } ?? false
            if repeatsOld || restrictedRate || refersToOldOrigin || namesWithdrawnValue(later) {
                // Keep the sentence including any earlier scope governor.
                while start > 0 {
                    let gap = source[parts[start-1].end..<parts[start].start]
                    if gap.contains("。") { break }
                    start -= 1
                }
                return String(source[parts[start].start...])
            }
        }
        return nil
    }

    static func preservesReferencedCorrection(source: String, candidate: String) -> Bool {
        guard source != candidate, let protected = liveCorrection(source) else { return true }
        // Keep the complete witnessed span, including the phrase that refers
        // back. Permit formatting-only Western commas/semicolons.
        func canonical(_ text: String) -> String {
            text.trimmingCharacters(in:.whitespacesAndNewlines)
                .replacingOccurrences(of:",",with:"，")
                .replacingOccurrences(of:";",with:"；")
        }
        return canonical(candidate).contains(canonical(protected))
    }

    private static func candidates(_ source: String) -> [String] {
        guard source.utf16.count <= 1000, source.rangeOfCharacter(from: unsafePunctuation) == nil,
              source.contains("错") || source.contains("反") || source.contains("不对") || source.contains("不准") || source.contains("颠倒") || source.contains("又说") || source.contains("又讲") || source.contains("又报") || source.contains("又念") || source.contains("老是说") || source.contains("总是说") || source.contains("不是"),
              !matches(source, #"[0-9][.,，][0-9]|[零〇一两二三四五六七八九十百0-9]点[零〇一两二三四五六七八九十百0-9]+(?:元|万元|秒|瓶|倍|米|斤|两|个|份|盒|公斤)"#) else { return [] }
        guard liveCorrection(source) == nil else { return [] }
        let parts = clauses(source)
        if matches(source, reporting) {
            // A first-person description of the wrong measurement can mention
            // hearing a value. Only that exact simple evidence clause is exempt
            // from the quotation/reporting veto, not other attributed speech.
            let markers = parts.indices.filter { matches(parts[$0].text, bareRetraction) || matches(parts[$0].text, cue) }
            guard markers.count == 1, let i = markers.first, i + 2 < parts.count,
                  matches(parts[i+1].text,#"^(?:我(?:刚才|刚刚|刚|方才)|(?:刚才|刚刚|方才)我)听(?:到|见)的是[\p{Han}]{1,24}$"#),
                  !matches(String(source[..<parts[i+1].start]) + "，" + source[parts[i+1].end...],reporting) else { return [] }
            return amountsWithExplanation(source,parts,at:i)
        }
        if !conditional(source), let property = propertyCorrection(source, parts) { return [property] }
        // A pause word between two cues does not end the retraction.
        func followedByCue(_ index: Int) -> Bool {
            var next = index + 1
            while next < parts.count, stopWords.contains(parts[next].text) { next += 1 }
            return next < parts.count && matches(parts[next].text, cue)
        }
        let markers = parts.indices.filter { i in
            let text = parts[i].text
            return matches(text, cue) || matches(text, echo) ||
                   matches(text, echoedValue) || matches(text, bareRetraction) && i + 1 < parts.count && !followedByCue(i) ||
                   matches(text, bareDenial) && i + 1 < parts.count && !followedByCue(i)
        }
        guard markers.count == 1, let i = markers.first, i > 0, i + 1 < parts.count else { return [] }
        if matches(parts[i].text,echoedValue) { return timeEcho(source,parts,at:i) }
        if matches(parts[i].text,bareRetraction) || matches(parts[i].text,cue) {
            let measured = amountsWithExplanation(source,parts,at:i)
            if !measured.isEmpty { return measured }
            let reassigned = changedAgent(source,parts,at:i)
            if !reassigned.isEmpty { return reassigned }
        }
        // Adjacent cues and pauses ("哦不对，等等，我说错了，") withdraw one
        // clause: the nearest content clause before the run, never a cue.
        var oldIndex = i - 1
        while oldIndex > 0, matches(parts[oldIndex].text, cue) || matches(parts[oldIndex].text, bareRetraction) ||
              stopWords.contains(parts[oldIndex].text) { oldIndex -= 1 }
        let old = parts[oldIndex], next = parts[i+1]
        let repair = introduced(next.text)
        guard !repair.isEmpty else { return [] }
        var replacements: [String] = []
        if let slot = filledSlots(old: old.text, repair: repair) { replacements.append(slot) }
        if !conditional(source), let echoed = echoedVerbNumber(old.text, next.text, later: String(source[next.end...])) {
            replacements.append(echoed)
        }
        if matches(parts[i].text, cue) {
            if repeatedFrame(old.text, repair) { replacements.append(repair) }
            replacements += reassignment(old: old.text, repair: repair, following: i + 2 < parts.count ? parts[i+2].text : nil)
        }
        if let changed = echoedSubstitution(old: old.text, cueText: parts[i].text, repair: repair) {
            replacements.append(changed)
        }
        let prefix = String(source[..<old.start])
        let suffix = String(source[next.end...])
        return replacements.flatMap { replacement in
            let base = prefix + replacement + suffix
            guard !conditional(source), parts[i].text.hasSuffix("说反了") || parts[i].text.hasSuffix("讲反了") else { return [base] }
            return [base, prefix + "刚才我说反了，" + replacement + suffix]
        }
    }

    static func correctedDraft(source: String) -> String? { candidates(source).first }

    static func permits(source: String, candidate: String) -> Bool {
        guard !candidate.isEmpty, candidate.utf16.count <= 1100,
              candidate.rangeOfCharacter(from: unsafePunctuation) == nil,
              !matches(candidate, #"^[，,。；;]|[，,；;]$|[，,。；;]\s*[，,。；;]"#) else { return false }
        func punctuation(_ text: String) -> String {
            var value = text.trimmingCharacters(in:.whitespaces)
                .replacingOccurrences(of:",",with:"，")
                .replacingOccurrences(of:";",with:"；")
            if value.last == "。" { value.removeLast() }
            return value
        }
        let actual = punctuation(candidate)
        return candidates(source).contains { punctuation($0) == actual }
    }
}
