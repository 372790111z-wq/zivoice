import AppKit

final class RecordingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class HUDRoundButton: NSButton {
    var finish = false
    override func draw(_ dirtyRect: NSRect) {
        (finish ? NSColor(white: 0.95, alpha: 1) : NSColor(white: 0.26, alpha: 1)).setFill()
        NSBezierPath(ovalIn: bounds).fill()
        let path = NSBezierPath()
        if finish {
            // Filled Material check geometry, 16px inside the 24px round button.
            // NSButton is flipped; preserve SVG's downward y direction there.
            for (index, point) in [(9.0,16.17),(4.83,12.0),(3.41,13.41),(9.0,19.0),(21.0,7.0),(19.59,5.59)].enumerated() {
                let p = NSPoint(x: 4 + point.0 * 2 / 3, y: isFlipped ? 4 + point.1 * 2 / 3 : 20 - point.1 * 2 / 3)
                if index == 0 { path.move(to: p) } else { path.line(to: p) }
            }
            path.close(); NSColor.black.setFill(); path.fill()
        } else {
            path.lineWidth = 1.5; path.lineCapStyle = .round
            path.move(to: NSPoint(x: 8, y: 8)); path.line(to: NSPoint(x: 16, y: 16)); path.move(to: NSPoint(x: 8, y: 16)); path.line(to: NSPoint(x: 16, y: 8))
            NSColor.white.setStroke(); path.stroke()
        }
    }
}

final class RecordingHUD: NSView {
    let cancelButton = HUDRoundButton()
    let finishButton = HUDRoundButton()
    let processingBackground = NSView()
    let processingFill = CALayer()
    let processingSheen = CAGradientLayer()
    let label = NSTextField(labelWithString: "")
    private(set) var phase = "idle"
    private(set) var processingFraction: CGFloat = 0
    private(set) var levels = [Double](repeating: 0, count: 20)
    private(set) var displayLevels = [Double](repeating: 0, count: 10)
    private var waveMotion = [WaveformMotion](repeating: WaveformMotion(), count: 10)
    private var lastLevelUpdate: TimeInterval = 0
    private var heldLevel = 0.0
    private var peakUntil: TimeInterval = 0
    private var lastAnimationFrame: TimeInterval = 0
    private var animation: Timer?
    private var phaseStart = Date()
    var mode = "dictation"
    static func pillWidth(for phase: String) -> CGFloat { phase == "notice" ? 128 : phase == "recording" ? 116 : phase == "starting" ? 54 : 92 }
    static func processingLabel(for phase:String,mode:String="dictation") -> String? {
        ["processing_asr","processing_text","delivering"].contains(phase) ? "Thinking" : nil
    }
    // Equal visual milestones, not elapsed-time or token percentages:
    // preparation complete, recognition complete, text processing complete.
    static func processingMilestone(for phase:String) -> CGFloat? {
        switch phase {
        case "processing_asr":return 0.25
        case "processing_text":return 0.5
        case "delivering":return 0.75
        default:return nil
        }
    }
    static func pillHeight(for phase: String) -> CGFloat { phase == "starting" ? 12 : 34 }
    init(target: AnyObject, stop: Selector, cancel: Selector) {
        super.init(frame: NSRect(x: 0, y: 0, width: 140, height: 58))
        for button in [cancelButton, finishButton] {
            button.isBordered = false; button.title = ""; button.focusRingType = .none
            button.target = target; addSubview(button)
        }
        cancelButton.action = cancel; cancelButton.setAccessibilityLabel("取消录音"); cancelButton.toolTip = "取消录音"
        finishButton.finish = true; finishButton.action = stop; finishButton.setAccessibilityLabel("结束录音"); finishButton.toolTip = "结束并转写"
        label.font = .systemFont(ofSize: 14, weight: .medium); label.textColor = NSColor(white: 0.95, alpha: 1); label.alignment = .center
        processingBackground.wantsLayer=true
        processingBackground.layer?.cornerRadius=17
        processingBackground.layer?.masksToBounds=true
        processingFill.backgroundColor=NSColor(calibratedWhite:0.24,alpha:1).cgColor
        processingFill.anchorPoint=CGPoint(x:0,y:0.5)
        processingFill.masksToBounds=true
        processingSheen.colors=[NSColor.white.withAlphaComponent(0).cgColor,NSColor.white.withAlphaComponent(0.08).cgColor,NSColor.white.withAlphaComponent(0).cgColor]
        processingSheen.locations=[0,0.5,1]
        processingSheen.startPoint=CGPoint(x:0,y:0.5);processingSheen.endPoint=CGPoint(x:1,y:0.5)
        processingFill.addSublayer(processingSheen)
        processingBackground.layer?.addSublayer(processingFill)
        addSubview(processingBackground);addSubview(label)
        setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("ZiVoice 录入状态")
        update(phase: "idle", mode: "dictation")
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { animation?.invalidate() }
    func update(phase: String, mode: String) {
        let wasProcessing = Self.processingLabel(for:self.phase) != nil
        self.phase = phase; self.mode = mode
        if !wasProcessing || Self.processingLabel(for:phase) == nil { phaseStart = Date() }
        animation?.invalidate(); animation = nil
        let recording = phase == "recording"
        let processing = ["processing_asr","processing_text","delivering"].contains(phase)
        cancelButton.isHidden = !recording; finishButton.isHidden = !recording; label.isHidden = recording || phase == "starting" || phase == "idle"
        let oldFraction=processingFraction
        let oldWidth=wasProcessing ? (processingFill.presentation()?.bounds.width ?? processingFill.bounds.width) : 0
        processingBackground.isHidden = !processing
        if let milestone=Self.processingMilestone(for:phase) {
            processingFraction=wasProcessing ? max(processingFraction,milestone) : milestone
        } else {processingFraction=0}
        if !processing || !wasProcessing || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            processingFill.removeAllAnimations();processingSheen.removeAllAnimations()
        }
        needsLayout=true;layoutSubtreeIfNeeded()
        // The model value is an already completed milestone. Smooth only the
        // visible catch-up, starting at the presentation layer when interrupted.
        // A clipped subtle sheen signals activity during long backend waits;
        // it never grows the progress fraction or restarts at a stage boundary.
        if processing,!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,processingSheen.animation(forKey:"processing-sheen") == nil {
            let sheen=CABasicAnimation(keyPath:"transform.translation.x")
            sheen.fromValue = -30;sheen.toValue = Self.pillWidth(for:phase)+30
            sheen.duration=1.4;sheen.repeatCount = .infinity;sheen.beginTime=CACurrentMediaTime()
            sheen.timingFunction=CAMediaTimingFunction(name:.linear)
            processingSheen.add(sheen,forKey:"processing-sheen")
        }
        if processing,(!wasProcessing || processingFraction > oldFraction),!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fill=CABasicAnimation(keyPath:"bounds.size.width")
            fill.fromValue=oldWidth;fill.toValue=processingFill.bounds.width
            fill.duration=1.6;fill.beginTime=CACurrentMediaTime()
            fill.timingFunction=CAMediaTimingFunction(name:.easeOut)
            processingFill.add(fill,forKey:"milestone-fill")
        }
        label.font = .systemFont(ofSize:14,weight:.medium)
        label.textColor=NSColor(white:processing ? 0.65 : 0.95,alpha:1)
        label.stringValue = Self.processingLabel(for:phase,mode:mode) ?? ""
        setAccessibilityValue(["recording": "正在录音", "starting": "正在启动", "processing_asr": "正在识别", "processing_text": "正在处理文字", "delivering": "正在输入"][phase] ?? "就绪")
        if !recording { levels = Array(repeating: 0, count: 20); displayLevels = Array(repeating: 0, count: 10); waveMotion = Array(repeating: WaveformMotion(), count: 10); lastLevelUpdate = 0; heldLevel = 0; peakUntil = 0 }
        if phase == "recording" || phase == "starting" {
            lastAnimationFrame = ProcessInfo.processInfo.systemUptime
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                self.advanceWaveform(deltaTime: now - self.lastAnimationFrame, now: now)
                self.lastAnimationFrame = now
                if self.phase != "recording" { self.label.textColor = NSColor(white: 0.95, alpha: 0.55 + 0.4 * abs(sin(Date().timeIntervalSince(self.phaseStart) * 3))) }
                self.needsDisplay = true
            }
            animation = timer; RunLoop.main.add(timer, forMode: .common)
        }
        needsLayout = true; needsDisplay = true
    }
    func showNotice(_ text: String) {
        update(phase: "notice", mode: "dictation")
        label.stringValue = text; label.textColor = NSColor(white: 0.95, alpha: 1)
        setAccessibilityValue(text)
    }
    func updateLevel(_ level: Double, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard phase == "recording" else { return }
        let valid = level.isFinite ? min(1, max(0, level)) : 0
        if valid >= heldLevel || now >= peakUntil {
            heldLevel = valid; peakUntil = now + 0.06
        }
        levels.removeFirst(); levels.append(heldLevel); lastLevelUpdate = now; needsDisplay = true
    }
    func advanceWaveform(deltaTime: TimeInterval, now: TimeInterval) {
        let dt = min(0.05, max(0, deltaTime))
        for index in displayLevels.indices {
            let distance = max(0, abs(Double(index) - 4.5) - 0.5)
            let sample = levels[levels.count - 1 - Int(distance / 2)]
            let target = phase == "recording" && now - lastLevelUpdate <= 0.2 ? sample * (1 - distance * 0.10) : 0
            waveMotion[index].advance(target: target, deltaTime: dt)
            displayLevels[index] = waveMotion[index].value
        }
    }
    override func layout() {
        super.layout()
        let left = (bounds.width - Self.pillWidth(for: phase)) / 2
        cancelButton.frame = NSRect(x: left + 5, y: 17, width: 24, height: 24)
        finishButton.frame = NSRect(x: left + 87, y: 17, width: 24, height: 24)
        label.frame = NSRect(x: left + 4, y: 19, width: Self.pillWidth(for: phase) - 8, height: 20)
        processingBackground.frame=NSRect(x:left+0.5,y:12.5,width:Self.pillWidth(for:phase)-1,height:33)
        CATransaction.begin();CATransaction.setDisableActions(true)
        processingFill.position=CGPoint(x:0,y:processingBackground.bounds.height/2)
        processingFill.bounds=NSRect(x:0,y:0,width:processingBackground.bounds.width*processingFraction,height:processingBackground.bounds.height)
        processingSheen.frame=NSRect(x:0,y:0,width:30,height:processingBackground.bounds.height)
        CATransaction.commit()
    }
    override func draw(_ dirtyRect: NSRect) {
        let height = Self.pillHeight(for: phase)
        let pill = NSRect(x: (bounds.width - Self.pillWidth(for: phase)) / 2, y: 29 - height / 2, width: Self.pillWidth(for: phase), height: height)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow(); shadow.shadowColor = .black.withAlphaComponent(0.25); shadow.shadowBlurRadius = 10; shadow.shadowOffset = NSSize(width: 0, height: -3); shadow.set()
        NSColor.black.withAlphaComponent(phase == "starting" ? 0.5 : 1).setFill(); let shape = NSBezierPath(roundedRect: pill, xRadius: height / 2, yRadius: height / 2); shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSColor.white.withAlphaComponent(0.32).setStroke(); shape.lineWidth = 1; shape.stroke()
        if phase == "starting" {
            NSGraphicsContext.saveGraphicsState(); shape.addClip()
            let x = pill.minX - 20 + CGFloat(Date().timeIntervalSince(phaseStart).truncatingRemainder(dividingBy: 0.7) / 0.7) * (pill.width + 40)
            NSGradient(colors: [.clear, .white.withAlphaComponent(0.5), .clear])?.draw(in: NSRect(x: x, y: pill.minY, width: 20, height: height), angle: 0)
            NSGraphicsContext.restoreGraphicsState(); return
        }
        if mode == "translation" || mode == "command" {
            let tint = mode == "translation" ? NSColor.systemBlue : NSColor.systemGreen
            tint.withAlphaComponent(0.6).setStroke(); let rim = NSBezierPath(); rim.lineWidth = 2
            rim.move(to: NSPoint(x: pill.midX - 20, y: pill.maxY - 1)); rim.line(to: NSPoint(x: pill.midX + 20, y: pill.maxY - 1)); rim.stroke()
        }
        guard phase == "recording" else { return }
        NSColor.white.setFill()
        for (index, value) in displayLevels.enumerated() {
            let height = CGFloat(2 + value * 18)
            NSBezierPath(roundedRect: NSRect(x: pill.midX - 19 + CGFloat(index) * 4, y: pill.midY - height / 2, width: 2, height: height), xRadius: 1, yRadius: 1).fill()
        }
    }
}
