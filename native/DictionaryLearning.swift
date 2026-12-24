import AppKit
import NaturalLanguage

struct DictionaryCorrection: Codable, Equatable {
    let original: String
    let replacement: String
}

/// Learned spelling is separate from LLM rewriting. Never infer a new fact.
enum DictionaryPolicy {
    static func safeWord(_ text: String) -> Bool {
        guard (2...40).contains(text.count), text.range(of: "^[\\p{L}·-]+$", options: .regularExpression) != nil else { return false }
        let protected = "零〇一二两三四五六七八九十百千万亿点分秒元角块年月日时号不无没别非勿否未加减乘除"
        return !text.contains(where: { protected.contains($0) }) &&
            text.range(of:"今天|明天|昨天|后天|前天|上午|下午|中午|晚上|凌晨|星期|礼拜|周[一二三四五六日天末]|[今明昨前后][早晚夜晨]|[上本下这]周|收款|汇款|退款|转账",options:.regularExpression) == nil &&
            !["yes","no","not","never","plus","minus","true","false"].contains(text.lowercased())
    }
    static func pronunciation(_ text: String) -> String {
        text.applyingTransform(.toLatin, reverse: false)?.folding(options: [.diacriticInsensitive,.caseInsensitive], locale: Locale(identifier:"en_US_POSIX")).filter { !$0.isWhitespace } ?? text.lowercased()
    }
    static func automaticallyLearnable(_ edit: DictionaryCorrection) -> Bool {
        // Only a same-pronunciation spelling correction; other edits need approval.
        safeWord(edit.original) && safeWord(edit.replacement) && edit.original.count >= 4 &&
            edit.original.range(of:"^[\\p{Script=Han}]{4,12}$",options:.regularExpression) != nil &&
            edit.replacement.range(of:"^[\\p{Script=Han}]{4,12}$",options:.regularExpression) != nil &&
            edit.original.count == edit.replacement.count &&
            pronunciation(edit.original) == pronunciation(edit.replacement)
    }
    static func hotwords(_ terms: [Term]) -> [String] {
        var count = 0
        return terms.filter { !$0.deleted }.prefix(64).compactMap {
            let word = $0.text.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !word.isEmpty, word.count <= 40, word.rangeOfCharacter(from:.controlCharacters) == nil, count + word.count <= 800 else { return nil }
            count += word.count; return word
        }
    }
    // Explicit aliases may contain spoken fillers and model numbers. This is
    // deliberately separate from safeWord, which also controls automatic learning.
    private static func contains(_ text:String, _ pattern:String) -> Bool {
        text.range(of:pattern,options:.regularExpression) != nil
    }
    private static let negation = #"不|无|没|别|非|勿|否|未|禁止|拒绝|取消|避免|莫要|不能|无需|并非|(?i)(?<![a-z])(no|not|never|don't|cannot|can't|without|false|yes|true|plus|minus)(?![a-z])"#
    private static let literal = #"[“”‘’「」『』《》〈〉"'\x60]|原话|原文|照读|原样|逐字|复述|回复|表示|提到|叫做|而非|引用|写的是|说的是|说过|说到|说[：:]|(?:他|她|我|你|对方|客户|同事|老板|老师|有人|经理)说|(?i)\b(said|quote|literal)\b"#
    private static let quantity = #"[0-9０-９零〇一二两三四五六七八九十百千万亿]+\s*(?:[点时分秒年月日号元角块万亿个次件份人台本斤米天周岁折成倍%％]|美元|人民币|小时|分钟|公斤|毫升|千克|(?i:am|pm|usd|rmb|kg|ml))|今天|明天|昨天|后天|前天|上午|下午|中午|晚上|凌晨|星期|礼拜|周[一二三四五六日天末]|[今明昨前后][早晚夜晨]|[上本下这]周|收款|汇款|退款|转账|付款|支付|[¥￥$€£]"#

    private static func numberParts(_ value:String) -> [String] {
        let digits = Array("零一二三四五六七八九")
        let normalized = value.map { c -> Character in
            if let i = digits.firstIndex(of:c) { return Character(String(i)) }
            if c == "两" { return "2" }
            if c == "〇" { return "0" }
            return c
        }
        return normalized.split(whereSeparator:{ !$0.isNumber && $0 != "." }).map { String($0) }
    }
    static func explicitPair(_ alias:String, _ target:String, manual:Bool) -> Bool {
        guard alias != target else { return false }
        if safeWord(alias) && safeWord(target) {
            return !contains(alias,negation) && !contains(target,negation)
                && !contains(alias,quantity) && !contains(target,quantity)
        }
        return manual && manualPair(alias,target)
    }

    private static func manualPair(_ alias:String, _ target:String) -> Bool {
        let spoken = alias.replacingOccurrences(of:#"(?:一|1)下$"#,with:"",options:.regularExpression)
        for value in [spoken,target] {
            guard (2...40).contains(value.count),
                  contains(value,#"\A[\p{L}0-9]+(?:[ ·-][\p{L}0-9]+|\.[0-9]+)*\z"#),
                  contains(value,#"\p{L}"#),
                  !contains(value,negation), !contains(value,quantity),
                  !contains(value,#"[十百千万亿点分秒元角块年月日时号加减乘除]|^[零〇一二两三四五六七八九0-9. ]+$"#) else { return false }
        }
        guard alias.count <= 40, alias != target else { return false }
        return numberParts(spoken) == numberParts(target)
    }

    private static func inNameContext(_ before:String, _ after:String) -> Bool {
        let left = before.trimmingCharacters(in:.whitespaces)
        let right = after.trimmingCharacters(in:.whitespaces)
        // An object before "打开" may be a physical object. Only accept a
        // standalone software command or an explicit destination.
        let destination = contains(left,#"(?:提交到|提交至|上传到|上传至|推送到|推送至|同步到|同步至|发布到|发布至|部署到|托管在|合并到|克隆自|登录|访问|接入|调用|切换到|升级到)$"#)
        let lead = #"(?:^|[，。！？,.!?；;])\s*(?:请|麻烦|能否|可以|我想|我要|你|帮我|帮忙|给我|先|再|直接|然后|去|把|用|在){0,5}"#
        let command = contains(left,lead + #"(?:打开|安装|启动|下载|运行|使用|搜索|查看|访问|登录|搜一下)$"#)
        let end = #"(?:$|[，。！？,.!?；;])"#
        if (destination || command) && contains(right,#"^(?:上|里|中)?(?:吧|吗|呢|啊|了)?"# + end) { return true }
        guard destination || command || contains(left,lead + #"(?:看|看下|看看|查一下|查看|登录|访问|在|到|去|用|从)?$"#) else { return false }
        // A bare noun in the next sentence is not sufficient evidence.
        let noun = #"(?:代码库|仓库|代码|项目|分支|提交记录|账号|账户|主页|官网|链接|客户端|插件|平台|应用|软件|模型|版本|接口|服务器|工作区|源代码|开源项目|API|PR|Issue|Actions)"#
        return contains(right,#"^(?:上|里|中)?(?:的)?"# + noun + #"(?:吧|吗|呢|啊|了)?"# + end)
    }

    static func corrected(_ text: String, terms: [Term]) -> (text: String, edits: [DictionaryCorrection]) {
        guard !text.isEmpty, !contains(text,literal), !text.contains("不是") else { return (text,[]) }
        let active=terms.filter { !$0.deleted }
        var mapping: [String:Set<String>] = [:]
        for term in active {
            for alias in term.aliases ?? [] where !alias.isEmpty && alias != term.text {
                if explicitPair(alias,term.text,manual:term.source == "manual") {
                    mapping[alias,default:[]].insert(term.text)
                }
            }
        }
        guard !mapping.isEmpty else { return (text,[]) }
        let original = text as NSString
        var occupied:[NSRange]=[]
        var replacements:[(NSRange,DictionaryCorrection)]=[]
        let protected = contains(text,negation) || contains(text,quantity) ||
            contains(text,#"说|问道|写道|念道|比如|例如|这句话|这个词|这几个字|拼写|误识别|意思是|怎么写|金额|价格|预算|费用|总共|数量|个数|(?:[0-9]{1,2}[:：][0-9]{2})"#)
        for alias in mapping.keys.sorted(by:{ $0.count == $1.count ? $0 < $1 : $0.count > $1.count }) {
            guard let regex=try? NSRegularExpression(pattern:NSRegularExpression.escapedPattern(for:alias)) else { continue }
            let matches=regex.matches(in:text,range:NSRange(location:0,length:original.length))
            guard !matches.isEmpty else {continue}
            defer { occupied.append(contentsOf:matches.map(\.range)) }
            guard mapping[alias]?.count == 1, let target=mapping[alias]?.first,
                  !active.contains(where:{ $0.text != target && $0.text.caseInsensitiveCompare(alias) == .orderedSame }) else { continue }
            let oral = contains(alias,#"一下|1下|^(?:给[它他她]|帮我|请你|咱们|我们|这个|那个)"#)
            let contextual = oral || !safeWord(alias) || !safeWord(target)
            if contextual && protected { continue }
            for match in matches {
                guard !occupied.contains(where:{ NSIntersectionRange($0,match.range).length > 0 }),
                      let span=Range(match.range,in:text) else { continue }
                let before=String(text[..<span.lowerBound].suffix(48))
                let after=String(text[span.upperBound...].prefix(20))
                if contains(before,#"[\p{N}_@/#\\]$"#) || contains(after,#"^[\p{N}_@/#\\]"#) { continue }
                if (contextual || contains(alias,#"[A-Za-z0-9]"#)) &&
                    (contains(before,#"[A-Za-z.-]$"#) || contains(after,#"^[A-Za-z-]|^\.[A-Za-z0-9]"#)) { continue }
                if contextual && !inNameContext(before,after) { continue }
                replacements.append((match.range,DictionaryCorrection(original:alias,replacement:target)))
            }
        }
        let output=NSMutableString(string:text)
        for (range,edit) in replacements.sorted(by: { $0.0.location > $1.0.location }) { output.replaceCharacters(in:range,with:edit.replacement) }
        return (output as String,replacements.sorted(by: { $0.0.location < $1.0.location }).map(\.1))
    }
    static func correction(before: String, after: String) -> DictionaryCorrection? {
        guard before != after,!before.isEmpty,!after.isEmpty,before.count <= 3000, after.count <= 3000 else { return nil }
        if (before+after).range(of:"[“”‘’「」『』《》\"]|原话|原文|不是|而非",options:.regularExpression) != nil { return nil }
        let a=Array(before), b=Array(after)
        var left=0, right=0
        while left < min(a.count,b.count), a[left] == b[left] { left += 1 }
        while right < min(a.count,b.count)-left, a[a.count-1-right] == b[b.count-1-right] { right += 1 }
        // Expand the changed span to word boundaries, preserving common spelling prefixes.
        func bounds(_ text:String, _ start:Int, _ end:Int) -> Range<String.Index> {
            let lo=text.index(text.startIndex,offsetBy:start), hi=text.index(text.startIndex,offsetBy:end)
            let tokenizer=NLTokenizer(unit:.word); tokenizer.string=text
            let first=tokenizer.tokenRange(at:lo == text.endIndex ? text.index(before:lo) : lo)
            let last=tokenizer.tokenRange(at:hi == text.startIndex ? hi : text.index(before:hi))
            var lower=min(first.lowerBound,lo)
            // Rare Chinese names often tokenize character by character. Keep
            // one identical preceding Han token, rather than learning only
            // the changed suffix (e.g. 琴起舞 instead of 智琴起舞).
            if lower == lo,lo > text.startIndex,lo < text.endIndex,
               String(text[lo]).range(of:"\\p{Script=Han}",options:.regularExpression) != nil,
               String(text[text.index(before:lo)]).range(of:"\\p{Script=Han}",options:.regularExpression) != nil {
                let previous=tokenizer.tokenRange(at:text.index(before:lo))
                if text[previous].count <= 4 { lower=previous.lowerBound }
            }
            return lower..<max(last.upperBound,hi)
        }
        let ar=bounds(before,left,a.count-right), br=bounds(after,left,b.count-right)
        guard before[..<ar.lowerBound] == after[..<br.lowerBound], before[ar.upperBound...] == after[br.upperBound...] else { return nil }
        let result=DictionaryCorrection(original:String(before[ar]),replacement:String(after[br]))
        guard safeWord(result.original),safeWord(result.replacement),result.original != result.replacement else { return nil }
        return result
    }
}

struct DictionaryObservation {
    let prefix:String
    let suffix:String
    init?(baseline:String,inserted:String) {
        guard !inserted.isEmpty,baseline.count <= 6000,let range=baseline.range(of:inserted),
              baseline.range(of:inserted,range:range.upperBound..<baseline.endIndex) == nil else { return nil }
        prefix=String(baseline[..<range.lowerBound]);suffix=String(baseline[range.upperBound...])
    }
    init?(baseline:String,inserted:String,range:NSRange) {
        guard !inserted.isEmpty, baseline.count <= 6000,
              EditorSnapshot.validSelection(range,in:baseline),
              let span=Range(range,in:baseline),String(baseline[span]) == inserted else { return nil }
        prefix=String(baseline[..<span.lowerBound]);suffix=String(baseline[span.upperBound...])
    }
    /// Proves that `inserted` was newly added to `prior` to produce `baseline`
    /// at a single unique location, preventing pre-existing identical text from
    /// masquerading as a newly dispatched insertion.
    init?(prior: String, baseline: String, inserted: String) {
        guard !inserted.isEmpty, prior.count <= 6000, baseline.count <= 6000, baseline != prior else { return nil }
        if prior == "\n", baseline == inserted {
            prefix = ""
            suffix = ""
            return
        }
        let old = Array(prior), new = Array(baseline), ins = Array(inserted)
        guard new.count == old.count + ins.count else { return nil }
        var p = 0, s = 0
        while p < old.count && old[p] == new[p] { p += 1 }
        while s < old.count && old[old.count - 1 - s] == new[new.count - 1 - s] { s += 1 }
        let lower = old.count - s
        let upper = min(p, old.count)
        guard lower <= upper else { return nil }
        var matchIndex: Int?
        for k in lower...upper {
            if Array(new[k..<(k + ins.count)]) == ins {
                guard matchIndex == nil else { return nil }
                matchIndex = k
            }
        }
        guard let k = matchIndex else { return nil }
        prefix = String(old[0..<k])
        suffix = String(old[k..<old.count])
    }
    @MainActor static func verifiedDelivery(before:EditorSnapshot,after:EditorSnapshot,inserted:String) -> Self? {
        guard before.verifiable,after.verifiable,let baseline=after.value,let selection=before.selection else {return nil}
        let exact=TextDelivery.expectedValue(before:before,text:inserted) == baseline
        let normalized=TextDelivery.verifiedEmptyLine(before:before,after:after,text:inserted)
        let insertion=exact || normalized ? nil : TextDelivery.uniqueInsertionRange(before:before,after:after,text:inserted)
        guard exact || normalized || insertion != nil else {return nil}
        return Self(baseline:baseline,inserted:inserted,range:NSRange(location:normalized ? 0 : (insertion?.location ?? selection.location),length:inserted.utf16.count))
    }
    func text(in value:String) -> String? {
        guard value.count <= 6000,value.hasPrefix(prefix),value.hasSuffix(suffix),value.count >= prefix.count+suffix.count else { return nil }
        return String(value.dropFirst(prefix.count).dropLast(suffix.count))
    }
}

@MainActor protocol DictionaryFieldReader: AnyObject {
    // nil means focus/identity/read access changed; stop without following it.
    func dictionaryFieldValue() -> String?
}
extension FocusTarget: DictionaryFieldReader {}

/// Opt-in; at most 15 seconds, one original field, no keyboard interception,
/// no persistent field contents and no network calls. Stop before next capture.
@MainActor final class DictionaryEditObserver {
    private var task: Task<Void,Never>?
    private let pause: (UInt64) async throws -> Void
    init(pause: @escaping (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds:$0) }) { self.pause=pause }
    func waitForCompletion() async { await task?.value }
    func stop() { task?.cancel(); task=nil }
    // The paste path never waits for this task. Establish a baseline only in
    // the original field when the complete insertion can be located uniquely.
    func startBackground(target: any DictionaryFieldReader, inserted: String, receive: @escaping (String, String, @escaping @MainActor () -> Bool) -> Void) {
        stop()
        task = Task { @MainActor in
            var baseline: DictionaryObservation?
            for _ in 0..<10 {
                do { try await pause(50_000_000) } catch { return }
                guard !Task.isCancelled, let value = target.dictionaryFieldValue() else { return }
                if let found = DictionaryObservation(baseline: value, inserted: inserted) {
                    baseline = found
                    break
                }
            }
            guard let baseline, !Task.isCancelled else { return }
            var last = inserted
            var stable = 0
            for _ in 0..<30 {
                do { try await pause(500_000_000) } catch { return }
                guard !Task.isCancelled, let value = target.dictionaryFieldValue(),
                      let edited = baseline.text(in: value),
                      !edited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
                if edited == last {
                    stable += 1
                } else {
                    stable = 0
                    last = edited
                }
                if edited != inserted, stable >= 3 {
                    receive(inserted, edited, { baseline.text(in: target.dictionaryFieldValue() ?? "") == edited })
                    return
                }
            }
        }
    }

    /// Verifies that `inserted` actually appeared relative to `priorValue`
    /// before observing stable in-place edits within ~30 seconds.
    func startBackgroundVerified(target: any DictionaryFieldReader, inserted: String, priorValue: String, status: @escaping (String) -> Void = { _ in }, receive: @escaping (String, String, @escaping @MainActor () -> Bool) -> Void) {
        stop()
        task = Task { @MainActor in
            var reason = "未能确认文字已进入原输入框"
            defer { if !Task.isCancelled && !reason.isEmpty { status(reason) } }
            var baseline: DictionaryObservation?
            for _ in 0..<20 {
                do { try await pause(50_000_000) } catch { return }
                guard !Task.isCancelled, let value = target.dictionaryFieldValue() else { return }
                if let found = DictionaryObservation(prior: priorValue, baseline: value, inserted: inserted) {
                    baseline = found
                    break
                }
                // An unrelated edit before confirmation invalidates the anchor.
                guard value == priorValue else { return }
            }
            guard let baseline, !Task.isCancelled else { return }
            reason = "未检测到稳定的修改"
            var last = inserted
            var stable = 0
            for _ in 0..<60 {
                do { try await pause(500_000_000) } catch { return }
                guard !Task.isCancelled, let value = target.dictionaryFieldValue(),
                      let edited = baseline.text(in: value),
                      !edited.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    reason = "焦点、输入范围或上下文已改变"
                    return
                }
                if edited == last {
                    stable += 1
                } else {
                    stable = 0
                    last = edited
                }
                if edited != inserted, stable >= 3 {
                    reason = ""
                    receive(inserted, edited, {
                        guard !Task.isCancelled, let current = target.dictionaryFieldValue() else { return false }
                        return baseline.text(in: current) == edited
                    })
                    return
                }
            }
        }
    }

    func start(target: any DictionaryFieldReader, inserted: String, observation: DictionaryObservation, receive: @escaping (DictionaryCorrection)->Void) {
        stop()
        task=Task { @MainActor in
            do {try await pause(300_000_000)} catch {return}
            guard !Task.isCancelled else { return }
            var last=inserted, stable=0
            for _ in 0..<30 {
                do {try await pause(500_000_000)} catch {return}
                guard !Task.isCancelled,let value=target.dictionaryFieldValue(),let edited=observation.text(in:value) else { return }
                if edited == last { stable += 1 } else { stable=0; last=edited }
                if edited != inserted,stable >= 3 {
                    if let edit=DictionaryPolicy.correction(before:inserted,after:edited) { receive(edit) }
                    return
                }
            }
        }
    }
}
