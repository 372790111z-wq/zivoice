import Foundation

enum NaturalGeneration {
    static func relevantTerms(_ words: [String], in source: String) -> [String] {
        let locale = Locale(identifier: "en_US_POSIX")
        func folded(_ text: String) -> String {
            text.folding(options: [.widthInsensitive, .caseInsensitive], locale: locale)
        }
        let text = folded(source)
        func wordCharacter(_ c: Character?) -> Bool {
            guard let c, c.isASCII else { return false }
            return c.isLetter || c.isNumber || c == "_"
        }
        var result: [String] = [], seen = Set<String>(), used = 0
        for raw in words {
            let word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty, word.count <= 40, word.rangeOfCharacter(from: .controlCharacters) == nil,
                  used + word.count <= 800 else { continue }
            let needle = folded(word)
            guard !needle.isEmpty, seen.insert(needle).inserted else { continue }
            var start = text.startIndex
            while let match = text.range(of: needle, options: .literal, range: start..<text.endIndex) {
                let before = match.lowerBound == text.startIndex ? nil : text[text.index(before: match.lowerBound)]
                let after = match.upperBound == text.endIndex ? nil : text[match.upperBound]
                if !(wordCharacter(needle.first) && wordCharacter(before)) && !(wordCharacter(needle.last) && wordCharacter(after)) {
                    result.append(word); used += word.count; break
                }
                start = text.index(after: match.lowerBound)
            }
            if result.count == 64 { break }
        }
        return result
    }
}

struct NaturalGenerationLoop: Error {}

/// Examine bounded suffixes as deltas arrive. Compare the proposed repeated
/// phrase with the entire transcript so intentional repetitions are allowed.
struct NaturalLoopDetector {
    private let source: String
    private let unpunctuatedSource: String
    private var tail: [Unicode.Scalar] = []
    private var count = 0
    init(source: String) {
        self.source = Self.normalized(source)
        unpunctuatedSource = Self.withoutPunctuation(self.source)
    }
    private static func withoutPunctuation(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.filter { !CharacterSet.punctuationCharacters.contains($0) }))
    }

    private static func normalized(_ text: String) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }))
    }

    mutating func consume(_ delta: String) throws {
        for scalar in Self.normalized(delta).unicodeScalars {
            tail.append(scalar); count += 1
            if tail.count > 1536 { tail.removeFirst(512) }
            guard count.isMultiple(of: 8), tail.count >= 32 else { continue }
            let n = tail.count
            for width in 1...min(192, n / 4) {
                let phrase = tail[(n-width)..<n]
                guard tail[n-width-1] == tail[n-1] else { continue }
                var copies = 1, end = n-width
                while end >= width && tail[(end-width)..<end].elementsEqual(phrase) {
                    copies += 1; end -= width
                }
                guard copies >= 4, copies * width >= 32 else { continue }
                // The suffix may begin mid-phrase; allow a partial occurrence
                // on each edge in addition to every actual source occurrence.
                let unit = String(String.UnicodeScalarView(phrase))
                let occurrences = source.components(separatedBy: unit).count - 1
                guard copies > occurrences + 2 else { continue }
                let letters = Self.withoutPunctuation(unit)
                if !letters.isEmpty, copies <= unpunctuatedSource.components(separatedBy: letters).count + 1 { continue }
                throw NaturalGenerationLoop()
            }
        }
    }
}
