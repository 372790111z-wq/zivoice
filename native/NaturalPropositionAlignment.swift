import Foundation

/// Whole-draft alignment for the certificate's canonical clauses. Ordered
/// equality proves a draft whose clauses kept their wording. This pass also
/// admits a clause whose surface changed through licensed operations and
/// nothing else: a local equivalence of an operator or predicate, a parallel
/// 把-clause merged into its twin, an elliptical condition echoing the clause
/// before it, a condition marker moved onto its consequent, or a question
/// frame whose topic survives. Every clause is consumed by exactly one step,
/// so a dropped or added fact, a swapped actor or a new condition leaves the
/// two clause lists unaligned. A merge is admitted only where the words prove
/// each role; where they leave one open ("他也一起搬进去" may move him or
/// move with him), the clauses stay unaligned.
enum NaturalPropositionAlignment {
    typealias Clause = NaturalEditCertificate.Clause
    private typealias Rule = NaturalEditCertificate.Rule
    private struct State: Hashable {
        // `solid`: the step before aligned source and draft clauses, so the
        // clauses above the cursor are a proved pair. `topic`: a frame was dropped.
        let i: Int, j: Int
        var solid = false
        var topic: String? = nil
    }

    private static let condition = #"如果|要是|假如|万一|若是|倘若|假使|如若"#
    private static let move = "搬|拿|带|送|放|收|抬|推|装|运|移|挪|挂|存|寄|领|拎|提|抱|拖"
    private static let together = "一起|一并|全都|一同|都"
    private static let otherQuestion = #"谁|怎么|如何|为什么|为何|什么|哪|几|多少|多久|还是|吗|呢|吧"#

    /// Operators that reach over the clause they stand in: a condition,
    /// negation, mood, time or sequence. A twin behind one of them is not
    /// proved to share that scope, so such a lead is never merged.
    private static let scoped = condition + #"|不|没|别|勿|无|非|莫|会|能|可以|要|得|想|打算|应该|该|愿意|可能|必须|需要|先|再|就|才|都|也|还|只|又|更|"#
        + NaturalEditCertificate.timePoint + #"|昨天|今天|明天|后天|前天|昨晚|刚才|当时|现在|等|之后|以后|然后|马上|立刻|时"#
    /// A stated place is a place; it may not carry a clause of its own.
    private static let stated = #"了|着|吗|呢|吧|啊|呀|哈|的话|如果|不|没|别|才|就|再|先"#
    /// What a merge may not carry inside an object: a scope operator, a
    /// parallel marker, or a clock or calendar unit. "把椅子明天搬进去"
    /// moves the chair tomorrow; merged after the lead's object it would
    /// date both.
    private static let carried = scoped + "|" + together + #"|[0-9０-９一二三四五六七八九十零两点半号日天周季年月星期礼拜早晚午晨凌晨]"#

    /// Two spellings of one operator or predicate. Every argument, actor,
    /// time and marker stays literal where it was. Whether a thing is counted
    /// (算/不算) and whether it holds (有效/无效) are different predicates:
    /// "运费不算" leaves a fee out of a total without voiding it, so no rule
    /// here may map one onto the other.
    private static let equivalences: [Rule] = [
        // "明早如果还下雨": the condition keeps its own time.
        Rule("^(" + NaturalEditCertificate.timePoint + ")(" + condition + #")(?=\p{Han})"#, "$2$1"),
        // Nothing changed: "还是原来的" and "没变" deny the same change.
        Rule(#"(?:(?:还是|仍然是|仍旧是|依然是)原来的$|(?:跟|和|与)原来(?:一样|相同)$|(?:没有|没)(?:变|换)$)"#, "没变"),
        // "是会发…吗": the copula adds nothing to a polar question about a modal.
        Rule(#"(?<![要不总正还也就才很更])是(?=会|能|可以|可能|应该|愿意|打算|要|需要)(?=.*吗$)"#, ""),
        // "发旧号上": the goal of a transfer or placement may omit its 到.
        Rule(#"(发|送|寄|传|转|贴|存|放|挂|写|记|抄|带|留|搬|挪|推)(?![到在往向给进出回开起来去走下上过])(\p{Han}{1,8}?)(上|里)(吗)?$"#, "$1到$2$3$4"),
        // Prohibitive mood and oral particles carry no fact of their own.
        Rule(#"(?:(?<=^)|(?<=[就才那也都]))(别|不要|不用|不必|甭)(\p{Han}+)了$"#, "$1$2"),
        Rule(#"(?<=\p{Han})[啊呀哈]$"#, "")
    ]

    /// Rounds a text may keep changing before it is left unproved.
    private static let rounds = 6

    /// The text under the licensed equivalences once no rule changes it
    /// anymore: one rule may expose the pattern of a rule before it ("放桌上啊"
    /// drops its particle, then takes its 到), so a single ordered pass is not
    /// a stable form. Every rule's step is read on its own, because rules
    /// applied in one pass may lead away and back ("甲"→"乙"→"甲") while the
    /// pass as a whole looks unchanged. A text that comes back, one still
    /// changing after `rounds`, or one grown past the one character a rule
    /// may insert has no stable form and proves nothing.
    static func stable(_ text: String, rules: [NaturalEditCertificate.Rule]) -> String? {
        var current = text
        var seen: Set<String> = [text]
        for _ in 0..<rounds {
            var changed = false
            for rule in rules {
                let next = rule.apply(current)
                if next == current { continue }
                guard next.count <= text.count + 1, !seen.contains(next) else { return nil }
                seen.insert(next)
                current = next
                changed = true
            }
            if !changed { return current }
        }
        return nil
    }

    /// nil when the text has no stable form; callers must not compare two.
    private static func lift(_ text: String) -> String? { stable(text, rules: equivalences) }

    /// "还算不算数？" and "算数吗？" ask the same polar question.
    private static func polar(_ part: Clause) -> String {
        guard part.markedQuestion, !part.text.hasSuffix("吗"),
              !NaturalEditCertificate.matches(part.text, NaturalEditCertificate.reported),
              let m = NaturalEditCertificate.capture(part.text, #"^(.{0,30}?)(\p{Han}{1,2})不\2(\p{Han}{0,4})$"#),
              !NaturalEditCertificate.matches(m[0] + m[2], otherQuestion),
              !m[2].hasPrefix("不"), !m[2].hasPrefix("没") else { return part.text }
        return m[0] + m[1] + m[2] + "吗"
    }

    /// A polar question converted from A-not-A is explicit by its words alone.
    private static func flags(_ a: Clause, _ b: Clause) -> Bool {
        let asked = { (part: Clause) in polar(part) == part.text && part.question }
        return a.guardedBreak == b.guardedBreak && asked(a) == asked(b) && (!b.framed || a.framed)
    }

    private static func same(_ a: Clause, _ b: Clause, topic: String?) -> Bool {
        guard flags(a, b), let x = lift(polar(a)), let y = lift(polar(b)) else { return false }
        // An anaphoric demonstrative may be spelled out with the announced topic.
        if let topic, let r = x.range(of: "那个") { return x == y || x.replacingCharacters(in: r, with: "的" + topic) == y }
        return x == y
    }

    /// The speaker's own marked question about the topic: its own words name
    /// the topic, and nobody else is reported as asking it.
    private static func asksAbout(_ part: Clause, _ topic: String) -> Bool {
        part.markedQuestion && part.text.contains(topic)
            && !NaturalEditCertificate.matches(part.text, NaturalEditCertificate.reported)
    }

    /// "我想问挂号的事" only announces a topic. It may go when the draft
    /// keeps a direct question of the speaker's own whose words name that same
    /// topic ("挂号排到几号了？"). A statement that happens to mention the
    /// topic, a question about something else, or a question put to somebody
    /// else's account does not carry the announced intent, and the frame stays.
    private static func droppedTopic(_ source: [Clause], _ draft: [Clause]) -> String? {
        guard let first = source.first, first.joinsNext, !first.markedQuestion, !first.framed,
              let m = NaturalEditCertificate.capture(first.text, #"^我(?:就|主要|其实|也|还)?(?:想问|想确认|想了解一下|想弄清楚|想请教|想知道|要问|想打听)(?:一下)?(\p{Han}{2,8}?)(?:的事|的问题)$"#),
              !NaturalEditCertificate.matches(m[0], #"不|没|别|谁|怎么|什么|哪|几|多少|多久|能否|可否|吗|呢"#),
              draft.contains(where: { asksAbout($0, m[0]) })
        else { return nil }
        return m[0]
    }

    /// A 把-clause read into the slots a merge has to keep. `goal` is the
    /// stated place; `deictic` is a bare 去/来 that may only echo the lead's goal.
    private struct Moved {
        let actor: String, object: String, verb: String, direction: String
        let goal: String, deictic: String
    }

    /// The canonical text spells a 把-clause one of two ways: literal, or as
    /// the certificate's ⟦actor¦object¦verb¦complement¦ending⟧ form once the
    /// verb carries a bare directional complement. Both declare the object by
    /// its own slot; only 到 and 进 are read, since 回/上/出/下 name a path
    /// that no stated place can confirm.
    private static func moved(_ text: String) -> Moved? {
        if let m = NaturalEditCertificate.capture(text, #"^⟦([^¦]*)¦([^¦]*)¦([^¦]*)¦([^¦]*)¦([^¦]*)⟧$"#) {
            // 0 actor, 1 object, 2 verb, 3 complement, 4 ending.
            guard m.count == 5, m[3].count == 2, "到进".contains(m[3].first!), "去来".contains(m[3].last!),
                  m[4].isEmpty, !m[1].isEmpty else { return nil }
            return Moved(actor: m[0], object: m[1], verb: m[2], direction: String(m[3].first!), goal: "",
                         deictic: String(m[3].last!))
        }
        // 0 actor, 1 object, 2 verb, 3 direction, 4 deictic 去/来, 5 stated goal.
        guard !text.contains("⟦"),
              let m = NaturalEditCertificate.capture(text, #"^(\p{Han}{0,8}?)(?:把|将)(\p{Han}{1,12}?)("# + move + #")([到进])(?:([去来])|(?![了吧吗呢啊])(\p{Han}{1,8}))$"#),
              m.count == 6, m[4].isEmpty != m[5].isEmpty,
              m[5].isEmpty || !NaturalEditCertificate.matches(m[5], stated)
        else { return nil }
        return Moved(actor: m[0], object: m[1], verb: m[2], direction: m[3], goal: m[5], deictic: m[4])
    }

    /// The twin's object slot closes with its parallel markers: "椅子也一起".
    /// `object` is the thing its own 把 declares; `together` is the marker
    /// after it, or empty when the twin has none.
    private static func marked(_ object: String) -> (object: String, together: String)? {
        // 0 object, 1 together.
        guard let m = NaturalEditCertificate.capture(object, "^(.+?)也?(" + together + ")?$"), m.count == 2 else { return nil }
        return (m[0], m[1])
    }

    /// The draft's object slot names both objects: "木箱和椅子一起".
    private static func paired(_ object: String) -> (first: String, second: String, together: String)? {
        // 0 first, 1 second, 2 together.
        guard let m = NaturalEditCertificate.capture(object, "^(.+?)和(.+?)(" + together + ")?$"), m.count == 3 else { return nil }
        return (m[0], m[1], m[2])
    }

    /// "你把木箱搬进仓库，把椅子也一起搬进去" and "你把木箱和椅子一起搬进仓库"
    /// state one action on both objects toward the one stated goal, where the
    /// words prove every role. Each object is declared by its own 把 or by the
    /// certificate's object slot; the twin names no agent but the lead's (or
    /// none), no ending, no time, and moves with the lead's verb and direction
    /// toward the lead's goal, restating it or pointing back with 去/来. The
    /// lead, the twin and the draft all read one direction: a lead that says
    /// "搬到仓库" over a twin that says "搬进去" stays unaligned, because a
    /// draft must then write 到 or 进 for the twin and the words do not prove
    /// which. A twin whose object has no such declaration is not merged
    /// whatever its words look like, and a lead behind a condition, negation,
    /// mood or time is not merged either.
    private static func merged(_ lead: Clause, _ twin: Clause, _ draft: Clause) -> Bool {
        guard lead.joinsNext, !lead.markedQuestion, !twin.markedQuestion, !draft.markedQuestion,
              flags(twin, draft), !lead.framed, !twin.framed,
              let l = moved(lead.text), let t = moved(twin.text), let d = moved(draft.text),
              !l.goal.isEmpty, d.goal == l.goal, d.actor == l.actor,
              !NaturalEditCertificate.matches(l.actor, scoped),
              !NaturalEditCertificate.matches(l.object, carried),
              t.verb == l.verb, d.verb == l.verb,
              t.direction == l.direction, d.direction == l.direction,
              t.goal == l.goal || t.goal.isEmpty,
              let x = marked(t.object), let p = paired(d.object),
              !NaturalEditCertificate.matches(x.object, carried),
              p.first == l.object, p.second == x.object, p.together == x.together
        else { return false }
        // The twin names no agent of its own: none, the bare 也 that ties it
        // to the lead, or the lead's very words. Nothing inside a named agent
        // is dropped to make it fit ("你也" is not "你").
        return t.actor.isEmpty || t.actor == "也" || t.actor == l.actor
    }

    private static func echo(_ part: Clause) -> (adverbs: [String], predicate: String)? {
        guard part.joinsNext, !part.markedQuestion, !part.framed,
              let m = NaturalEditCertificate.capture(part.text, "^(?:" + condition + #")((?:还|也|就|仍|仍然|确实|真的)*)(\p{Han}{1,6})$"#),
              !m[1].isEmpty else { return nil }
        return (m[0].map(String.init), m[1])
    }

    /// "如果还算" restates the predicate of the clause before it. Two such
    /// echoes agree once their antecedents are a proved pair and each predicate
    /// is read from its own antecedent.
    private static func echoes(_ before: Clause, _ a: Clause, _ after: Clause, _ b: Clause) -> Bool {
        guard flags(a, b), a.joinsNext == b.joinsNext, let x = echo(a), let y = echo(b),
              before.text.contains(x.predicate), after.text.contains(y.predicate),
              Set(y.adverbs).isSubset(of: Set(x.adverbs)) else { return false }
        if NaturalEditCertificate.matches(x.predicate, #"不|没|别|无|非"#) { return x.predicate == y.predicate }
        guard let p = lift(x.predicate), let q = lift(y.predicate) else { return false }
        return p == q
    }

    /// The 就 that opens a consequent stands before a modal, an auxiliary or a
    /// verb of its clause ("就可以代领"). A 就 inside another word (就近, 就是,
    /// 就餐) or before other text says nothing about a condition.
    private static let connective = #"^(?:可以|能|会|应该|应当|必须|需要|得|愿意|打算|去|来|把|将|别|不|没|先|再|用|给|向|让|叫|请|帮|替|按|照)"#

    /// "要值夜班的话，家里人可以代领" and "要值夜班，家里人就可以代领" keep
    /// the same condition and consequent; only the marker moves onto 就.
    /// Where the draft leaves the consequent as spoken, "的话" may go only if the
    /// antecedent still says by itself that it is a condition ("如果…的话"):
    /// a 就 that was already there (就近, 就餐) is no evidence of one.
    private static func transferred(_ a: Clause, _ consequent: Clause, _ b: Clause, _ rest: Clause) -> Bool {
        guard a.joinsNext, !a.markedQuestion, a.text.hasSuffix("的话"), flags(consequent, rest),
              // "你说的话" names words, not a condition.
              !NaturalEditCertificate.matches(a.text, #"(?:说|讲|写|念|读|提|交代|嘱咐|留)的话$"#) else { return false }
        var head = a; head.text = String(a.text.dropLast(2))
        guard same(head, b, topic: nil) else { return false }
        if rest.text == consequent.text { return NaturalEditCertificate.matches(head.text, condition) }
        // Otherwise the draft must have added the one connective: it opens the
        // consequent after at most a three-character subject and stands before a
        // modal or verb. Removing it gives back the source clause unchanged.
        let draft = Array(rest.text), spoken = Array(consequent.text)
        guard draft.filter({ $0 == "就" }).count == spoken.filter({ $0 == "就" }).count + 1,
              let y = lift(consequent.text) else { return false }
        return draft.indices.filter { draft[$0] == "就" && $0 < 4 }.contains { at in
            NaturalEditCertificate.matches(String(draft[(at + 1)...]), connective) &&
                lift(String(draft[..<at]) + String(draft[(at + 1)...])) == y
        }
    }

    static func aligns(_ source: [Clause], _ draft: [Clause]) -> Bool {
        guard !source.isEmpty, !draft.isEmpty, source.count <= 32, draft.count <= 32 else { return false }
        let topic = droppedTopic(source, draft)
        var seen: Set<State> = [State(i: 0, j: 0)]
        var queue = [State(i: 0, j: 0)]
        while let s = queue.popLast() {
            if s.i == source.count, s.j == draft.count { return true }
            var next: [State] = []
            let i = s.i, j = s.j
            if i == 0, j == 0, let topic { next.append(State(i: 1, j: 0, topic: topic)) }
            if i < source.count, j < draft.count {
                var lead = source[i]
                // "就是" only appends to a frame that was just dropped.
                if s.topic != nil, !s.solid, lead.text.hasPrefix("就是") { lead.text = String(lead.text.dropFirst(2)) }
                if same(lead, draft[j], topic: s.topic) { next.append(State(i: i + 1, j: j + 1, solid: true, topic: s.topic)) }
                if i + 1 < source.count, merged(source[i], source[i + 1], draft[j]) {
                    next.append(State(i: i + 2, j: j + 1, solid: true, topic: s.topic))
                }
                if s.solid, i > 0, j > 0, echoes(source[i - 1], source[i], draft[j - 1], draft[j]) {
                    next.append(State(i: i + 1, j: j + 1, solid: true, topic: s.topic))
                }
            }
            if i + 1 < source.count, j + 1 < draft.count,
               transferred(source[i], source[i + 1], draft[j], draft[j + 1]) {
                next.append(State(i: i + 2, j: j + 2, solid: true, topic: s.topic))
            }
            for state in next where seen.insert(state).inserted { queue.append(state) }
        }
        return false
    }
}
