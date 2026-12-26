import Foundation
import CryptoKit

struct SyncScope:Codable,Equatable {
    var words=false, style=false
    var any:Bool { words || style }
}
struct SyncProfile:Codable,Equatable {
    var words=[Term]()
    var habits=[ExpressionHabit]()
    var edits=[EditReceipt]()
}
struct SyncOwner:Codable {
    var user:UUID
    var project:String
    var scope=SyncScope()
    var base=SyncProfile()
    var last:Date?
    var revision=0
    var acknowledgedEdits:Int?
    var termIDs=[String:String]()
    var paused=true
    var signedOut=false
}
struct LocalProfile:Codable {
    var words:[Term]
    var memory:ExpressionMemory
    var style:LocalStyleProfile?
    init(_ state:DiskState,seed:ExpressionMemory=ExpressionMemory()) {
        words=state.terms
        memory=state.m5ShadowV1 ?? seed
        memory.migrateAudit()
        style=state.styleProfile
    }
    func apply(to state:inout DiskState) {
        state.terms=words;state.m5ShadowV1=memory;state.styleProfile=style
    }
}
struct WordConflict {
    let local:Term, remote:Term
    var key:String {remote.id}
}
struct ProfileMerge {
    static let invalid=ZiError("同步内容无法安全合并，已保留本机数据。")
    var profile:LocalProfile
    var owner:SyncOwner
    var output:SyncProfile
    var conflicts=[WordConflict]()
    private static func norm(_ x:String)->String {
        x.folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX"))
    }
    private static func keys(_ word:Term)->Set<String>{
        Set(([word.text]+(word.aliases ?? [])).map(norm))
    }
    private static func check(_ word:Term)throws{
        let entries=word.aliases ?? []
        guard UUID(uuidString:word.id) != nil,(1...200).contains(word.text.count),
              word.text.trimmingCharacters(in:.whitespacesAndNewlines)==word.text,
              word.source==nil || ["manual","auto"].contains(word.source!),
              entries.count<=8, ([word.text]+entries).allSatisfy({$0.rangeOfCharacter(from:.controlCharacters)==nil}),
              entries.allSatisfy({$0 != word.text && DictionaryPolicy.explicitPair($0,word.text,manual:word.source=="manual")})
        else{throw invalid}
    }
    static func same(_ a:Term,_ b:Term)->Bool {
        a.text==b.text && a.deleted==b.deleted && (a.aliases ?? [])==(b.aliases ?? [])
    }
    private mutating func mergeWords(_ incoming:[Term],_ choices:[String:Bool])throws{
        guard profile.words.count<=5000,incoming.count<=5000,Set(incoming.map(\.id)).count==incoming.count else{throw Self.invalid}
        guard Set(owner.base.words.map(\.id)).count==owner.base.words.count else{throw Self.invalid}
        let base=Dictionary(uniqueKeysWithValues:owner.base.words.map{($0.id,$0)})
        var matched=Set<String>()
        var result=[Term]()
        var byID=[String:Int](), byKey=[String:Set<Int>]()
        for (idx,local) in profile.words.enumerated() {
            let id=owner.termIDs[local.id] ?? local.id
            guard byID.updateValue(idx,forKey:id)==nil else{throw Self.invalid}
            for key in Self.keys(local){byKey[key,default:[]].insert(idx)}
        }

        for remote in incoming {
            try Self.check(remote)
            let old=base[remote.id]
            let keys=Self.keys(remote)
            var idx=byID[remote.id]
            if idx==nil && !remote.deleted {
                var hits=Set<Int>()
                for key in keys {hits.formUnion(byKey[key] ?? [])}
                let live=hits.filter{!profile.words[$0].deleted}
                if !live.isEmpty {hits=Set(live)}
                guard hits.count<2 else{throw ZiError("多个本机词条共用一种写法，请先在词典里区分。")}
                idx=hits.first
            }
            guard let idx else {
                if !remote.deleted || old != nil {profile.words.append(remote)}
                result.append(remote);matched.insert(remote.id);continue
            }
            let local=profile.words[idx]
            guard matched.insert(local.id).inserted else{throw Self.invalid}
            owner.termIDs[local.id]=remote.id
            var useRemote=false
            if !Self.same(local,remote) {
                if let old,Self.same(old,local) {useRemote=true}
                else if let old,Self.same(old,remote) {useRemote=false}
                else if let choice=choices[remote.id]{useRemote=choice}
                else {conflicts.append(WordConflict(local:local,remote:remote))}
            }
            var chosen=useRemote ? remote:local
            chosen.id=local.id
            profile.words[idx]=chosen
            chosen.id=remote.id
            result.append(chosen)
        }
        for var local in profile.words where !matched.contains(local.id) {
            local.id=owner.termIDs[local.id] ?? local.id
            guard base[local.id]==nil else {throw Self.invalid}
            if !local.deleted {result.append(local)}
        }
        var unique=Set<String>()
        guard result.count<=5000,Set(result.map(\.id)).count==result.count else{throw Self.invalid}
        for word in result {
            try Self.check(word)
            if !word.deleted && !unique.insert(Self.norm(word.text)).inserted {throw Self.invalid}
        }
        output.words=result;owner.base.words=result
    }

    // Do not send bundle names or the text-derived local fingerprint.
    // Evidence identity uses rule ID + observation time, independent of text.
    static func code(_ name:String)->String {
        Data(SHA256.hash(data:Data(name.utf8)).prefix(12)).base64EncodedString()
    }
    private static let known=Dictionary(uniqueKeysWithValues:StyleScenario.portableApplications.map{(code($0),$0)})
    static func portable(_ h:ExpressionHabit)->ExpressionHabit {
        var copy=h
        copy.evidence=h.evidence.map{e in
            var out=e
            out.app=e.app.hasPrefix("@") ? String(e.app.dropFirst()):code(e.app)
            if e.fingerprint.count != 32 {
                out.fingerprint=Data(SHA256.hash(data:Data((h.id+"|"+String(e.date.timeIntervalSinceReferenceDate)).utf8)))
            }
            return out
        }
        return copy
    }
    static func validate(_ h:ExpressionHabit)throws {
        guard UUID(uuidString:h.id) != nil,h.evidence.count<=16,(0...1_000_000).contains(h.reversals),
              h.evidence.allSatisfy({e in e.fingerprint.count==32 && Data(base64Encoded:e.app)?.count==12 &&
                  e.date.timeIntervalSinceNow<86400 && e.date.timeIntervalSince1970>0 &&
                  (known[e.app].map{StyleScenario.resolve(bundleIdentifier:$0)==e.scene} ?? true)}) else{throw invalid}
        switch h.rule {
        case .request(let r): guard ExpressionPattern.Register.allowed(r.old),ExpressionPattern.Register.allowed(r.new),r.old != r.new else{throw invalid}
        case .formatting(let f):guard f.valid else{throw invalid}
        default:break
        }
    }
    private mutating func mergeStyle(_ remote:SyncProfile)throws {
        guard remote.habits.count<=64,remote.edits.count<=20000,
              Set(remote.edits.map(\.id)).count==remote.edits.count else{throw Self.invalid}
        let local=profile.memory.audit.receipts ?? []
        var seen=[UUID:EditReceipt]()
        for e in remote.edits+local {
            guard e.date.timeIntervalSinceNow<86400,e.date.timeIntervalSince1970>0,
                  !(e.learned && e.pending),!e.reversed || e.hit==false,
                  seen[e.id].map({$0==e}) ?? true else{throw Self.invalid}
            seen[e.id]=e
        }
        guard seen.count<=20000 else{throw Self.invalid}
        let sorted=seen.values.sorted{$0.date==$1.date ? $0.id.uuidString<$1.id.uuidString:$0.date<$1.date}
        profile.memory.acceptReceipts(sorted)
        output.edits=sorted;owner.base.edits=[]
        owner.acknowledgedEdits=profile.memory.audit.receipts?.count ?? 0
        var habits=profile.memory.habits
        let prior=owner.base.habits
        // Deletions win over a stale copy. Never resurrect a forgotten habit.
        habits.removeAll{ h in prior.contains{$0.rule==h.rule} && !remote.habits.contains{$0.rule==h.rule} }
        for incoming in remote.habits {
            try Self.validate(incoming)
            guard remote.habits.filter({$0.rule==incoming.rule}).count==1 else{throw Self.invalid}
            let old=prior.first{$0.rule==incoming.rule}
            let index=habits.firstIndex{$0.rule==incoming.rule}
            if index==nil && old != nil {continue}
            var merged=index.map{habits[$0]} ?? ExpressionHabit(id:incoming.id,rule:incoming.rule)
            if old==nil {merged.disabled = merged.disabled || incoming.disabled}
            else if old?.disabled==merged.disabled {merged.disabled=incoming.disabled}
            merged.lastReversal=[incoming.lastReversal,merged.lastReversal].compactMap{$0}.max()
            merged.reversals=max(merged.reversals,incoming.reversals)
            var ids=Set(Self.portable(merged).evidence.map(\.fingerprint))
            for var e in incoming.evidence where ids.insert(e.fingerprint).inserted {
                e.app=Self.known[e.app] ?? "@"+e.app
                merged.evidence.append(e)
            }
            merged.evidence=Array(merged.evidence.sorted{$0.date<$1.date}.suffix(16))
            if let index {habits[index]=merged} else {habits.append(merged)}
        }
        guard habits.count<=64,Set(habits.map(\.id)).count==habits.count else{throw Self.invalid}
        profile.memory.habits=habits
        profile.memory.observeOnly=true
        output.habits=habits.map(Self.portable).map{h in
            var out=h
            if let match=remote.habits.first(where:{$0.rule==h.rule}) {out.id=match.id}
            return out
        }.sorted{$0.id<$1.id}
        for h in output.habits {try Self.validate(h)}
        owner.base.habits=output.habits
    }
    init(local:LocalProfile,owner:SyncOwner,remote:SyncProfile,scope:SyncScope,choices:[String:Bool]=[:])throws {
        guard scope.any else{throw Self.invalid}
        self.profile=local;self.owner=owner;output=SyncProfile()
        if scope.words {try mergeWords(remote.words,choices)}
        if scope.style {try mergeStyle(remote)}
        self.owner.scope=scope
    }
}
