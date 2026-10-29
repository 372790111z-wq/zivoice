import Foundation

/// Constrained decoding, not a replacement formatter: the LLM still chooses all
/// punctuation/paragraph boundaries, but cannot invent, reorder or omit words.
enum RefinementGrammar {
    static func make(_ text: String) throws -> String {
        try LocalTextModel.validateText(text)
        let scalars = Array(text.unicodeScalars)
        guard !scalars.contains(where: { CharacterSet.controlCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0) }) else { throw ZiError("转写含不支持的控制字符，未发送给本机模型。") }
        let content = scalars.enumerated().map { i, scalar -> String in
            if CharacterSet.punctuationCharacters.contains(scalar), !ModelServices.protectedDictationPunctuation(scalars, at: i) { return " " }
            return String(scalar)
        }.joined()
        let pattern = try NSRegularExpression(pattern: "[A-Za-z0-9@#%_.,:/+'\\-¥￥]+|[^\\s]")
        let source = content as NSString
        let matches = pattern.matches(in: content, range: NSRange(location: 0, length: source.length))
        let units = matches.map { source.substring(with: $0.range) }
        guard ModelServices.preservesDictationContent(source: text, result: units.joined(separator: " ")) else { throw ZiError("无法在保留原文的前提下约束本机整理，原始转写已保留。") }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.withoutEscapingSlashes]
        func asciiWord(_ c: Character?) -> Bool { guard let c, let scalar = c.unicodeScalars.first, c.unicodeScalars.count == 1 else { return false }; return scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) }
        var parts = ["p"]
        for (i, unit) in units.enumerated() {
            parts.append(String(decoding: try encoder.encode(unit), as: UTF8.self))
            let needsBoundary = i + 1 < units.count && asciiWord(unit.last) && asciiWord(units[i + 1].first)
            parts.append(needsBoundary ? "boundary" : "p")
        }
        return "root ::= " + parts.joined(separator: " ") + "\np ::= [，。！？；：、,.!?;: \\n]{0,2}\nboundary ::= [，。！？；：、,.!?;: \\n]{1,2}\n"
    }
}
