import AppKit

private final class FailurePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Persistent, non-activating recovery; the action is bound to a record ID by
/// the controller, never to whichever record happens to be current on click.
@MainActor final class FailureRecoveryPanel: NSWindowController {
    private let label = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let retry = NSButton(title: "重试", target: nil, action: nil)
    private var action: (() -> Void)?
    init() {
        let panel = FailurePanel(contentRect: NSRect(x:0,y:0,width:350,height:78), styleMask:[.borderless,.nonactivatingPanel], backing:.buffered, defer:false)
        panel.isReleasedWhenClosed=false; panel.hidesOnDeactivate=false; panel.level = .floating
        panel.collectionBehavior=[.moveToActiveSpace]; panel.backgroundColor = .clear; panel.isOpaque=false; panel.hasShadow=true
        super.init(window:panel)
        let content=NSView(); content.wantsLayer=true; content.layer?.cornerRadius=16
        content.layer?.backgroundColor=NSColor(calibratedWhite:0.12,alpha:1).cgColor
        content.setAccessibilityIdentifier("zv-failure-recovery")
        panel.contentView=content; panel.appearance=NSAppearance(named:.darkAqua)
        label.font = .systemFont(ofSize:13,weight:.medium); label.textColor = .white
        retry.target=self; retry.action=#selector(invoke); retry.bezelStyle = .rounded
        retry.setAccessibilityIdentifier("zv-failure-retry")
        let close=NSButton(title:"×",target:self,action:#selector(dismiss)); close.isBordered=false; close.setAccessibilityLabel("关闭失败提示")
        let spacer=NSView(); spacer.setContentHuggingPriority(.init(1),for:.horizontal)
        let row=NSStackView(views:[label,spacer,retry,close]); row.spacing=10; row.alignment = .centerY
        detail.font = .systemFont(ofSize:11); detail.textColor = .secondaryLabelColor; detail.maximumNumberOfLines=2
        let stack=NSStackView(views:[row,detail]); stack.orientation = .vertical; stack.spacing=4; stack.alignment = .leading
        stack.translatesAutoresizingMaskIntoConstraints=false; content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:14),stack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-14),stack.centerYAnchor.constraint(equalTo:content.centerYAnchor),row.widthAnchor.constraint(equalTo:stack.widthAnchor),detail.widthAnchor.constraint(equalTo:stack.widthAnchor)])
        label.setContentHuggingPriority(.defaultLow,for:.horizontal)
    }
    required init?(coder:NSCoder) { fatalError("init(coder:) has not been implemented") }
    func present(detail:String, action:(() -> Void)?) {
        self.action=action
        label.stringValue=action == nil ? "需要重新录音" : "录入失败，可重试"
        retry.isHidden=action == nil; retry.isEnabled=true; self.detail.stringValue=detail; self.detail.toolTip=detail
        guard let window else { return }
        if let screen=NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main {
            window.setFrameOrigin(NSPoint(x:screen.visibleFrame.midX-window.frame.width/2,y:screen.visibleFrame.minY+88))
        }
        window.orderFrontRegardless()
    }
    @objc private func invoke() {
        guard retry.isEnabled, let action else { return }
        retry.isEnabled=false; self.action=nil; window?.orderOut(nil); action()
    }
    @objc private func dismiss() { action=nil; window?.orderOut(nil) }
    override func close() { action=nil; super.close() }
}
