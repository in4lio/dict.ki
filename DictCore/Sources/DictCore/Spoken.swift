import Foundation

/// Text as a voice should read it: what a dictionary or a word set writes as notation is taken out or spelled out.
/// "der Täter, – / die Täterin, -nen" gives "der Täter, die Täterin"; "jdm die Daumen drücken" gives "jemandem die
/// Daumen drücken"; "[…] Nimm dich in Acht (vor ihr)" gives "Nimm dich in Acht vor ihr".
public enum Spoken {
    private static let steps: [(NSRegularExpression, String)] = [
        (#"\[[^\]]*\]"#, ""),                       // an editor's note or an omission: "[…]", "[Anmerkung: …]"
        (#"\((Nom|Akk|Dat|Gen)\.\)"#, ""),          // a case label: "etwas (Dat.) entgegensehen"
        (#"[()]"#, ""),                             // an optional word is read: "den (eigenen) Horizont"
        (#",\s*Pl\.[^/]*"#, ""),                    // ", Pl. die Ansprüche"
        (#",\s*[-–][\p{L}]*"#, ""),                 // ", -en", ", –"
        (#"\s*/\s*"#, ", "),                        // "geben / sagen"
        (#"…|\.\.\."#, ""),
        (#"\bjdm\b\.?"#, "jemandem"), (#"\bjdn\b\.?"#, "jemanden"), (#"\bjds\b\.?"#, "jemandes"),
        (#"\bjmd\b\.?"#, "jemand"), (#"\bjmdm\b\.?"#, "jemandem"), (#"\bjmdn\b\.?"#, "jemanden"), (#"\bjmds\b\.?"#, "jemandes"),
        (#"\betw\."#, "etwas"),
        (#"\s+,"#, ","), (#",(\s*,)+"#, ","), (#"\s+"#, " "),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    public static func text(_ raw: String) -> String {
        var text = raw
        for (pattern, replacement) in steps {
            text = pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: replacement)
        }
        return text.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
    }
}
