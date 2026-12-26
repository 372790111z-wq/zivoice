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
struct LearningAudit: Codable {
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
    func finishObservation(id:String,app:String,raw:String,before:String,after:String?,reason:String) throws -> (row:ExpressionEvent,notify:Bool)? {
        guard state.preferences.styleLearningEnabled else{return nil}
        var value=memory
        let waiting=value.audit.first==nil
        guard let row=value.observe(id:id,app:app,raw:raw,before:before,after:after,reason:reason) else{return nil}
        let notify=waiting && value.audit.first != nil
        if row.habit != nil || notify {try commitMemory(value)}
        else {stageDiagnostics(value)}
        return (row,notify)
    }
}
