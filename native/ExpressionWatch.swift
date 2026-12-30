import AppKit
import ApplicationServices

/// A dictionary classifier can finish after Return. Only a verified edit in
/// the same, previously empty field may survive that specific clear.
@MainActor final class DictionaryEditProof {
    private let anchor: DictionaryObservation
    private let after: String
    private let read: () -> String?
    private let keys: () -> UInt32
    private let count: UInt32
    private var returned: Bool
    init(anchor:DictionaryObservation, after:String, read:@escaping ()->String?,
         keys:@escaping ()->UInt32, count:UInt32, returned:Bool) {
        self.anchor=anchor; self.after=after; self.read=read
        self.keys=keys; self.count=count; self.returned=returned
    }
    func plainReturn() { returned=true }
    func valid() -> Bool {
        guard let field=read() else { return false }
        if anchor.text(in:field)==after { return true }
        return returned && field.isEmpty && anchor.prefix.isEmpty && anchor.suffix.isEmpty
            && keys()==count &+ 1
    }
}

// Scoped AX notifications. No event taps, key contents, or tracking a new field.
// A cleared field is not proof of delivery. Never train from a vanished draft.
@MainActor final class ExpressionWatch {
    private var listener: AXObserver?
    private var source: AXUIElement?
    private var read: (() -> String?)?
    private var task:Task<Void,Never>?
    private var debounce:Task<Void,Never>?
    private var completion:((String?,String)->Void)?
    private var correction:((String,DictionaryEditProof)->Void)?
    private weak var judging:DictionaryEditProof?
    private var anchor:DictionaryObservation?
    private var baselineKeys:UInt32=0
    private var inserted=""
    private var pending=""
    private var lastChange=0.0
    private var remaining=0
    private var version=0
    private var candidateKeys:UInt32=0
    private var confirmed=false
    private var returnAt=0.0
    private var check: Task<Void,Never>?
    var observing:Bool {completion != nil}
    func plainReturn(){
        judging?.plainReturn()
        guard anchor != nil else{return}
        returnAt=ProcessInfo.processInfo.systemUptime
        changed()
    }
    func loseContext(){ if completion != nil {end(nil,"焦点或设备状态已变化")} }
    private static var owners=[ObjectIdentifier:ExpressionWatch]()
    private static func handle(_ observer:AXObserver) {
        owners[ObjectIdentifier(observer)]?.changed()
    }
    private let keys: ()->UInt32
    init(keys:@escaping ()->UInt32 = { CGEventSource.counterForEventType(.combinedSessionState,eventType:.keyDown) }) {
        self.keys=keys
    }
    private func listen(_ target:FocusTarget) {
        var observer:AXObserver?
        guard AXObserverCreate(target.pid,{obs,_,_,_ in
            MainActor.assumeIsolated { ExpressionWatch.handle(obs) }
        },&observer) == .success, let observer,
        AXObserverAddNotification(observer,target.element,kAXValueChangedNotification as CFString,nil) == .success else{return}
        listener=observer;source=target.element
        Self.owners[ObjectIdentifier(observer)]=self
        CFRunLoopAddSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes)
    }
    func changed(){
        guard anchor != nil,debounce==nil else{return}
        debounce=Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds:35_000_000) } catch {return}
            self?.debounce=nil
            self?.sample()
        }
    }
    func start(target:any DictionaryFieldReader,prior:String,text:String,
               correction:((String,DictionaryEditProof)->Void)?=nil,
               finish:@escaping(String?,String)->Void){
        stop()
        self.correction=correction
        completion=finish;read={target.dictionaryFieldValue()};inserted=text
        let token=version
        task=Task { @MainActor in
            for _ in 0..<18 {
                do{try await Task.sleep(nanoseconds:50_000_000)}catch{return}
                guard token==self.version else{return}
                guard let value=read?() else{end(nil,"无法读取原输入框");return}
                if let base=DictionaryObservation(prior:prior,baseline:value,inserted:text){
                    anchor=base;baselineKeys=keys();remaining=180
                    if let focus=target as? FocusTarget {listen(focus)}
                    break
                }
                if value != prior {break}
            }
            guard anchor != nil else{end(nil,"未核实本次插入");return}
            let until=ProcessInfo.processInfo.systemUptime+30
            while ProcessInfo.processInfo.systemUptime<until {
                do{try await Task.sleep(nanoseconds:listener==nil ? 220_000_000 : 2_000_000_000)}catch{return}
                guard token==version else{return}
                sample()
                guard token==version else{return}
            }
            end(nil,"未观察到可核实的稳定修改")
        }
    }
    private func sample(){
        guard anchor != nil else{return}
        guard remaining>0 else{end(nil,"修改频繁，已停止本次观察");return}
        remaining-=1
        guard let anchor, let field=read?() else{end(nil,"无法核实原输入框");return}
        let now=ProcessInfo.processInfo.systemUptime
        if field.isEmpty, anchor.prefix.isEmpty,anchor.suffix.isEmpty,
           now-returnAt<0.6,returnAt>=lastChange,confirmed,
           !pending.isEmpty,keys()==candidateKeys &+ 1 {
            end(pending,"已核实回车前修改，发送状态未知",returned:true);return
        }
        guard let text=anchor.text(in:field),
              !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else{
            end(nil,"输入框已改变或已清空，无法确认发送");return
        }
        if text==inserted {pending="";confirmed=false;baselineKeys=keys();check?.cancel();return}
        guard keys() != baselineKeys else{end(nil,"无法确认是手动修改");return}
        if text != pending || keys() != candidateKeys {
            pending=text;lastChange=now;candidateKeys=keys();confirmed=false
            check?.cancel()
            check=Task { @MainActor [weak self] in
                do {try await Task.sleep(nanoseconds:90_000_000)}catch{return}
                self?.sample()
                do {try await Task.sleep(nanoseconds:1_350_000_000)}catch{return}
                self?.sample()
            }
            return
        }
        confirmed=now-lastChange>=0.08
        guard now-lastChange>=1.4 else{return}
        end(text,"已核实原位置的修改")
    }
    private func end(_ value:String?,_ reason:String,returned:Bool=false) {
        let callback=completion, onEdit=correction
        let proof:DictionaryEditProof?
        if onEdit != nil,let value,let anchor,let read {
            proof=DictionaryEditProof(anchor:anchor,after:value,read:read,keys:keys,
                                      count:candidateKeys,returned:returned)
        } else { proof=nil }
        stop()
        judging=proof
        if let proof,let value { onEdit?(value,proof) }
        callback?(value,reason)
    }
    func stop() {
        version += 1
        check?.cancel();check=nil;confirmed=false;returnAt=0;lastChange=0
        task?.cancel();debounce?.cancel();task=nil;debounce=nil
        if let listener,let source {
            Self.owners[ObjectIdentifier(listener)]=nil
            CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(listener),.commonModes)
            AXObserverRemoveNotification(listener,source,kAXValueChangedNotification as CFString)
        }
        listener=nil;source=nil;read=nil;completion=nil;correction=nil;judging=nil
        anchor=nil;inserted="";pending=""
    }
}
