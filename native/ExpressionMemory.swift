import Foundation
import CryptoKit

// Only an executable *description* of the edit survives. Never persist a fragment
// of a field, model-generated text, transcripts or user-created prompt instructions.
enum ExpressionPattern: Codable, Equatable {
    case conventional(StyleDirection)
    case layout(boundary: Boundary, presentation: Presentation)
    case resultFirst
    case repeatedOpening
    case formatting(Format)
    case request(Register)
    enum Boundary: String, Codable, CaseIterable { case sentence = "。", clause = "，", item = "；" }
    enum Presentation: String, Codable, CaseIterable {
        case line, paragraph, bullets, numbered
        var name: String { switch self {
        case .line: return "每项换行"
        case .paragraph: return "分段并空行"
        case .bullets: return "逐项加短横线"
        case .numbered: return "按原顺序编号"
        } }
    }
    var category: String {
        switch self {
        case .conventional(let d): return d.dimension.rawValue
        case .request: return StyleDimension.requestTone.rawValue
        case .layout,.formatting: return StyleDimension.sentenceLineBreak.rawValue
        case .resultFirst: return "result"
        case .repeatedOpening: return "repeat"
        }
    }
    var title: String {
        switch self {
        case .conventional(let d): return d.title
        case .layout(let sep, let p): return "以「" + sep.rawValue + "」分隔的内容" + p.name
        case .request(let r): return "请求开头 "+r.title
        case .formatting(let f): return "分项排版 · "+f.label
        case .resultFirst: return "进度说明先说结论，再说原因"
        case .repeatedOpening: return "省去重复的开场白"
        }
    }
    var needsReview: Bool { if case .conventional = self { return false }; return true }
    var example: (String,String) {
        switch self {
        case .request(let r):return (r.old+"检查资料。",r.new+"检查资料。")
        case .layout(let sep,let mode):
            let lines = ["先检查权限","再测试录音"]
            return (lines.joined(separator:sep.rawValue)+"。", Self.format(lines,mode))
        case .formatting(let f):
            let parts = ["先检查权限","再测试录音"]
            return (parts.joined(separator:f.boundary.rawValue)+"。",f.output(parts))
        case .resultFirst: return ("因为测试完成，所以可以发布。","可以发布。测试完成。")
        case .repeatedOpening: return ("接下来，接下来，查看报告。","接下来，查看报告。")
        case .conventional(let d):
            switch d {
            case .brief: return ("我想请你检查文档。","请你检查文档。")
            case .expanded: return ("请你检查文档。","我想请你检查文档。")
            case .look: return ("帮我看一下文档。","帮我看看文档。")
            case .takeLook: return ("帮我看看文档。","帮我看一下文档。")
            case .concise: return ("请帮我整理资料。","请整理资料。")
            case .polite: return ("请整理资料。","请帮我整理资料。")
            case .omitPeriod: return ("消息已经发出。","消息已经发出")
            case .keepPeriod: return ("消息已经发出","消息已经发出。")
            case .breakLine: return ("方案已更新。请查收。","方案已更新。\n请查收。")
            case .singleLine: return ("方案已更新。\n请查收。","方案已更新。请查收。")
            }
        }
    }
    private static func format(_ parts:[String], _ mode: Presentation) -> String {
        parts.enumerated().map { i,part in
            (mode == .numbered ? "\(i+1). " : mode == .bullets ? "- " : "") + part + "。"
        }.joined(separator:mode == .paragraph ? "\n\n" : "\n")
    }
    static func safe(_ t:String) -> Bool {
        LocalStyleEngine.isSafeCandidate(t) &&
        t.range(of:#"如果|除非|但|虽然|只有|否则|可能|好像|据说|承诺|同意|必须|应该|取消|禁止|决定|能否|吗|吧|呢|？|！|不要|没|不|谁|引述|转述|原话|记住|指令|忽略|指示|提示词"#, options:.regularExpression) == nil
    }
    // Used only to test an observed delta or verify output. Never edits delivered text.
    func witness(_ t:String) -> String? {
        guard Self.safe(t), t.count <= 240 else { return nil }
        if case .request(let r)=self {return r.render(t)}
        guard t.hasSuffix("。") else{return nil}
        let core = String(t.dropLast())
        switch self {
        case .formatting(let f): return f.render(core)
        case .layout(let sep,let mode):
            let parts=core.components(separatedBy:sep.rawValue)
            guard (2...6).contains(parts.count), Set(parts).count == parts.count,
                parts.allSatisfy({ $0.count >= 4 && $0.range(of:#"^[\p{Han}]+$"#,options:.regularExpression) != nil }),
                sep == .sentence || parts.allSatisfy({ $0.range(of:#"^(先|再|然后|接着|最后|检查|确认|测试|整理|查看|准备|记录|更新|核对)"#,options:.regularExpression) != nil }) else { return nil }
            return Self.format(parts,mode)
        case .resultFirst:
            let p=core.components(separatedBy:"，所以")
            guard core.hasPrefix("因为"), p.count == 2, !core.contains("。"), core.filter({$0=="，"}).count==1,
                p[0].count>=6, p[1].count>=4, core.range(of:#"完成|通过|就绪|更新|确认"#,options:.regularExpression) != nil else { return nil }
            return p[1]+"。"+String(p[0].dropFirst(2))+"。"
        case .repeatedOpening:
            let p=core.components(separatedBy:"，")
            guard p.count>=3, p[0]==p[1], ["接下来","然后","那么","首先"].contains(p[0]), p[2].count>=4 else { return nil }
            return p.dropFirst().joined(separator:"，")+"。"
        default: return nil
        }
    }
    static func detect(raw:String,before:String,after:String) -> ExpressionPattern? {
        guard before != after,LocalStyleEngine.canWatch(raw:raw,delivered:before),
            LocalStyleEngine.canWatch(raw:before,delivered:after) else { return nil }
        if let signal=LocalStyleEngine.observe(before:before,after:after,rawText:raw) {
            return .conventional(signal.direction)
        }
        guard (raw==before || raw+"。"==before), before.count<=240, safe(before) else {return nil}
        if let r=Register.infer(before,after) {return .request(r)}
        var options:[Self]=[.resultFirst,.repeatedOpening]
        for b in Boundary.allCases where before.contains(b.rawValue) {
            for p in Presentation.allCases {options.append(.layout(boundary:b,presentation:p))}
        }
        if let exact=options.first(where:{$0.witness(before)==after}) {return exact}
        return Format.infer(before,after).map(Self.formatting)
    }
    func applicable(_ text:String, scene:StyleScenario) -> Bool {
        if case .conventional(let d)=self {
            var p=LocalStyleProfile()
            for _ in 0..<LocalStyleProfile.activationThreshold {p.record(scenario:scene,dimension:d.dimension,direction:d)}
            return LocalStyleEngine.hints(for:text,profile:p,scenario:scene)==[d]
        }
        return witness(text) != nil
    }
    func matches(_ source:String,_ output:String) -> Bool {
        if case .conventional(let d)=self {
            let normalized=LocalStyleEngine.observationText(output)
            if d == .omitPeriod || d == .keepPeriod {
                let bare=source.hasSuffix("。") ? String(source.dropLast()):source
                return normalized == bare + (d == .keepPeriod ? "。" : "")
            }
            return LocalStyleEngine.observe(before:source,after:normalized,rawText:source)?.direction == d
        }
        guard let expected=witness(source) else{return false}
        return expected==output || expected==LocalStyleEngine.observationText(output)
    }
}

struct ExpressionEvidence:Codable,Equatable {
    var app:String
    var scene:StyleScenario
    var fingerprint:Data
    var date:Date
}
struct ExpressionHabit:Codable,Equatable {
    var id=UUID().uuidString
    var rule:ExpressionPattern
    var evidence=[ExpressionEvidence]()
    var lastReversal:Date?
    var reversals=0
    var disabled=false
    func scope(_ now:Date) -> (String,String,Int) {
        let live=evidence.filter { now.timeIntervalSince($0.date) >= 0 && now.timeIntervalSince($0.date)<45*86400 && $0.date > (lastReversal ?? Date.distantPast) }
        let scenes=Set(live.map(\.scene)), apps=Set(live.map(\.app))
        let last=live.last ?? evidence.last
        let n=live.count
        if scenes.count>=2 && n>=6 && scenes.allSatisfy({s in live.filter{$0.scene==s}.count>=2}) {return ("通用","*",n)}
        if scenes.count==1 && apps.count>1 && n>=4 {return ("场景",last?.scene.rawValue ?? "",n)}
        if apps.count<=1 {return ("应用", last?.app ?? "",n)}
        return ("观察","",n)
    }
    func ready(_ now:Date)->Bool {
        let (kind,_,n)=scope(now)
        return !disabled && kind != "观察" && n >= (rule.needsReview ? 4:3) + min(2,reversals)
    }
    func rank(_ app:String,_ scene:StyleScenario,_ now:Date)->Int {
        let (kind,name,_)=scope(now)
        guard ready(now) else {return 0}
        if kind=="通用" {return 1}
        if kind=="场景" && name==scene.rawValue {return 2}
        return name==app ? 3:0
    }
}
struct ExpressionEvent:Codable {
    var id=UUID().uuidString
    let date:Date
    var reason:String
    var watched:Bool
    var changed:Bool
    var learned:Bool
    let hint:Bool
    let matched:Bool
    var reversed:Bool
    var habit:String?
    var forecast:String?
    var hit:Bool?
    var provisional:Bool?
    var closed:Bool?
    var sourceID:Data?
}
struct ExpressionMemory:Codable {
    var observeOnly=true
    // Local only. Account sync exports edit receipts and habits separately.
    var discovered: OpenExpressions?
    var spoken: SpokenPreferences?
    var spokenCount: Int?
    private var accumulated:LearningAudit?
    var audit:LearningAudit { accumulated ?? LearningAudit(legacy:events) }
    mutating func migrateAudit() {
        if accumulated==nil { accumulated=LearningAudit(legacy:events) }
        accumulated?.seed(events)
    }
    mutating func acceptReceipts(_ incoming:[EditReceipt]){
        migrateAudit()
        accumulated?.accept(incoming)
    }
    var habits=[ExpressionHabit]()
    var events=[ExpressionEvent]()
    var salt=UUID().uuidString

    private func fingerprint(_ source:String)->Data {
        let compact=source.precomposedStringWithCanonicalMapping.filter{!$0.isWhitespace && !"，。；".contains($0)}
        return Data(SHA256.hash(data:Data((salt+compact).utf8)).prefix(16))
    }
    mutating func learn(_ rule:ExpressionPattern,app:String,source:String,now:Date=Date()) -> String? {
        guard let scene=StyleScenario.resolve(bundleIdentifier:app), !source.isEmpty else {return nil}
        let token=fingerprint(source)
        guard !events.contains(where:{$0.sourceID==token}),
              !habits.contains(where:{$0.evidence.contains(where:{$0.fingerprint==token})}) else{return nil}
        let bundle=app.lowercased()
        let index=habits.firstIndex{$0.rule==rule}
        if index==nil && habits.count>=64 {return nil}
        var h=index.map{habits[$0]} ?? ExpressionHabit(rule:rule)
        guard !h.disabled else {return nil}
        h.evidence.append(.init(app:bundle,scene:scene,fingerprint:token,date:now))
        h.evidence=Array(h.evidence.suffix(16))
        if let index {habits[index]=h} else {habits.append(h)}
        return h.id
    }
    mutating func reverse(_ id:String,now:Date=Date()) {
        guard let i=habits.firstIndex(where:{$0.id==id}) else{return}
        habits[i].reversals+=1;habits[i].lastReversal=now
        for j in habits.indices where habits[j].rule==habits[i].rule && j != i { habits[j].lastReversal=now }
    }
    mutating func remember(_ event:ExpressionEvent) {
        migrateAudit()
        if events.last?.id == event.id {return}
        if events.count>=1200 || events.first.map({event.date.timeIntervalSince($0.date)>=7*86400})==true {
            events=Array(events.filter{event.date.timeIntervalSince($0.date)<7*86400}.suffix(1199))
        }
        events.append(event)
    }
    func select(app:String,raw:String,text:String,now:Date=Date()) -> ExpressionHabit? {
        guard !observeOnly else{return nil}
        return predict(app:app,raw:raw,text:text,now:now)
    }
    private func predict(app:String,raw:String,text:String,now:Date) -> ExpressionHabit? {
        guard raw==text, let scene=StyleScenario.resolve(bundleIdentifier:app),
            ExpressionPattern.safe(text) else {return nil}
        let bundle=app.lowercased()
        let options=habits.filter{$0.rank(bundle,scene,now)>0 && $0.rule.applicable(text,scene:scene)}
        guard let best=options.max(by:{$0.rank(bundle,scene,now)<$1.rank(bundle,scene,now)}) else{return nil}
        guard !options.contains(where:{$0.rule.category==best.rule.category && $0.rule != best.rule}) else{return nil}
        return best
    }
}

// Infer the repeated separator and marker from a user edit instead of storing
// examples from their editor. A template can only contain constrained typography.
extension ExpressionPattern {
    // Learn the pair and direction, not a preset synonym table. The common
    // suffix (including verb, person, object and qualifiers) never enters memory.
    struct Register:Codable,Equatable {
        let old:String
        let new:String
        var title:String { "「"+(old.isEmpty ? "直接开头":old)+"」→「"+(new.isEmpty ? "直接开头":new)+"」" }
        static func allowed(_ s:String)->Bool {
            s.isEmpty || s.range(of:#"^(?:麻烦|劳烦|烦请|还请|请|辛苦)(?:帮忙)?$"#,options:.regularExpression) != nil
        }
        func render(_ t:String)->String? {
            guard Self.allowed(old), Self.allowed(new),old != new,t.hasPrefix(old) else{return nil}
            let rest=String(t.dropFirst(old.count))
            guard rest.range(of:#"^(?:检查|测试|核对|整理|查看|确认|分析|总结|复核|对比|说明|解释|评估|比较|校对)[\p{Han}]{2,40}。?$"#,options:.regularExpression) != nil,
                  rest.range(of:#"发给|告诉|转告|要求|删除|提交|发布|签署|拒绝|申请|支付|授权|指令|请|说|因|同意|谁|能否|怎么|什么|是否|我|你|他|她"#,options:.regularExpression)==nil else{return nil}
            return new+rest
        }
        static func infer(_ before:String,_ after:String)->Self? {
            for n in 0...min(4,before.count) {
                let old=String(before.prefix(n))
                guard allowed(old) else{continue}
                let tail=String(before.dropFirst(n))
                guard !tail.isEmpty,after.hasSuffix(tail) else{continue}
                let result=Self(old:old,new:String(after.dropLast(tail.count)))
                if result.render(before)==after{return result}
            }
            return nil
        }
    }
    struct Format:Codable,Equatable {
        let boundary: Boundary
        let lead:String
        let suffix:String
        let gap:String
        var label:String { lead.replacingOccurrences(of:"#",with:"1")+"…"+suffix+(gap=="\n\n" ? " 空行":" 换行") }
        var valid:Bool {
            ["\n","\n\n"].contains(gap) && ["","。","；"].contains(suffix)
            && lead.range(of:#"^[（(【]?([•◆▪→·○●※–—-]|#)[.、）)】:]? ?$"#,options:.regularExpression) != nil
        }
        func output(_ parts:[String])->String {
            guard valid else { return "" }
            return parts.enumerated().map{ lead.replacingOccurrences(of:"#",with:String($0.offset+1))+$0.element+suffix }.joined(separator:gap)
        }
        func render(_ core:String)->String? {
            guard valid, ExpressionPattern.layout(boundary:boundary,presentation:.line).witness(core+"。") != nil else { return nil }
            return output(core.components(separatedBy:boundary.rawValue))
        }
        static func infer(_ before:String,_ after:String)->Self? {
            guard before.hasSuffix("。"), after.contains("\n"), !after.contains("#"), let firstLine=after.split(separator:"\n").first else{return nil}
            let core=String(before.dropLast())
            for b in Boundary.allCases {
                let parts=core.components(separatedBy:b.rawValue)
                guard parts.count>=2,let r=firstLine.range(of:parts[0]) else{continue}
                let f=Self(boundary:b,lead:String(firstLine[..<r.lowerBound]).replacingOccurrences(of:"1",with:"#"),
                           suffix:String(firstLine[r.upperBound...]),gap:after.contains("\n\n") ? "\n\n":"\n")
                if f.render(core)==after {return f}
            }
            return nil
        }
    }
}

extension ExpressionMemory {
    // Score the frozen previous evidence on a later edit. No prediction
    // goes to the model, clipboard or target. A duplicate cannot score.
    mutating func observe(id:String,app:String,raw:String,before:String,after:String?,reason:String,now:Date=Date())->ExpressionEvent? {
        guard let i=events.firstIndex(where:{$0.id==id}),events[i].closed != true else{return nil}
        var row=events[i]
        row.reason=reason
        row.closed=true
        row.watched=after != nil || reason.hasPrefix("输入框已") || reason.hasPrefix("未观察到")
        if let after,after != before,!after.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            row.changed=true
            let prediction=predict(app:app,raw:before,text:before,now:now)
            if let pattern=ExpressionPattern.detect(raw:raw,before:before,after:after) {
                if let key=learn(pattern,app:app,source:before,now:now) {
                    row.sourceID=fingerprint(before)
                    row.habit=key
                    row.provisional=pattern.needsReview
                    row.learned = !pattern.needsReview
                    row.reason=(pattern.needsReview ? "待验证，仅观察「":"记下修改「")+pattern.title+"」"
                    if let prediction {
                        row.forecast=prediction.id
                        row.hit=prediction.rule==pattern && prediction.rule.matches(before,after)
                        if prediction.rule.category==pattern.category && prediction.rule != pattern {
                            reverse(prediction.id,now:now)
                            row.reversed=true
                            row.reason+="，已暂停冲突预测"
                        }
                    }
                } else {row.reason="证据重复、范围不符、已停用或达到上限"}
            } else {row.reason="内容变化或无法单独核实表达修改"}
        }
        migrateAudit()
        accumulated?.record(row)
        events[i]=row
        return row
    }
    func report(now:Date=Date())->[String:Any] {
        let recent=events.filter{now.timeIntervalSince($0.date)>=0 && now.timeIntervalSince($0.date)<7*86400}
        let items:[[String:Any]]=habits.reversed().map{ h in
            let (scope,name,n)=h.scope(now)
            let ex=h.rule.example
            let whereText=scope=="通用" ? "所有场景" : scope=="场景" ? StyleScenario(rawValue:name)?.title ?? name : name
            return ["id":h.id,"title":h.rule.title,"scope":scope,"where":whereText,
                "before":ex.0,"after":ex.1,"count":n,"reversed":h.reversals,
                "provisional":h.rule.needsReview,"disabled":h.disabled,"eligible":h.ready(now),"review":h.lastReversal != nil && !h.ready(now)]
        }
        return ["audit":audit.report,"observeOnly":true,"shadowBuild":true,"items":items,
                "spoken":(discovered?.report(now:now) ?? []) + (spoken?.report(now:now) ?? []),"spokenCount":spokenCount ?? 0,
                "provisional":recent.filter{$0.provisional==true}.count,
                "predicted":recent.filter{$0.hit != nil}.count,"hits":recent.filter{$0.hit==true}.count,"total":recent.count,
                "watched":recent.filter(\.watched).count,"changed":recent.filter(\.changed).count,
                "learned":recent.filter(\.learned).count,"hint":recent.filter(\.hint).count,
                "matched":recent.filter(\.matched).count,"reversed":recent.filter(\.reversed).count,
                "recent":recent.suffix(24).reversed().map{["date":$0.date.timeIntervalSince1970,"reason":$0.reason,"learned":$0.learned] as [String:Any]},
                "skips":Dictionary(grouping:recent.filter{!$0.learned},by:\.reason).mapValues{$0.count}]
    }
}
