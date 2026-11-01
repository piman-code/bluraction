import Foundation

/// What 문구 가리기 looks for: typed phrases, optionally tolerant of OCR misreads, and preset patterns.
/// Every match is a label plus the matched characters of the normalized line. A pattern match is
/// labelled with the value actually read (that phone number), so tracking then follows it exactly.
struct PhraseQuery: Equatable, ExpressibleByArrayLiteral {
    enum Pattern: Hashable {
        case phone, email, residentNumber
        /// A standalone run of exactly this many digits (student or staff numbers).
        case digits(Int)
    }
    struct Match: Equatable {
        var label: String
        /// Range in the characters of `PhraseCover.normalize(text)`.
        var range: Range<Int>
    }

    /// Normalized, unique, sorted; each at least `PhraseCover.minimumLength` long.
    private(set) var phrases: [String]
    private(set) var patterns: [Pattern]
    /// Treats look-alike characters (0/O, 1/l/I, 5/S, 8/B) as equal, and lets a phrase of
    /// `tolerantLength` or more characters that is not all digits differ by one character.
    private(set) var tolerant: Bool

    static let digitCounts = 4...20
    static let tolerantLength = 4
    /// Longest label kept; `AutomaticCover` stores labels and accepts at most 200 characters.
    static let maximumLabelLength = 200

    init(_ phrases: [String], patterns: [Pattern] = [], tolerant: Bool = false) {
        self.phrases = Array(Set(phrases.map(PhraseCover.normalize).filter { $0.count >= PhraseCover.minimumLength })).sorted()
        var unique: [Pattern] = []
        for pattern in patterns where !unique.contains(pattern) {
            if case .digits(let count) = pattern, !Self.digitCounts.contains(count) { continue }
            unique.append(pattern)
        }
        self.patterns = unique
        self.tolerant = tolerant
    }
    init(arrayLiteral elements: String...) { self.init(elements) }

    var isEmpty: Bool { phrases.isEmpty && patterns.isEmpty }

    /// The same tolerance, looking only for these labels (as literal phrases). Tracking uses this to
    /// keep following the value it found instead of any other value of the same pattern.
    func narrowed(to labels: [String]) -> PhraseQuery { PhraseQuery(labels, tolerant: tolerant) }

    /// Unique labels found in `text`, sorted.
    func labels(in text: String) -> [String] { Array(Set(matches(in: text).map(\.label))).sorted() }

    func matches(in text: String) -> [Match] {
        let normal = Array(PhraseCover.normalize(text))
        guard !normal.isEmpty else { return [] }
        var found: [Match] = []
        let folded = tolerant ? normal.map(Self.fold) : normal
        for phrase in phrases {
            let needle = tolerant ? Array(phrase).map(Self.fold) : Array(phrase)
            let edits = tolerant && needle.count >= Self.tolerantLength && !needle.allSatisfy(\.isNumber) ? 1 : 0
            found += Self.occurrences(of: needle, in: folded, edits: edits).map { Match(label: phrase, range: $0) }
        }
        found += patternMatches(in: text)
        return found
    }

    // MARK: Literal phrases

    /// Look-alike characters OCR confuses, folded to one representative. Applied to normalized
    /// (lowercased) characters only, so both sides of a comparison fold the same way.
    static func fold(_ character: Character) -> Character {
        switch character {
        case "o": return "0"
        case "l", "i": return "1"
        case "s": return "5"
        case "b": return "8"
        default: return character
        }
    }

    /// Non-overlapping occurrences of `needle`. With `edits` 1, a window may differ by one
    /// substitution, insertion or deletion; exact windows win, then windows of the needle's length.
    static func occurrences(of needle: [Character], in haystack: [Character], edits: Int) -> [Range<Int>] {
        guard !needle.isEmpty else { return [] }
        var candidates: [(range: Range<Int>, distance: Int)] = []
        let lengths = edits == 0 ? [needle.count] : [needle.count, needle.count - 1, needle.count + 1]
        for length in lengths where length >= PhraseCover.minimumLength && length <= haystack.count {
            for start in 0...(haystack.count - length) {
                let window = Array(haystack[start..<(start + length)])
                let distance = window == needle ? 0 : edits == 0 ? Int.max : editDistance(window, needle, limit: edits)
                if distance <= edits { candidates.append((start..<(start + length), distance)) }
            }
        }
        candidates.sort {
            ($0.distance, abs($0.range.count - needle.count), $0.range.lowerBound)
                < ($1.distance, abs($1.range.count - needle.count), $1.range.lowerBound)
        }
        var taken: [Range<Int>] = []
        for candidate in candidates where !taken.contains(where: { $0.overlaps(candidate.range) }) {
            taken.append(candidate.range)
        }
        return taken.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// Levenshtein distance, or `limit + 1` once it is certain to exceed `limit`.
    static func editDistance(_ a: [Character], _ b: [Character], limit: Int) -> Int {
        guard abs(a.count - b.count) <= limit else { return limit + 1 }
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var previous = Array(0...b.count)
        for i in 1...a.count {
            var current = [i] + Array(repeating: 0, count: b.count)
            for j in 1...b.count {
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            if current.min()! > limit { return limit + 1 }
            previous = current
        }
        return previous[b.count]
    }

    // MARK: Patterns

    /// Patterns run on the text as read, where separators still divide one number from the next,
    /// then each match is mapped onto the normalized characters.
    private func patternMatches(in text: String) -> [Match] {
        guard !patterns.isEmpty else { return [] }
        // Digit patterns read look-alike letters as digits when tolerant. Each fold maps one letter to
        // one digit, so the folded text normalizes to as many characters as `text`.
        let digitText = tolerant ? String(text.map(Self.digitFold)) : text
        var found: [Match] = []
        for pattern in patterns {
            let source = pattern == .email ? text : digitText
            let whole = NSRange(source.startIndex..., in: source)
            for result in Self.regex(pattern).matches(in: source, range: whole) {
                guard let raw = Range(result.range, in: source) else { continue }
                guard pattern != .residentNumber || Self.validBirthDate(String(source[raw])) else { continue }
                let range = Self.normalizedRange(of: raw, in: source)
                let label = String(Array(PhraseCover.normalize(source))[range])
                guard label.count >= PhraseCover.minimumLength, label.count <= Self.maximumLabelLength else { continue }
                found.append(Match(label: label, range: range))
            }
        }
        return found
    }

    private static func digitFold(_ character: Character) -> Character {
        switch character {
        case "O", "o": return "0"
        case "I", "l": return "1"
        case "S": return "5"
        case "B": return "8"
        default: return character
        }
    }

    private static func regex(_ pattern: Pattern) -> NSRegularExpression {
        let source: String
        switch pattern {
        case .phone:
            // 010-1234-5678, 02 123 4567, (031)123-4567, +82 10-1234-5678.
            source = #"(?<![\d+])(?:\+82[-.\s]?0?|\(?0)\d{1,2}\)?[-.\s]?\d{3,4}[-.\s]?\d{4}(?!\d)"#
        case .email:
            source = #"[A-Za-z0-9._%+-]+\s?@\s?[A-Za-z0-9-]+(?:\s?\.\s?[A-Za-z0-9-]+)*\s?\.\s?[A-Za-z]{2,}"#
        case .residentNumber:
            // The back half may be masked (900101-1******); the visible part is still covered.
            source = #"(?<!\d)\d{6}\s?[-–]?\s?[1-4][\d*]{6}(?![\d*])"#
        case .digits(let count):
            source = #"(?<!\d)\d{"# + String(count) + #"}(?!\d)"#
        }
        // NSRegularExpression (ICU) because Swift Regex has no lookbehind; the sources above are constant.
        return try! NSRegularExpression(pattern: source)
    }

    /// YYMMDD at the start of a resident number must be a real month and day.
    private static func validBirthDate(_ match: String) -> Bool {
        let digits = match.compactMap(\.wholeNumberValue)
        guard digits.count >= 6 else { return false }
        let month = digits[2] * 10 + digits[3], day = digits[4] * 10 + digits[5]
        return (1...12).contains(month) && (1...31).contains(day)
    }

    /// The normalized characters that the raw `range` of `text` becomes.
    private static func normalizedRange(of range: Range<String.Index>, in text: String) -> Range<Int> {
        let before = PhraseCover.normalize(String(text[text.startIndex..<range.lowerBound])).count
        let inside = PhraseCover.normalize(String(text[range])).count
        return before..<(before + inside)
    }
}
