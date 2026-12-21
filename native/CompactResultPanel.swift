import AppKit

private final class CompactPanel: NSPanel {
    var onHide: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func orderOut(_ sender: Any?) { onHide?(); super.orderOut(sender) }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
}

@MainActor final class CompactResultPanel: NSWindowController {
    private let heading=NSTextField(labelWithString:"")
    private let text=NSTextView()
    private let scroll=NSScrollView()
    private let feedback=NSTextField(wrappingLabelWithString:"")
    private let actionButton=NSButton(title:"复制",target:nil,action:nil)
    private var action:(() throws -> Void)?
    private var successTitle="已复制"
    private var closesOnSuccess=false
    private var pendingClose:Task<Void,Never>?
    private var presentation=UUID()
    private var bodyHeight:NSLayoutConstraint!
    init() {
        let panel=CompactPanel(contentRect:NSRect(x:0,y:0,width:360,height:124),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.isReleasedWhenClosed=false; panel.hidesOnDeactivate=false; panel.becomesKeyOnlyIfNeeded=true
        panel.isMovableByWindowBackground=true; panel.level = .floating; panel.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary]
        panel.backgroundColor = .clear; panel.isOpaque=false; panel.hasShadow=true
        super.init(window:panel)
        panel.onHide = { [weak self] in self?.cancelPendingClose() }
        let content=NSView(); content.wantsLayer=true; content.layer?.cornerRadius=12
        content.layer?.backgroundColor=NSColor(calibratedRed:0.125,green:0.118,blue:0.118,alpha:1).cgColor
        content.layer?.borderWidth=1;content.layer?.borderColor=NSColor(calibratedWhite:0.28,alpha:1).cgColor
        panel.contentView=content; panel.appearance=NSAppearance(named:.darkAqua)
        let stack=NSStackView();stack.orientation = .vertical;stack.spacing=10;stack.alignment = .centerX;stack.translatesAutoresizingMaskIntoConstraints=false
        content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:18),stack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-18),stack.topAnchor.constraint(equalTo:content.topAnchor,constant:14),stack.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-14)])
        let top=NSView();top.heightAnchor.constraint(equalToConstant:20).isActive=true
        let titleGroup=NSStackView();titleGroup.orientation = .horizontal;titleGroup.spacing=8;titleGroup.alignment = .centerY;titleGroup.translatesAutoresizingMaskIntoConstraints=false
        let info=NSImageView(image:NSImage(systemSymbolName:"info.circle",accessibilityDescription:nil)!);info.contentTintColor=NSColor(calibratedRed:0.40,green:0.52,blue:1,alpha:1)
        info.widthAnchor.constraint(equalToConstant:14).isActive=true;info.heightAnchor.constraint(equalToConstant:14).isActive=true
        heading.font = .systemFont(ofSize:14,weight:.semibold);heading.textColor = .white;heading.lineBreakMode = .byTruncatingTail
        titleGroup.addArrangedSubview(info);titleGroup.addArrangedSubview(heading);top.addSubview(titleGroup)
        let close=NSButton(title:"×",target:self,action:#selector(closePanel));close.isBordered=false;close.keyEquivalent="\u{1b}";close.setAccessibilityLabel("关闭结果")
        close.translatesAutoresizingMaskIntoConstraints=false;top.addSubview(close)
        NSLayoutConstraint.activate([titleGroup.centerXAnchor.constraint(equalTo:top.centerXAnchor),titleGroup.centerYAnchor.constraint(equalTo:top.centerYAnchor),titleGroup.leadingAnchor.constraint(greaterThanOrEqualTo:top.leadingAnchor,constant:24),titleGroup.trailingAnchor.constraint(lessThanOrEqualTo:close.leadingAnchor,constant:-4),close.trailingAnchor.constraint(equalTo:top.trailingAnchor,constant:4),close.centerYAnchor.constraint(equalTo:top.centerYAnchor),close.widthAnchor.constraint(equalToConstant:20)])
        stack.addArrangedSubview(top)
        text.isEditable=false;text.isSelectable=true;text.isRichText=false;text.drawsBackground=false;text.font = .systemFont(ofSize:13);text.textColor=NSColor(calibratedWhite:0.81,alpha:1)
        text.textContainerInset=NSSize(width:0,height:2);text.textContainer?.lineFragmentPadding=0;text.isVerticallyResizable=true;text.isHorizontallyResizable=false;text.autoresizingMask=[.width];text.textContainer?.widthTracksTextView=true
        scroll.documentView=text;scroll.hasVerticalScroller=true;scroll.drawsBackground=false;scroll.borderType = .noBorder
        stack.addArrangedSubview(scroll)
        feedback.font = .systemFont(ofSize:12);feedback.textColor = .secondaryLabelColor;feedback.isHidden=true;stack.addArrangedSubview(feedback)
        actionButton.target=self;actionButton.action=#selector(invoke);actionButton.bezelStyle = .rounded;actionButton.setAccessibilityIdentifier("zv-no-input-copy");stack.addArrangedSubview(actionButton)
        actionButton.font = .systemFont(ofSize:13);actionButton.heightAnchor.constraint(equalToConstant:28).isActive=true
        for view in [top,scroll,feedback] { view.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true }
        bodyHeight=scroll.heightAnchor.constraint(equalToConstant:28);bodyHeight.isActive=true
        content.setAccessibilityIdentifier("zv-no-input-result")
    }
    required init?(coder:NSCoder) { fatalError("init(coder:) has not been implemented") }
    func configure(title:String,body:String,button:String="复制",success:String="已复制",closeOnSuccess:Bool=false,note:String?=nil,action:@escaping () throws -> Void) {
        cancelPendingClose()
        heading.stringValue=title;text.string=body;actionButton.title=button;actionButton.isEnabled=true
        self.action=action;successTitle=success;closesOnSuccess=closeOnSuccess;feedback.stringValue=note ?? "";feedback.isHidden=note == nil
        resizeToContent(width:360)
        text.scrollToBeginningOfDocument(nil)
    }
    private func resizeToContent(width:CGFloat) {
        let bodyWidth=max(100,width-36)
        let measured=ceil((text.string as NSString).boundingRect(with:NSSize(width:bodyWidth,height:100000),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:NSFont.systemFont(ofSize:13)]).height)+4
        bodyHeight.constant=min(144,max(28,measured))
        text.alignment=measured <= 40 ? .center : .left
        let errorHeight=feedback.isHidden ? 0 : 10+ceil((feedback.stringValue as NSString).boundingRect(with:NSSize(width:bodyWidth,height:1000),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:NSFont.systemFont(ofSize:12)]).height)
        window?.setContentSize(NSSize(width:width,height:96+bodyHeight.constant+errorHeight))
        window?.contentView?.layoutSubtreeIfNeeded()
    }
    func present() {
        guard let window else { return }
        if !window.isVisible { window.center() }
        if let screen=NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main {
            resizeToContent(width:min(360,screen.visibleFrame.width-24))
            var rect=window.frame;rect.size.width=min(rect.width,screen.visibleFrame.width-24);rect.size.height=min(rect.height,screen.visibleFrame.height-24)
            rect.origin.x=max(screen.visibleFrame.minX+12,min(rect.origin.x,screen.visibleFrame.maxX-rect.width-12));rect.origin.y=max(screen.visibleFrame.minY+12,min(rect.origin.y,screen.visibleFrame.maxY-rect.height-12));window.setFrame(rect,display:true)
        }
        window.orderFrontRegardless()
    }
    @objc private func invoke() {
        do {
            guard pendingClose == nil,actionButton.isEnabled,let action else { return }
            try action();actionButton.title=successTitle
            if closesOnSuccess {
                let expected=presentation
                pendingClose=Task { @MainActor [weak self] in
                    do { try await Task.sleep(nanoseconds:600_000_000) } catch { return }
                    guard let self,self.presentation == expected,!Task.isCancelled else { return }
                    self.window?.orderOut(nil)
                }
            }
        }
        catch { feedback.stringValue=(error as? ZiError)?.message ?? "操作未成功，请重试。";feedback.isHidden=false;resizeToContent(width:window?.frame.width ?? 360) }
    }
    @objc private func closePanel() { window?.orderOut(nil) }
    private func cancelPendingClose() { pendingClose?.cancel();pendingClose=nil;presentation=UUID() }
    override func close() { cancelPendingClose();super.close() }
}
