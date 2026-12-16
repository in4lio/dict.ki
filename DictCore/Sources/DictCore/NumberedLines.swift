import Foundation

/// The model's answer to "translate each numbered line": lines that start with a number are read back by that number,
/// so each translation can be put under its own sentence.
public enum NumberedLines {
    /// The text after each number from 1 to `count`. A line without a number continues the numbered line before it.
    /// A number outside 1...count is dropped with its text; when a number comes twice, the first one counts.
    /// One line asked and no number in the answer: the whole answer is that line.
    public static func parse(_ text: String, count: Int) -> [Int: String] {
        var found: [Int: String] = [:]
        var current: Int?
        var sawNumber = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if let (number, rest) = split(line) {
                sawNumber = true
                if (1...max(count, 1)).contains(number), found[number] == nil {
                    found[number] = rest
                    current = number
                } else {
                    current = nil
                }
            } else if let current {
                found[current] = [found[current] ?? "", line].filter { !$0.isEmpty }.joined(separator: " ")
            }
        }
        if count == 1, !sawNumber {
            let whole = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return whole.isEmpty ? [:] : [1: whole]
        }
        return found.filter { !$0.value.isEmpty }
    }

    /// "2. Text", "2) Text", "2: Text" or "2 - Text": the number and what follows it.
    private static func split(_ line: String) -> (Int, String)? {
        let digits = line.prefix { $0.isASCII && $0.isNumber }
        guard !digits.isEmpty, digits.count <= 2, let number = Int(digits) else { return nil }
        var rest = line.dropFirst(digits.count)
        guard let mark = rest.first, ".):-–".contains(mark) || mark == " " else { return nil }
        // A bare number followed by a space is a list number only when a mark follows the spaces ("2 - Text").
        if mark == " " {
            let afterSpaces = rest.drop { $0 == " " }
            guard let next = afterSpaces.first, "-–".contains(next) else { return nil }
            rest = afterSpaces
        }
        rest = rest.dropFirst()
        return (number, rest.trimmingCharacters(in: .whitespaces))
    }
}
