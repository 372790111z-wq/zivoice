import Foundation
import NaturalLanguage

/// Span-witnessed structural editing of dictated speech. The certificate keeps
/// safe spoken-structure cleanup separate from free rewriting: every licensed
/// edit is a deletion whose licence is a contiguous fragment of the source
/// itself — an exact restart overlap, a repeated topic, a closed first-person
/// meta frame, or a demonstrative sitting immediately before a nominalisation
/// or a self-contained question. Nothing is inserted, reordered or
/// paraphrased, so roles, negations, conditions, times, quantities, quoted
/// speech and speech acts cannot pass through unproved.
enum NaturalSpeechStructureCertificate {
    private struct Clause { let text: String; let stop: String }
    private struct Edit { let start: Int; let count: Int } // grapheme offsets

    private static let breaks = Set("，,。；;！？!?\n\r")
    private static let soft: Set<String> = ["，", ","]
    private static let quotes = CharacterSet(charactersIn: "“”‘’「」『』《》\u{22}\u{27}<>【】[]()（）")
    private static let quotedContext = #"逐字|一字不差|原样|台词|原句|示例|例句|照抄|转述|复述|措辞|字眼|谁说|她说|他说|听说|有人说|告诉我|回答|回复|假如我说|假设我说|让我说|要我说"#
    private static let blockedStart: Set<Character> = ["我","你","他","她","它","您","谁","这","那","是"]
    private static let particles: Set<Character> = ["啊","呀","哈","嘛","哦","呗","啦"]
    private static let timeWords: Set<String> = ["今天","明天","后天","今早","明早","今晚","明晚","后晚","上午","下午","早上","中午","傍晚","晚上","夜里","凌晨","这周","下周","上周","本周","周末","周一","周二","周三","周四","周五","周六","周日"]
    // Closed first-person question frames. The opening may double the verb
    // and carry a discourse token ("我想问问就是那个"); the closing names the
    // items it refers to ("这就是想问的两个问题", "就想弄清楚这两点"), with or
    // without a second "这", and only collapses when that many questions
    // survive. It has to be a wish to know: a closing that states knowledge
    // already had ("我知道这两件事") is content and stays.
    private static let introFrame = #"^我(?:就是|真的是?|是真|是|就|真)?(?:想|要|打算)?问(?:一问|一下|问|下)?(?:的是)?(?:就是)?(?:那个|这[一两三几]个)?[啊哈哦呀]?$"#
    private static let closureFrame = #"^(?:我(?:就是|真的是?|是真|是|就|真)?(?:想|要|打算)?问(?:的)?(?:就是|的是|说)?|这就是我想问的|这就是我要问的|我?(?:就|都|就是)?(?:想|要)(?:弄清楚|弄明白|搞清楚|搞明白|问清楚|问明白|知道|了解)(?:的)?(?:就是|是)?)这?[一两三二几][个件样点](?:事|问题|的)?[了啊哈哦呀]?$"#
    private static let assertionFrame = #"^(?:我(?:想|要)?说的是|我想(?:要)?表达的是|我的意思是|我是(?:想)?说(?:的是)?|我指的是|怎么说呢|怎么讲呢)"#
    private static let embeddedVerb = #"知道|不确定|怀疑|是否"#
    // "多久" is a question word only outside "没多久" and "没过多久"; a 哪
    // word followed by 都/也 ranges over everything and asks nothing.
    private static let interrogativeMark = #"吗$|呢$|怎么办|怎么弄|怎么处理|怎么走|怎么去|怎么来|怎么样|为什么|多少|(?<![没不好过这那])多久|几[点个件次张]|去哪|在哪|到哪|(?![\p{Han}]{0,3}[都也])(?:哪些|哪个|哪里|哪儿)|([\p{Han}])不\1|怎么(?!说|讲)[\p{Han}]"#
    // What follows an alternative when the clause is a statement about it
    // rather than the question itself: it still has to be asked or settled
    // ("明天能不能来得再问", "去不去要看情况", "来不来再说").
    private static let pendingActs = #"(?:问|询问|确认|核实|说|讲|看|定|决定|知道|确定|通知|联系|等|试|查|考虑|商量|约|回复|答复|申请|安排)[\p{Han}]{0,4}"#
    private static let pendingNeed = try! NSRegularExpression(pattern:
        #"^[\p{Han}]{1,6}?(?<![也都不])(?:得|需要|必须|要|还要)(?:再|重新|回头|到时候|另行|另外|进一步)?"# + pendingActs + #"[了啊呀吧哦哈嘛]?$"#)
    private static let pendingLater = try! NSRegularExpression(pattern:
        #"^[\p{Han}]{1,8}?(?:再说|另说|看情况|还不确定|还不知道|还不好说|还没定|不一定|难说)[了啊呀吧哦哈嘛]?$"#)

    // MARK: - public entry points

    /// A deliverable tidied draft built only from licensed structure edits.
    /// Returns nil when the source admits no structural cleanup beyond
    /// punctuation, or when the result cannot prove itself against `permits`.
    static func sourceDraft(source: String) -> String? {
        guard isEligible(source), let work = composePlan(source) else { return nil }
        let draft = assemble(work)
        guard draft != source,
              RefinementPlan.wordCost(draft) <= RefinementPlan.wordCost(source) - 2,
              permits(source: source, candidate: draft) else { return nil }
        return draft
    }

    /// Rewrite hook for the composition search: only a seed that still carries
    /// the source's own words can be structurally rewritten from the source.
    static func rewrite(source: String, seed: String) -> String? {
        guard norm(seed) == norm(source) else { return nil }
        return sourceDraft(source: source)
    }

    /// True when the candidate is fully covered by licensed structure edits
    /// over the source: every candidate clause matches a span-derived
    /// reduction of a source clause, merges rest on exact overlaps and drops
    /// rest on closed frames or filler runs, in source order and completeness.
    static func permits(source: String, candidate: String) -> Bool {
        guard source != candidate, (6...1800).contains(source.count),
              (1...2200).contains(candidate.count), isEligible(source),
              candidate.rangeOfCharacter(from: quotes) == nil else { return false }
        let s = segment(source), c = segment(candidate)
        let n = s.count, m = c.count
        guard (2...40).contains(n), (1...40).contains(m), m <= n else { return false }
        let candNorms = c.map { norm($0.text) }
        let candInter = c.map { isInterrogative($0.text) }
        let origNorms = s.map { norm($0.text) }
        let inter = s.map { isInterrogative($0.text) }
        // Reduction closure per source clause (dedup uses the original
        // previous clause as its witness).
        var variantNorms: [[String]] = []
        for (i, cl) in s.enumerated() {
            variantNorms.append(clauseVariants(cl.text, prevOrig: i > 0 ? s[i-1].text : nil).map(norm))
        }
        // Restart merges live on intra-reduced, dedup-free cores.
        var mergedNorm: [String?] = []
        for i in 0..<(n-1) {
            guard soft.contains(s[i].stop) else { mergedNorm.append(nil); continue }
            let head = intraCore(s[i].text)
            // A comment on the repeated topic keeps its own ending ("挺新的").
            let text = mergedText(head, intraCore(s[i+1].text)) ?? mergedText(head, s[i+1].text)
            mergedNorm.append(text.map(norm))
        }
        var droppable = [Bool]()
        for i in 0..<n {
            let text = s[i].text
            if pureFillerTokens(text) != nil, !["？","?","！","!"].contains(s[i].stop) { droppable.append(true); continue }
            if i == 0, matches(introFrame, text), inter.dropFirst().contains(true) { droppable.append(true); continue }
            if i == n-1, let want = closureCount(text),
               inter.dropLast().filter({ $0 }).count >= want { droppable.append(true); continue }
            droppable.append(false)
        }
        // A dropped filler run may take one duplicated leading token with it.
        var continuation: [Int: [String]] = [:]
        for i in 0..<(n-1) where pureFillerTokens(s[i].text) != nil {
            guard !["？","?","！","!"].contains(s[i].stop),
                  let tokens = pureFillerTokens(s[i].text), let last = tokens.last, last != "就是" else { continue }
            let g = Array(s[i+1].text)
            if hasToken(g, 0, last), g.count > last.count, g.count - last.count >= 2,
               !blockedStart.contains(g[last.count]) {
                continuation[i+1, default: []].append(norm(String(g.dropFirst(last.count))))
            }
        }
        // reach[i][j][u]: derivable with u = a structural edit already used.
        var reach = Array(repeating: Array(repeating: (false, false), count: m+1), count: n+1)
        reach[n][m] = (true, true)
        for i in stride(from: n, through: 0, by: -1) {
            for j in stride(from: m, through: 0, by: -1) {
                guard i < n || j < m else { continue }
                var zero = false, used = false
                if i < n, j < m {
                    let key = candNorms[j]
                    var variants = variantNorms[i]
                    if let extra = continuation[i] { variants += extra }
                    if variants.contains(key),
                       stopsCompatible(s[i].stop, c[j].stop, isLastDst: j == m-1, dstInterrogative: candInter[j]) {
                        let usedHere = key != origNorms[i]
                        let next = reach[i+1][j+1]
                        if next.0 { if usedHere { used = true } else { zero = true } }
                        if next.1 { used = true }
                    }
                    if i+1 < n, let merged = mergedNorm[i], merged == key,
                       stopsCompatible(s[i+1].stop, c[j].stop, isLastDst: j == m-1, dstInterrogative: candInter[j]) {
                        if reach[i+2][j+1].0 { used = true }
                        if reach[i+2][j+1].1 { used = true }
                    }
                }
                if i < n, droppable[i] {
                    if reach[i+1][j].0 { used = true }
                    if reach[i+1][j].1 { used = true }
                }
                reach[i][j] = (zero, used)
            }
        }
        return reach[0][0].1
    }

    // MARK: - draft composition

    private struct Work { var text: String; var stop: String; var origIdx: Int }

    private static func composePlan(_ source: String) -> [Work]? {
        let orig = segment(source)
        guard (2...40).contains(orig.count) else { return nil }
        let inter = orig.map { isInterrogative($0.text) }
        var work = orig.enumerated().map { Work(text: $0.element.text, stop: $0.element.stop, origIdx: $0.offset) }
        // 1. Pure filler clauses go away, taking one duplicated leading token
        //    of the next clause with them when the run proves the restart.
        var i = 0
        while i < work.count {
            if let tokens = pureFillerTokens(work[i].text),
               !["？","?","！","!"].contains(work[i].stop) {
                let next = work.indices.contains(i+1) ? work[i+1] : nil
                work.remove(at: i)
                if var next, let last = tokens.last, last != "就是" {
                    let g = Array(next.text)
                    if hasToken(g, 0, last), g.count > last.count, g.count - last.count >= 2,
                       !blockedStart.contains(g[last.count]) {
                        next.text = String(g.dropFirst(last.count))
                        work[i] = next
                    }
                }
                continue
            }
            i += 1
        }
        // 2. Intra-clause reductions (leading runs, frames, positioned
        //    demonstratives, trailing particles).
        for k in work.indices { work[k].text = intraCore(work[k].text) }
        guard !work.isEmpty else { return nil }
        // 2b. A closed leading question frame goes before the restart merges:
        //     its trailing discourse token would otherwise be fused into the
        //     question ("我就是想问那个，那个停车券在哪里领").
        if work.count > 1, work[0].origIdx == 0, matches(introFrame, work[0].text),
           inter.dropFirst().contains(true) {
            work.removeFirst()
        }
        // 3. Restart merges on the reduced cores, consuming pairs left to right.
        var merged: [Work] = []
        var k = 0
        while k < work.count {
            if k+1 < work.count, soft.contains(work[k].stop) {
                // A comment on the repeated topic keeps its own ending ("挺新的").
                let raw = orig[work[k+1].origIdx].text
                let text = mergedText(work[k].text, work[k+1].text)
                    ?? (work[k+1].text == intraCore(raw) ? mergedText(work[k].text, raw) : nil)
                if let text {
                    merged.append(Work(text: text, stop: work[k+1].stop, origIdx: work[k].origIdx))
                    k += 2
                    continue
                }
            }
            merged.append(work[k]); k += 1
        }
        work = merged
        // 4. Repeated topics: drop a leading span that the original previous
        //    clause already ended with.
        for k in work.indices where k > 0 {
            let prevIdx = work[k].origIdx - 1
            guard prevIdx >= 0 else { continue }
            if let dedup = dedupEdit(work[k].text, prev: orig[prevIdx].text) {
                let g = Array(work[k].text)
                work[k].text = String(g.dropFirst(dedup.count))
            }
        }
        // 5. A closed closing question frame collapses when every question of
        //    the body survives (drops in 1 never remove a question). The
        //    opening frame already went in 2b, before the restart merges.
        if work.count > 1, work.last!.origIdx == orig.count - 1,
           let want = closureCount(work.last!.text),
           inter.dropLast().filter({ $0 }).count >= want {
            work.removeLast()
        }
        guard !work.isEmpty, work.allSatisfy({ !$0.text.isEmpty }) else { return nil }
        return work
    }

    private static func assemble(_ work: [Work]) -> String {
        var out = ""
        for (k, w) in work.enumerated() {
            let last = k == work.count - 1
            let stop: String
            if isInterrogative(w.text), soft.contains(w.stop) || w.stop.isEmpty {
                stop = "？"
            } else if last, w.stop.isEmpty || soft.contains(w.stop) {
                stop = "。"
            } else if w.stop.isEmpty {
                stop = "，"
            } else {
                stop = w.stop
            }
            out += w.text + stop
        }
        return out
    }

    // MARK: - licensed intra-clause edits

    /// All subsets of licensed deletions, including the untouched original.
    private static func clauseVariants(_ text: String, prevOrig: String?) -> [String] {
        var edits = intraEdits(text)
        if let prevOrig, let dedup = dedupEdit(text, prev: prevOrig) { edits.append(dedup) }
        var results = Set<String>([text])
        guard !edits.isEmpty, edits.count <= 6 else { return Array(results) }
        for mask in 1..<(1 << edits.count) {
            let chosen = (0..<edits.count).filter { mask & (1 << $0) != 0 }
            var ok = true
            for a in chosen { for b in chosen where a < b {
                let x = edits[a], y = edits[b]
                if x.start < y.start + y.count && y.start < x.start + x.count { ok = false }
            } }
            guard ok else { continue }
            let g = Array(text)
            var offset = 0
            var pieces: [Character] = []
            for e in chosen.map({ edits[$0] }).sorted(by: { $0.start < $1.start }) {
                pieces.append(contentsOf: g[offset..<e.start])
                offset = e.start + e.count
            }
            pieces.append(contentsOf: g[offset...])
            let reduced = String(pieces)
            if reduced.trimmingCharacters(in: .whitespaces).count >= 1 { results.insert(reduced) }
        }
        return Array(results)
    }

    /// The clause with every intra-clause edit applied (no dedup, no merge).
    private static func intraCore(_ text: String) -> String {
        let edits = intraEdits(text)
        guard !edits.isEmpty else { return text }
        let g = Array(text)
        var pieces: [Character] = []
        var offset = 0
        for e in edits.sorted(by: { $0.start < $1.start }) {
            pieces.append(contentsOf: g[offset..<e.start])
            offset = e.start + e.count
        }
        pieces.append(contentsOf: g[offset...])
        return String(pieces)
    }

    private static func intraEdits(_ text: String) -> [Edit] {
        let g = Array(text)
        guard g.count >= 3 else { return [] }
        var edits: [Edit] = []
        let (run, frame) = leadingRegion(g)
        if let run { edits.append(Edit(start: run.0, count: run.1)) }
        if let frame { edits.append(Edit(start: frame.0, count: frame.1)) }
        for d1 in demonstrativeEdits(g) { edits.append(Edit(start: d1.0, count: d1.1)) }
        if let tail = trailingParticleEdit(g) { edits.append(Edit(start: tail.0, count: tail.1)) }
        return edits
    }

    /// Optional leading filler run (at least two filler tokens, or a single
    /// bare 就是 before a non-pronoun), followed by an optional closed
    /// first-person assertion frame.
    private static func leadingRegion(_ g: [Character]) -> (run: (Int, Int)?, frame: (Int, Int)?) {
        var idx = 0
        var conj = 0
        for word in ["还有", "而且"] where hasToken(g, 0, word) {
            if hasToken(g, 2, "就是") || hasToken(g, 2, "那个") || hasToken(g, 2, "这个") { conj = 2 }
            break
        }
        idx += conj
        let fillerStart = idx
        while hasToken(g, idx, "就是") || hasToken(g, idx, "那个") || hasToken(g, idx, "这个") { idx += 2 }
        let tokens = (idx - fillerStart) / 2
        var run: (Int, Int)? = nil
        if tokens >= 2, g.count - idx >= 2 {
            run = (0, idx)
        } else if tokens == 1, hasToken(g, fillerStart, "就是"), g.count - idx >= 2,
                  !blockedStart.contains(g[idx]) {
            run = (fillerStart, 2) // a conjunction before a bare 就是 survives
        }
        let frameStart = run.map { $0.0 + $0.1 } ?? 0
        var frame: (Int, Int)? = nil
        if frameStart < g.count {
            let rest = String(g[frameStart...])
            if let length = prefixLength(assertionFrame, rest), g.count - frameStart - length >= 1 {
                frame = (frameStart, length)
            }
        }
        return (run, frame)
    }

    /// A demonstrative deletes only with a positional witness: clause-initial
    /// before a nominalisation, after a time word before a nominalisation, or
    /// after an additive conjunction before a self-contained question. The
    /// conjunction may go with it: it only introduced that same question.
    private static func demonstrativeEdits(_ g: [Character]) -> [(Int, Int)] {
        var out: [(Int, Int)] = []
        func isDemo(_ i: Int) -> Bool { hasToken(g, i, "那个") || hasToken(g, i, "这个") }
        if isDemo(0), nominalises(g, from: 2) || asksQuestion(g, from: 2) { out.append((0, 2)) }
        for word in timeWords.sorted(by: { $0.count > $1.count }) {
            let len = word.count
            if hasToken(g, 0, word), isDemo(len), nominalises(g, from: len + 2) { out.append((len, 2)) }
        }
        if hasToken(g, 0, "还有") || hasToken(g, 0, "而且") {
            if isDemo(2), asksQuestion(g, from: 4) {
                out.append((2, 2))
                out.append((0, 2))
            }
        }
        return out
    }

    /// "那个借梯子的事": a demonstrative before X 的 Y where X is 2-10 hanzi,
    /// Y is 1-4 hanzi and the remainder carries no digits, negation or a
    /// pronoun start.
    private static func nominalises(_ g: [Character], from f: Int) -> Bool {
        let rest = Array(g[f...])
        guard rest.count >= 4, !blockedStart.contains(rest.first!) else { return false }
        for ch in rest {
            if "不没别谁怎".contains(ch) { return false }
            if ch.isNumber || "一两二三四五六七八九十百千万零几".contains(ch) { return false }
        }
        for p in 2...min(10, rest.count - 2) where rest[p] == "的" {
            if (1...4).contains(rest.count - p - 1) { return true }
        }
        return false
    }

    /// "还有那个押金退不退": the remainder is a self-contained question with
    /// its own subject and predicate.
    private static func asksQuestion(_ g: [Character], from f: Int) -> Bool {
        let rest = Array(g[f...])
        guard rest.count >= 4 else { return false }
        if rest.last == "吗" || rest.last == "呢" { return true }
        if isInterrogative(String(rest)) { return true }
        for k in 0..<(rest.count - 2) where rest[k+1] == "不" && rest[k] == rest[k+2] { return true }
        return false
    }

    private static func trailingParticleEdit(_ g: [Character]) -> (Int, Int)? {
        var end = g.count
        var stripped = 0
        while end >= 2, stripped < 2, particles.contains(g[end-1]) {
            end -= 1; stripped += 1
            guard end >= 2 else { break }
        }
        return stripped > 0 ? (end, stripped) : nil
    }

    /// Drop a leading span that the original previous clause already ended
    /// with: the repeated topic is witnessed by both contiguous spans.
    private static func dedupEdit(_ text: String, prev: String) -> Edit? {
        let g = Array(text), p = Array(prev)
        guard p.count >= 4 else { return nil }
        let len = overlapLen(p, g, minLen: 3, maxLen: 12)
        guard len >= 3 else { return nil }
        let span = String(g[..<len])
        for ch in span where "不没别吗呢".contains(ch) { return nil }
        guard p.count > len, span.rangeOfCharacter(from: quotes) == nil else { return nil }
        // Positive restart evidence only, with the boundary kept: a head
        // carrying its own verb marks a completed action whose object the
        // repeated noun supplied, and this clause gives that noun an action
        // of its own ("我去接王经理，王经理去接你"). Unknown heads are not a
        // licence; the two clauses keep their actors.
        guard headLicensesRestart(String(p[..<(p.count-len)]), reuttered: span, overlapCopula: span.last == "是",
                                  continuation: String(g[len...]), strict: false) else { return nil }
        return Edit(start: 0, count: len)
    }

    private static let pronouns: Set<String> = ["我","你","他","她","它","您","我们","你们","他们","她们","它们","咱们","大家"]
    private static let functionWords: Set<Character> = ["把","将","给","对","跟","和","与","在","从","向","被","按","比","让","叫","替","为"]

    /// Two clauses restart-merge only on positive restart evidence. The first
    /// clause must be an unfinished fragment: a bare pronoun the second clause
    /// re-utters, a clause ending on a function word whose object the second
    /// clause supplies again after the same word, a start re-uttered whole, or
    /// a copula awaiting its attribute. A noun the first clause already acted
    /// on is the subject of the second clause's own action
    /// ("我先联系陈老师，陈老师再联系你"): both propositions and their actors
    /// stay, unless the second clause only describes that noun ("缝纫机挺新
    /// 的"). Unknown structures keep their original clauses.
    private static func mergedText(_ a: String, _ b: String) -> String? {
        var base = Array(a)
        var guardCount = 0
        while base.count >= 3, guardCount < 2 {
            var lastLen = 0
            for token in ["那个", "这个", "就是"] where hasToken(base, base.count - 2, token) { lastLen = 2 }
            if lastLen == 0, base.count >= 3, ["嘛","啊","呀","哈","哦"].contains(base[base.count-1]) { lastLen = 1 }
            if lastLen == 0 { break }
            base.removeLast(lastLen); guardCount += 1
        }
        let gb = Array(b)
        // "问一下那个，那个厂家…" / "说就是，就是星期三去": one copy of a
        // discourse token re-uttered at the head of the next clause. The kept
        // copy must introduce nominal content, not a predicate of its own.
        if let merged = discourseRestart(Array(a), gb) { return merged }
        // "我，我周一下午…" / "我们这个，我们周六…": an aborted pronoun start.
        if let merged = pronounRestart(base, gb) { return merged }
        guard base.count >= 2 else { return nil }
        // "你先把，就是把这两袋面粉…": the clause stops at a function word
        // that the next clause re-utters before supplying its object.
        if let merged = functionWordRestart(base, gb) { return merged }
        // "周六，周六我要上课" / "我在，我在公司楼下等你": a two-character
        // start that the next clause re-utters whole. Only the duplicated
        // prefix goes; a response or a negation is not a start, and an
        // assertion never folds into the question re-uttering it.
        if base.count == 2, Array(b).starts(with: base), !isResponseStart(base),
           isInterrogative(a) == isInterrogative(b) { return b }
        // "这根线是，线是接到左边的": the clause stops right after the copula
        // and the next clause re-utters topic+copula. Only this explicit
        // unfinished shape may merge on an overlap shorter than three
        // characters; wholesale single-character deletion stays forbidden.
        if base.last == "是" {
            let len = overlapLen(base, gb, minLen: 1, maxLen: 12)
            if len >= 1, gb.count > len,
               continuationIsAttribute(String(gb[len...]), strict: true) {
                return String(base[..<(base.count-len)]) + b
            }
            return nil
        }
        let len = restartOverlap(base, gb)
        guard len >= 2 else { return nil }
        let span = Array(base[(base.count-len)...])
        for ch in span where "不没别".contains(ch) { return nil }
        // A span right behind a speech verb is the topic being introduced
        // ("我跟你说病历，病历…"), not a restart the next clause re-utters.
        if base.count - len >= 1, "说问讲谈聊提".contains(base[base.count - len - 1]) { return nil }
        guard base.count > len || gb.count > len else { return nil }
        guard isInterrogative(a) == isInterrogative(b) else { return nil }
        // Positive restart evidence only. An unknown head is not a licence:
        // a head carrying its own verb marks a completed action whose object
        // the overlap supplied ("我先联系那位陈老师，陈老师再联系你").
        guard headLicensesRestart(String(base[..<(base.count-len)]), reuttered: String(span), overlapCopula: span.last == "是",
                                  continuation: String(gb[len...]), strict: true) else { return nil }
        return String(base[..<(base.count-len)]) + b
    }

    /// Length of the material the next clause re-utters at the head of its
    /// continuation. Two characters stand only behind a bare starting fragment
    /// ("我周六，周六要…") or before a closed description of the repeated noun
    /// ("旧风扇，风扇还挺结实"); every other junction needs three. A clause
    /// re-uttered whole is not an overlap here: it has its own rule above.
    private static func restartOverlap(_ base: [Character], _ gb: [Character]) -> Int {
        let len = overlapLen(base, gb, minLen: 3, maxLen: 12)
        if len >= 3 { return len }
        let short = overlapLen(base, gb, minLen: 2, maxLen: 12)
        guard short == 2, short < base.count else { return 0 }
        let head = String(base[..<(base.count-short)])
        return isStartFragment(head) || isDescriptiveComment(String(gb[short...])) ? short : 0
    }

    private static let predicateHeads: Set<Character> = ["不","很","太","也","都","挺","更","最","就","还","才","又","真","非"]
    private static let responseStart: Set<Character> = ["不","没","别","非","嗯","呃","哦","啊","呀","吧","呢","吗","对","行","好","是","有"]

    private static func isResponseStart(_ base: [Character]) -> Bool {
        base.contains { responseStart.contains($0) }
    }

    /// A discourse token (那个/这个/就是) ends the first clause and opens the
    /// second: exactly one copy survives when the second copy precedes
    /// nominal material ("那个厂家"), not a standalone predicate ("那个不错").
    private static func discourseRestart(_ raw: [Character], _ gb: [Character]) -> String? {
        for token in ["那个", "这个", "就是"] {
            guard raw.count >= 3, hasToken(raw, raw.count - 2, token),
                  gb.count >= 5, hasToken(gb, 0, token) else { continue }
            guard let scalar = gb[2].unicodeScalars.first, (0x4E00...0x9FFF).contains(scalar.value),
                  !"了着过".contains(gb[2]), !predicateHeads.contains(gb[2]),
                  !blockedStart.contains(gb[2]) else { return nil }
            return String(raw[..<(raw.count - 2)]) + String(gb)
        }
        return nil
    }

    /// The whole first clause is a pronoun (plus trailing demonstrative
    /// filler) that the second clause re-utters and extends.
    private static func pronounRestart(_ base: [Character], _ gb: [Character]) -> String? {
        let head = String(base)
        guard pronouns.contains(head), gb.count > base.count, hasToken(gb, 0, head) else { return nil }
        return String(gb)
    }

    /// The first clause ends on a grammatical function word whose object the
    /// second clause supplies again after re-uttering the same word.
    private static func functionWordRestart(_ base: [Character], _ gb: [Character]) -> String? {
        guard let last = base.last, functionWords.contains(last),
              base.count >= 2, gb.count >= 3, gb.first == last else { return nil }
        return String(base) + String(gb.dropFirst())
    }

    /// Delivery-level witness shared by every admission route: a boundary
    /// whose second clause re-subjects the first clause's closing material
    /// may only fuse on the same positive restart evidence that builds
    /// drafts and admits candidates.
    static func licensesBoundaryMerge(_ a: String, _ b: String) -> Bool {
        mergedText(a, b) != nil
    }

    /// Positive restart evidence for the material before an overlap. An
    /// identification in progress — the overlap itself is copula-final frame
    /// material, or the head ends on the copula — may only complete with an
    /// attribute-like continuation. A clause re-uttered whole must itself
    /// have been an unfinished start (`isUnfinishedStart`). Otherwise the head
    /// must be a bare starting fragment, or the continuation a closed
    /// description of the repeated noun. Every other head — a completed
    /// action whose object the overlap supplied ("我先联系那位陈老师，陈老师
    /// 再联系你") or unknown grammar — keeps its actors and its boundary: that
    /// a tagger finds no verb in it proves nothing. Aspect particles mark a
    /// completed action outright.
    private static func headLicensesRestart(_ head: String, reuttered start: String, overlapCopula: Bool, continuation: String, strict: Bool) -> Bool {
        if overlapCopula { return continuationIsAttribute(continuation, strict: strict) }
        if head.isEmpty { return isUnfinishedStart(start) }
        if "了着过".contains(head.last!) { return false }
        if head.last == "是" { return continuationIsAttribute(continuation, strict: strict) }
        // A comment on the repeated topic ("看到一台缝纫机，缝纫机挺新的"):
        // the action of the head is kept whole and the continuation only
        // describes the noun it re-utters, so no actor or action is lost.
        if isDescriptiveComment(continuation) { return true }
        return isStartFragment(head)
    }

    private static let fragmentTimes: [String] = (timeWords + ["昨天","前天","大后天","半夜","深夜","这个月","下个月","上个月",
                                                                "今年","明年","去年","后年","当天","第二天","这几天","刚才","平时"])
        .sorted { $0.count > $1.count }

    /// A head that is only a starting fragment: a pronoun, one time word or a
    /// run of consecutive ones ("我", "我周六", "我们今天下午"), one bare nominal
    /// ("猫") or nothing but pronouns and preposition-like words ("你帮我问一
    /// 下，问一下物业…") — a subject that has not acted yet. A phrase of any
    /// other shape is unknown grammar and keeps its actors and its boundary,
    /// whether or not a tagger happens to find a verb in it.
    private static func isStartFragment(_ head: String) -> Bool {
        var rest = Substring(head)
        if let word = pronouns.sorted(by: { $0.count > $1.count }).first(where: { rest.hasPrefix($0) }) {
            rest = rest.dropFirst(word.count)
        }
        // Consecutive time words form one adverbial ("今天下午", "周六上午").
        // Each word consumed is positive evidence; only what then remains decides.
        while let word = fragmentTimes.first(where: { rest.hasPrefix($0) }) {
            rest = rest.dropFirst(word.count)
        }
        if rest.isEmpty { return true }
        // No action can sit in a head made only of pronouns and function
        // words, so the overlap is not an object the next clause re-subjects.
        if head.allSatisfy({ "我你他她它您咱帮给跟对和与让叫替为把将向从在到".contains($0) }) { return true }
        return isBareNominal(head)
    }

    private static let cognitiveFrames: [String] = ["记得", "知道", "觉得", "认为", "以为", "想"]

    /// Positive evidence that a clause the next one re-utters whole was an
    /// unfinished start and not a complete act of its own: a bare starting
    /// fragment, a cognitive frame kept once before its content ("我记得",
    /// "我觉得"), a time frame ("出门的时候") or a demonstrative topic ("那台
    /// 机器"). A command repeated with its reason attached ("慢点开，慢点开
    /// 路上结冰了") is a complete clause, like any unknown grammar, and keeps
    /// its boundary.
    private static func isUnfinishedStart(_ start: String) -> Bool {
        if isStartFragment(start) { return true }
        if let word = pronouns.sorted(by: { $0.count > $1.count }).first(where: { start.hasPrefix($0) }),
           cognitiveFrames.contains(String(start.dropFirst(word.count))) { return true }
        if (4...12).contains(start.count), start.hasSuffix("的时候") { return true }
        return isDemonstrativePhrase(start)
    }

    private static let fragmentMarks: Set<Character> = ["的","了","着","过","地","呢","吧","啊","呀","嘛","哦","把","被","给","对","跟","和","与","在","从","向","按","比","让","叫","替","为","先","再","也","都","就","才","还","又","很","太","最","更","不","没","别"]

    /// One short word free of every function mark, which the tagger reads as a
    /// single noun or pronoun. The tag only corroborates this shape: a bare
    /// nominal carries no action, so nothing is re-attributed when the next
    /// clause continues it. A verb not being found is never the evidence.
    private static func isBareNominal(_ head: String) -> Bool {
        let g = Array(head)
        guard (1...3).contains(g.count), !g.contains(where: { fragmentMarks.contains($0) }) else { return false }
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = head
        let range = head.startIndex..<head.endIndex
        tagger.setLanguage(.simplifiedChinese, range: range)
        var covered = 0
        tagger.enumerateTags(in: range, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace, .omitPunctuation]) { tag, span in
            guard tag == .noun || tag == .pronoun else { covered = -1; return false }
            covered += head[span].count
            return true
        }
        return covered == g.count
    }

    /// Classifiers closing a demonstrative phrase ("那台机器").
    private static let classifiers: Set<Character> = [
        "个","些","位","名","家","种","类","项","款","件","份","篇","张","幅","面","片","块","条","根","支","只","枝",
        "群","批","对","双","副","套","组","串","束","包","袋","箱","桶","瓶","杯","盒","台","架","辆","艘","座","栋",
        "层","间","户","处","所","门","点","次","回","趟","遍","场","道","步","本","册","卷","页","句","段","声"]

    /// A demonstrative phrase ("那台机器"): a topic named again before its own
    /// predicate. The shape is closed — a demonstrative, a classifier, and
    /// nothing but a bare nominal behind them — so no action sits in it.
    private static func isDemonstrativePhrase(_ start: String) -> Bool {
        let g = Array(start)
        guard g.count >= 2, "那这哪".contains(g[0]), classifiers.contains(g[1]) else { return false }
        return g.count == 2 || isBareNominal(String(g[2...]))
    }

    /// Material continuing a copular junction may only complete the
    /// identification. A new action with its own participant ("再联系你")
    /// keeps its subject and the boundary between the clauses. Dedup keeps
    /// the boundary, so listener-directed adverbs ("先别…") stay fine there.
    private static func continuationIsAttribute(_ post: String, strict: Bool) -> Bool {
        let banned = strict ? #"再|又|先|才|[你我他她您]|咱们|请|让|叫|帮|使"# : #"再|又|[你我他她您]|咱们|请|让|叫|帮|使"#
        return post.range(of: banned, options: .regularExpression) == nil
    }

    private static let commentMark = try! NSRegularExpression(
        pattern: #"^(?:也|还|都)?(?:挺|很|太|蛮|比较|特别|非常|有点|有些|真|够|不太|不大|不算)(\p{Han}{1,3})(?:的|得很|极了|一些|一点|多了|不少)?[了啊呀哦哈嘛]?$"#)

    /// A closed descriptive predicate on the repeated topic: a degree adverb,
    /// a short core and nothing else. The frame is the licence; a participant
    /// ("特别想见你"), a negation ("真不想去") or a verb ("很能说") in the core
    /// marks an act with its own actor, which withholds it.
    private static func isDescriptiveComment(_ post: String) -> Bool {
        guard let m = commentMark.firstMatch(in: post, range: NSRange(location: 0, length: (post as NSString).length)),
              let core = Range(m.range(at: 1), in: post) else { return false }
        let word = String(post[core])
        return !word.contains(where: { "你我他她您它谁咱不没别未无".contains($0) }) && containsNoPredicate(word)
    }

    /// Part-of-speech statistics only assist the descriptive frame: a verb
    /// found in the core withholds the licence. No verb being found is never
    /// a licence by itself.
    private static func containsNoPredicate(_ head: String) -> Bool {
        let tagger = NLTagger(tagSchemes: [.lexicalClass])
        tagger.string = head
        let range = head.startIndex..<head.endIndex
        tagger.setLanguage(.simplifiedChinese, range: range)
        var ok = true
        tagger.enumerateTags(in: range, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace, .omitPunctuation]) { tag, span in
            if tag == .verb {
                let word = String(head[span])
                if !["是","叫","像","算","当","有","在","为","属于","等于"].contains(where: word.contains) { ok = false }
            }
            return ok
        }
        return ok
    }

    // MARK: - whole-clause drops

    /// A clause made only of additive conjunction and demonstrative/discourse
    /// filler tokens. Affirmations (嗯/呃/哦) are never filler here.
    private static func pureFillerTokens(_ text: String) -> [String]? {
        let g = Array(text)
        var start = 0, end = g.count
        var tokens: [String] = []
        if hasToken(g, start, "还有") || hasToken(g, start, "而且") { tokens.append(String(g[start..<start+2])); start += 2 }
        while hasToken(g, start, "就是") || hasToken(g, start, "那个") || hasToken(g, start, "这个") {
            tokens.append(String(g[start..<start+2])); start += 2
        }
        while end > start, ["啊","呀","哈","嘛","哦"].contains(g[end-1]) { end -= 1 }
        guard start == end, !tokens.isEmpty else { return nil }
        return tokens
    }

    // MARK: - primitives

    private static func isEligible(_ source: String) -> Bool {
        guard (6...1800).contains(source.count),
              source.rangeOfCharacter(from: quotes) == nil,
              source.range(of: quotedContext, options: .regularExpression) == nil else { return false }
        return true
    }

    private static func segment(_ s: String) -> [Clause] {
        var out: [Clause] = [], current = ""
        for ch in s {
            if breaks.contains(ch) {
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { out.append(Clause(text: trimmed, stop: String(ch))) }
                current = ""
            } else { current.append(ch) }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { out.append(Clause(text: tail, stop: "")) }
        return out
    }

    private static func norm(_ x: String) -> String {
        let folded = x.folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var out = ""
        for scalar in folded.unicodeScalars {
            guard !CharacterSet.whitespacesAndNewlines.contains(scalar) else { continue }
            out.unicodeScalars.append(canonical(scalar))
        }
        return out
    }

    private static func canonical(_ c: Unicode.Scalar) -> Unicode.Scalar {
        switch c {
        case "，", ",", "、": return ","
        case "。", "．", ".": return "."
        case "；", ";": return ";"
        case "！", "!": return "!"
        case "？", "?": return "?"
        case "：", ":": return ":"
        default: return c
        }
    }

    private static func isInterrogative(_ text: String) -> Bool {
        guard text.range(of: embeddedVerb, options: .regularExpression) == nil else { return false }
        guard text.range(of: interrogativeMark, options: .regularExpression) != nil else { return false }
        // "周六能不能用" asks; "明天能不能来得再问" states that it still has to be asked.
        return !statesPendingAlternative(text)
    }

    /// The alternatives of an A-not-A form are the topic of a statement when
    /// what follows is an act or a settling still to come.
    private static func statesPendingAlternative(_ text: String) -> Bool {
        guard let re = try? NSRegularExpression(pattern: #"([\p{Han}])不\1"#) else { return false }
        let ns = text as NSString
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let rest = ns.substring(from: NSMaxRange(m.range)) as NSString
            let range = NSRange(location: 0, length: rest.length)
            if pendingNeed.firstMatch(in: rest as String, range: range) != nil { return true }
            // "要不要改天再说" proposes; another alternative followed by a
            // later settling states a matter still open.
            if ns.substring(with: m.range) != "要不要",
               pendingLater.firstMatch(in: rest as String, range: range) != nil { return true }
        }
        return false
    }

    private static func matches(_ pattern: String, _ text: String) -> Bool {
        text.range(of: pattern, options: .regularExpression) != nil
    }

    /// The counting word inside a closed question frame: the body must carry
    /// at least that many questions or topics for the frame to be pure
    /// self-reference that can collapse.
    private static func closureCount(_ text: String) -> Int? {
            guard matches(closureFrame, text),
              let re = try? NSRegularExpression(pattern: "这?([一两三几二])[个件样点]"),
              let m = re.matches(in: text, range: NSRange(text.startIndex..., in: text)).last,
              let span = Range(m.range(at: 1), in: text) else { return nil }
        switch String(text[span]) {
        case "一": return 1
        case "两", "二": return 2
        case "三": return 3
        case "几": return 2
        default: return nil
        }
    }

    /// Grapheme length of an anchored prefix match.
    private static func prefixLength(_ pattern: String, _ text: String) -> Int? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)),
              m.range.location == 0 else { return nil }
        return (text as NSString).substring(with: m.range).count
    }

    private static func hasToken(_ g: [Character], _ i: Int, _ word: String) -> Bool {
        let w = Array(word)
        guard i >= 0, i + w.count <= g.count else { return false }
        return Array(g[i..<i+w.count]) == w
    }

    private static func overlapLen(_ a: [Character], _ b: [Character], minLen: Int, maxLen: Int) -> Int {
        let cap = min(maxLen, a.count, b.count)
        guard cap >= minLen else { return 0 }
        for l in stride(from: cap, through: minLen, by: -1)
        where Array(a[(a.count-l)...]) == Array(b[..<l]) { return l }
        return 0
    }

    /// Punctuation may flex at clause boundaries, but an explicit question
    /// mark survives and a new one needs interrogative content behind it.
    private static func stopsCompatible(_ src: String, _ dst: String, isLastDst: Bool, dstInterrogative: Bool) -> Bool {
        let question: Set<String> = ["？", "?"]
        let exclaim: Set<String> = ["！", "!"]
        if question.contains(src) { return question.contains(dst) || exclaim.contains(dst) }
        if question.contains(dst) { return question.contains(src) || dstInterrogative }
        if exclaim.contains(src) { return exclaim.contains(dst) || (isLastDst && dst.isEmpty) }
        if exclaim.contains(dst) { return exclaim.contains(src) }
        if dst.isEmpty { return isLastDst }
        return true
    }
}
