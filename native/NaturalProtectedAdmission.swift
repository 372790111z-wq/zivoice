import Foundation

extension RefinementPlan {
    /// Keep the entire sentence that owns a quotation or an unclosed report,
    /// including its attribution. A separately bounded sentence can still be
    /// edited if its own source supports the complete change.
    func admitsEditsOutsideProtectedSentences(_ candidate: String) -> Bool {
        guard level == .natural, !protectedSpeechRanges.isEmpty, corrections.isEmpty,
              !parts.allSatisfy(\.literal), source != candidate,
              source.utf16.count <= 1000, candidate.utf16.count <= 1200,
              keepsResponse(candidate), !NaturalEditCertificate.changesScope(source: source, candidate: candidate),
              NaturalDictation.preservesReferencedRepetition(source, candidate) else { return false }

        let original = source as NSString
        let proposed = candidate as NSString
        let stops = CharacterSet(charactersIn: "。！？!?\n")
        var locked: [NSRange] = []
        var start = 0
        func finish(at end: Int) {
            let sentence = NSRange(location: start, length: end - start)
            if protectedSpeechRanges.contains(where: { NSIntersectionRange($0, sentence).length > 0 }) {
                locked.append(sentence)
            }
            start = end
        }
        for i in 0..<original.length {
            guard let scalar = Unicode.Scalar(original.character(at: i)), stops.contains(scalar),
                  !protectedSpeechRanges.contains(where: { NSLocationInRange(i, $0) }) else { continue }
            finish(at: i + 1)
        }
        if start < original.length { finish(at: original.length) }
        guard !locked.isEmpty else { return false }

        var sourceEnd = 0
        var candidateEnd = 0
        var edited = false
        func gapMatches(_ s: NSRange, _ t: NSRange) -> Bool {
            let before = original.substring(with: s), after = proposed.substring(with: t)
            if before == after { return true }
            // The punctuation on the seam keeps the next literal outside the
            // scope of this edit. In particular, a comma cannot replace it.
            guard !before.isEmpty, !after.isEmpty,
                  before.last == after.last || NSMaxRange(s) == original.length,
                  NaturalEditCertificate.permits(source: before, candidate: after) else { return false }
            edited = true
            return true
        }
        for span in locked {
            let needle = original.substring(with: span)
            let search = NSRange(location: candidateEnd, length: proposed.length - candidateEnd)
            let at = proposed.range(of: needle, options: .literal, range: search)
            guard at.location != NSNotFound else { return false }
            let remaining = NSRange(location: NSMaxRange(at), length: proposed.length - NSMaxRange(at))
            guard proposed.range(of: needle, options: .literal, range: remaining).location == NSNotFound,
                  gapMatches(NSRange(location: sourceEnd, length: span.location - sourceEnd),
                             NSRange(location: candidateEnd, length: at.location - candidateEnd)) else { return false }
            sourceEnd = NSMaxRange(span)
            candidateEnd = NSMaxRange(at)
        }
        return gapMatches(NSRange(location: sourceEnd, length: original.length - sourceEnd),
                          NSRange(location: candidateEnd, length: proposed.length - candidateEnd)) && edited
    }
}
