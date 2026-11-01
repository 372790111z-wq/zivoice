import AppKit

@MainActor final class Receiver: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    var window: NSWindow!
    let text = NSTextView()
    let status = NSTextField(labelWithString:"等待粘贴公开测试文字")
    var expected: [(String,String)] = []
    func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.count == 2,
           let data = try? Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])),
           let root = try? JSONSerialization.jsonObject(with:data) as? [String:Any],
           let records = root["records"] as? [[String:Any]] {
            expected = records.compactMap { r in
                guard let id = r["id"] as? String else { return nil }
                let final = r["finalText"] as? String ?? "", raw = r["rawText"] as? String ?? ""
                return (id,final.isEmpty ? raw : final)
            }
        }
        window = NSWindow(contentRect:NSRect(x:150,y:150,width:660,height:450),styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
        window.title = "ZiVoice 复制验收接收器（公开资料）"
        let scroll = NSScrollView(frame:NSRect(x:18,y:60,width:624,height:370))
        scroll.hasVerticalScroller = true; scroll.autoresizingMask = [.width,.height]
        text.frame = scroll.bounds; text.isRichText = false; text.isVerticallyResizable = true
        text.autoresizingMask = [.width]; text.font = .systemFont(ofSize:14)
        text.setAccessibilityLabel("公开复制内容接收区"); text.delegate = self
        scroll.documentView = text
        status.frame = NSRect(x:18,y:18,width:624,height:28); status.autoresizingMask = [.width]
        status.setAccessibilityLabel("全文核验结果")
        window.contentView!.addSubview(scroll); window.contentView!.addSubview(status)
        window.makeKeyAndOrderFront(nil); window.makeFirstResponder(text)
        NSApp.activate(ignoringOtherApps:true)
    }
    func textDidChange(_ notification:Notification) {
        let body = text.string
        if body.isEmpty { status.stringValue = "接收区为空"; return }
        if let match = expected.first(where: { !$0.1.isEmpty && $0.1 == body }) {
            status.stringValue = "全文完全匹配：\(match.0)，UTF16=\(body.utf16.count)"
        } else { status.stringValue = "未匹配完整公开样例，UTF16=\(body.utf16.count)" }
    }
}
@main struct Main {
    @MainActor static func main() {
        let app = NSApplication.shared
        let owner = Receiver(); app.delegate = owner; app.setActivationPolicy(.regular); app.run()
    }
}
