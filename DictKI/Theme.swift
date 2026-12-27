import DictCore
import SwiftUI
import UIKit

/// The two looks of the app, chosen in Settings. "Munich 72" takes its palette from the visual system of the 1972
/// Munich Olympics and shows a noun's gender as the colour of the word's header. "Sapporo 72" is its winter pair,
/// named after the Winter Games of the same year: a white ground, blocks of an icy blue, cold greys, no gender
/// colours. It grew out of the plain iOS look and keeps its stored name, `standard`.
enum AppStyle: String, CaseIterable, Identifiable {
    case standard, munich
    var id: String { rawValue }
}

/// Grammatical gender of a noun.
enum Gender {
    case der, die, das

    /// From the article a word is written with.
    init?(article: String?) {
        switch article {
        case "der": self = .der
        case "die": self = .die
        case "das": self = .das
        default: return nil
        }
    }

    /// From the dictionary's gender code: "m", "f" or "n". A plural-only noun ("pl") has no gender.
    init?(code: String?) {
        switch code {
        case "m": self = .der
        case "f": self = .die
        case "n": self = .das
        default: return nil
        }
    }
}

extension Color {
    /// A colour with its own value for the dark appearance.
    init(light: UInt32, dark: UInt32) {
        self.init(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// Colours and shapes of one look. Views read it from the environment and keep their layout.
struct Theme {
    let style: AppStyle
    var isMunich: Bool { style == .munich }

    /// Behind everything: light blue in Munich 72, white in Sapporo 72. In the dark appearance Munich 72 is
    /// blue-black and Sapporo 72 nearly black with clearly lighter blocks; with the first values the two could not
    /// be told apart there (style review of 16 December 2026).
    var ground: Color { isMunich ? Color(light: 0xEAF4FB, dark: 0x0C1820) : Color(light: 0xFFFFFF, dark: 0x04070B) }
    /// A block of content standing on the ground: white in Munich 72, icy blue in Sapporo 72.
    var surface: Color { isMunich ? Color(light: 0xFFFFFF, dark: 0x172530) : Color(light: 0xEAF2FA, dark: 0x1D2A3A) }
    /// A quiet fill: a cell with a word form inside a block, a secondary button, the learner's own question.
    var well: Color { isMunich ? Color(light: 0xEAF4FB, dark: 0x0C1820) : Color(light: 0xD6E4F2, dark: 0x2D3F56) }
    /// Under the row the sheet "Sources" was opened at: the well. Sapporo's dark one is a step darker there, because
    /// the tappable colour stood on the well at 4.46:1 and stands on this at 4.6:1 (design review of 26 December 2026).
    var markedFill: Color { isMunich ? well : Color(light: 0xD6E4F2, dark: 0x2B3D53) }
    /// A quiet shape standing on the ground itself: the learner's own question, a notice. Munich's well has the
    /// colour of its ground, so there the shape is white.
    var bubble: Color { isMunich ? surface : well }
    /// The words of a failure on a row of Settings: red, and readable. The system's red stood at 3.2 to 3.6:1 on the
    /// rows' surface in light. These are the reds of the article "die" (`articleInk`), at 5.4:1 or more on the
    /// surface of both looks in both appearances.
    var errorInk: Color { Color(light: 0xBE1E2D, dark: 0xFF8A8A) }
    /// The grey words of an empty field. The system's own placeholder stood at 1.7:1 on the light fields.
    var placeholder: Color { Color(light: 0x5B6B78, dark: 0x8494A3) }
    /// Everything that can be tapped.
    var tint: Color { isMunich ? Color(light: 0x1C6FB8, dark: 0x7FC0EE) : Color.accentColor }
    /// The fill of a prominent button. White text stands on it in both appearances with a contrast of at least 4.5:1.
    var buttonFill: Color { isMunich ? Color(light: 0x1C6FB8, dark: 0x1C6FB8) : Color("ButtonFill") }
    /// The mark of dictionary content.
    var dictionary: Color { isMunich ? tint : Color("DictTint") }
    /// The mark of what the language model wrote.
    var model: Color { isMunich ? Color(light: 0x6A4C9C, dark: 0xA88EE0) : Color("ModelTint") }
    /// Text of second rank: a translation, a note.
    var secondaryInk: Color { isMunich ? Color(light: 0x3C4B58, dark: 0xA9B8C4) : Color(light: 0x475569, dark: 0xA6B4C6) }
    /// Between a headword and its speaker button, on every card. The button has 6 points of its own on each side,
    /// so the icon stands 9 points from the word; at 14 it looked detached (the owner, 16 December 2026).
    static let speakerGap: CGFloat = 3
    /// Corners of a block.
    var radius: CGFloat { isMunich ? 10 : 14 }
    /// Trainer progress: the part of a bar, or the square of a block, that is started but not yet learned.
    /// A middle step of the tint: lighter values could hardly be told from the empty square, and Munich's first
    /// one was the colour of the der field.
    var startedFill: Color { isMunich ? Color(light: 0x4FA3DA, dark: 0x4C8DB8) : Color(light: 0x5C97E6, dark: 0x3F6FA8) }
    /// Trainer progress: nothing started yet.
    var emptyFill: Color { isMunich ? Color(light: 0xD3DEE7, dark: 0x2A3A46) : Color(light: 0xCBD8E6, dark: 0x2C3A4C) }
    /// The mark "words here are due for repetition": the tint of the look, so that it stays quiet and in the app's
    /// own colours. Until 17 December 2026 it was a burnt orange; the owner found it between red and orange and chose
    /// the blue of the buttons among five trial colours.
    var due: Color { tint }
    /// A line that comes up over the feed for a moment ("added to favourites", "feed cleared"): the fill of the
    /// look's main button with white text, not a black shape (the owner's wish of 16 December 2026).
    var toastFill: Color { buttonFill }
    /// Sapporo 72 shows a noun's gender as the ink of its written article: blue for der, red for die, steel grey
    /// for das (the owner's choice of 16 December 2026 among three trial variants). The article stays written, so
    /// the colour never carries the gender alone. The three colours are those of the emblem of the 1972 Winter
    /// Games; no exact historical values are on record, these were proposed by the style reviewer. On the look's
    /// ground, block and well each stands at 4.6:1 or more in both appearances.
    /// nil in Munich 72, which shows gender as the field behind the word.
    func articleInk(_ gender: Gender) -> Color? {
        guard !isMunich else { return nil }
        switch gender {
        case .der: return Color(light: 0x0B4EA2, dark: 0x8DBBFF)
        case .die: return Color(light: 0xBE1E2D, dark: 0xFF8A8A)
        case .das: return Color(light: 0x55657A, dark: 0xB4C0CE)
        }
    }

    /// A word of the dictionary as it is written, its article in the ink of its gender. `code` is the dictionary's
    /// gender code; a plural-only noun ("pl") also starts with "die" and keeps plain ink.
    func worded(_ text: String, gender code: String?) -> Text {
        guard let gender = Gender(code: code) else { return Text(text) }
        return inked(text, only: gender)
    }

    /// The same for a word of the trainer, where the written article is all that tells the gender. In a pair
    /// ("der Täter, – / die Täterin, -nen") each word gets its own.
    func worded(_ text: String) -> Text {
        let words = text.components(separatedBy: " / ")
        return words.dropFirst().reduce(inked(words[0])) { Text("\($0) / \(inked($1))") }
    }

    private func inked(_ text: String, only expected: Gender? = nil) -> Text {
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, let gender = Gender(article: parts[0]), expected == nil || expected == gender,
              let ink = articleInk(gender) else { return Text(text) }
        return Text("\(Text(parts[0]).foregroundStyle(ink)) \(parts[1])")
    }

    /// Trainer progress in the dark appearance: the outline of the square of a word or block not started yet. There
    /// the filled empty square stood at about 1.3:1 on its block and could hardly be counted, so it is drawn hollow
    /// (the owner's decision after the final style review, 16 December 2026). The outline stands at 4.2:1 on Munich's
    /// dark block and at 3.9:1 on Sapporo's.
    var emptyStroke: Color { Color(light: 0x8FA3B8, dark: 0x6F86A3) }
    /// The tint handed to system controls and to the toolbar: in both looks what can be tapped has one colour.
    var controlTint: Color? { tint }

    /// Munich 72: the flat field behind a headword. Light blue for der, orange for die, green for das, silver for a
    /// word without gender. nil in Sapporo 72, which has no such field.
    func field(_ gender: Gender?) -> Color? {
        guard isMunich else { return nil }
        switch gender {
        case .der?: return Color(light: 0x7CC0E8, dark: 0x7CC0E8)
        case .die?: return Color(light: 0xF08A24, dark: 0xF08A24)
        case .das?: return Color(light: 0x7DBB4E, dark: 0x7DBB4E)
        // Silver, with its own darker value for the dark appearance: the light one was the brightest shape on
        // the screen there, and most words looked up are not nouns.
        case nil: return Color(light: 0xCBD8E2, dark: 0x9FB0BE)
        }
    }

    /// Ink on a gender field. The fields are light in both appearances, so the ink is always dark: its contrast on
    /// them is between 6.7:1 and 8.5:1.
    var fieldInk: Color { Color(light: 0x14202B, dark: 0x14202B) }
}

extension EnvironmentValues {
    @Entry var theme = Theme(style: .standard)
}

/// Munich 72: a headword on the flat field of its gender. The same header stands on the dictionary card, on the
/// trainer's card and in the feedback after an answer.
struct WordHeader: View {
    @Environment(AppModel.self) private var app
    @Environment(\.theme) private var theme
    /// The line above the word: "die · feminine", or the part of speech.
    let label: String
    let word: String
    /// What the speaker button reads.
    let spoken: String
    let field: Color
    /// Shows the dictionary's book icon before the label, where the header is all that marks the source.
    var fromDictionary = false
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if fromDictionary {
                    Image(systemName: "book.closed.fill").accessibilityLabel(app.t("Словарь", "Dictionary"))
                }
                Text(label)
            }
            .font(.footnote.weight(.semibold))
            // The speaker stands at the middle of the word's height and at a size that goes with it, as on the
            // sketches the looks were chosen from.
            HStack(alignment: .center, spacing: Theme.speakerGap) {
                FittedWord(text: word, size: compact ? 22 : 34, style: compact ? .title2 : .largeTitle)
                SpeakButton(text: spoken, font: compact ? .body : .title2).tint(theme.fieldInk)
            }
        }
        .foregroundStyle(theme.fieldInk)
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(field)
    }
}

/// A headword on one line. A long word is set smaller, step by step down to 60 % of its size, until it fits; a word
/// or expression that does not fit even then wraps at the smallest size.
struct FittedWord: View {
    let text: String
    /// The word as it is drawn when it is not plain: with its article in the ink of its gender (Sapporo 72).
    var shown: Text?
    @ScaledMetric private var size: CGFloat
    var weight = Font.Weight.bold

    init(text: String, size: CGFloat, style: Font.TextStyle, weight: Font.Weight = .bold, shown: Text? = nil) {
        self.text = text
        self.shown = shown
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach([1.0, 0.9, 0.8, 0.7, 0.6], id: \.self) { factor in
                (shown ?? Text(text)).font(.system(size: size * factor, weight: weight)).lineLimit(1).fixedSize()
            }
            (shown ?? Text(text)).font(.system(size: size * 0.6, weight: weight)).fixedSize(horizontal: false, vertical: true)
        }
        .textSelection(.enabled)
    }
}

/// A secondary button as a capsule. Munich 72 draws it as an outline, so that a filled shape stays the mark of a
/// screen's one main action; the standard look keeps the system's bordered capsule.
struct CapsuleButtonStyle: ButtonStyle {
    @Environment(\.theme) private var theme
    @Environment(\.isEnabled) private var isEnabled
    var large = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font((large ? Font.body : .subheadline).weight(theme.isMunich ? .semibold : .regular))
            .foregroundStyle(theme.tint)
            // The padding and the text size are never reduced to make a row fit: the owner prefers a row that
            // scrolls a little to buttons that look squeezed (16 December 2026).
            .padding(.horizontal, large ? 16 : 11)
            // The capsule is 36 points high: at 44 and then at 40 it looked heavy around one word (the owner,
            // twice on 16 December 2026). The area that takes the tap stays 44 points high.
            .frame(minHeight: 36)
            .background(fill(pressed: configuration.isPressed), in: Capsule())
            .overlay { if theme.isMunich { Capsule().strokeBorder(theme.tint, lineWidth: 1.5) } }
            .opacity(isEnabled ? 1 : 0.4)
            .padding(.vertical, 4).contentShape(Rectangle()).padding(.vertical, -4)
    }

    private func fill(pressed: Bool) -> Color {
        if theme.isMunich { return pressed ? theme.tint.opacity(0.15) : .clear }
        return theme.well.opacity(pressed ? 0.6 : 1)
    }
}

extension View {
    /// A larger tap target around a small glyph, at least 44 by 44 points, without making the layout larger: the
    /// glyph keeps its place and its neighbours keep theirs.
    func tapArea(_ extra: CGFloat = 12) -> some View {
        padding(extra).contentShape(Rectangle()).padding(-extra)
    }

    /// An icon keeps its thin line when the phone's Bold Text setting is on. Text follows that setting; the icons
    /// of the toolbar, the speaker and the clear button of the feed do not (the owner, 16 December 2026: he
    /// preferred the thin line of screenshots taken without the setting, in both looks).
    func thinLine() -> some View {
        environment(\.legibilityWeight, .regular)
    }

    /// A list on the theme's ground, which shows behind the rows.
    func themedList(_ theme: Theme) -> some View {
        scrollContentBackground(.hidden).background(theme.ground.ignoresSafeArea())
    }

    /// A page that is not a list, on the theme's ground.
    func themedGround(_ theme: Theme) -> some View {
        background(theme.ground.ignoresSafeArea())
    }
}

extension TrainerUnit {
    /// What Munich 72 writes on the gender field for a unit of the trainer: the line above the word, the word
    /// without its article, and the gender when the unit is one noun.
    func header(ru: Bool) -> (label: String, word: String, gender: Gender?) {
        let form = spoken
        let parts = form.split(separator: " ", maxSplits: 1).map(String.init)
        if kind == "noun", parts.count == 2, let gender = Gender(article: parts[0]), !parts[1].contains(",") {
            let name: String
            switch gender {
            case .der: name = ru ? "мужской род" : "masculine"
            case .die: name = ru ? "женский род" : "feminine"
            case .das: name = ru ? "средний род" : "neuter"
            }
            return (parts[0] + " · " + name, parts[1], gender)
        }
        let label: String
        switch kind {
        case "noun": label = ru ? "существительное" : "noun"
        case "verb": label = ru ? "глагол" : "verb"
        case "adj": label = ru ? "прилагательное" : "adjective"
        case "adv": label = ru ? "наречие" : "adverb"
        case "prep": label = ru ? "предлог" : "preposition"
        case "phrase": label = ru ? "выражение" : "phrase"
        default: label = ru ? "слово" : "word"
        }
        return (label, form, nil)
    }
}
