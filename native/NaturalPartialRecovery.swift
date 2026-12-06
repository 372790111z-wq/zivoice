import Foundation

extension RefinementPlan {
    private var indivisibleRanges: [NSRange] {
        protectedSpeechRanges + corrections.map { NSRange(location: $0.location, length: $0.length) }
    }

    var allowsMixedSpeechEditing: Bool {
        guard level == .natural, !protectedSpeechRanges.isEmpty,
              !parts.allSatisfy(\.literal), source.count <= 3000 else { return false }
        return !Self.breaks(in: Array(source), source: true, locked: indivisibleRanges).isEmpty
    }

    /// Render a source range, deleting only onset characters licensed in
    /// the full utterance. A newly split sentence cannot grant new edits.
    private func restoringSource(in range: NSRange) -> String {
        let slice = (source as NSString).substring(with: range)
        guard !onsetDeletions.isEmpty else { return slice }
        let result = NSMutableString(string: slice)
        for edit in onsetDeletions.reversed() where NSIntersectionRange(range, edit) == edit {
            result.deleteCharacters(in: NSRange(location: edit.location - range.location, length: edit.length))
        }
        return result as String
    }

    /// When every segment-level recovery also fails, the source still carries
    /// its own licensed cleanup: lattice permissions plus the same restart
    /// folds the draft used. Nothing outside those permissions is applied, so
    /// the result is acceptable to this plan by construction.
    func naturalSafeOrganization() -> String {
        guard level == .natural else { return source }
        if let questions, let draft = questions.draft { return draft }
        guard allowsContextualEditing else { return restoringSource(in: NSRange(source.startIndex..., in: source)) }
        let safe = NaturalDictation.fluentDraft(NaturalDictation.discourseForm(NaturalDictation.draft(editingText)))
        guard !safe.isEmpty, NaturalDictation.preservesPolarityBreaks(editingText, safe) else { return source }
        return safe
    }

    /// Validate source-derived edits before the model sees a single working text.
    /// Generation and fallback use the same draft; all proposals still face the original plan.
    func checkedNaturalInput() throws -> String {
        guard level == .natural else { return editingText }
        let mechanical = naturalSafeOrganization()
        var baseline = source
        if mechanical != source, !mechanical.isEmpty, try accepts(mechanical) {
            baseline = mechanical
        } else if let spoken = checkedSpokenDraft, try accepts(spoken) {
            baseline = spoken
        }
        // If the previous draft uses a subset of the same source edits, keep
        // those edits and add the remaining independently licensed ones.
        if let proof = verifiedSourceEdits, baseline == source || proof.accepts(baseline),
           try accepts(proof.draft) { return proof.draft }
        return baseline
    }

    /// An accepted response can still put back a restart that was already removed.
    /// Keep further edits only if they also make sense relative to the checked draft.
    func keepsCheckedDraft(over candidate: String, draft: String) throws -> Bool {
        guard level == .natural, draft != source, draft != candidate else { return false }
        if candidate == source { return true }
        let checkedPlan = try RefinementPlan(source: draft, level: .natural)
        if try checkedPlan.accepts(candidate) { return false }
        return checkedPlan.newMeaningDecision(candidate)?.accepted != true
    }

    /// Called only after whole-text validation fails. Source boundaries govern
    /// what may be restored. Candidate punctuation only locates corresponding text.
    func recoverIndependentEdits(in candidate: String) throws -> (text: String, restored: Int)? {
        guard level == .natural, !NaturalVerifiedEdits.losesSpeechFrame(source, candidate) else { return nil }
        // A slice is checked against itself alone; actors spanning two slices
        // ("…联系陈老师。陈老师再联系你") are judged here against the whole source.
        if let existing = try recoverByClause(in: candidate),
           keepsResponse(existing.text), preservesClauseSubjects(source: source, candidate: existing.text),
           NaturalDictation.preservesReferencedRepetition(source, existing.text) { return existing }
        guard !candidate.isEmpty, candidate.utf16.count <= 3000,
              let text = verifiedSourceEdits?.recover(candidate),
              try accepts(text) else { return nil }
        return (text, 1)
    }

    private func recoverByClause(in candidate: String) throws -> (text: String, restored: Int)? {
        guard level == .natural, (allowsContextualEditing || allowsMixedSpeechEditing || !corrections.isEmpty),
              !candidate.isEmpty, source.count <= 3000, candidate.count <= 3000,
              candidate.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) }) else { return nil }
        if protectedSpeechRanges.isEmpty, NaturalQuestions.reinterpretsUnmarkedClause(source, candidate) { return nil }
        if NaturalQuestions.requiresBoundaryProof(source, candidate) { return nil }
        if let recovered = questions?.recovering(candidate) { return recovered }
        let before = Array(source), after = Array(candidate)
        let sources = Self.breaks(in: before, source: true, locked: indivisibleRanges)
        let targets = Self.breaks(in: after, source: false)
        guard !sources.isEmpty, sources.count <= 40, !targets.isEmpty, targets.count <= 160 else { return nil }

        var cuts: [(Int, Int)] = [(0, 0)]
        for boundary in sources {
            var best = 0, matches: [Int] = []
            for target in targets {
                let left = Self.commonPrefix(boundary.left, target.left)
                let right = Self.commonPrefix(boundary.right, target.right)
                guard max(left, right) >= 3 || min(left, right) >= 2 else { continue }
                let score = left + right
                if score > best { matches = []; best = score }
                if score == best { matches.append(target.offset) }
            }
            guard matches.count == 1, let position = matches.first else { continue }
            // Crossed or collapsed boundaries can signal a reordered or omitted
            // proposition. Never splice based on the ordinal number of a sentence.
            guard position > cuts.last!.1 else { return nil }
            cuts.append((boundary.offset, position))
        }
        guard cuts.count > 1 else { return nil }
        cuts.append((before.count, after.count))

        var output = "", restored = 0, edited = false, sourceOffset = 0
        for (start, end) in zip(cuts, cuts.dropFirst()) {
            let original = String(before[start.0..<end.0]), proposed = String(after[start.1..<end.1])
            // Put the source separator back at every splice, including questions.
            // Candidate punctuation may have merged two originally independent ideas.
            defer { sourceOffset += original.utf16.count }
            let lhs = Self.splitEnding(original), rhs = Self.splitEnding(proposed)
            let piece = rhs.body + lhs.ending
            let range = NSRange(location: sourceOffset, length: original.utf16.count)
            if original == piece {
                let restoredPiece = restoringSource(in: range)
                output += restoredPiece
                edited = edited || restoredPiece != original
                continue
            }
            let local = try RefinementPlan(source: original, level: .natural)
            // Removing the following context can turn a choice into a seeming
            // explicit correction. A part cannot grant itself that permission.
            let correctionsMatch = local.corrections.allSatisfy { edit in
                corrections.contains {
                    $0.location == sourceOffset + edit.location && $0.length == edit.length &&
                    $0.replacement == edit.replacement
                }
            }
            let onsetsMatch = local.onsetDeletions.allSatisfy {
                onsetDeletions.contains(NSRange(location: sourceOffset + $0.location, length: $0.length))
            }
            // Only context-independent surface edits may be certified within a
            // slice. A cut cannot grant permission to retract a previous event.
            let outsideProtectedSpeech = !protectedSpeechRanges.contains {
                NSIntersectionRange(range, $0).length > 0
            }
            let surfaceEdit = outsideProtectedSpeech && corrections.isEmpty &&
                NaturalEditCertificate.permits(source: original, candidate: piece)
            if correctionsMatch, onsetsMatch, !rhs.body.isEmpty, try (local.accepts(piece) || surfaceEdit) {
                output += piece
                edited = true
            } else {
                let restoredPiece = restoringSource(in: range)
                output += restoredPiece
                edited = edited || restoredPiece != original
                restored += 1
            }
        }
        guard edited, output != source, NaturalDictation.preservesPolarityBreaks(source, output) else { return nil }
        return (output, restored)
    }

    private struct Boundary {
        let offset: Int
        let left: [Character]
        let right: [Character]
    }
    private static let stop = Set("。！？；!?;\n")
    private static let pause = Set("，,。！？；!?;\n")
    private static func splitEnding(_ text: String) -> (body: String, ending: String) {
        let end = text.lastIndex(where: { !pause.contains($0) && !$0.isWhitespace }).map { text.index(after: $0) } ?? text.startIndex
        return (String(text[..<end]), String(text[end...]))
    }
    private static func commonPrefix(_ a: [Character], _ b: [Character]) -> Int {
        zip(a, b).prefix(while: { $0.0 == $0.1 }).count
    }

    private static func breaks(in chars: [Character], source: Bool, locked: [NSRange] = []) -> [Boundary] {
        var result: [Boundary] = [], groupStart = 0
        var utf16Offset = 0
        for i in chars.indices {
            utf16Offset += chars[i].utf16.count
            guard pause.contains(chars[i]), i + 1 < chars.count,
                  !locked.contains(where: { NSLocationInRange(utf16Offset, $0) }) else { continue }
            let next = i + 1
            guard !pause.contains(chars[next]) else { continue }
            if source {
                let head = String(chars[next..<min(chars.count, next + 16)]).trimmingCharacters(in: .whitespaces)
                let topicChange = head.range(of: #"^(?:另外|还有一件事|还有个事|顺便|说回|至于|换个话题)"#, options: .regularExpression) != nil
                guard stop.contains(chars[i]) || topicChange else { continue }
                let previous = String(chars[groupStart..<i])
                guard !Self.linked(previous, head) else { continue }
                groupStart = next
            }
            let left = chars[max(0, i - 18)..<i].reversed().filter { !pause.contains($0) && !$0.isWhitespace }
            let right = chars[next..<min(chars.count, next + 18)].filter { !pause.contains($0) && !$0.isWhitespace }
            result.append(Boundary(offset: next, left: Array(left.prefix(12)), right: Array(right.prefix(12))))
        }
        return result
    }

    // Keep an unfinished condition and its consequence, pronoun continuations,
    // questions and their qualifications, and loan/return relations together.
    private static func linked(_ previous: String, _ next: String) -> Bool {
        if ["不","不是","不要","没有","别"].contains(previous.trimmingCharacters(in: .whitespaces)) { return true }
        if next.range(of: #"^(?:或者|或是|还没确定|也不对|否则|不然|所以|因此|这样才|才会|才能|就(?:先|别|得|可|会|不)|收到以后|没收到|确认后|如果没|没有的话|但(?:是)?|可是|不过|[他她](?!们?(?:说|问|回复|回答|提到))|它|对方|后者|前者)"#, options: .regularExpression) != nil { return true }
        if previous.range(of: #"^(?:[我你他她]们?)?(?:如果|假如|只要|除非|要是|一旦|等到|先等|因为)[^，,。！？；]*$"#, options: .regularExpression) != nil { return true }
        return previous.contains("借") && next.range(of: "还给|归还|还没还|还我|还他|还她", options: .regularExpression) != nil
    }
}
