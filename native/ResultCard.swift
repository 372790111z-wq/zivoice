import AppKit

enum ResultCardPresentation {
    static func detached(mode: String, delivery: String) -> Bool {
        guard !["inserted","displayed"].contains(delivery) else { return false }
        return mode == "ask" || (["translation", "command"].contains(mode) && ["card", "unconfirmed"].contains(delivery))
    }
    static func status(_ record: VoiceRecord) -> String {
        if record.mode == "ask" { return "答案已生成 · 结果卡片" }
        if record.delivery == "unconfirmed" { return "已尝试输入，但未能确认。请先检查原输入框，避免重复粘贴。" }
        switch record.deliveryRun?.reason {
        case "not_editable": return "未自动输入：当前焦点不是可编辑输入框。可复制结果后自行粘贴。"
        case "selection_changed", "replacement_selection_changed": return "未自动输入：选区已变化。可复制结果后自行粘贴。"
        case "application_changed", "focused_element_changed": return "未自动输入：焦点已变化。可复制结果后自行粘贴。"
        default: return "未自动输入。结果已保存在历史中，可复制后自行粘贴。"
        }
    }
}

// A nonactivating panel never reopens/orders the main window or its settings.
// It contains only this result; closing it cannot discard a settings draft.
@MainActor final class ResultCard: NSWindowController {
    private let titleLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let modelLabel = NSTextField(wrappingLabelWithString: "")
    private let feedback = NSTextField(wrappingLabelWithString: "")
    private let resultText = NSTextView()
    private let rawText = NSTextView()
    private let rawScroll = NSScrollView()
    private let rawToggle = NSButton(checkboxWithTitle: "查看原始识别", target: nil, action: nil)
    private let copyButton = NSButton(title: "复制结果", target: nil, action: nil)
    private var copyResult: (() throws -> Void)?

    init() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 580, height: 440),
                            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "ZiVoice 结果"; panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 420, height: 340)
        panel.hidesOnDeactivate = false; panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.moveToActiveSpace]
        super.init(window: panel)
        let content = NSView(), stack = NSStackView()
        panel.contentView = content
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false; content.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20)])
        titleLabel.font = .systemFont(ofSize: 22, weight: .semibold)
        statusLabel.font = .systemFont(ofSize: 13)
        modelLabel.font = .systemFont(ofSize: 12); modelLabel.textColor = .secondaryLabelColor
        feedback.font = .systemFont(ofSize: 12); feedback.textColor = .secondaryLabelColor
        for label in [titleLabel, statusLabel, modelLabel] { stack.addArrangedSubview(label) }
        let finalScroll = NSScrollView()
        configureText(resultText, in: finalScroll); configureText(rawText, in: rawScroll)
        stack.addArrangedSubview(finalScroll)
        finalScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
        finalScroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        rawToggle.target = self; rawToggle.action = #selector(toggleRaw)
        stack.addArrangedSubview(rawToggle); stack.addArrangedSubview(rawScroll)
        rawScroll.heightAnchor.constraint(equalToConstant: 86).isActive = true; rawScroll.isHidden = true
        let footer = NSStackView(); footer.orientation = .horizontal; footer.spacing = 10
        copyButton.target = self; copyButton.action = #selector(copyClicked)
        let closeButton = NSButton(title: "关闭", target: self, action: #selector(closeClicked))
        closeButton.keyEquivalent = "\u{1b}"
        footer.addArrangedSubview(feedback); footer.addArrangedSubview(closeButton); footer.addArrangedSubview(copyButton)
        feedback.setContentHuggingPriority(.defaultLow, for: .horizontal)
        stack.addArrangedSubview(footer)
        for view in [statusLabel, modelLabel, finalScroll, rawScroll, footer] {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    private func configureText(_ text: NSTextView, in scroll: NSScrollView) {
        text.isEditable = false; text.isSelectable = true; text.isRichText = false
        text.font = .systemFont(ofSize: 15); text.textColor = .labelColor
        text.drawsBackground = false; text.textContainerInset = NSSize(width: 8, height: 8)
        text.isVerticallyResizable = true; text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]; text.textContainer?.widthTracksTextView = true
        text.minSize = .zero; text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        scroll.hasVerticalScroller = true; scroll.hasHorizontalScroller = false
        scroll.borderType = .bezelBorder; scroll.documentView = text
    }
    func configure(_ record: VoiceRecord, copy: @escaping () throws -> Void) {
        titleLabel.stringValue = ["ask":"问答结果", "translation":"翻译结果", "command":"改写结果"][record.mode] ?? "录入结果"
        window?.title = "ZiVoice · " + titleLabel.stringValue
        statusLabel.stringValue = ResultCardPresentation.status(record)
        if record.refinement?.status == "model_direct", let note = record.processingNote {
            statusLabel.stringValue += " " + note
        }
        let model = record.textRun?.reportedModel ?? record.textRun?.requestedModel ?? "模型未回报"
        let location = ["remote":"云端", "local":"本机"][record.textRun?.provider ?? ""] ?? "位置未记录"
        let elapsed = record.postStopElapsedMs.map { String(format: " · 停录到处理结束 %.2f 秒", Double($0)/1000) } ?? ""
        modelLabel.stringValue = model + " · " + location + elapsed
        let review=record.asrRun?.status == "review"
        rawToggle.title=review ? "查看带词典的首次识别" : "查看原始识别"
        rawToggle.isHidden=review && record.asrSourceText == nil
        if review {
            titleLabel.stringValue="识别待核对"; window?.title="ZiVoice · 识别待核对"
            statusLabel.stringValue=record.processingNote ?? "请核对识别内容。未自动输入。"
            modelLabel.stringValue=QwenASRModel.name + " · 本机"
        }
        resultText.string = record.finalText
        rawText.string = record.asrSourceText ?? record.rawText
        rawToggle.state = .off; rawScroll.isHidden = true
        feedback.stringValue = ""; copyResult = copy
        copyButton.isEnabled = (try? HistoryCopy.content(record)) != nil
        resultText.scrollToBeginningOfDocument(nil)
    }
    func present() {
        if window?.isVisible != true { window?.center() }
        window?.orderFrontRegardless()
    }
    @objc private func toggleRaw() { rawScroll.isHidden = rawToggle.state != .on }
    @objc private func copyClicked() {
        do { guard let copyResult else { throw ZiError("没有可复制的结果。") }; try copyResult(); feedback.stringValue = "已复制完整结果" }
        catch { feedback.stringValue = (error as? ZiError)?.message ?? "复制失败，结果仍在历史中。" }
    }
    @objc private func closeClicked() { close() }
}
