import AppKit

private final class RecoveryPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A result remains available without taking focus or claiming a failed paste.
/// No clipboard writes happen until the user opens the result and chooses Copy.
@MainActor final class DeliveryRecoveryPanel: NSWindowController {
    private var action: (() -> Void)?
    init() {
        let panel=RecoveryPanel(contentRect:NSRect(x:0,y:0,width:280,height:42),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false;panel.hidesOnDeactivate=false;panel.level = .floating
        panel.collectionBehavior=[.moveToActiveSpace];panel.backgroundColor = .clear;panel.isOpaque=false;panel.hasShadow=true
        super.init(window:panel)
        let content=NSView();content.wantsLayer=true;content.layer?.cornerRadius=16
        content.layer?.backgroundColor=NSColor(calibratedWhite:0.12,alpha:1).cgColor
        panel.contentView=content;panel.appearance=NSAppearance(named:.darkAqua)
        content.setAccessibilityIdentifier("zv-delivery-recovery")
        let label=NSTextField(labelWithString:"未能核验输入")
        label.font = .systemFont(ofSize:12);label.textColor = .secondaryLabelColor
        let view=NSButton(title:"查看结果",target:self,action:#selector(viewResult))
        view.bezelStyle = .rounded;view.font = .systemFont(ofSize:12);view.setAccessibilityIdentifier("zv-delivery-view-result")
        let close=NSButton(title:"×",target:self,action:#selector(dismiss));close.isBordered=false;close.setAccessibilityLabel("关闭输入核验提示")
        let stack=NSStackView(views:[label,view,close]);stack.orientation = .horizontal;stack.spacing=10;stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints=false;content.addSubview(stack)
        NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo:content.centerXAnchor),stack.centerYAnchor.constraint(equalTo:content.centerYAnchor),stack.leadingAnchor.constraint(greaterThanOrEqualTo:content.leadingAnchor,constant:10),stack.trailingAnchor.constraint(lessThanOrEqualTo:content.trailingAnchor,constant:-10)])
    }
    required init?(coder:NSCoder) {fatalError("init(coder:) has not been implemented")}
    func present(action:@escaping () -> Void) {
        self.action=action
        guard let window else {return}
        if let screen=NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main {
            window.setFrameOrigin(NSPoint(x:screen.visibleFrame.midX-window.frame.width/2,y:screen.visibleFrame.minY+88))
        }
        window.orderFrontRegardless()
    }
    @objc private func viewResult() {let next=action;dismiss();next?()}
    @objc private func dismiss() {action=nil;window?.orderOut(nil)}
    override func close() {action=nil;super.close()}
}
