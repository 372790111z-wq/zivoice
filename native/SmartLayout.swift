import Foundation

/// Only replace spoken markers with equivalent plain-text punctuation.
/// Item bodies (including names, dates, conditions and questions) stay intact.
enum SmartLayout {
    static func format(_ text: String) -> String {
        let source = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard source.count >= 6, source.contains(where: { "，、：,。；第一首".contains($0) }),
              source.range(of: #"(?m)^\s*\d+[.、]\s*|[“”‘’「」『』《》\"{}\x60]|//|=>|==|逐字|原样|原话|照录|按原文|引用|一字不|原封不动|(?:不要|别|不用)(?:改排版|分段|换行|编号)|(?:说|回答|回复|写道)[，：:]|名次|排名|冠军"#, options: .regularExpression) == nil
        else { return text }
        return headings(source) ?? list(source) ?? text
    }

    // Only existing titles located at sentence boundaries can introduce sections.
    private static func headings(_ text: String) -> String? {
        let pattern = #"(?:^|(?<=[。！？；!?;\n]))[ \t]*((?:项目|业务|产品|技术|系统|当前|主要|关键|核心|改进|优化|解决|下一步|后续|本周|下周)?(?:背景|现状|前提|概述|目标|需求|范围|问题|痛点|风险|原因|建议|方案|措施|步骤|待办|计划|进度|进展|结论|总结|备注|注意事项))[，,：:。]\s*"#
        let ns = text as NSString
        guard let matches = try? NSRegularExpression(pattern: pattern).matches(in: text, range: NSRange(location: 0, length: ns.length)),
              matches.count >= 2 else { return nil }
        var titles = Set<String>()
        var lines = [ns.substring(to: matches[0].range.location).trimmingCharacters(in: .whitespacesAndNewlines)]
        for (i, match) in matches.enumerated() {
            let title = ns.substring(with: match.range(at: 1))
            let start = NSMaxRange(match.range)
            let end = i+1 < matches.count ? matches[i+1].range.location : ns.length
            let body = ns.substring(with: NSRange(location: start, length: end-start)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard titles.insert(title).inserted, effectiveContentLength(body) >= 2 else { return nil }
            if let numbered = list(body) { lines.append(title + "：\n" + numbered) }
            else { lines.append(title + "：" + normalizeSentenceEnding(body)) }
        }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func list(_ text: String) -> String? {
        // A bare ordinal needs a clear action or question. In particular,
        // 点 in 点击/点开 is a verb, and 第一版/第一天 are not markers.
        let number = #"(?:十[一二三四五六七八九]|二十|[一二三四五六七八九十])"#
        let action = #"(?=检查|修改|确认|核对|提交|安排|处理|完成|测试|更新|下载|上传|安装|打开|关闭|点击|点开|保留|删除|添加|整理|准备|设计|优化|解决|分析|讨论|提出|验证|发布|调整|汇报|保存|讲|说|需要|我们|先|再|请|不要|不能|如何|怎么|什么)"#
        let boundary = #"(?:^|(?<=[，,。；;！？!?\n：:\s])|(?<=比如说)|(?<=例如)|(?<=如下)|(?<=有两点)|(?<=有三点))"#
        let marker = #"第("# + number + #")(点(?!击|开|选|亮|播|名)|条|项|个|步)?(?:是(?!不是|否)[，,、：:]?|[，,、：:]|"# + action + #")"#
        let numeral = #"("# + number + #")(?:是(?!不是|否)[，,、：:]?|、)"#
        let discourse = #"(首先|其次|最后)(?:是(?!不是|否)[，,、：:]?|[，,、：:]|"# + action + #")"#
        // ASR sometimes emits no punctuation at all. Permit the same action
        // pattern after the first marker, still requiring consecutive ranks.
        let continuation = #"(?=第[二三四五六七八九十](?:点|步)?"# + action + ")"
        let pattern = "(?:(?:" + boundary + "|" + continuation + ")" + marker +
                      "|" + boundary + "(?:" + numeral + "|" + discourse + #"))\s*"#
        let ns = text as NSString
        guard let matches = try? NSRegularExpression(pattern: pattern).matches(in: text, range: NSRange(location: 0, length: ns.length)),
              matches.count >= 2, matches.count <= 20 else { return nil }
        let lead = ns.substring(to: matches[0].range.location).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("？") || text.hasSuffix("?") {
            guard text.dropLast().contains(where: { "？?。；：\n".contains($0) }) else { return nil }
        }
        var family: String?
        var lines = lead.isEmpty ? [] : [formatLeadIn(lead)]
        var trailer: String?
        for (i, match) in matches.enumerated() {
            let kind: String
            if match.range(at: 4).location != NSNotFound {
                let sequence = ["首先", "其次", "最后"]
                guard i < sequence.count, capture(ns, match, 4) == sequence[i] else { return nil }
                kind = "discourse"
            } else {
                let ordinal = match.range(at: 1).location != NSNotFound
                guard parseChineseOrdinal(capture(ns, match, ordinal ? 1 : 3)) == i+1 else { return nil }
                kind = ordinal ? "第" + capture(ns, match, 2) : "numeral"
            }
            guard family == nil || family == kind else { return nil }
            family = kind
            let start = NSMaxRange(match.range)
            let end = i+1 < matches.count ? matches[i+1].range.location : ns.length
            var body = ns.substring(with: NSRange(location: start, length: end-start)).trimmingCharacters(in: .whitespacesAndNewlines)
            if i+1 == matches.count, let split = body.range(of: #"[，。；](?=这些(?:都|理论上|就是)|以上(?:几点|两点|内容|就是)|综上所述|总的来说)"#, options: .regularExpression) {
                trailer = String(body[split.upperBound...])
                body = String(body[..<split.lowerBound])
            }
            guard effectiveContentLength(body) >= 2 else { return nil }
            lines.append("\(i+1). \(normalizeSentenceEnding(body))")
        }
        if let trailer { lines.append(trailer) }
        return lines.joined(separator: "\n")
    }

    private static func formatLeadIn(_ leadIn: String) -> String {
        let trimmed = leadIn.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return trimmed }
        if "？?！!".contains(last) {
            return trimmed
        }
        let stripped = trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "，,。；;：:、 \t"))
        return stripped.isEmpty ? trimmed : stripped + "："
    }

    private static func normalizeSentenceEnding(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return trimmed }
        if "。！？!?.".contains(last) {
            return trimmed
        }
        if "，,；;、：:".contains(last) {
            let base = String(trimmed.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            return base + "。"
        }
        return trimmed + "。"
    }

    private static func effectiveContentLength(_ text: String) -> Int {
        var count = 0
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) ||
                CharacterSet.punctuationCharacters.contains(scalar) ||
                CharacterSet.symbols.contains(scalar) {
                continue
            }
            count += 1
        }
        return count
    }

    private static func capture(_ ns: NSString, _ match: NSTextCheckingResult, _ group: Int) -> String {
        let range = match.range(at: group)
        guard range.location != NSNotFound else { return "" }
        return ns.substring(with: range)
    }

    private static func parseChineseOrdinal(_ value: String) -> Int? {
        let digits: [Character: Int] = [
            "一": 1, "二": 2, "三": 3, "四": 4, "五": 5,
            "六": 6, "七": 7, "八": 8, "九": 9
        ]
        if value == "十" { return 10 }
        if value == "二十" { return 20 }
        if value.count == 1, let single = value.first, let num = digits[single] {
            return num
        }
        if value.hasPrefix("十"), value.count == 2, let second = value.last, let ones = digits[second] {
            return 10 + ones
        }
        return nil
    }
}
