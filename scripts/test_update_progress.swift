// Build with the app sources excluding main.swift. Never show a window or post an input event.
import AppKit
@MainActor func verifyUpdateUI() throws {
    var count=0
    func check(_ ok:Bool,_ label:String) throws {
        guard ok else { throw ZiError(label) }
        count += 1
    }
    let binder=ReleaseUpdates()
    let menu=NSMenu()
    binder.bind(menu)
    let panel=SoftwareUpdatePanel()
    var release=DailyRelease(version:"0.1.18",build:"202612261000",notes:"## Updates\n- Header\n- Second\n- \(String(repeating:"中文",count:200))",digest:"xx")
    release.size=1000
    var state=UpdateDisplay(phase:.connecting,release:release)
    var decoder=UpdateLines()
    let partial=try decoder.append(Data("{\"phase\":".utf8))
    try check(partial.isEmpty,"partial")
    let more=try decoder.append(Data("\"download\"}\n{\"prepared\":true}\n".utf8))
    try check(more.count==2,"joined")
    do { _=try decoder.append(Data(repeating:20,count:32770));throw ZiError("unbounded frame") } catch let e as ZiError {try check(e.message != "unbounded frame","bound")}
    func frame(_ amount:Int,_ length:Int=1000,_ phase:String="download")->UpdateFrame {
        UpdateFrame(phase:phase,received:amount,total:length,speed:400,prepared:nil,error:nil)
    }
    func buttons(_ view:NSView)->[NSButton] { (view as? NSButton).map {[$0]} ?? view.subviews.flatMap(buttons) }
    func render(_ value:UpdateDisplay) throws {
        binder.renderMenu(value)
        panel.render(value,current:"0.1.17",previous:"0.1.16",available:true)
        let content=panel.window.contentView!
        content.layoutSubtreeIfNeeded()
        let items=buttons(content)
        let rects=items.map { $0.convert($0.bounds,to:content) }
        for (i,r) in rects.enumerated(){
            try check(r.width>2 && r.height>2 && content.bounds.contains(r),"layout \(items[i].title) \(r)")
            for j in 0..<i { try check(!rects[j].intersects(r),"overlap") }
        }
        try check(!panel.window.isVisible && !NSApp.isActive,"no takeover")
        print(value.phase.rawValue,items.map{$0.title})
    }
    try check(!state.update(frame(2,0)) && !state.update(frame(1001)) && !state.update(frame(-1)),"invalid")
    for n in [0,10,680,999,1000] {
        try check(state.update(frame(n)),"progress")
        try render(state)
        let expected=String(n/10)+"%"
        let row=menu.items[0]
        let meter=menu.items[1].view?.subviews.first as? NSProgressIndicator
        try check(row.title.contains(expected) && !menu.items[1].isHidden && meter?.doubleValue==Double(n/10) && panel.meter.doubleValue==Double(n/10) && panel.status.stringValue.contains(expected) && state.snapshot["percent"] as? Int == n/10,"synchronized")
    }
    try check(!state.update(frame(1)) && !state.update(frame(1000,1001)),"backwards")
    try check(state.update(frame(1000,1000,"verify")) && state.update(frame(1000,1000,"stage")),"verify")
    for phase in [UpdateDisplay.Phase.offer,.ready,.failed,.verify,.stage,.idle,.checking,.cancelling,.restoring,.restarting] {
        state.phase=phase
        try render(state)
        try check(menu.items[1].isHidden && panel.meter.isHidden,"stale progress")
    }
    print("PASS update checks",count)
    // Use the same line reader and re-enter the actual AppKit menu tracking mode without showing a menu.
    let transport=Pipe()
    @MainActor final class Delivery {
        var rows=[Int]()
        var done=false
    }
    let events=Delivery()
    ReleaseUpdates.readFrames(transport.fileHandleForReading){ data in
        guard let data else {events.done=true;return}
        if let event=try? JSONDecoder().decode(UpdateFrame.self,from:data), let n=event.received {
            events.rows.append(n)
            var progress=UpdateDisplay(phase:.download,release:release)
            progress.received=n;progress.total=100
            binder.renderMenu(progress)
        }
    }
    let sender=Process()
    sender.executableURL=URL(fileURLWithPath:"/bin/sh")
    sender.arguments=["-c",#"printf '{"received":'; sleep .05; printf '7}\n{"received":68}\n'; sleep .05; printf '{"received":100}\n'"#]
    sender.standardOutput=transport
    try sender.run()
    try? transport.fileHandleForWriting.close()
    func track() {
        let end=Date().addingTimeInterval(3)
        let timer=Timer(timeInterval:0.04,repeats:true){_ in }
        RunLoop.main.add(timer,forMode:.eventTracking)
        defer {timer.invalidate()}
        while !events.done && end>Date(){RunLoop.main.run(mode:.eventTracking,before:Date().addingTimeInterval(0.05))}
    }
    track()
    try check(events.done && events.rows == [7,68,100] && menu.items[0].title.contains("100%"),"tracking \(events.rows)")
    print("PASS eventTracking",events.rows)
    state.phase = .ready
    for busy in [true,false,true,false] {
        panel.render(state,current:"0.1.17",previous:"0.1.16",available:true,activeTask:busy)
        let install=buttons(panel.window.contentView!).first { $0.title=="安装并重启" }
        try check(install?.isEnabled == !busy,"busy")
    }
    var dictation=VoiceRecord()
    dictation.mode="dictation";dictation.status="completed";dictation.finalText="只复制这条"
    for method in ["local_field","native_paste","ax_selected_text","unicode_after_unposted_paste"] {
        for reason in ["focus_changed_after_attempt","focus_changed_during_readback","local_readback_unknown","clipboard_fallback_unconfirmed","readback_not_confirmed","unexpected_value_change","unknown"] {
            let result=TextDeliveryResult(status:"unconfirmed",method:method,reason:reason)
            try check(ApplicationController.dictationCopyTitle(result,record:dictation) != nil,"direct-copy")
        }
    }
    print("PASS busy gate, copy cases and menu tracking",count)
    try check(!NSApp.isActive && NSApp.windows.allSatisfy{!$0.isVisible},"offscreen")
}
@main struct CheckSoftwareUpdates {
    @MainActor static func main() {
        let app=NSApplication.shared
        app.setActivationPolicy(.prohibited)
        do { try verifyUpdateUI() } catch { print("FAIL",error);exit(1) }
    }
}
