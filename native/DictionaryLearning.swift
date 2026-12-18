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
            text.range(of:"今天|明天|昨天|后天|前天|上午|下午|中午|晚上|凌晨|星期|周末|退款|转账",options:.regularExpression) == nil &&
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
    static func corrected(_ text: String, terms: [Term]) -> (text: String, edits: [DictionaryCorrection]) {
        // Only explicit, persisted aliases. Homophones alone never authorize replacement.
        var mapping: [String:Set<String>] = [:]
        for term in terms where !term.deleted && safeWord(term.text) {
            for alias in term.aliases ?? [] where safeWord(alias) && alias != term.text {
                mapping[alias,default:[]].insert(term.text)
            }
        }
        guard !mapping.isEmpty else { return (text,[]) }
        // Quotes and reported speech are literal unless a future explicit
        // per-occurrence approval says otherwise. ASR may omit closing marks.
        if text.range(of:"[“”‘’「」『』《》\"]|原话|原文|客户说|对方说|回复|表示|提到|不是|叫做|而非",options:.regularExpression) != nil { return (text,[]) }
        let ns = text as NSString
        let quoted = (try? NSRegularExpression(pattern:"[“‘「『《\"].*?[”’」』》\"]").matches(in:text,range:NSRange(location:0,length:ns.length)).map(\.range)) ?? []
        var replacements: [(NSRange,DictionaryCorrection)] = []
        for alias in mapping.keys.sorted(by: { $0.count > $1.count }) {
            guard mapping[alias]?.count == 1, let target = mapping[alias]?.first,
                  let regex = try? NSRegularExpression(pattern: NSRegularExpression.escapedPattern(for:alias)) else { continue }
            for match in regex.matches(in:text,range:NSRange(location:0,length:ns.length)) {
                guard !quoted.contains(where:{ NSIntersectionRange($0,match.range).length > 0 }),
                      !replacements.contains(where:{ NSIntersectionRange($0.0,match.range).length > 0 }) else { continue }
                // Latin aliases must be whole tokens, never fragments of another name.
                if alias.range(of:"[A-Za-z]",options:.regularExpression) != nil {
                    let before = match.range.location > 0 ? ns.substring(with:NSRange(location:match.range.location-1,length:1)) : ""
                    let end = NSMaxRange(match.range)
                    let after = end < ns.length ? ns.substring(with:NSRange(location:end,length:1)) : ""
                    if (before+after).range(of:"[A-Za-z0-9_]",options:.regularExpression) != nil { continue }
                }
                replacements.append((match.range,DictionaryCorrection(original:alias,replacement:target)))
            }
        }
        let output = NSMutableString(string:text)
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
    /// before observing stable in-place edits within ~15 seconds.
    func startBackgroundVerified(target: any DictionaryFieldReader, inserted: String, priorValue: String, receive: @escaping (String, String, @escaping @MainActor () -> Bool) -> Void) {
        stop()
        task = Task { @MainActor in
            var baseline: DictionaryObservation?
            for _ in 0..<10 {
                do { try await pause(50_000_000) } catch { return }
                guard !Task.isCancelled, let value = target.dictionaryFieldValue() else { return }
                if let found = DictionaryObservation(prior: priorValue, baseline: value, inserted: inserted) {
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
