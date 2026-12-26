import Foundation

/// Isolated writing-style scenarios. Unknown applications and generic browsers
/// intentionally resolve to nil and never share or inherit another scenario.
enum StyleScenario: String, Codable, CaseIterable, Hashable {
    case chat
    case mail
    case document
    case assistant
    case developer

    var title: String {
        switch self {
        case .chat: return "聊天"
        case .mail: return "邮件"
        case .document: return "文档"
        case .assistant: return "AI 助手"
        case .developer: return "开发工具"
        }
    }

    var summary: String {
        switch self {
        case .chat: return "微信、飞书等即时聊天应用"
        case .mail: return "邮件客户端"
        case .document: return "文档与笔记编辑器"
        case .assistant: return "AI 助手客户端"
        case .developer: return "Codex、T3 Code、WorkBuddy、Antigravity 等"
        }
    }

    private static let exactBundleMap: [String: StyleScenario] = [
        // Chat
        "com.tencent.xinwechat": .chat,
        "com.electron.lark": .chat,
        "com.bytedance.lark": .chat,
        "com.larksuite.larkapp": .chat,
        "com.alibaba.dingtalkmac": .chat,
        "com.tencent.weworkmac": .chat,
        "com.tencent.qq": .chat,
        "com.tinyspeck.slackmacgap": .chat,
        "com.apple.mobilesms": .chat,
        "ru.keepcoder.telegram": .chat,
        "com.hnc.discord": .chat,
        // Mail
        "com.apple.mail": .mail,
        "com.microsoft.outlook": .mail,
        "com.readdle.smartemail-mac": .mail,
        "com.readdle.sparkdesktop": .mail,
        "com.freron.mailmate": .mail,
        "org.mozilla.thunderbird": .mail,
        "com.tencent.foxmail": .mail,
        // Document
        "com.apple.iwork.pages": .document,
        "com.apple.notes": .document,
        "com.apple.textedit": .document,
        "com.microsoft.word": .document,
        "notion.id": .document,
        "md.obsidian": .document,
        "abnerworks.typora": .document,
        "net.shinyfrog.bear": .document,
        "com.kingsoft.wpsoffice.mac": .document,
        "com.ulyssesapp.mac": .document,
        // AI Assistant
        "com.openai.chat": .assistant,
        "com.anthropic.claudefordesktop": .assistant,
        "com.bytedance.doubao": .assistant,
        "com.perplexity.perplexity": .assistant,
        "com.poe.electron": .assistant,
        // Developer Tools
        "com.openai.codex": .developer,
        "dev.zcode.app": .developer,
        "com.t3tools.t3code": .developer,
        "com.tencent.workbuddy.mac": .developer,
        "com.google.antigravity": .developer,
        "com.microsoft.vscode": .developer,
        "com.microsoft.vscodeinsiders": .developer,
        "com.todesktop.230313mzl4w4u92": .developer,
        "com.exafunction.windsurf": .developer,
        "dev.zed.zed": .developer,
        "com.apple.dt.xcode": .developer,
        "com.apple.terminal": .developer,
        "com.googlecode.iterm2": .developer,
        "dev.warp.warp-stable": .developer,
        "com.mitchellh.ghostty": .developer,
        "com.sublimetext.4": .developer
    ]

    static var portableApplications:[String] { Array(exactBundleMap.keys) }
    static func resolve(bundleIdentifier: String?) -> StyleScenario? {
        guard let raw = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        let normalized = raw.lowercased()
        if normalized == "unknown" { return nil }
        if let mapped = exactBundleMap[normalized] { return mapped }
        if normalized.hasPrefix("com.jetbrains.") { return .developer }
        return nil
    }
}

/// Supported verifiable writing-style preference dimensions.
enum StyleDimension: String, Codable, CaseIterable, Hashable {
    case brevity, wording
    case requestTone = "request_tone"
    case trailingPeriod = "trailing_period"
    case sentenceLineBreak = "sentence_line_break"

    var title: String {
        switch self {
        case .brevity: return "请求精简"
        case .wording: return "查看用词"
        case .requestTone: return "请求开头"
        case .trailingPeriod: return "陈述句末句号"
        case .sentenceLineBreak: return "相邻句换行"
        }
    }

    var directions: (StyleDirection, StyleDirection) {
        switch self {
        case .brevity: return (.brief, .expanded)
        case .wording: return (.look, .takeLook)
        case .requestTone: return (.polite, .concise)
        case .trailingPeriod: return (.keepPeriod, .omitPeriod)
        case .sentenceLineBreak: return (.breakLine, .singleLine)
        }
    }

    func contains(_ direction: StyleDirection) -> Bool {
        let pair = directions
        return direction == pair.0 || direction == pair.1
    }
}

/// Verifiable direction within one of the supported dimensions.
enum StyleDirection: String, Codable, CaseIterable, Hashable {
    case brief, expanded, look, takeLook
    case polite = "polite"
    case concise = "concise"
    case keepPeriod = "keep_period"
    case omitPeriod = "omit_period"
    case breakLine = "break_line"
    case singleLine = "single_line"

    var dimension: StyleDimension {
        switch self {
        case .brief, .expanded: return .brevity
        case .look, .takeLook: return .wording
        case .polite, .concise: return .requestTone
        case .keepPeriod, .omitPeriod: return .trailingPeriod
        case .breakLine, .singleLine: return .sentenceLineBreak
        }
    }

    var title: String {
        switch self {
        case .brief: return "请你"
        case .expanded: return "我想请你"
        case .look: return "看看"
        case .takeLook: return "看一下"
        case .polite: return "礼貌开头（请帮我）"
        case .concise: return "简洁开头（请）"
        case .keepPeriod: return "保留句末句号"
        case .omitPeriod: return "省略句末句号"
        case .breakLine: return "相邻完整句换行"
        case .singleLine: return "相邻完整句同行"
        }
    }
}

/// Single uniquely attributable style edit extracted from a stable user correction.
struct StyleSignal: Codable, Equatable {
    let dimension: StyleDimension
    let direction: StyleDirection
}

/// Persisted per-dimension bounded statistics. Never stores text, snapshots,
/// URLs, window titles, or keystrokes.
struct StyleDimensionRecord: Codable, Equatable {
    var recent: [StyleDirection] = []
    var total: Int = 0
}

struct StyleScenarioRecord: Codable, Equatable {
    var dimensions: [String: StyleDimensionRecord] = [:]

    // Old builds decode every enum in dimensions. Keep new values in a
    // separate optional field so downgrading never breaks the state file.
    var extra: [String: StyleDimensionRecord]?
    func record(for dimension: StyleDimension) -> StyleDimensionRecord {
        (dimension == .brevity || dimension == .wording ? extra : dimensions)?[dimension.rawValue] ?? StyleDimensionRecord()
    }
}

/// Persisted on-device profile containing only bounded scenario/dimension/direction counts.
struct LocalStyleProfile: Codable, Equatable {
    static let windowSize = 5
    static let activationThreshold = 3

    var version: Int = 1
    var scenarios: [String: StyleScenarioRecord] = [:]

    mutating func record(scenario: StyleScenario, dimension: StyleDimension, direction: StyleDirection) {
        guard dimension.contains(direction) else { return }
        var scenarioRecord = scenarios[scenario.rawValue] ?? StyleScenarioRecord()
        var dimRecord = scenarioRecord.record(for: dimension)
        dimRecord.recent.append(direction)
        if dimRecord.recent.count > Self.windowSize {
            dimRecord.recent = Array(dimRecord.recent.suffix(Self.windowSize))
        }
        dimRecord.total += 1
        if dimension == .brevity || dimension == .wording {
            var extra = scenarioRecord.extra ?? [:]
            extra[dimension.rawValue] = dimRecord
            scenarioRecord.extra = extra
        } else {
            scenarioRecord.dimensions[dimension.rawValue] = dimRecord
        }
        scenarios[scenario.rawValue] = scenarioRecord
    }

    func activeDirection(scenario: StyleScenario, dimension: StyleDimension) -> StyleDirection? {
        evaluation(scenario: scenario, dimension: dimension).activeDirection
    }

    func evaluation(scenario: StyleScenario, dimension: StyleDimension) -> StyleDimensionEvaluation {
        let dimRecord = scenarios[scenario.rawValue]?.record(for: dimension) ?? StyleDimensionRecord()
        let pair = dimension.directions
        let validRecent = dimRecord.recent.filter { dimension.contains($0) }.suffix(Self.windowSize)
        let firstCount = validRecent.filter { $0 == pair.0 }.count
        let secondCount = validRecent.filter { $0 == pair.1 }.count
        let windowCount = firstCount + secondCount

        let majorityDirection: StyleDirection?
        let majorityCount: Int
        let tied: Bool
        if firstCount == secondCount {
            majorityDirection = nil
            majorityCount = 0
            tied = firstCount > 0
        } else if firstCount > secondCount {
            majorityDirection = pair.0
            majorityCount = firstCount
            tied = false
        } else {
            majorityDirection = pair.1
            majorityCount = secondCount
            tied = false
        }

        let progress = tied || majorityCount == 0
            ? 0.0
            : min(100.0, (Double(majorityCount) / Double(Self.activationThreshold)) * 100.0)
        let activeDirection: StyleDirection? = (majorityCount >= Self.activationThreshold) ? majorityDirection : nil
        let learningDirection: StyleDirection? = (majorityCount > 0 && majorityCount < Self.activationThreshold) ? majorityDirection : nil

        return StyleDimensionEvaluation(
            dimension: dimension,
            totalCorrections: dimRecord.total,
            windowCount: windowCount,
            majorityDirection: majorityDirection,
            majorityCount: majorityCount,
            tied: tied,
            progress: progress,
            activeDirection: activeDirection,
            learningDirection: learningDirection
        )
    }

    var isEmpty: Bool {
        scenarios.values.allSatisfy { sc in
            sc.dimensions.values.allSatisfy { $0.total == 0 && $0.recent.isEmpty }
        }
    }
}

struct StyleDimensionEvaluation: Equatable {
    let dimension: StyleDimension
    let totalCorrections: Int
    let windowCount: Int
    let majorityDirection: StyleDirection?
    let majorityCount: Int
    let tied: Bool
    let progress: Double
    let activeDirection: StyleDirection?
    let learningDirection: StyleDirection?
}

struct StyleAppliedRule: Codable, Equatable {
    let dimension: StyleDimension
    let direction: StyleDirection
}

struct StyleApplyResult: Equatable {
    let text: String
    let scenario: StyleScenario
    let applied: [StyleAppliedRule]

    var changed: Bool { !applied.isEmpty }
}

/// Structured report exported to the UI and directly verifiable in unit tests.
struct StyleDimensionReport: Codable, Equatable {
    let id: String
    let title: String
    let totalCorrections: Int
    let windowCount: Int
    let majorityCount: Int
    let threshold: Int
    let tied: Bool
    let progress: Double
    let progressText: String
    let activeDirection: String?
    let activeTitle: String?
    let learningDirection: String?
    let learningTitle: String?
}

struct StyleScenarioReport: Codable, Equatable {
    let id: String
    let title: String
    let summary: String
    let hasData: Bool
    let corrections: Int
    let progress: Double?
    let progressText: String
    let activePreferences: [String]
    let learningDirections: [String]
    let dimensions: [StyleDimensionReport]
}

struct StyleReport: Codable, Equatable {
    let enabled: Bool
    let recordedScenarioCount: Int
    let totalCorrections: Int
    let activePreferenceCount: Int
    let overallProgress: Double?
    let overallProgressText: String
    let scenarios: [StyleScenarioReport]
}

/// Pure Foundation local style engine. Both observation and application enforce
/// identical strict safety guards for bounded Chinese and mixed-language prose.
enum LocalStyleEngine {
    static let maxTextLength = 1200
    static let minHanCount = 2

    private static let allowedCharsPattern = #"^[\p{Script=Han}A-Za-z ，。、；？！\n]+$"#
    private static let hanPattern = #"\p{Script=Han}"#

    // Protects negation, conditionals, numbers/amounts, time/dates, quotes/reported
    // speech, code/URLs, verbatim requests, lists, and explicit self-corrections.
    private static let localPatterns: [String] = [
        // Negation
        #"不|没|别|非|勿|否|未|无|休|莫|绝|禁止|取消|停止"#,
        // Digits, currency, amounts, and Chinese numerals (allowing everyday idioms 一下/一起/一致/一般/一样)
        #"[0-9０-９¥$€£￥%]|[零〇二两三四五六七八九十百千万亿]|一(?!(?:下|起|致|般|样|遍))|元|(?<!这|那)块|角|分钱|毛|美元|人民币|港币|欧元|日元|英镑|金额|付款|转账|退款|报价|预算|折扣|百分比"#,
        // Time and dates
        #"今天|明天|昨天|后天|前天|大后天|大前天|今日|明日|昨日|前日|后日|次日|当日|每天|每日|改天|今晚|明晚|昨晚|今早|明早|昨早|今晨|明晨|昨晨|今夜|明夜|昨夜|上午|下午|中午|晚上|凌晨|傍晚|深夜|清晨|早间|午间|晚间|夜间|半夜|星期|礼拜|本周|上周|下周|这周|每周|当周|周[一二三四五六日天末]|周初|周中|本月|上月|下月|这个月|上个月|下个月|每月|当月|月初|月中|月底|月末|今年|明年|去年|前年|后年|当年|每年|年初|年中|年底|年末|季度|上季度|下季度|本季度|小时|分钟|秒钟|日期|截止|之前|之后|以内|以前|以后|点钟|点半|几点|时刻|定时|准时|届时|稍后|晚点|晚些|待会|等会"#,
    ]
    private static let sharedPatterns: [String] = [
        #"\b(?:not|no|never|without|unless|if|except|don't|cannot|cancel|must|only)\b"#,
        // Conditionals
        #"如果|要是|假如|假使|假若|假定|假设|倘若|倘使|如若|设若|若是|若|只要|只有|除非|否则|万一|一旦|哪怕|即便|即使|纵然|纵使|前提|条件|的话|有空再|方便时再|有时间再|回头再|改天再|稍后再|晚点再|如遇|如需|如有|如无|视情况|看情况"#,
        // Quotes and reported speech
        #"[“”‘’「」『』《》〈〉"']|原话|原文|引文|引用|客户说|对方说|他说|她说|老板说|同事说|回复说|表示|提到|写道|问道|说道"#,
        // Code and URLs
        #"https?://|www\.|mailto:|ftp://|[`{}\[\]<>\\/=+\*&|^~$@#_:]|代码|函数|脚本|命令|报错|源码|变量|接口"#,
        // Verbatim requests
        #"逐字|原样|原封不动|一字不|照录|按原文|保持原样|原文输出|原句"#,
        // Lists and structured cues
        #"第一|第二|第三|首先|其次|再次|最后|清单|列表|如下|以下|："#,
        // Explicit spoken self-corrections
        #"不对|改成|说错|更正|应该是|改为|重说|换个说法|算了|我是说|打错"#,
    ]
    private static let protectedPatterns = localPatterns + sharedPatterns

    private static let allowedRequestTailVerbs: [String] = [
        "整理", "发送", "打印", "检查", "核对", "核实", "确认", "更新",
        "查看", "修改", "转发", "总结", "梳理", "查找", "翻译", "润色",
        "准备", "看看", "汇总", "校对", "补充", "改写", "起草", "导出",
        "同步", "归档", "记录", "保存", "安排", "处理", "跟进", "调整",
        "优化", "看一下", "查一下", "改一下", "写一下", "发一下"
    ]

    private static let interrogativePattern =
        #"哪里|哪儿|哪个|哪些|哪位|哪边|哪天|哪年|哪会|哪能|哪有|哪来|哪项|哪条|哪页|哪份|哪家|去哪|在哪|到哪|从哪|往哪|选哪|看哪|是哪|什么|啥|怎么|怎样|如何|为何|为什么|干嘛|干吗|谁|几点|几个|几天|几次|几年|几月|几号|几时|几分|几岁|几份|几项|几条|几页|几件|几周|几步|几家|几处|几位|多少|多久|多远|多大|多长|多高|多晚|多早|难道|究竟|到底|是不是|能不能|要不要|会不会|有没有|行不行|好不好|对不对|是否|(.)[不没]\1"#

    private static let trailingQuestionParticles: Set<Character> = ["吗", "呢", "么"]
    private static let sentenceEndPunctuation: Set<Character> = ["。", "！", "？"]
    private static let prosePunctuation: Set<Character> = ["，", "。", "、", "；", "？", "！", "\n"]

    /// Detects protected semantics even on unpunctuated raw ASR transcripts.
    static func hasProtectedContent(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        for pattern in protectedPatterns {
            if text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                return true
            }
        }
        return false
    }

    /// Strict gate shared by both learning and application.
    static func isSafeCandidate(_ text: String) -> Bool {
        guard !text.isEmpty,
              text.count >= minHanCount,
              text.count <= maxTextLength,
              text == text.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.contains("\n\n"),
              !text.contains("\r"),
              !text.contains("\t") else { return false }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        guard lines.count <= 24, lines.allSatisfy({ !$0.isEmpty }) else { return false }

        guard text.range(of: allowedCharsPattern, options: .regularExpression) != nil else { return false }
        guard hanCount(in: text) >= minHanCount else { return false }
        guard !hasProtectedContent(text) else { return false }
        return true
    }

    static func canObserve(level: String?, modelStatus: String?, refinement: String?, corrected: Bool) -> Bool {
        guard modelStatus == "success", !corrected, level == "natural" || level == "written" else { return false }
        return refinement == "model_direct" || refinement == "success"
    }

    // Only allow an exact, reversible substitution at the beginning of
    // a request. No free text from an editor ever becomes a prompt.
    private static func phraseEdit(_ text: String, toward direction: StyleDirection) -> String? {
        guard !text.contains("？"), text.range(of: interrogativePattern, options: .regularExpression) == nil else { return nil }
        switch direction {
        case .brief, .expanded:
            let from = direction == .brief ? "我想请你" : "请你"
            guard text.hasPrefix(from) else { return nil }
            let rest = String(text.dropFirst(from.count))
            guard isValidRequestTail(rest) else { return nil }
            return (direction == .brief ? "请你" : "我想请你") + rest
        case .look, .takeLook:
            let from = direction == .look ? "看一下" : "看看"
            for prefix in ["请帮我", "帮我", "麻烦你", "请你", "请", ""] where text.hasPrefix(prefix + from) {
                let rest = String(text.dropFirst(prefix.count + from.count))
                guard hanCount(in: rest) >= 2, !rest.hasPrefix("下"), !rest.hasPrefix("看") else { return nil }
                return prefix + (direction == .look ? "看看" : "看一下") + rest
            }
            return nil
        default: return nil
        }
    }

    private static func detectPhrase(before: String, after: String) -> StyleSignal? {
        for direction: StyleDirection in [.brief, .expanded, .look, .takeLook] {
            if phraseEdit(before, toward: direction) == after {
                return StyleSignal(dimension: direction.dimension, direction: direction)
            }
        }
        return nil
    }

    // Keep a protected sentence out of learning. Only a separate sentence
    // witnessed in the raw transcript may contribute a style-only edit.
    private static func parts(_ text: String) -> [String] {
        var result = [String](), line = ""
        for ch in text {
            line.append(ch)
            if sentenceEndPunctuation.contains(ch) {
                result.append(line)
                line = ""
            }
        }
        if !line.isEmpty { result.append(line) }
        return result
    }

    private static func separable(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= maxTextLength,
              text.range(of: #"^[\p{Script=Han}A-Za-z0-9 ，。、；？！\n]+$"#, options: .regularExpression) != nil else { return false }
        // Reported speech, instructions to preserve wording, conditions,
        // lists and code can span sentences and are not separable.
        return !sharedPatterns.contains { pattern in
            return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }

    // Before dispatch check only bounded input, never the words or subject.
    // Field identity, consent and scene are checked separately by the caller.
    static func canWatch(raw: String, delivered: String) -> Bool {
        [raw, delivered].allSatisfy { value in
            !value.isEmpty && value.utf16.count <= 4 * maxTextLength &&
            value.count <= maxTextLength && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static func isolatedEdit(before: String, after: String, raw: String) -> StyleSignal? {
        guard separable(raw), separable(before), separable(after) else { return nil }
        let a = parts(before), b = parts(after)
        guard a.count > 1, a.count == b.count else { return nil }
        let changed = a.indices.filter { a[$0] != b[$0] }
        guard changed.count == 1, let i = changed.first,
              parts(raw) == a, isSafeCandidate(a[i]), isSafeCandidate(b[i]) else { return nil }
        return observe(before: a[i], after: b[i])
    }

    // Only fixed, relevant directions may reach B3. Never put an editor
    // snapshot, an example edit, or a bundle identifier in the prompt.
    static func hints(for text: String, profile: LocalStyleProfile, scenario: StyleScenario) -> [StyleDirection] {
        guard isSafeCandidate(text), !text.contains("？"), !text.contains("！"),
              text.range(of: #"吗|呢|吧|嗯|呃|或许|可能|大概|好像|应该|似乎|据说|听说"#, options: .regularExpression) == nil,
              text.range(of: interrogativePattern, options: .regularExpression) == nil else { return [] }
        return StyleDimension.allCases.compactMap { dimension in
            guard let direction = profile.activeDirection(scenario: scenario, dimension: dimension) else { return nil }
            switch dimension {
            case .brevity, .wording:
                guard phraseEdit(text, toward: direction) != nil else { return nil }
            case .requestTone:
                guard !text.contains("？"), !text.contains("吗"), !text.contains("呢"),
                      text.range(of: interrogativePattern, options: .regularExpression) == nil,
                      text.hasPrefix("请"), applyRequestTone(text, direction: direction) != text else { return nil }
            case .sentenceLineBreak:
                guard splitAdjacentSentences(text) != nil else { return nil }
            case .trailingPeriod:
                let core = text.hasSuffix("。") ? String(text.dropLast()) : text
                guard isDeclarativeCore(core) else { return nil }
            }
            return direction
        }
    }

    // Compare a Markdown hard break like a newline only in style detection.
    // Keep the actual model output and the verified field boundaries intact.
    static func observationText(_ text: String) -> String {
        text.replacingOccurrences(of: "。  \n", with: "。\n")
    }

    // Derive a single reversible change before classifying its context. No
    // content from the field may become part of the preference or the hint.
    private static func exactChange(_ before: String, _ after: String) -> StyleSignal? {
        let matches = [
            detectPhrase(before: before, after: after),
            detectRequestTone(before: before, after: after),
            detectTrailingPeriod(before: before, after: after),
            detectSentenceLineBreak(before: before, after: after)
        ].compactMap { $0 }
        return matches.count == 1 ? matches[0] : nil
    }

    // In a protected sentence require literal source evidence. Only the
    // trailing full stop or a fixed request opening may differ. Everything
    // else (including negation, time, amounts and names) must be identical.
    private static func witnessedChange(_ change: StyleSignal, raw: String, before: String, after: String) -> Bool {
        guard raw == before, separable(before), separable(after),
              [before,after].allSatisfy({ value in
                  value == value.trimmingCharacters(in: .whitespacesAndNewlines) &&
                  !value.contains("\n") && hanCount(in: value) >= minHanCount
              }),
              !before.contains("？"), !before.contains("！"),
              before.range(of: interrogativePattern, options: .regularExpression) == nil,
              before.range(of: #"吗|呢|吧|嗯|呃|或许|可能|大概|好像|应该|似乎|据说|听说"#,
                           options: .regularExpression) == nil else { return false }
        switch change.dimension {
        case .trailingPeriod:
            return applyTrailingPeriod(before, direction: change.direction) == after
        case .requestTone, .brevity:
            guard parts(before).count == 1, !before.contains("，"), !before.contains("；"),
                  !before.contains("、"), !before.contains("不要"), !before.contains("禁止"),
                  !before.contains("取消"), !before.contains("停止") else { return false }
            return change.dimension == .requestTone
                ? applyRequestTone(before, direction: change.direction) == after
                : phraseEdit(before, toward: change.direction) == after
        default: return false
        }
    }

    static func observe(before: String, after: String, rawText: String? = nil) -> StyleSignal? {
        guard canWatch(raw: before, delivered: after), before != after else { return nil }
        let original = before, edit = after
        let before = observationText(before), after = observationText(after)
        guard before != after else { return nil }
        let change = exactChange(before, after)
        if isSafeCandidate(before), isSafeCandidate(after), rawText.map(isSafeCandidate) ?? true {
            return change
        }
        // Never combine normalization and a protected edit into one signal.
        guard let raw = rawText, original == before, edit == after,
              canWatch(raw: raw, delivered: before) else { return nil }
        if let change, witnessedChange(change, raw: raw, before: before, after: after) {
            return change
        }
        return isolatedEdit(before: before, after: after, raw: raw)
    }

    /// Applies active scenario preferences locally with identical strict safety rules.
    static func apply(text: String, profile: LocalStyleProfile, scenario: StyleScenario, rawText: String? = nil) -> StyleApplyResult {
        if let rawText, hasProtectedContent(rawText) {
            return StyleApplyResult(text: text, scenario: scenario, applied: [])
        }
        guard isSafeCandidate(text) else {
            return StyleApplyResult(text: text, scenario: scenario, applied: [])
        }

        var current = text
        var applied: [StyleAppliedRule] = []

        if let tone = profile.activeDirection(scenario: scenario, dimension: .requestTone) {
            let next = applyRequestTone(current, direction: tone)
            if next != current {
                current = next
                applied.append(StyleAppliedRule(dimension: .requestTone, direction: tone))
            }
        }

        if let lineBreak = profile.activeDirection(scenario: scenario, dimension: .sentenceLineBreak) {
            let next = applySentenceLineBreak(current, direction: lineBreak)
            if next != current {
                current = next
                applied.append(StyleAppliedRule(dimension: .sentenceLineBreak, direction: lineBreak))
            }
        }

        if let period = profile.activeDirection(scenario: scenario, dimension: .trailingPeriod) {
            let next = applyTrailingPeriod(current, direction: period)
            if next != current {
                current = next
                applied.append(StyleAppliedRule(dimension: .trailingPeriod, direction: period))
            }
        }

        guard isSafeCandidate(current) else {
            return StyleApplyResult(text: text, scenario: scenario, applied: [])
        }
        return StyleApplyResult(text: current, scenario: scenario, applied: applied)
    }

    /// Computes canonical learning-progress statistics for Home and Settings reports.
    static func report(profile: LocalStyleProfile, enabled: Bool) -> StyleReport {
        var scenarioReports: [StyleScenarioReport] = []
        var recordedProgressSum = 0.0
        var recordedScenarioCount = 0
        var totalCorrections = 0
        var activePreferenceCount = 0

        for scenario in StyleScenario.allCases {
            let evaluations = StyleDimension.allCases.map { profile.evaluation(scenario: scenario, dimension: $0) }
            let corrections = evaluations.reduce(0) { $0 + $1.totalCorrections }
            let hasData = corrections > 0

            let dimensionReports: [StyleDimensionReport] = evaluations.map { eval in
                let hasDimData = eval.totalCorrections > 0 || eval.windowCount > 0
                return StyleDimensionReport(
                    id: eval.dimension.rawValue,
                    title: eval.dimension.title,
                    totalCorrections: eval.totalCorrections,
                    windowCount: eval.windowCount,
                    majorityCount: eval.majorityCount,
                    threshold: LocalStyleProfile.activationThreshold,
                    tied: eval.tied,
                    progress: eval.progress,
                    progressText: hasDimData ? formatPercent(eval.progress) : "—",
                    activeDirection: eval.activeDirection?.rawValue,
                    activeTitle: eval.activeDirection?.title,
                    learningDirection: eval.learningDirection?.rawValue,
                    learningTitle: eval.learningDirection?.title
                )
            }

            let activePreferences = evaluations.compactMap { eval -> String? in
                guard let dir = eval.activeDirection else { return nil }
                return "\(eval.dimension.title)：\(dir.title)"
            }
            let learningDirections = evaluations.compactMap { eval -> String? in
                if let dir = eval.learningDirection {
                    return "\(eval.dimension.title)：倾向\(dir.title)（\(eval.majorityCount)/\(LocalStyleProfile.activationThreshold)）"
                }
                if eval.tied {
                    return "\(eval.dimension.title)：正反方向拉平，暂不应用"
                }
                return nil
            }

            let scenarioProgress: Double?
            if hasData {
                let avg = evaluations.reduce(0.0) { $0 + $1.progress } / Double(StyleDimension.allCases.count)
                scenarioProgress = avg
                recordedProgressSum += avg
                recordedScenarioCount += 1
                totalCorrections += corrections
                activePreferenceCount += activePreferences.count
            } else {
                scenarioProgress = nil
            }

            scenarioReports.append(StyleScenarioReport(
                id: scenario.rawValue,
                title: scenario.title,
                summary: scenario.summary,
                hasData: hasData,
                corrections: corrections,
                progress: scenarioProgress,
                progressText: scenarioProgress.map(formatPercent) ?? "—",
                activePreferences: activePreferences,
                learningDirections: learningDirections,
                dimensions: dimensionReports
            ))
        }

        let overallProgress: Double? = recordedScenarioCount > 0
            ? recordedProgressSum / Double(recordedScenarioCount)
            : nil

        return StyleReport(
            enabled: enabled,
            recordedScenarioCount: recordedScenarioCount,
            totalCorrections: totalCorrections,
            activePreferenceCount: enabled ? activePreferenceCount : 0,
            overallProgress: overallProgress,
            overallProgressText: overallProgress.map(formatPercent) ?? "—",
            scenarios: scenarioReports
        )
    }

    static func formatPercent(_ value: Double) -> String {
        let clamped = max(0.0, min(100.0, value))
        let rounded = (clamped * 10.0).rounded() / 10.0
        return String(format: "%.1f%%", rounded)
    }

    // MARK: - Dimension 1: Request Tone ("请帮我" <-> "请")

    private static func isValidRequestTail(_ tail: String) -> Bool {
        guard let first = tail.first, isHan(first) else { return false }
        guard hanCount(in: tail) >= 2 else { return false }
        guard !tail.contains("？"), !tail.contains("！") else { return false }
        guard !tail.contains("我") else { return false }
        return allowedRequestTailVerbs.contains(where: { tail.hasPrefix($0) })
    }

    private static func detectRequestTone(before: String, after: String) -> StyleSignal? {
        if before.hasPrefix("请帮我"), after.hasPrefix("请"), !after.hasPrefix("请帮我") {
            let tailBefore = String(before.dropFirst(3))
            let tailAfter = String(after.dropFirst(1))
            if tailBefore == tailAfter, isValidRequestTail(tailBefore) {
                return StyleSignal(dimension: .requestTone, direction: .concise)
            }
        }
        if before.hasPrefix("请"), !before.hasPrefix("请帮我"), after.hasPrefix("请帮我") {
            let tailBefore = String(before.dropFirst(1))
            let tailAfter = String(after.dropFirst(3))
            if tailBefore == tailAfter, isValidRequestTail(tailBefore) {
                return StyleSignal(dimension: .requestTone, direction: .polite)
            }
        }
        return nil
    }

    private static func applyRequestTone(_ text: String, direction: StyleDirection) -> String {
        switch direction {
        case .concise:
            guard text.hasPrefix("请帮我") else { return text }
            let tail = String(text.dropFirst(3))
            guard isValidRequestTail(tail) else { return text }
            return "请" + tail
        case .polite:
            guard text.hasPrefix("请"), !text.hasPrefix("请帮我") else { return text }
            let tail = String(text.dropFirst(1))
            guard isValidRequestTail(tail) else { return text }
            return "请帮我" + tail
        default:
            return text
        }
    }

    // MARK: - Dimension 2: Declarative Trailing Period

    private static func isDeclarativeCore(_ core: String) -> Bool {
        guard let last = core.last, isHan(last) else { return false }
        guard !trailingQuestionParticles.contains(last), last != "吧" else { return false }
        guard hanCount(in: core) >= minHanCount else { return false }
        // Only declarative ending on the final clause/sentence.
        guard let lastSentence = core.split(whereSeparator: { sentenceEndPunctuation.contains($0) || $0 == "\n" }).last else {
            return false
        }
        let finalClause = String(lastSentence)
        if finalClause.contains("？") || finalClause.contains("！") {
            return false
        }
        if finalClause.range(of: interrogativePattern, options: .regularExpression) != nil {
            return false
        }
        return true
    }

    private static func detectTrailingPeriod(before: String, after: String) -> StyleSignal? {
        if before.hasSuffix("。"), !after.hasSuffix("。"), String(before.dropLast()) == after {
            if isDeclarativeCore(after) {
                return StyleSignal(dimension: .trailingPeriod, direction: .omitPeriod)
            }
        }
        if !before.hasSuffix("。"), after.hasSuffix("。"), String(after.dropLast()) == before {
            if isDeclarativeCore(before) {
                return StyleSignal(dimension: .trailingPeriod, direction: .keepPeriod)
            }
        }
        return nil
    }

    private static func applyTrailingPeriod(_ text: String, direction: StyleDirection) -> String {
        switch direction {
        case .omitPeriod:
            guard text.hasSuffix("。") else { return text }
            let core = String(text.dropLast())
            guard isDeclarativeCore(core) else { return text }
            return core
        case .keepPeriod:
            guard let last = text.last, !prosePunctuation.contains(last) else { return text }
            guard isDeclarativeCore(text) else { return text }
            return text + "。"
        default:
            return text
        }
    }

    // MARK: - Dimension 3: Adjacent Complete Sentence Line Break

    /// Splits prose into 2–24 adjacent complete sentences.
    /// Every non-final sentence must terminate with [。！？]; the final sentence
    /// may terminate with [。！？] or be a valid declarative core (when trailing
    /// period was omitted).
    private static func splitAdjacentSentences(_ text: String) -> (sentences: [String], hasLineBreaks: Bool)? {
        let hasNewline = text.contains("\n")
        if hasNewline {
            let parts = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard (2...24).contains(parts.count) else { return nil }
            for (index, part) in parts.enumerated() {
                guard isValidSentenceSegment(part, isFinal: index == parts.count - 1) else { return nil }
                // Each line must be a single sentence (no extra internal sentence terminators).
                if part.dropLast().contains(where: { sentenceEndPunctuation.contains($0) }) { return nil }
            }
            return (parts, true)
        } else {
            var sentences: [String] = []
            var current = ""
            for ch in text {
                current.append(ch)
                if sentenceEndPunctuation.contains(ch) {
                    sentences.append(current)
                    current = ""
                }
            }
            if !current.isEmpty {
                sentences.append(current)
            }
            guard (2...24).contains(sentences.count) else { return nil }
            for (index, part) in sentences.enumerated() {
                guard isValidSentenceSegment(part, isFinal: index == sentences.count - 1) else { return nil }
            }
            return (sentences, false)
        }
    }

    private static func isValidSentenceSegment(_ segment: String, isFinal: Bool) -> Bool {
        guard !segment.isEmpty,
              let first = segment.first, isHan(first),
              hanCount(in: segment) >= 2 else { return false }
        guard let last = segment.last else { return false }
        if sentenceEndPunctuation.contains(last) {
            return true
        }
        return isFinal && isDeclarativeCore(segment)
    }

    private static func detectSentenceLineBreak(before: String, after: String) -> StyleSignal? {
        guard let beforeSplit = splitAdjacentSentences(before),
              let afterSplit = splitAdjacentSentences(after),
              beforeSplit.sentences == afterSplit.sentences,
              beforeSplit.hasLineBreaks != afterSplit.hasLineBreaks else { return nil }
        return StyleSignal(
            dimension: .sentenceLineBreak,
            direction: afterSplit.hasLineBreaks ? .breakLine : .singleLine
        )
    }

    private static func applySentenceLineBreak(_ text: String, direction: StyleDirection) -> String {
        guard let split = splitAdjacentSentences(text) else { return text }
        switch direction {
        case .breakLine:
            guard !split.hasLineBreaks else { return text }
            return split.sentences.joined(separator: "\n")
        case .singleLine:
            guard split.hasLineBreaks else { return text }
            return split.sentences.joined(separator: "")
        default:
            return text
        }
    }

    // MARK: - Character Helpers

    private static func isHan(_ character: Character) -> Bool {
        String(character).range(of: hanPattern, options: .regularExpression) != nil
    }

    private static func hanCount(in text: String) -> Int {
        var count = 0
        for ch in text where isHan(ch) {
            count += 1
        }
        return count
    }
}
