import Foundation

/// Text normalisation shared with the dictionary builder (`dict-build/build_dict.py`).
/// The two sides must stay identical, otherwise lookups silently miss.
public enum Norm {
    public static func de(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.precomposedStringWithCanonicalMapping.lowercased().unicodeScalars {
            switch u {
            case "ä": out.append("a")
            case "ö": out.append("o")
            case "ü": out.append("u")
            case "ß": out.append(contentsOf: "ss".unicodeScalars)
            case "a"..."z", "0"..."9": out.append(u)
            default: out.append(" ")
            }
        }
        return collapse(String(out))
    }

    public static func ru(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for u in s.precomposedStringWithCanonicalMapping.lowercased().unicodeScalars {
            switch u {
            case "ё": out.append("е")
            case "а"..."я", "0"..."9": out.append(u)
            case "\u{0300}", "\u{0301}": continue   // stress marks, as in the builder
            default: out.append(" ")
            }
        }
        return collapse(String(out))
    }

    public static func en(_ s: String) -> String {
        var lowered = s.precomposedStringWithCanonicalMapping.lowercased()
        if lowered.hasPrefix("to ") { lowered.removeFirst(3) }
        var out = String.UnicodeScalarView()
        for u in lowered.unicodeScalars {
            switch u {
            case "a"..."z", "0"..."9": out.append(u)
            default: out.append(" ")
            }
        }
        return collapse(String(out))
    }

    static func collapse(_ s: String) -> String {
        s.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ")
    }

    public static func containsCyrillic(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    }

    /// "abhaengen" → "abhangen": learners without a German keyboard write ae/oe/ue.
    public static func umlautDigraphVariant(_ norm: String) -> String? {
        let v = norm.replacingOccurrences(of: "ae", with: "a")
            .replacingOccurrences(of: "oe", with: "o")
            .replacingOccurrences(of: "ue", with: "u")
        return v == norm ? nil : v
    }

    public static let articles: Set<String> = [
        "der", "die", "das", "den", "dem", "des", "ein", "eine", "einen", "einem", "einer", "eines",
    ]
    public static let leadingParticles: Set<String> = ["sich", "zu"]
    /// Prepositions in normalised spelling ("für" → "fur"), with the common contractions. A learner often types a word
    /// together with the preposition it takes: "abhängig von", "warten auf", "Angst vor".
    public static let prepositions: Set<String> = [
        "an", "auf", "aus", "bei", "durch", "fur", "gegen", "hinter", "in", "mit", "nach", "neben", "ohne", "uber", "um",
        "unter", "von", "vor", "zu", "zwischen", "wegen", "seit", "bis", "als",
        "am", "ans", "aufs", "beim", "im", "ins", "vom", "zum", "zur",
    ]

    /// Optimal string alignment distance (Levenshtein plus adjacent transposition), capped.
    public static func editDistance(_ a: String, _ b: String, cap: Int = 4) -> Int {
        let x = Array(a.unicodeScalars), y = Array(b.unicodeScalars)
        if abs(x.count - y.count) > cap { return cap + 1 }
        if x.isEmpty { return y.count }
        if y.isEmpty { return x.count }
        var prev2 = [Int](repeating: 0, count: y.count + 1)
        var prev = Array(0...y.count)
        var cur = [Int](repeating: 0, count: y.count + 1)
        for i in 1...x.count {
            cur[0] = i
            var rowMin = cur[0]
            for j in 1...y.count {
                let cost = x[i - 1] == y[j - 1] ? 0 : 1
                var v = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
                if i > 1, j > 1, x[i - 1] == y[j - 2], x[i - 2] == y[j - 1] {
                    v = min(v, prev2[j - 2] + 1)
                }
                cur[j] = v
                rowMin = min(rowMin, v)
            }
            if rowMin > cap { return cap + 1 }
            (prev2, prev, cur) = (prev, cur, prev2)
        }
        return prev[y.count]
    }
}
