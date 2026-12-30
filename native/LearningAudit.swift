import Foundation

// Aggregate only. No text, bundle, stable device identifier or edit fingerprint.
// The rolling diagnostic window and preference expiry never drive this counter.
struct EditTally: Codable, Equatable {
    private(set) var changed=0, learned=0, pending=0, predicted=0, hits=0, conflicts=0
    var skipped:Int { changed - learned - pending }
    mutating func add(_ e:ExpressionEvent) {
        guard e.closed == true, e.watched, e.changed, !e.hint else{return}
        changed += 1
        guard e.habit != nil else{return}
        if e.learned { learned += 1 }
        else if e.provisional==true { pending += 1 }
        if let hit=e.hit,e.forecast != nil {
            predicted += 1
            if hit {hits += 1}
            if e.reversed {conflicts += 1}
        }
    }
    var counts:[String:Int] { ["changed":changed,"learned":learned,"pending":pending,"skipped":skipped,
        "predicted":predicted,"hits":hits,"conflicts":conflicts] }

    var assessment:String {
        if conflicts>0 {return "发现同类改法冲突，需核对偏好是否因场景而变。"}
        if predicted==0 {return "还没有可验证的后续预测，暂不能判断是否学会。"}
        if hits<predicted {return "有预测与实际改法不符，请结合后续独立修改复核。"}
        return "已有预测与后续修改一致，样本仍少，继续观察。"
    }

}
// Stable receipts outlive the seven-day diagnostic window. No source text,
// application, fingerprint, free-form diagnostic or local habit ID is serialized.
struct EditReceipt: Codable, Equatable {
    var id:UUID
    var date:Date
    var learned:Bool
    var pending:Bool
    var hit:Bool?
    var reversed:Bool
    init?(_ event:ExpressionEvent) {
        guard event.closed==true,event.watched,event.changed,!event.hint,
              let uid=UUID(uuidString:event.id) else{return nil}
        id=uid;date=event.date
        learned=event.habit != nil && event.learned
        pending=event.habit != nil && !learned && event.provisional==true
        hit=event.forecast==nil || event.habit==nil ? nil : event.hit
        reversed=hit != nil && event.reversed
    }
    var event:ExpressionEvent {
        ExpressionEvent(id:id.uuidString,date:date,reason:"",watched:true,changed:true,
            learned:learned,hint:false,matched:false,reversed:reversed,
            habit:learned || pending || hit != nil ? "synced":nil,
            forecast:hit==nil ? nil:"synced",hit:hit,provisional:pending,closed:true)
    }
}

struct LearningAudit: Codable {
    private(set) var receipts:[EditReceipt]?
    mutating func seed(_ events:[ExpressionEvent]){
        guard receipts==nil else{return}
        var seen=Set<UUID>()
        receipts=events.compactMap(EditReceipt.init).filter{seen.insert($0.id).inserted}
    }
    mutating func accept(_ incoming:[EditReceipt]) {
        var seen=Set((receipts ?? []).map(\.id))
        for note in incoming where seen.insert(note.id).inserted { record(note.event) }
    }
    static let threshold=30
    private(set) var lifetime=EditTally()
    private(set) var first:EditTally?
    private(set) var completedAt:Date?
    init(legacy:[ExpressionEvent]=[]) {
        // Only migrate still available closed rows, never infer from ASR / B3 history.
        var seen=Set<String>()
        for e in legacy where e.closed==true && seen.insert(e.id).inserted {record(e)}
    }
    mutating func record(_ row:ExpressionEvent) {
        if let note=EditReceipt(row) {
            if receipts==nil {receipts=[]}
            receipts?.append(note)
        }
        lifetime.add(row)
        if first==nil && lifetime.changed==Self.threshold {
            first=lifetime
            completedAt=row.date
        }
    }
    var report:[String:Any] {
        var out:[String:Any]=["lifetime":lifetime.counts,"threshold":Self.threshold]
        if let first, let completedAt {
            out["first"]=first.counts
            out["assessment"]=first.assessment
            out["completedAt"]=completedAt.timeIntervalSince1970
        }
        return out
    }
}

extension StateStore {
    // Persist the transition before signalling. No extra save on the usual
    // no-change path. Duplicate callbacks are rejected by ExpressionMemory.
    func finishObservation(id:String,app:String,raw:String,before:String,after:String?,reason:String,used:String?=nil) throws -> (row:ExpressionEvent,notify:Bool)? {
        guard state.preferences.styleLearningEnabled else{return nil}
        var value=memory
        let waiting=value.audit.first==nil
        guard let row=value.observe(id:id,app:app,raw:raw,before:before,after:after,reason:reason) else{return nil}
        let notify=waiting && value.audit.first != nil
        var edited=false
        if row.changed,let after,let scene=StyleScenario.resolve(bundleIdentifier:app) {
            var discovered=value.discovered ?? OpenExpressions()
            edited=discovered.edit(raw:raw,before:before,after:after,scene:scene,used:used)
            if edited {value.discovered=discovered}
        }
        // Commit alongside the original event once. The local-only entry does
        // not synthesize a synced habit or an extra learning audit receipt.
        if row.habit != nil || notify || edited {try commitMemory(value,notifySync:row.habit != nil || notify)}
        else {stageDiagnostics(value)}
        return (row,notify)
    }
}
