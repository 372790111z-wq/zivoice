import Foundation

// Lossless conversion of explicit yuan/jiao/fen units only. Bare decimals,
// ambiguous punctuation, rates, account numbers and spoken words stay untouched.
enum AmountNormalization {
    static func normalize(_ text: String) -> String {
        let digits = "零〇一二两三四五六七八九0123456789"
        let pattern = "(?<![0-9.])([¥￥]\\s*[+-]?[0-9]+|[+-]?[0-9]+\\s*[元圆块])\\s*(?:([\(digits)]{1,2})角(?:\\s*([\(digits)]{1,2})分)?|([\(digits)]{1,2})分)(?![\(digits)角分厘毫之])"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        var result = text
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            func capture(_ index: Int) -> String? { guard let range = Range(match.range(at: index), in: text) else { return nil }; return String(text[range]) }
            guard let prefix = capture(1), let range = Range(match.range, in: result) else { continue }
            let jiao = capture(2).flatMap(digit) ?? 0
            let fenText = capture(3) ?? capture(4)
            guard capture(2) == nil || digit(capture(2)!) != nil, fenText == nil || digit(fenText!) != nil else { continue }
            let fen = fenText.flatMap(digit) ?? 0
            let fraction = String(format: "%02d", jiao * 10 + fen)
            let compact = prefix.filter { !$0.isWhitespace }
            let suffix = compact.last.map { "元圆块".contains($0) } == true ? String(compact.suffix(1)) : ""
            let whole = suffix.isEmpty ? compact : String(compact.dropLast())
            result.replaceSubrange(range, with: whole + "." + fraction + suffix)
        }
        return result
    }
    private static func digit(_ text: String) -> Int? {
        let values: [Character: Int] = ["零":0,"〇":0,"一":1,"二":2,"两":2,"三":3,"四":4,"五":5,"六":6,"七":7,"八":8,"九":9]
        let mapped = text.compactMap { values[$0] ?? $0.wholeNumberValue }
        guard mapped.count == text.count, mapped.count == 1 || mapped.count == 2 && mapped[0] == 0 else { return nil }
        return mapped.last
    }
}
