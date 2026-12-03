import Foundation
import NaturalLanguage

/// A small monotone edit graph. Every character is a required edge by default,
/// including characters NLTagger cannot classify, negation, argument order,
/// modifiers, pronouns, and punctuation. Optional edges have a local witness in
/// the source. A tag match or the mere presence of a word elsewhere never suffices.
enum NaturalLexicalProof {
    private struct Unit {
        let text: String
        let range: Range<Int>
        let boundary: Character?
    }
    private struct Alternative: Hashable {
        let end: Int
        let replacement: String
    }
    private struct Word {
        let value: String
        let tag: NLTag?
    }

    private static let stops = Set("，,；;。！!？?\n")
    private static let pauses = Set("，,")
    private static let literal = #"引号|逐字|字面|原话|原样|台词|字眼|口号|这[一二三四五六七八九十几0-9]*个字|重复.{0,3}(?:次|遍)|(?:讲|说|念|读|喊).{0,3}(?:次|遍)|强调|说的次数|记次数|[“”‘’「」『』《》\x22\x27\x60<>【】\[\]]"#
    private static let speechScope = #"听说|据说|假如|假设|以为|好像|怀疑|觉得|可能|未必|从未|关心|反对|否认|指的是|指代|角色|(?:他说|她说|有人说|传言)|我不问|不是问|没问|被问|告诉|[他她](?:想问|问)|(?:并|也)?不知道是谁|随便|不管|无论"#
    private static let lexicalGuard = #"第|前|后|另|更|再|又|只|都|还|才|已经|必须|不是|没有|没|别|不|两|一共|当时|后来|刚才|随后|重[新复]|第一次|两次|原先|[0-9A-Za-z]"#
    private static let interrogatives = try! NSRegularExpression(pattern:
        #"要不要|能不能|会不会|可不可以|是不是|有没有|(?:[谁哪何几](?:儿|里|个|位|些|种|点|时|人)?|多少|多久|怎么样|怎么)(?!也|都)|吗$"#)
    private static func test(_ str:String,_ pattern:String) -> Bool {
        str.range(of:pattern,options:.regularExpression) != nil
    }
    private static func pieces(_ chars:[Character]) -> [Unit] {
        var out:[Unit]=[], start=0
        for (n,ch) in chars.enumerated() where stops.contains(ch) {
            out.append(Unit(text:String(chars[start..<n]),range:start..<n,boundary:ch));start=n+1
        }
        if start<chars.count {out.append(Unit(text:String(chars[start...]),range:start..<chars.count,boundary:nil))}
        return out
    }
    private static func words(_ text:String)->[Word] {
        guard !text.isEmpty else { return [] }
        let t=NLTagger(tagSchemes:[.lexicalClass]);t.string=text
        let range=text.startIndex..<text.endIndex;t.setLanguage(.simplifiedChinese,range:range)
        var out:[Word]=[]
        t.enumerateTags(in:range,unit:.word,scheme:.lexicalClass,options:[.omitWhitespace,.omitPunctuation]) { tag,r in
            out.append(Word(value:String(text[r]),tag:tag));return true
        }
        return out
    }
    private static func question(_ text:String)->Bool {
        interrogatives.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)) != nil
    }
    private static func qend(_ c:Character?)->Bool { c=="？" || c=="?" }
    private static func pause(_ c:Character?)->Bool { c.map(pauses.contains) == true }
    private static func prefix(_ text:String,_ items:[String])->String? {
        items.first(where:{text.hasPrefix($0) && text.count>$0.count})
    }

    static func accepts(source:String,candidate:String)->Bool {
        projection(source:source,candidate:candidate,partial:false) == candidate
    }

    /// Return only source-licensed changes from the nearest graph path. This lets
    /// the caller recover a repeated request while keeping a name or qualifier
    /// that the model dropped elsewhere. Similarity never licenses an edit.
    static func recover(source:String,candidate:String)->String? {
        projection(source:source,candidate:candidate,partial:true)
    }

    private static func projection(source:String,candidate:String,partial:Bool)->String? {
        guard source != candidate, (4...1000).contains(source.count), !candidate.isEmpty,
              candidate.count <= source.count+10, !test(source,literal), !test(candidate,literal) else {return nil}
        let chars=Array(source), dst=Array(candidate), a=pieces(chars), b=pieces(dst)
        guard !a.isEmpty, !b.isEmpty, a.count<=30, b.count<=30,
              !a.contains(where:{$0.text.isEmpty}),!b.contains(where:{$0.text.isEmpty}) else { return nil }
        var edges:[Int:Set<Alternative>]=[:]
        func edge(_ range:Range<Int>,_ replacement:String="") {
            guard !range.isEmpty,range.lowerBound>=0,range.upperBound<=chars.count else {return}
            edges[range.lowerBound,default:[]].insert(Alternative(end:range.upperBound,replacement:replacement))
        }
        let final=a.count-1
        let wordsByPart=a.map { words($0.text) }
        // Discourse-only words cannot erase evidential content. A postposed
        // speaker frame is optional only if it names the current act rather
        // than an event reported by another speaker.
        let topicalIntro=["怎么讲呢","该怎么说呢","怎么说呢","那我想说的是","我想说的是","怎么说","我想说的就是"]
        if pause(a[0].boundary),topicalIntro.contains(a[0].text),
           !test(source,#"措辞|翻译|答复|条款|意见|我的说法|说的是不是|想怎么说|表达方式|转述|不要回答|不许说|没说|怎么说的|教我|答案|字数|原文|题目|话题|文案|用词|他说|她说"#) {
            edge(a[0].range.lowerBound..<min(chars.count,a[0].range.upperBound+1))
        }
        let questionParts=b.filter { qend($0.boundary) && question($0.text) }
        let twoQuestions = questionParts.count==2 && b.count==2 && !test(source,speechScope)
        // Word order and arguments inside an interrogative are left literal;
        // only list or first-person frames can contract around them.
        if twoQuestions {
            func countMark(_ t:String)->Bool {
                test(t,#"两件事|两回事|两个问题|这两点|这两样|这两个|(?:一个|一件)(?:是|就是)|另一个|另外一个|第二个"#)
            }
            let announced = test(a[0].text,#"我(?:现在|目前|主要|就|其实|还)?(?:有[^，,。；;？！]{0,7}想问|(?:有点|有些)?(?:想问|想知道|想确认|想弄清楚|搞不清|弄不清)|没(?:搞|弄)明白|不太清楚)"#)
            let listEvidence=announced && a.contains(where:{countMark($0.text)}) &&
                !test(source,#"本来|本想|原先|曾经|当时|以前|昨天想|想问过|不用问|没(?:有)?开口"#)
            if listEvidence {
                for (i,u) in a.enumerated() {
                    let t=u.text
                    if i==0, pause(u.boundary) {
                        if let r=t.range(of:#"我(?:现在|其实|主要|就|还)?(?:有点|有些)?(?:想(?:问|知道|确认|弄清楚)|没弄明白|没搞清楚|不太清楚|搞不清|弄不清)(?:的)?(?:就是|是)?$"#,options:.regularExpression) {
                            let frame=String(t[r]), top=String(t[..<r.lowerBound])
                            if top.isEmpty || (top.count<=14 && !test(top,#"想|问|说|没|不|假|要我|让我|曾经|原本|以前|当时|昨天|之前|没有|以为|以为|帮|替|本来"#)) {
                                edge(u.range.upperBound-frame.count..<u.range.upperBound+1)
                            }
                        }
                        if let p=prefix(t,["我最想问的是","我想知道的是","我想问的是","我想问一下","我想知道"]), question(String(t.dropFirst(p.count))) {
                            edge(u.range.lowerBound..<u.range.lowerBound+p.count)
                        }
                    }
                    if let p=prefix(t,["另外一个就是","另外一个是","另一个就是","另一个是","一个就是","一个是","还有一个是","再有一个是","还有就是","第二个是"]),
                       question(String(t.dropFirst(p.count))) { edge(u.range.lowerBound..<u.range.lowerBound+p.count) }
                    if i>0,i<final, pause(u.boundary), question(a[i-1].text),
                       ["这是一个","一个是这个","这是其一","这算一件","这个是一个"].contains(t) {
                        edge(u.range.lowerBound..<u.range.upperBound+1)
                    }
                    if i<final && pause(u.boundary), question(t),
                       a[(i+1)...].contains(where:{question($0.text)}) {
                        edge(u.range.upperBound..<u.range.upperBound+1,"？")
                    }
                    if i==final, i>0, let end=a[i-1].boundary, pause(end),
                       test(t,#"^我(?:现在|主要|就|主要就)?(?:想知道的|想问的|想确认的|没弄明白的|搞不清楚的|卡)(?:的)?(?:大概)?(?:也)?(?:就是|是|在)?(?:这儿|这里|这两件事|这两个问题|这两点|这两个)$"#) {
                        let range=a[i-1].range.upperBound..<chars.count
                        edge(range,"？")
                    }
                }
            }
        }
        for (i,u) in a.enumerated() {
            let ws=wordsByPart[i]
            // 把话题放在句首后，再用确定指向同一个名词的词组起句。
            // 例如“寄给同事的文件，那个文件你帮我带上”。保留第一处完整修饰。
            if i>0,pause(a[i-1].boundary),let head=wordsByPart[i-1].last,head.tag == .noun,
               (2...8).contains(head.value.count), !test(head.value,lexicalGuard),
               !test(a[i-1].text,#"另|这|那|某|两|三|多|各|其他|另外|不同|同样|和|或|几|前|后|不是|不要|比较|相比|只|要是|如果|比如|不是|叫作|指的是"#) {
                for det in ["那个","这份","该份","那份","这件","那件","这个","这张","那张","这个","这本","那本"] {
                    let repeated=det+head.value
                    if u.text.hasPrefix(repeated) {
                        let tail=String(u.text.dropFirst(repeated.count))
                        if test(tail,#"^(?:你|您|麻烦|请|咱们|我们|我想请你)"#) {edge(u.range.lowerBound..<u.range.lowerBound+repeated.count)}
                    }
                }
            }
            if i==final,i>0,pause(a[i-1].boundary),u.boundary==nil || u.boundary=="。",
               !test(source,#"(?:不是|并非|没|不想).{0,6}(?:说|问|谈|讲|指)|对方|别的|另一个|其他|比较|而言|而非|到底哪个|到底哪件|区分|话题|他们说|她们说|之前说|从前说|他说|她说|没有说|并非|而是我说"#),
               test(u.text,#"^我(?:说|讲|指)的(?:就是|是)这(?:个|件)(?:问题|事情|事|情况)$"#),
               wordsByPart[i-1].contains(where:{$0.tag == .verb || $0.tag == .adjective}) {
                edge(a[i-1].range.upperBound..<chars.count,u.boundary.map(String.init) ?? "")
            }
            // Collapse a final polite repetition only when the same addressee
            // and ordered verb phrase were already spoken as a request. All
            // intervening nouns must be in appositive or locative phrases, not
            // a new direct object, reported proposition or subsequent event.
            if i==final,i>0,pause(a[i-1].boundary),u.boundary==nil || u.boundary=="。",
               !test(source,#"本来|曾经|之前|当时|原本|原先|本想|又要|还要|另外|另一个|换一个|再拿|不同|特别|务必|强调|千万|一定|刚才|重复|提醒|不要|不是|谁说|他说|她说|误会|本以为|如果|要是|不想|没想"#),
               let politeness=prefix(u.text,["麻烦你们","麻烦您","麻烦你","请你们","请您","请你","劳驾你","拜托你"]),
               let who=["你们","您","你"].first(where:{politeness.hasSuffix($0)}) {
                let predicate=String(u.text.dropFirst(politeness.count))
                let deps=words(predicate)
                if (2...17).contains(predicate.count),deps.first?.tag == .verb,
                   !deps.contains(where:{$0.tag == .pronoun || $0.tag == .number}) {
                    for prior in 0..<i where i-prior<=4 && a[prior].text.hasSuffix(predicate) {
                        let lead=String(a[prior].text.dropLast(predicate.count))
                        let cues=["我想"+who, "我希望"+who,"我想请"+who,"我请"+who,"我麻烦"+who,"我拜托"+who]
                        let repeats=cues.contains { cue in [cue,cue+"帮我",cue+"替我"].contains { addressed in
                            guard lead.hasSuffix(addressed) else {return false}
                            let topic=String(lead.dropLast(addressed.count))
                            return !words(topic).contains(where:{$0.tag == .verb || $0.tag == .adverb}) &&
                                !test(topic,#"传言|消息|假定|假若|要是|竟然|刚才|之前|昨天|当时|之前|本来|以为|料想|既然|据|证明|称|[：:]"#)
                        } }
                        if repeats && (prior+1..<i).allSatisfy({ index in
                            let phrase=a[index].text
                            // Direct objects are forbidden in between two
                            // objectless requests. 在 and endpoint 到 must
                            // immediately govern the first noun of the aside.
                            guard !test(phrase,#"另|改|还要|也要|拿到|得到|取得|收到|找到|见到|听到|看到|买到|换到|取到|没有|相比|新[的了]|[他她它]们?|先把|再把"#),
                                  let rel=phrase.range(of:#"在|到"#,options:.regularExpression) else {return false}
                            let pre=String(phrase[..<rel.lowerBound]), post=String(phrase[rel.upperBound...])
                            return !pre.isEmpty && !post.isEmpty && !words(pre).contains(where:{$0.tag == .noun || $0.tag == .pronoun}) &&
                                (test(post,#"(?:这|那)[把个张份件本串]$"#) || test(post,#"(?:公司|单位|家|学校|宿舍|办公室|仓库|厂里|店里|门口|楼下|楼上|这儿|那儿|这里|那里)(?:来|去)(?:就好|就行)?$"#))
                        }) {
                            edge(a[i-1].range.upperBound..<chars.count,u.boundary.map(String.init) ?? "");break
                        }
                    }
                }
            }
            // Explicitly marked polite requests keep the complete addressee,
            // beneficiary, action and object. The trailing sentence particle
            // can disappear only with a surviving literal request.
            if u.text.hasSuffix("吧"),!qend(u.boundary),test(u.text,#"你帮我|您帮我|请你|请您|麻烦你|麻烦您"#),
               !test(u.text,#"该|可能|或许|据说|不知|不敢|觉得|以为|让你|让您|是不是|对吧|要不"#),
               !test(source,speechScope) {
                edge((u.range.upperBound-1)..<u.range.upperBound)
            }
            // Remove repeated event predicates only when their subject, its
            // arguments and EVERY modifier still match the previous assertion.
            // An overt onset at the same wait boundary may be redundant. The
            // surviving first assertion retains the full timing and action.
            if i>0,pause(a[i-1].boundary), !test(source,speechScope),
               !test(source,#"强调|两遍|再三|复述|次数|又来|其实|反倒|分别|口令"#),
               let earlier=Self.waitSignature(wordsByPart[i-1]),let later=Self.waitSignature(ws),
               earlier==later,a[i-1].text != u.text,
               a[i-1].text.contains("等"), u.text.hasPrefix(earlier[0]) {
                edge(a[i-1].range.upperBound..<u.range.upperBound)
            }
            // A real repeated predicate must retain its action and all arguments.
            // Require lexical equality after only speech particles or an equivalent
            // aspect marker, then require a neighbouring source clause with it.
            if i>0, pause(a[i-1].boundary), !test(source,#"强调|又来|又来一次|另一次|两次|多次|多遍|每次|重复|反复|再做|有节奏|一共有|分别|刻意|录音里|我数|数过"#) {
                let prior=a[i-1]
                var firstWords=wordsByPart[i-1].map(\.value), currentWords=ws.map(\.value)
                func simplified(_ terms:[String])->[String] {
                    terms.filter{!["啊","呀","呃"].contains($0)}
                }
                firstWords=simplified(firstWords);currentWords=simplified(currentWords)
                // A bare repeated full assertion can be deliberate emphasis.
                // Only an explicit reformulation selects the previous proposition.
                let marked=prefix(u.text,["也就是说","我的意思是","我是说"])
                if let marked {currentWords=simplified(words(String(u.text.dropFirst(marked.count))).map(\.value))}
                if marked != nil,!test(prior.text,speechScope),!test(prior.text,#"说|问|希望|据|声称|听|想|认为|反对|写|告诉"#),firstWords==currentWords && firstWords.count>=3,
                   firstWords.joined().count>=5 && !test(u.text,#"别|不要|一定|千万|记住|务必|必须|绝对|肯定|真的|真的|好|真的|听见|看见|来了|响了|发生"#) {
                    let end=u.range.upperBound
                    // Keep the final stop attached to the surviving assertion.
                    edge(prior.range.upperBound..<end)
                }
            }
            // Ground a noun or verb only at the same location on both sides of a
            // tiny grammatical variant. No lexical item is globally discarded.
            // For "以后"/"之后", retain the direction (after), never compare to "以前".
            if let term=ws.last,["以后","之后","以前","之前"].contains(term.value),
               (u.boundary.map(pauses.contains) == true), ws.count>=3,
               ws.dropLast().contains(where:{$0.tag == .verb}), u.text.hasSuffix(term.value) {
                edge((u.range.upperBound-term.value.count)..<u.range.upperBound, term.value.hasSuffix("后") ? "后" : "前")
            }
            if pause(u.boundary), let first=ws.first,first.tag == .pronoun,
               first.value=="我" || first.value=="你", let verb=ws.dropFirst().first(where:{$0.tag == .verb}) {
                // The modal contrast retains its first mentioned verb. A second
                // identical modal can be elided, but never its negation/recipient.
                let modal=verb.value
                if i<final, ["承诺","答应","同意","打算","希望"].contains(modal),
                   u.text.hasPrefix(first.value+modal+"的是"),a[i+1].text.hasPrefix("不是"+modal) {
                    let rest=String(a[i+1].text.dropFirst(2+modal.count)), head=words(rest).first
                    if let head, (head.tag == .verb || ["替","陪","帮","给","向","为"].contains(head.value)),
                       !test(rest,#"^(?:[他她我你咱您]|小[\p{Han}]|阿[\p{Han}]|老[\p{Han}]|对方|公司|领导|某)"#) {
                        let st=a[i+1].range.lowerBound+2;edge(st..<st+modal.count)
                    }
                }
            }
        }
        if edges.isEmpty { return nil }
        if partial { return closestAllowed(source:chars,target:dst,edges:edges) }
        // Source index always increases, so every path conserves order. Deleted
        // or substituted words must be covered by one of the witnessed ranges.
        var active=[Set<Int>](repeating:[],count:chars.count+1);active[0]=[0]
        for s in chars.indices where !active[s].isEmpty {
            for t in active[s] {
                if t<dst.count && chars[s]==dst[t] {active[s+1].insert(t+1)}
                for option in edges[s] ?? [] {
                    let replacement=Array(option.replacement)
                    if t+replacement.count<=dst.count && dst[t...].starts(with:replacement) {active[option.end].insert(t+replacement.count)}
                }
            }
        }
        return active[chars.count].contains(dst.count) ? candidate : nil
    }
    // The signature is an ordered list, rather than a bag of predicates.
    // Keep the complete actor and event arguments either side of 再.
    private static func waitSignature(_ input:[Word]) -> [String]? {
        var tokens=input
        if tokens.first?.value=="就" {tokens.removeFirst()}
        if tokens.first?.value=="等" {tokens.removeFirst()}
        guard let pivot=tokens.firstIndex(where:{$0.value=="再"}),pivot>=2,
              tokens[..<pivot].contains(where:{$0.tag == .noun || $0.tag == .pronoun}),
              tokens[..<pivot].contains(where:{$0.tag == .verb}),
              pivot+1<tokens.count else {return nil}
        var next=Array(tokens[(pivot+1)...])
        if next.first?.value=="开始" && next.count>=2 {next.removeFirst()}
        else if next.first?.value=="开" && next.count==2 && next[1].value=="吃" {next.removeFirst()}
        guard next.first?.tag == .verb,
              !tokens.contains(where:{["又","过","没","别","不","只","才","都","会","应该","可能","认为","说","告诉","提到","包括"].contains($0.value)}) else {return nil}
        return tokens[..<pivot].map(\.value)+["再"]+next.map(\.value)
    }

    // Find the nearest text that can be produced from the source graph, copying
    // even the unmatched source facts into the emitted result. Ties keep the
    // original. Proposal matching here chooses among *already proved* edits.
    private static func closestAllowed(source:[Character],target:[Character],edges:[Int:Set<Alternative>])->String? {
        let n=source.count,m=target.count
        guard n<=450,m<=450,n*m<=150_000 else {return nil}
        let width=m+1, high=Int32.max/2, step:Int32=2048
        var costs=[Int32](repeating:high,count:(n+1)*width)
        // prev index and choice (nil: not an alternative) packed separately.
        var parents=[Int32](repeating:-1,count:costs.count)
        var choice=[Int16](repeating:-1,count:costs.count)
        var alternatives=[(Int,Alternative)]()
        var ids=[Int:[Int]]()
        for key in edges.keys.sorted() {
            for op in (edges[key] ?? []).sorted(by:{$0.end==$1.end ? $0.replacement<$1.replacement : $0.end<$1.end}) {
                guard op.replacement.count<=1 else {continue}
                ids[key,default:[]].append(alternatives.count);alternatives.append((key,op))
            }
        }
        guard alternatives.count<Int(Int16.max) else {return nil}
        costs[0]=0
        func offer(_ at:Int,_ from:Int,_ cost:Int32,_ op:Int16) {
            if cost<costs[at] {costs[at]=cost;parents[at]=Int32(from);choice[at]=op}
        }
        for s in 0...n {
            for t in 0...m {
                let from=s*width+t, base=costs[from]
                guard base<high else {continue}
                if t<m { offer(from+1,from,base+step,-1) }
                if s<n {
                    offer(from+width,from,base+step,-1)
                    if t<m {offer(from+width+1,from,base+(source[s]==target[t] ? 0:step),-1)}
                    for id in ids[s] ?? [] {
                        let alt=alternatives[id].1
                        if alt.replacement.isEmpty {offer(alt.end*width+t,from,base+1,Int16(id))}
                        else if t<m && alt.replacement.first==target[t] {offer(alt.end*width+t+1,from,base+1,Int16(id))}
                    }
                }
            }
        }
        var used=[(Int,Alternative)](),ptr=costs.count-1
        while ptr>0,parents[ptr]>=0 {
            if choice[ptr]>=0 {used.append(alternatives[Int(choice[ptr])])}
            ptr=Int(parents[ptr])
        }
        guard !used.isEmpty else{return nil}
        // A candidate unlike the source cannot witness edits simply by being
        // shorter. Require surviving textual context around the chosen edges.
        let candidate=String(target)
        let stripped=String(candidate.filter{!stops.contains($0)})
        var result=source
        let witnesses=used.filter { s,alt in
            let left=source[max(0,s-8)..<s].filter{!stops.contains($0)}
            let right=source[alt.end..<min(n,alt.end+8)].filter{!stops.contains($0)}
            let removed=source[s..<alt.end].filter{!stops.contains($0)}
            let repeated = removed.count>=3 && removed.indices.dropLast(2).contains { i in
                let fragment=String(removed[i..<i+3])
                return stripped.contains(fragment) && (String(source[..<s]).contains(fragment) || String(source[alt.end...]).contains(fragment))
            }
            return (left.count>=2 && stripped.contains(String(left.suffix(2)))) ||
                (right.count>=2 && stripped.contains(String(right.prefix(2)))) || repeated
        }
        guard !witnesses.isEmpty, witnesses.count*2>=used.count else {return nil}
        for (s,alt) in used {result.replaceSubrange(s..<alt.end,with:Array(alt.replacement))}
        return result.isEmpty ? nil : String(result)
    }
}
