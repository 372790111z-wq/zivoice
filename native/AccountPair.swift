import Foundation

// Pairing uses two short-lived logins. No access token or proof crosses the web bridge.
struct PairStatus: Decodable {
    let user:UUID
    let epoch,partner,principal:UUID?
    let revision:Int?
}
struct PairPreview: Codable {
    let user,peer:UUID
    let left,right:SyncProfile
    let units:[Int]
    let current:SyncProfile?
    let created:Double?
    let revision:Int
}
extension SyncAPI {
    func binding<T:Decodable>(_ login:Login,_ op:String,_ args:[String:Any]=[:])async throws->T {
        guard let installation else{throw SyncFailure.stale}
        var body=args
        body["op"]=op;body["installation_id"]=installation.uuidString
        let raw=try await transport.request("rest/v1/rpc/zv_bind",body,login.access_token)
        return try JSONDecoder().decode(T.self,from:raw)
    }
    func pairRPC<T:Decodable>(_ login:Login,_ op:String,_ args:[String:Any]=[:])async throws->T {
        var body=args;body["op"]=op
        let raw=try await transport.request("rest/v1/rpc/zv_pair",body,login.access_token)
        return try JSONDecoder().decode(T.self,from:raw)
    }
}

struct PairSelection {
    let left,right:SyncProfile
    struct Difference {
        let key,title,first,second:String
        var row:[String:String] {["key":key,"title":title,"first":first,"second":second]}
    }
    var diff=[Difference]()
    var output=SyncProfile()
    static let scope=SyncScope(words:true,style:true)
    static func counts(_ x:SyncProfile)->[Int] {
        let live=x.words.filter{!$0.deleted}
        return [live.count,live.reduce(0){$0+($1.aliases?.count ?? 0)},x.habits.count,x.edits.count]
    }
    static func unpack(_ x:SyncProfile)throws->LocalProfile {
        var local=LocalProfile(DiskState())
        local.words=x.words
        for t in x.words{try ProfileMerge.check(t)}
        guard Set(x.words.map(\.id)).count==x.words.count else{throw ProfileMerge.invalid}
        let merge=try ProfileMerge(local:local,owner:SyncOwner(user:UUID(),project:""),remote:SyncProfile(habits:x.habits,edits:x.edits),scope:SyncScope(style:true))
        guard Set(merge.profile.memory.habits.map(\.id)).count==x.habits.count else{throw ProfileMerge.invalid}
        return merge.profile
    }
    static func describe(_ w:Term)->String {
        (w.deleted ? "已删除 · ":"")+w.text+((w.aliases ?? []).isEmpty ? "":" ← "+(w.aliases ?? []).joined(separator:"、"))
    }
    static func opposite(_ a:ExpressionPattern,_ b:ExpressionPattern)->Bool {
        if a==b{return false}
        switch (a,b) {
        case (.conventional(let x),.conventional(let y)): return x.dimension==y.dimension
        case (.layout(let x,_),.layout(let y,_)):return x==y
        case (.request(let x),.request(let y)):return x.old==y.old
        case (.formatting(let x),.formatting(let y)):return x.boundary==y.boundary
        default:return false
        }
    }
    init(_ a:SyncProfile,_ b:SyncProfile,_ choices:[String:Bool])throws {
        left=a;right=b
        var local=try Self.unpack(a)
        _=try Self.unpack(b)
        let owner=SyncOwner(user:UUID(),project:"")
        let first=try ProfileMerge(local:local,owner:owner,remote:b,scope:SyncScope(words:true))
        var picked=[String:Term]()
        for c in first.conflicts {
            let key="word:"+c.key
            diff.append(Difference(key:key,title:"词典写法",first:Self.describe(c.local),second:Self.describe(c.remote)))
            picked[c.key]=choices[key]==true ? c.remote:c.local
        }
        var rhs=b
        var omit=Set<String>(),skip=Set<String>()
        var grouped=Set<String>()
        for x in a.habits {
            guard !b.habits.contains(where:{$0.id==x.id && $0.rule != x.rule}) else{throw ProfileMerge.invalid}
            if grouped.contains(x.id){continue}
            func related(_ h:ExpressionHabit)->Bool {x.rule==h.rule || Self.opposite(x.rule,h.rule)}
            let lhs=a.habits.filter(related),right=b.habits.filter(related)
            grouped.formUnion(lhs.map(\.id))
            guard let y=right.first else{continue}
            func same(_ h:ExpressionHabit,_ r:ExpressionHabit)->Bool {h.rule==r.rule && h.disabled==r.disabled}
            if lhs.count==right.count && lhs.allSatisfy({h in right.contains{same(h,$0)}}){continue}
            func describe(_ set:[ExpressionHabit])->String {
                set.map{$0.rule.title+($0.disabled ? "（停用）":"")}.joined(separator:"、")
            }
            let key="habit:"+x.id+":"+y.id
            diff.append(Difference(key:key,title:"表达习惯",first:describe(lhs),second:describe(right)))
            let chooseRight=choices[key]==true
            for h in lhs {
                if let other=right.first(where:{$0.rule==h.rule}),
                   let i=local.memory.habits.firstIndex(where:{$0.id==h.id}),
                   let j=rhs.habits.firstIndex(where:{$0.id==other.id}) {
                    let disabled=chooseRight ? other.disabled:h.disabled
                    local.memory.habits[i].disabled=disabled;rhs.habits[j].disabled=disabled
                }else if chooseRight {omit.insert(h.id)}
            }
            if !chooseRight {for h in right where !lhs.contains(where:{$0.rule==h.rule}) {skip.insert(h.id)}}
        }
        local.memory.habits.removeAll{omit.contains($0.id)}
        rhs.habits.removeAll{skip.contains($0.id)}
        for x in local.memory.habits {
            if let y=rhs.habits.first(where:{$0.rule==x.rule}) {
                let evidence=ProfileMerge.portable(x).evidence+y.evidence
                var seen=[Data:ExpressionEvidence]()
                for e in evidence {
                    guard seen[e.fingerprint].map({$0==e}) ?? true else{throw ProfileMerge.invalid}
                    seen[e.fingerprint]=e
                }
                guard seen.count<=16 else{throw ZiError("同一习惯的证据超过当前上限，已停止合并并保留双方资料。")}
            }
        }
        let merged=try ProfileMerge(local:local,owner:owner,remote:rhs,scope:Self.scope,choices:picked)
        guard merged.conflicts.isEmpty else{throw ProfileMerge.invalid}
        output=merged.output
        // Keep unrelated tombstones so offline devices cannot recreate a removed word.
        let live=Set(output.words.map(\.id))
        output.words+=a.words.filter{$0.deleted && !live.contains($0.id) && merged.owner.termIDs[$0.id]==nil}
        guard output.words.count<=5000 else{throw ProfileMerge.invalid}
    }
}
struct PairDraft {
    let id=UUID(), started=Date()
    let split:Bool
    let first:LoginMethod
    let second:LoginMethod
    var primary:Login?,secondary:Login?
    var binding:UUID?
    var newIdentity=false
    var preview:PairPreview?,selection:PairSelection?,proof:UUID?,local:Data?
    var choices=[String:Bool]()
    var expired:Bool {Date().timeIntervalSince(started)>420}
    var snapshot:[String:Any] {
        var data:[String:Any]=["id":id.uuidString,"split":split,"first":first.rawValue,"second":second.rawValue,
            "reuse":binding != nil,"verified":[primary != nil,secondary != nil],"emails":[primary?.user.email ?? "",secondary?.user.email ?? ""],
            "choices":choices,"expired":expired]
        if let p=preview {
            data["peer"]=p.peer.uuidString
            data["counts"]=[PairSelection.counts(p.left),PairSelection.counts(p.right),PairSelection.counts(selection?.output ?? p.current ?? p.left)]
            data["devices"]=p.units;data["issues"]=selection?.diff.map(\.row) ?? []
            if let created=p.created {data["created"]=created}
        }
        return data
    }
}
