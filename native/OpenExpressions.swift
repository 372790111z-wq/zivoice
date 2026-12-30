import Foundation
import CryptoKit

// Per local profile. Neither the short fragments nor their identifiers are
// ExpressionHabits or edit receipts. They must never enter SyncProfile.
struct OpenExpressions: Codable {
    enum Place: String, Codable {
        case start, inside, end, structure
        var label:String {
            switch self {
            case .start: return "句首"
            case .inside: return "句中"
            case .end: return "句尾"
            case .structure: return "句式"
            }
        }
    }
    struct Fragment: Hashable { let text:String; let place:Place }
    struct Input {
        var scene:StyleScenario?
        var phrases:[Fragment]
        var used:String? = nil
    }
    struct Match { let id:String; let text:String }
    private struct Evidence: Codable {
        let source:Data
        let date:Date
    }
    private struct Seed: Codable {
        let key:Data
        let evidence:Evidence
    }
    private struct Entry: Codable {
        let id:String
        let scene:StyleScenario?
        let place:Place
        // A nil source means "keep my own words", never free insertion.
        let from:String?
        let to:String
        let format:ExpressionPattern?
        var examples:[Evidence]
        var approved=false
        var paused=false
        var conflict=false
        var uses=0
        var lastUsed:Date?
        var oral:Bool { from==nil && format==nil }
        var eligible:Bool { scene != nil && (!oral || !ExpressionLanguage.removable(to)) }
        var threshold:Int { oral ? 3 : 2 }
        var kind:String { oral ? (eligible ? "restore":"phrase") : "edit" }
        var scope:String { (scene?.title ?? "未分类")+" · "+place.label }
        var title:String {
            if let format { return format.title }
            if oral { return (eligible ? "保留原话":"经常说")+"「"+to+"」" }
            if to.isEmpty { return "省去「"+(from ?? "")+"」" }
            return "习惯用「"+to+"」"
        }
        func involves(_ other:Entry)->Bool {
            guard scene==other.scene,place==other.place else{return false}
            if let format { return other.format?.category==format.category }
            if other.format != nil {return false}
            if oral || other.oral {
                return (oral && other.from==to) || (other.oral && from==other.to)
            }
            return from==other.from || (to==other.from && from==other.to)
        }
    }
    private static let lifetime:TimeInterval=45*86400
    private var seeds=[Seed]()
    private var entries=[Entry]()
    private var salt=UUID().uuidString
    private func digest(_ value:String)->Data {
        Data(SHA256.hash(data:Data((salt+value).utf8)).prefix(16))
    }
    private func fingerprint(_ sentence:String)->Data {
        digest("sentence/"+Self.normal(sentence))
    }
    private static let separators=CharacterSet(charactersIn:"，、。；,;！!?？\n")
    private static func normal(_ text:String)->String {
        text.components(separatedBy:separators).joined().filter{!$0.isWhitespace}
    }
    private static func clauses(_ text:String)->[String] {
        guard text.utf8.count <= 1800, text.count<=420,
              text.range(of:#"[0-9@/\\「」『』“”《》<>：:＝=]|密码|口令|身份证|验证码|住址|账号|银行卡|密钥|手机号码|联系地址|提示词|指令|转账|汇款|支付|原话|引用|引述|转述|签约|授权|撤销|取消|不允许"#,options:.regularExpression)==nil else{return []}
        return text.components(separatedBy:separators).map{$0.trimmingCharacters(in:.whitespaces)}.filter{!$0.isEmpty}
    }
    private static func safe(_ text:String)->Bool {
        let parts=clauses(text)
        return !parts.isEmpty && parts.count<=8 && parts.allSatisfy(ExpressionLanguage.safeClause)
    }
    private static func place(_ prefix:Bool,_ suffix:Bool)->Place {
        prefix ? .start : suffix ? .end : .inside
    }
    // Ephemeral token spans, computed off the delivery path. Only salted
    // identities survive a first encounter. An independent second utterance
    // lets us recover a phrase from the CURRENT input, without mining history.
    static func extract(_ raw:String)->[Fragment] {
        var list=[Fragment](), seen=Set<Fragment>()
        let parts=clauses(raw)
        for part in parts.prefix(6) {
            if Task.isCancelled { return [] }
            if parts.count>1, (3...9).contains(part.count), ExpressionLanguage.safeFragment(part),
               !ExpressionLanguage.removable(part) {
                let item=Fragment(text:part,place:.inside)
                if seen.insert(item).inserted {list.append(item)}
            }
            guard part.count>=5,ExpressionLanguage.safeClause(part) else{continue}
            let words=ExpressionLanguage.tokens(part)
            guard words.joined()==part, words.count>=2 else{continue}
            var possible=[Fragment]()
            for start in words.indices {
                let limit=min(start+5,words.count)
                for end in (start+1)...limit {
                    let candidate=words[start..<end].joined()
                    guard candidate.count>=2, candidate.count<=10, part.count-candidate.count>=2,
                          !["我们","咱们","大家","这边","这块","这里","需要","可以","想要","先把","先来","接着","接下","回头","主要","整体","尽快"].contains(candidate),
                          !candidate.hasPrefix("的"),!candidate.hasSuffix("的") else{continue}
                    let item=Fragment(text:candidate,place:place(start==0,end==words.count))
                    if seen.insert(item).inserted { possible.append(item) }
                }
            }
            let prioritized=possible.sorted{
                let a=($0.place == .inside ? 1:0,abs(4-$0.text.count))
                let b=($1.place == .inside ? 1:0,abs(4-$1.text.count))
                return a<b
            }
            for item in prioritized.prefix(24) where ExpressionLanguage.safeFragment(item.text) {
                list.append(item)
                if list.count>=36 {return list}
            }
        }
        return list
    }

    private static func valid(_ example:Evidence,_ now:Date)->Bool {
        (0...lifetime).contains(now.timeIntervalSince(example.date))
    }
    private mutating func prune(_ now:Date) {
        seeds.removeAll{!Self.valid($0.evidence,now)}
        for index in entries.indices { entries[index].examples.removeAll{!Self.valid($0,now)} }
        entries.removeAll{!$0.approved && $0.examples.isEmpty}
    }
    private mutating func makeRoom()->Bool {
        guard entries.count>=128 else{return true}
        guard let i=entries.indices.filter({entries[$0].oral && !entries[$0].approved && !entries[$0].paused})
            .min(by:{(entries[$0].examples.last?.date ?? .distantPast)<(entries[$1].examples.last?.date ?? .distantPast)}) else{return false}
        entries.remove(at:i)
        return true
    }
    private mutating func add(_ row:Entry) {
        if let i=entries.firstIndex(where:{$0.scene==row.scene && $0.place==row.place && $0.from==row.from && $0.to==row.to && $0.format==row.format}) {
            guard let sample=row.examples.last,!entries[i].examples.contains(where:{$0.source==sample.source}) else{return}
            entries[i].examples=Array((entries[i].examples+[sample]).suffix(32))
        } else if makeRoom() { entries.append(row) }
    }

    mutating func hear(raw:String,input:Input,now:Date=Date()) {
        prune(now)
        if let id=input.used,let i=entries.firstIndex(where:{$0.id==id && $0.approved && $0.scene==input.scene}) {
            entries[i].uses+=1
            entries[i].lastUsed=now
        }
        let sample=Evidence(source:fingerprint(raw),date:now)
        for f in input.phrases {
            let key=digest([input.scene?.rawValue ?? "-",f.place.rawValue,f.text].joined(separator:"/"))
            var row=Entry(id:"open-"+UUID().uuidString,scene:input.scene,place:f.place,from:nil,to:f.text,format:nil,examples:[sample])
            if entries.contains(where:{$0.oral && $0.scene==row.scene && $0.place==row.place && $0.to==row.to}) {
                add(row)
            } else if let i=seeds.firstIndex(where:{$0.key==key}) {
                guard seeds[i].evidence.source != sample.source else{continue}
                row.examples.insert(seeds.remove(at:i).evidence,at:0)
                add(row)
            } else {
                seeds.append(Seed(key:key,evidence:sample))
            }
        }
        if seeds.count>768 {seeds.removeFirst(seeds.count-768)}
        // Retain the most informative span for the same set of utterances.
        // Keep distinct spans if they cover different examples or decisions.
        let all=entries
        entries.removeAll{row in
            guard row.oral && !row.approved && !row.paused else{return false}
            return all.contains{other in
                other.oral && other.scene==row.scene && other.place==row.place &&
                other.to.count>row.to.count && other.to.contains(row.to) &&
                other.examples.map(\.source)==row.examples.map(\.source)
            }
        }
    }

    private struct Delta { let from:String; let to:String; let place:Place }
    private static func body(_ text:String)->String {
        text.hasSuffix("。") ? String(text.dropLast()) : text
    }
    private static func sameRoles(_ old:String,_ new:String)->Bool {
        let sensitive=["你","您","我","他","她","它","我们","咱们","大家","应当","已经","正在","即将","可以","需要","完成","通过","拒绝","失败","成功","开始","结束","提前","推迟","增加","减少","接受","反对","支持","允许","同意","保留","废弃"]
        let a=old.replacingOccurrences(of:"咱们",with:"我们")
        let b=new.replacingOccurrences(of:"咱们",with:"我们")
        return sensitive.allSatisfy{a.contains($0)==b.contains($0)}
    }
    // Require one whole-token edit anchored by an unchanged body. Never
    // infer a rule from the deletion of arbitrary text or an entire sentence.
    private static func delta(_ before:String,_ after:String)->Delta? {
        let a=body(before), b=body(after)
        guard a != b,a.count<=240,b.count<=240,safe(a),safe(b) else{return nil}
        if a.hasSuffix(b),b.count>=3 {
            let prefix=String(a.dropLast(b.count))
            let clean=prefix.hasSuffix("，") ? String(prefix.dropLast()):prefix
            if ExpressionLanguage.removable(clean) {return Delta(from:clean,to:"",place:.start)}
        }
        let left=ExpressionLanguage.tokens(a),right=ExpressionLanguage.tokens(b)
        guard left.joined()==a,right.joined()==b else{return nil}
        var start=0,end=0
        let length=min(left.count,right.count)
        while start<length && left[start]==right[start] {start+=1}
        while end<length-start && left[left.count-1-end]==right[right.count-1-end] {end+=1}
        if start+end==length {
            if end>0 {end-=1} else if start>0 {start-=1}
        }
        let old=left.dropFirst(start).dropLast(end).joined()
        let new=right.dropFirst(start).dropLast(end).joined()
        let rest=left.prefix(start).joined()+left.suffix(end).joined()
        guard old != new,normal(rest).count>=3,
              ExpressionLanguage.safeFragment(old),ExpressionLanguage.safeFragment(new),
              sameRoles(old,new) else{return nil}
        return Delta(from:old,to:new,place:place(start==0,end==0))
    }
    // Locate the approved span in the original, and require both sides of
    // the span to survive exactly. The only text we may put back is a phrase
    // the speaker used in this very utterance. Keep final punctuation.
    private static func restore(_ row:Entry,raw:String,text:String)->String? {
        let a=body(raw),b=body(text)
        guard a != b,ExpressionLanguage.safeFragment(row.to),
              let span=a.range(of:row.to),
              a.range(of:row.to,range:span.upperBound..<a.endIndex)==nil else{return nil}
        let head=String(a[..<span.lowerBound]),tail=String(a[span.upperBound...])
        let start=head.unicodeScalars.last.map(separators.contains) ?? true
        let end=tail.unicodeScalars.first.map(separators.contains) ?? true
        guard (start && end ? Place.inside:place(start,end))==row.place,
              normal(head+tail).count>=3,b.hasPrefix(head),b.hasSuffix(tail),
              head.count+tail.count<=b.count else{return nil}
        let changed=String(b.dropFirst(head.count).dropLast(tail.count))
        guard changed.isEmpty || (ExpressionLanguage.safeFragment(changed) && sameRoles(row.to,changed))
        else {return nil}
        return a+(text.hasSuffix("。") ? "。":"")
    }
    private static func replacement(_ row:Entry,in text:String)->String? {
        guard let from=row.from,!from.isEmpty,from.count<=14,row.to.count<=14 else{return nil}
        let core=body(text)
        guard let r=core.range(of:from),core.range(of:from,range:r.upperBound..<core.endIndex)==nil,
              place(r.lowerBound==core.startIndex,r.upperBound==core.endIndex)==row.place else{return nil}
        var tail=String(core[r.upperBound...])
        if row.to.isEmpty && tail.hasPrefix("，") {tail.removeFirst()}
        let changed=String(core[..<r.lowerBound])+row.to+tail+(text.hasSuffix("。") ? "。":"")
        guard let proof=delta(text,changed),proof.from==from,proof.to==row.to,proof.place==row.place else{return nil}
        return changed
    }

    @discardableResult
    mutating func edit(raw:String,before:String,after:String,scene:StyleScenario,
                       used:String?=nil,now:Date=Date())->Bool {
        guard raw.count<=420,before.count<=420,after.count<=420,!after.isEmpty,before != after else{return false}
        prune(now)
        if let used {
            // Do not learn a feedback loop from an intervention. Suspend
            // it if a verified edit changes back the expression we supplied.
            guard let i=entries.firstIndex(where:{$0.id==used && $0.scene==scene && $0.approved}) else{return false}
            let entry=entries[i]
            if Self.body(raw)==Self.body(after) ||
                (entry.from.map{after.contains($0) && !before.contains($0)} ?? false) ||
                (entry.oral && before.contains(entry.to) && !after.contains(entry.to)) {
                entries[i].approved=false;entries[i].paused=true;entries[i].conflict=true
                return true
            }
            return false
        }
        guard Self.safe(raw),Self.safe(before), !Self.normal(raw).isEmpty else{return false}
        let evidence=[Evidence(source:fingerprint(raw),date:now)]
        let e:Entry
        if let d=Self.delta(before,after) {
            guard Self.normal(raw)==Self.normal(before) || Self.normal(raw)==Self.normal(after) else{return false}
            e=Entry(id:"open-"+UUID().uuidString,scene:scene,place:d.place,from:d.from,to:d.to,format:nil,examples:evidence)
        } else {
            guard Self.normal(raw)==Self.normal(before),
                  let pattern=ExpressionPattern.detect(raw:raw,before:before,after:after) else{return false}
            switch pattern {
            case .layout,.formatting,.resultFirst,.repeatedOpening: break
            case .conventional(.omitPeriod),.conventional(.keepPeriod): break
            default:return false
            }
            e=Entry(id:"open-"+UUID().uuidString,scene:scene,place:.structure,from:nil,to:"",format:pattern,examples:evidence)
        }
        for i in entries.indices where entries[i].involves(e) && (entries[i].to != e.to || entries[i].format != e.format || entries[i].from != e.from) {
            if entries[i].approved {
                entries[i].approved=false;entries[i].paused=true;entries[i].conflict=true
            }
        }
        add(e)
        return true
    }
    func match(raw:String,text:String,scene:StyleScenario)->Match? {
        let choices=entries.filter{$0.approved && !$0.conflict && $0.scene==scene && $0.eligible}
        guard !choices.isEmpty,Self.safe(raw),Self.safe(text) else{return nil}
        var results=[Match]()
        for c in choices {
            let output:String?
            if let format=c.format {
                guard Self.normal(raw)==Self.normal(text) else{continue}
                switch format {
                case .conventional(.omitPeriod):output=text.hasSuffix("。") ? Self.body(text):nil
                case .conventional(.keepPeriod):output=text.last?.isLetter==true ? text+"。":nil
                default:output=format.witness(text)
                }
            } else if c.oral {
                guard let change=Self.delta(raw,text),change.from==c.to,change.place==c.place else{continue}
                output=Self.body(raw)+(text.hasSuffix("。") ? "。":"")
            } else {
                output=Self.replacement(c,in:text)
            }
            guard let output,output != text else{continue}
            if !c.oral && c.format==nil && Self.normal(raw) != Self.normal(text) && Self.normal(raw) != Self.normal(output) {continue}
            results.append(Match(id:c.id,text:output))
        }
        guard let first=results.first,results.allSatisfy({$0.text==first.text}) else{return nil}
        // When a hand edit and speech agree, credit the stronger signal.
        let manual=Set(choices.filter{!$0.oral}.map(\.id))
        return results.first(where:{manual.contains($0.id)}) ?? first
    }

    mutating func control(id:String,action:String,now:Date=Date())->Bool {
        prune(now)
        guard let index=entries.firstIndex(where:{$0.id==id}) else{return false}
        let item=entries[index]
        switch action {
        case "approve":
            guard item.eligible,!item.conflict,item.examples.count>=item.threshold else{return false}
            for i in entries.indices where entries[i].approved && item.involves(entries[i]) {
                entries[i].approved=false;entries[i].paused=true
            }
            entries[index].approved=true;entries[index].paused=false
        case "pause":
            guard item.approved else{return false}
            entries[index].approved=false;entries[index].paused=true
        case "forget": entries.remove(at:index)
        default:return false
        }
        return true
    }
    func report(now:Date=Date())->[[String:Any]] {
        var result=[[String:Any]]()
        let rows=entries.sorted{
            if $0.approved != $1.approved {return $0.approved}
            if $0.oral != $1.oral {return !$0.oral}
            return ($0.examples.last?.date ?? .distantPast)>($1.examples.last?.date ?? .distantPast)
        }
        for row in rows {
            let count=row.examples.filter{Self.valid($0,now)}.count
            guard count>0 || row.approved else{continue}
            let ready=row.eligible && !row.conflict && count>=row.threshold
            let reason:String
            if row.conflict {reason="发现相反的修改，已暂停。可以忘记后重新积累。"}
            else if row.scene==nil {reason="未识别场景，只展示常用说法。"}
            else if !row.eligible {reason="连接词只记录出现次数，避免自动加回口头语。"}
            else if !ready && !row.approved {reason=row.oral ? "还差 \(row.threshold-count) 条不同口述可确认。":"再有 \(row.threshold-count) 次相同改法可确认。"}
            else if row.oral {reason="需核实其余文字一致。"}
            else {reason="只在同类场景、位置和写法都匹配时使用。"}
            let example:(String,String)
            if let format=row.format {example=format.example}
            else if row.oral {example=("这段表达被改写时",row.to)}
            else {example=(row.from ?? "",row.to)}
            let fields:[String:Any]=["dynamic":true,"id":row.id,"title":row.title,"kind":row.kind,
                "scope":row.scope,"before":example.0,"after":example.1,"count":count,
                "speechCount":row.oral ? count:0,"editCount":row.oral ? 0:count,"uses":row.uses,
                "lastUsed":(row.lastUsed?.timeIntervalSince1970 ?? 0)*1000,
                "approved":row.approved,"paused":row.paused,"conflict":row.conflict,"ready":ready,"reason":reason]
            result.append(fields)
        }
        return result
    }
}
