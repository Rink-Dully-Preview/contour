import Foundation

/// One spelling per place: names are cleaned before they are stored, and compared by a folded key, so `cafe x`,
/// `Cafe  X` and `ＣＡＦＥ Ｘ` are the same place name.
enum PlaceNames {
    /// The stored form: Unicode NFC, trimmed, runs of whitespace (including ideographic spaces) collapsed.
    static func clean(_ name: String) -> String {
        let composed = name.precomposedStringWithCanonicalMapping
        let parts = composed.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        return parts.joined(separator: " ")
    }

    /// The comparison key: the clean form folded for case and character width. Diacritics are kept, because
    /// folding them would also merge Japanese voiced kana (ガ and カ).
    static func key(_ name: String) -> String {
        clean(name).folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    static func same(_ a: String, _ b: String) -> Bool { key(a) == key(b) }

    /// The spelling to show when several differ only by case or width: the one with the most "title-like"
    /// casing (not all lower, not all upper), then the most common, then the first seen.
    static func preferred(_ spellings: [String]) -> String? {
        let cleaned = spellings.map(clean).filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        var counts: [String: Int] = [:]
        for s in cleaned { counts[s, default: 0] += 1 }
        func casing(_ s: String) -> Int {
            let letters = s.unicodeScalars.filter { CharacterSet.letters.contains($0) }
            let hasUpper = letters.contains { CharacterSet.uppercaseLetters.contains($0) }
            let hasLower = letters.contains { CharacterSet.lowercaseLetters.contains($0) }
            if hasUpper && hasLower { return 2 }
            if !hasUpper && !hasLower { return 2 } // Scripts without case (Japanese) are fine as they are.
            return hasUpper ? 1 : 0
        }
        var best = cleaned[0]
        for s in cleaned.dropFirst() {
            let a = (casing(s), counts[s] ?? 0), b = (casing(best), counts[best] ?? 0)
            if a > b { best = s }
        }
        return best
    }
}
