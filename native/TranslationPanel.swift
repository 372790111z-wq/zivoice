import AppKit

private final class TranslationWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var escape: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { escape?() }
}
private final class TranslationSurface: NSView {
    override var isFlipped: Bool { true }
}

@MainActor final class TranslationPanel: NSObject {
    private let panel = TranslationWindow(contentRect: NSRect(x:0,y:0,width:464,height:200),
        styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    var window: NSPanel { panel }
    private let root = TranslationSurface()
    private let body = NSTextView(), original = NSTextView()
    private let textScroll = NSScrollView(), sourceScroll = NSScrollView()
    private let mode = NSButton(), more = NSButton(), dismiss = NSButton()
    private let heading = NSTextField(labelWithString:"")
    private let languageIcon = NSImageView()
    private let toggle = NSButton(), copyRaw = NSButton(), copy = NSButton()
    private let chinese = NSButton(), english = NSButton()
    private let status = NSTextField(wrappingLabelWithString:"")
    private let detail = NSTextField(wrappingLabelWithString:"")
    private let feedback = NSTextField(wrappingLabelWithString:"")
    private let line = NSBox()
    private var expanded = false
    private var closing: Task<Void,Never>?
    private(set) var version = UUID()
    private var onCopy: ((Bool) throws -> Void)?
    private var onMode: ((String,String?) async throws -> Void)?
    private var choice: CheckedContinuation<String?,Never>?
    private var setting = Preferences()

    override init() {
        super.init()
        panel.isReleasedWhenClosed=false; panel.hidesOnDeactivate=false; panel.becomesKeyOnlyIfNeeded=true
        panel.isMovableByWindowBackground=true; panel.level = .floating
        panel.collectionBehavior=[.moveToActiveSpace]; panel.backgroundColor = .clear
        panel.isOpaque=false; panel.hasShadow=true; panel.appearance=NSAppearance(named:.darkAqua)
        panel.contentView=root
        panel.escape={ [weak self] in self?.close() }
        root.wantsLayer=true; root.layer?.cornerRadius=18
        root.layer?.backgroundColor=NSColor(calibratedWhite:0.135,alpha:1).cgColor
        root.layer?.borderColor=NSColor(white:1,alpha:0.2).cgColor; root.layer?.borderWidth=1
        for (text,scroll) in [(body,textScroll),(original,sourceScroll)] {
            text.isEditable=false; text.isSelectable=true; text.isRichText=false; text.drawsBackground=false
            text.isVerticallyResizable=true; text.isHorizontallyResizable=false; text.autoresizingMask=[.width]
            text.textContainer?.widthTracksTextView=true; text.textContainer?.lineFragmentPadding=0
            text.minSize = .zero; text.maxSize=NSSize(width:10000,height:CGFloat.greatestFiniteMagnitude)
            scroll.documentView=text; scroll.drawsBackground=false; scroll.borderType = .noBorder
            scroll.hasVerticalScroller=true; scroll.scrollerStyle = .overlay; scroll.autohidesScrollers=true
            root.addSubview(scroll)
        }
        languageIcon.image=NSImage(systemSymbolName:"translate",accessibilityDescription:"翻译") ?? NSImage(systemSymbolName:"globe",accessibilityDescription:"翻译")
        languageIcon.contentTintColor=NSColor(calibratedRed:0.67,green:0.75,blue:1,alpha:1)
        line.boxType = .separator
        for view in [languageIcon,line,heading,detail,feedback,status] as [NSView] { root.addSubview(view) }
        for label in [heading,detail,feedback,status] {
            label.font = .systemFont(ofSize:label === heading ? 13:12)
            label.textColor = .secondaryLabelColor
        }
        for (button,title,action) in [
            (mode,"自动互译 ⌄",#selector(openMode)), (more,"⋯",#selector(showDetails)), (dismiss,"×",#selector(close)),
            (toggle,"›  查看原文",#selector(toggleSource)), (copyRaw,"复制原文",#selector(copySource)),
            (copy,"复制译文",#selector(copyResult)), (chinese,"译为中文",#selector(chooseChinese)), (english,"译为英语",#selector(chooseEnglish))
        ] {
            button.title=title; button.target=self; button.action=action
            button.isBordered=false; button.font = .systemFont(ofSize:13,weight:.medium)
            root.addSubview(button)
        }
        for b in [copy,chinese,english] {
            b.wantsLayer=true; b.layer?.cornerRadius=9
            b.layer?.backgroundColor=NSColor(calibratedWhite:0.96,alpha:1).cgColor
            b.contentTintColor = .black
        }
        for b in [copy,copyRaw] {
            b.image=NSImage(systemSymbolName:"doc.on.doc",accessibilityDescription:nil)
            b.imagePosition = .imageLeading; b.imageHugsTitle=true
        }
        more.font = .systemFont(ofSize:20); dismiss.font = .systemFont(ofSize:20)
        dismiss.keyEquivalent="\u{1b}"; dismiss.setAccessibilityLabel("关闭翻译浮窗")
        more.setAccessibilityLabel("翻译详情"); more.toolTip="翻译详情"
        mode.toolTip="选择下一次翻译模式"
        toggle.alignment = .left; toggle.contentTintColor = .lightGray
        copyRaw.contentTintColor = .lightGray
        toggle.setAccessibilityIdentifier("zv-translation-source")
        copy.setAccessibilityIdentifier("zv-translation-copy")
        copyRaw.setAccessibilityIdentifier("zv-translation-copy-source")
        chinese.setAccessibilityIdentifier("zv-translation-zh")
        english.setAccessibilityIdentifier("zv-translation-en")
    }

    private func prepare(_ text:String, original source:String = "") {
        close()
        expanded=false; toggle.title="›  查看原文"; detail.isHidden=true
        feedback.stringValue=""; body.string=text; original.string=source
        copy.title="复制译文"; copy.isEnabled=true; copyRaw.isEnabled=true
    }
    func choose(_ text:String) async -> String? {
        prepare(text)
        heading.stringValue="请选择本次翻译方向"; status.stringValue="未确定主要语言，选择后仅显示译文。"
        root.setAccessibilityIdentifier("zv-translation-choice")
        let token=version
        return await withTaskCancellationHandler(operation:{
            await withCheckedContinuation { continuation in
                choice=continuation
                if Task.isCancelled { close() } else { present() }
            }
        },onCancel:{ [weak self] in Task { @MainActor in if self?.version == token { self?.close() } } })
    }
    private func finish(_ target:String?) {
        let pending=choice; choice=nil
        closing?.cancel(); closing=nil; version=UUID()
        panel.orderOut(nil); onCopy=nil; onMode=nil
        pending?.resume(returning:target)
    }
    // The shortcut tap runs on the main loop. Defer window changes and bind
    // Escape to the exact presentation, including when another app is key.
    func requestEscape() -> Bool {
        guard panel.isVisible else { return false }
        let token = version
        Task { @MainActor [weak self] in
            guard self?.version == token else { return }
            self?.close()
        }
        return true
    }
    @objc func close() { finish(nil) }
    @objc private func chooseChinese(){ finish(TranslationRoute.zh) }
    @objc private func chooseEnglish(){ finish(TranslationRoute.en) }

    func show(_ record: VoiceRecord, preferences: Preferences, copyAction:@escaping (Bool) throws -> Void,
              changeMode:@escaping (String,String?) async throws -> Void) {
        prepare(record.finalText,original:record.asrSourceText ?? record.rawText)
        setting=preferences; onCopy=copyAction; onMode=changeMode
        root.setAccessibilityIdentifier("zv-translation-result")
        let route=record.translation
        mode.title = route.map { $0.mode == "auto" ? "自动互译 ⌄" : "固定目标 ⌄" } ?? "翻译 ⌄"
        heading.stringValue=route?.title ?? ""
        if let run=record.textRun {
            let location=["remote":"云端","local":"本机"][run.provider] ?? "位置未知"
            detail.stringValue=(run.reportedModel ?? run.requestedModel)+" · "+location
        } else { detail.stringValue=route?.unchanged == true ? "与目标语言相同，未调用模型" : "未记录翻译模型" }
        if let ms=record.postStopElapsedMs { detail.stringValue+=String(format:" · 停录至完成 %.2f 秒",Double(ms)/1000) }
        if record.delivery == "unconfirmed" { status.stringValue="请先检查原输入框，避免重复粘贴。" }
        else if record.deliveryRun?.reason == "retry_preview" { status.stringValue=ApplicationController.recoveryWarning(record) ?? "重试结果，仅供复制" }
        else if route?.manual == true { status.stringValue="本次手动选择，未自动输入" }
        else {
            switch record.deliveryRun?.reason {
            case "no_target","not_editable": status.stringValue="未找到输入框，可手动粘贴"
            case "selection_changed","replacement_selection_changed":status.stringValue="选区已变化，未自动输入"
            case "application_changed","focused_element_changed":status.stringValue="焦点已变化，未自动输入"
            default:status.stringValue="未自动输入，可手动粘贴"
            }
        }
        if route?.unchanged == true { status.stringValue="原文已是目标语言。"+status.stringValue }
        present()
    }

    private func present() {
        layout(center:true); body.scrollToBeginningOfDocument(nil); original.scrollToBeginningOfDocument(nil)
        panel.orderFrontRegardless()
    }
    private func layout(center:Bool=false) {
        let screen=(center ? NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) : panel.screen) ?? NSScreen.main
        guard let bounds=screen?.visibleFrame else { return }
        let w=min(464,bounds.width-24), inner=w-42
        let asking=choice != nil
        var y:CGFloat=15
        func place(_ view:NSView,_ x:CGFloat,_ width:CGFloat,_ height:CGFloat) {
            view.frame=NSRect(x:x,y:y,width:width,height:height)
        }
        func label(_ field:NSTextField,_ width:CGFloat, minimum:CGFloat=0)->CGFloat {
            max(minimum,ceil(field.cell?.cellSize(forBounds:NSRect(x:0,y:0,width:width,height:1000)).height ?? 20))
        }
        func paragraph(_ view:NSTextView, _ scroll:NSScrollView, size:CGFloat, limit:CGFloat) {
            let style=NSMutableParagraphStyle(); style.lineSpacing=4
            let attrs:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:size),.paragraphStyle:style,
                .foregroundColor:view === body ? NSColor.white : NSColor.lightGray]
            let width=inner-10
            if !view.string.isEmpty {
                view.textStorage?.setAttributes(attrs,range:NSRange(location:0,length:view.string.utf16.count))
            }
            let height=ceil((view.string as NSString).boundingRect(with:NSSize(width:width,height:100000),
                options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:attrs).height)+6
            let shown=min(max(height,26),limit)
            place(scroll,21,inner,shown)
            view.setFrameSize(NSSize(width:width,height:max(height,shown)))
            view.textContainer?.widthTracksTextView=false
            view.textContainer?.containerSize=NSSize(width:width,height:CGFloat.greatestFiniteMagnitude)
            y+=shown+10
        }
        languageIcon.frame=NSRect(x:21,y:y+4,width:21,height:21)
        mode.isHidden=asking; more.isHidden=asking
        place(mode,45,83,28)
        let titleHeight = ceil(heading.intrinsicContentSize.height)
        place(heading,asking ? 49:137,w-(asking ? 100:223),titleHeight)
        heading.frame.origin.y += floor((28-titleHeight)/2)
        place(more,w-81,30,28); place(dismiss,w-47,30,28); y+=43
        if !detail.isHidden { let h=label(detail,inner);place(detail,21,inner,h); y+=h+10 }
        let space=max(130,bounds.height-340)
        paragraph(body,textScroll,size:body.string.count>140 ? 16:20,limit:min(286,space*0.64))
        toggle.isHidden=asking || original.string.isEmpty
        copyRaw.isHidden = !expanded; sourceScroll.isHidden = !expanded
        if !toggle.isHidden {
            place(toggle,20,110,28);place(copyRaw,w-116,95,28);y+=37
            if expanded { paragraph(original,sourceScroll,size:15,limit:min(156,space*0.36)) }
        }
        feedback.isHidden=feedback.stringValue.isEmpty
        if !feedback.isHidden { let h=label(feedback,inner);place(feedback,21,inner,h);y+=h+9 }
        place(line,21,inner,1); y+=14
        copy.isHidden=asking; chinese.isHidden = !asking; english.isHidden = !asking
        let statusWidth=asking ? inner:inner-122, h=label(status,statusWidth,minimum:18)
        place(status,21,statusWidth,h)
        if asking {
            y+=h+12;place(chinese,21,(inner-10)/2,34);place(english,26+inner/2,(inner-10)/2,34);y+=34
        } else {
            let rowHeight=max(34,h)
            status.frame.origin.y += floor((rowHeight-h)/2)
            place(copy,w-129,108,34)
            copy.frame.origin.y += floor((rowHeight-34)/2)
            y+=rowHeight
        }
        let height=y+15
        let x=center ? bounds.midX-w/2 : panel.frame.minX
        let bottom=center ? bounds.midY-height/2 : panel.frame.maxY-height
        panel.setFrame(NSRect(x:min(max(x,bounds.minX),bounds.maxX-w),y:min(max(bottom,bounds.minY),bounds.maxY-height),width:w,height:height),display:true)
    }
    @objc private func toggleSource(){expanded.toggle();toggle.title=expanded ? "⌄  收起原文":"›  查看原文";layout()}
    @objc private func showDetails(){detail.isHidden.toggle();layout()}
    @objc private func copySource(){performCopy(true)}
    @objc private func copyResult(){performCopy(false)}
    private func performCopy(_ raw:Bool) {
        guard closing == nil,let onCopy else {return}
        do {
            try onCopy(raw)
            feedback.stringValue=raw ? "原文已复制":""
            feedback.textColor = .secondaryLabelColor
            if !raw {
                copy.title="已复制";copy.isEnabled=false;copyRaw.isEnabled=false
                let token=version
                closing=Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds:600_000_000)
                    guard !Task.isCancelled,self?.version==token else {return}
                    self?.close()
                }
            }
        } catch { feedback.stringValue=(error as? ZiError)?.message ?? "复制失败，请重试。"; feedback.textColor = .systemOrange }
        layout()
    }
    @objc private func openMode() {
        let menu=NSMenu(title:"下次翻译")
        let title=menu.addItem(withTitle:"下次翻译",action:nil,keyEquivalent:"");title.isEnabled=false
        for target in [""]+setting.targetLanguages {
            let item=menu.addItem(withTitle:target.isEmpty ? "中英自动互译" : "固定译为"+TranslationRoute.name(target),action:#selector(selectMode(_:)),keyEquivalent:"")
            item.target=self; item.representedObject=target
            item.state=(setting.effectiveTranslationMode=="auto" ? target.isEmpty : setting.translationTarget==target) ? .on:.off
        }
        menu.popUp(positioning:nil,at:NSPoint(x:0,y:0),in:mode)
    }
    @objc func selectMode(_ sender:NSMenuItem) {
        guard let target=sender.representedObject as? String,let onMode else {return}
        let next=target.isEmpty ? "auto":"fixed", token=version
        Task { @MainActor [weak self] in
            guard let self,self.version==token else {return}
            do {
                try await onMode(next,target.isEmpty ? nil:target)
                guard self.version==token else {return}
                self.setting.translationMode=next
                if !target.isEmpty {self.setting.translationTarget=target}
                self.feedback.stringValue="下一句将使用"+sender.title
                self.feedback.textColor = .secondaryLabelColor
            } catch {
                guard self.version==token else {return}
                self.feedback.stringValue=(error as? ZiError)?.message ?? "设置未保存，请重试。"
                self.feedback.textColor = .systemOrange
            }
            self.layout()
        }
    }
}

extension ApplicationController {
    func presentTranslation(_ record: VoiceRecord) {
        let ticket = generation
        translationPanel.show(record,preferences:store.state.preferences,copyAction:{ [weak self] raw in
            guard let self, self.generation == ticket,
                  let saved=self.store.state.records.first(where:{$0.id==record.id}),
                  saved.finalText == record.finalText,
                  (saved.asrSourceText ?? saved.rawText) == (record.asrSourceText ?? record.rawText)
            else { throw ZiError("记录已变化，请从历史中重新查看。") }
            try HistoryCopy.writeTranslation(saved, original:raw)
        },changeMode:{ [weak self] mode,target in
            guard let self else {throw ZiError("窗口已关闭。")}
            let presentation = self.translationPanel.version
            let canChange = try await self.web.evaluateJavaScript("!editing && !settingsSaving") as? Bool
            guard canChange == true, self.phase == "idle", self.generation == ticket,
                  self.translationPanel.version == presentation, self.translationPanel.window.isVisible else {throw ZiError("设置正在更改或任务进行中，请稍后再切换。")}
            let previous=self.store.state.preferences
            var next=previous
            next.translationMode=mode
            if let target { next.translationTarget=target }
            guard next.validTranslationSettings else {throw ZiError("目标语言已变化，请在设置中重新选择。")}
            self.store.state.preferences=next
            do {try self.store.save()} catch {self.store.state.preferences=previous;throw error}
            self.broadcast()
        })
    }
}

extension HistoryCopy {
    static func writeTranslation(_ record:VoiceRecord, original:Bool, to board:NSPasteboard = .general) throws {
        guard record.mode == "translation", record.status == "completed", !record.deleted else {
            throw ZiError("记录不可用，请先恢复或重新查看。")
        }
        var snapshot=record
        if original {snapshot.finalText=record.asrSourceText ?? record.rawText}
        guard !snapshot.finalText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {throw ZiError("没有可复制的文字。")}
        try write(snapshot,to:board)
    }
}
