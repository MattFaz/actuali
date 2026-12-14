import Foundation

/// Tag extraction and matching shared by the rule engine and report filters.
/// Port of upstream loot-core `shared/tags.ts` (`extractTagsForFilter`) plus
/// the tag pattern from `server/rules/condition.ts` / the AQL filter path.
/// The rule engine matches case-insensitively (it lowercases both sides);
/// AQL filters stay case-sensitive — callers pick via `caseSensitive`.
enum TagFilter {
    /// Every whitespace-separated token (leading `#`s stripped) becomes a
    /// `#token` tag, deduped preserving order:
    /// "one #one ##one ##two three" → ["#one", "#two", "#three"]
    static func extractTags(_ value: String) -> [String] {
        var seen = Set<String>()
        var tags: [String] = []
        for token in value.split(whereSeparator: { $0.isWhitespace || $0 == "#" }) {
            let tag = "#" + token
            if seen.insert(tag).inserted {
                tags.append(tag)
            }
        }
        return tags
    }

    private static let hashtagRegex = try! NSRegularExpression(pattern: "(?<!#)#([^\\s#]+)")

    /// Extracts genuine `#hashtags` from a transaction note string.
    /// Unlike `extractTags(_:)` which is for filter input where words can omit `#`,
    /// this parses free-form notes where only tokens with a `#` prefix are tags.
    /// Excludes `##hidden` prefixes per upstream Actual Budget convention.
    /// E.g. "Team lunch #reimbursable #food" → ["#reimbursable", "#food"]
    /// A purchase-details block's item titles (`#10 envelopes`) aren't tags.
    static func extractHashtags(from notes: String) -> [String] {
        guard notes.contains("#") else { return [] }
        let notes = PurchaseNote(notes).userText
        let range = NSRange(notes.startIndex..., in: notes)
        let matches = hashtagRegex.matches(in: notes, range: range)
        var seen = Set<String>()
        var result: [String] = []
        for match in matches {
            guard let tagRange = Range(match.range, in: notes) else { continue }
            let rawTag = String(notes[tagRange])
            let normalized = Tag.normalizeTagName(rawTag)
            guard Tag.isValidTagName(normalized) else { continue }
            let tagWithHash = "#" + normalized
            if seen.insert(tagWithHash.lowercased()).inserted {
                result.append(tagWithHash)
            }
        }
        return result
    }

    /// One piece of a note: plain text, or a genuine `#hashtag`.
    enum NoteSegment: Equatable {
        case text(String)
        case tag(String)
    }

    /// A note line split into plain text and `#hashtags`, in reading order, so a
    /// row can draw the tags in place (as chips) within the note's own line.
    /// `##hidden` and invalid tags stay in the text, mirroring
    /// `extractHashtags`; whitespace is collapsed and empty text is dropped.
    /// The caller lays out each newline-separated line independently.
    /// E.g. "Lunch #food with Sam" → [.text("Lunch"), .tag("#food"), .text("with Sam")]
    static func noteSegments(_ notes: String) -> [NoteSegment] {
        var segments: [NoteSegment] = []
        var text = ""
        func flushText() {
            let collapsed = text
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !collapsed.isEmpty {
                segments.append(.text(collapsed))
            }
            text = ""
        }
        var cursor = notes.startIndex
        let range = NSRange(notes.startIndex..., in: notes)
        for match in hashtagRegex.matches(in: notes, range: range) {
            guard let tagRange = Range(match.range, in: notes) else { continue }
            let normalized = Tag.normalizeTagName(String(notes[tagRange]))
            guard Tag.isValidTagName(normalized) else { continue }
            text += notes[cursor..<tagRange.lowerBound]
            flushText()
            segments.append(.tag("#" + normalized))
            cursor = tagRange.upperBound
        }
        text += notes[cursor...]
        flushText()
        return segments
    }

    /// Matches upstream's tag pattern `(?<!#)tag([\s#]|$)`: the tag must not
    /// be preceded by an extra `#` (so `##hidden` tags never match) and must
    /// end at whitespace, another tag, or the end of the notes.
    /// Ignores a purchase-details block, as `extractHashtags` does.
    static func notesContainTag(_ notes: String, tag: String, caseSensitive: Bool) -> Bool {
        let notes = PurchaseNote(notes).userText
        let needle = caseSensitive ? tag : tag.lowercased()
        let haystack = caseSensitive ? notes : notes.lowercased()
        let escaped = NSRegularExpression.escapedPattern(for: needle)
        guard let regex = try? NSRegularExpression(pattern: "(?<!#)\(escaped)([\\s#]|$)") else {
            return false
        }
        let range = NSRange(haystack.startIndex..., in: haystack)
        return regex.firstMatch(in: haystack, range: range) != nil
    }
}
