import SwiftUI
import UIKit

/// German text of a row of the feed whose selection menu carries one item of the app's own after the system's.
///
/// SwiftUI's `Text` selects a word on a long press as well, with Copy, Look Up and Translate, but gives no way into
/// that menu (iOS 27). A text view does: its delegate is asked for the menu. So the words stay drawn by a `Text`, as
/// everywhere in the feed, and a text view with the same words in no colour lies over them and does the selecting:
/// what it draws is the highlight, the handles and the menu.
///
/// The text view is made when a finger first lands on the text. A row made with its text view takes four times as
/// long to come on screen as one with a selectable `Text`, and a feed has hundreds of rows that are never pressed.
///
/// The `Text` has a renderer that changes nothing. With one, `Text` breaks its lines as a text view does, also where
/// a line is squeezed a little to take one more word; a plain `Text` breaks such a line (a few rows in a hundred
/// thousand), and the highlight would then lie beside the words.
///
/// In a row this view must stand in front of a selectable `Text` under it (`zIndex`): the system's selection of that
/// `Text` reaches over its own frame and, from the front, takes the long presses on the line above.
struct MenuText: View {
    /// The item added to the selection menu.
    struct Item {
        let title: String
        let symbol: String
        let action: () -> Void
    }

    let text: String
    /// The colour of the selection and its handles.
    let tint: Color
    let item: Item

    var body: some View {
        Text(text).font(.body)
            .textRenderer(AsMeasured())
            // Its own selection would take the long press and show the menu without the item.
            .textSelection(.disabled)
            .overlay(alignment: .topLeading) { SelectionLayer(text: text, tint: tint, item: item) }
    }

    /// A text view that only selects: no editing, no scrolling, no margins of its own.
    static func textView() -> UITextView {
        let view = UITextView(usingTextLayoutManager: true)
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        // Among several scroll views the system does not know which one a tap on the status bar sends to its top.
        view.scrollsToTop = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.dataDetectorTypes = []
        view.textDragInteraction?.isEnabled = false
        // A scroll view by its class only: it must not take part in what the feed does at its edges.
        for edge in [view.topEdgeEffect, view.leftEdgeEffect, view.bottomEdgeEffect, view.rightEdgeEffect] { edge.isHidden = true }
        return view
    }

    /// How much taller than the `Text` the text view is. A text view counts the space under the last line as part
    /// of that line and `Text` does not, and a text view that is not tall enough for its last line leaves it out.
    static func room(under font: UIFont) -> CGFloat { max(0, font.leading).rounded(.up) + 1 }

    /// Puts the string into the text view the way `Text` lays it out: its font, lines broken as a label breaks
    /// them. The words have no colour, since the `Text` under the text view shows them. The text is set only when
    /// it is another: setting it again would drop a selection, and a row is drawn again whenever a translation
    /// arrives next to it.
    static func show(_ text: String, font: UIFont, in view: UITextView) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakStrategy = .standard
        // `Text` begins every line at the leading edge. A text view left to itself begins a paragraph whose first
        // word is written right to left at the other edge, and the words would not lie over the ones shown (one
        // example of the dictionary begins with an Arabic word). The view is in its hierarchy by now, and has its
        // direction from there.
        paragraph.alignment = view.effectiveUserInterfaceLayoutDirection == .rightToLeft ? .right : .left
        let shown = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: UIColor.clear, .paragraphStyle: paragraph])
        if !shown.isEqual(to: view.attributedText) { view.attributedText = shown }
    }
}

/// Draws the lines as they come. It is there for what it does to the line breaks (see `MenuText`).
private struct AsMeasured: TextRenderer {
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout { context.draw(line) }
    }
}

private struct SelectionLayer: UIViewRepresentable {
    let text: String
    let tint: Color
    let item: MenuText.Item

    func makeUIView(context: Context) -> SelectionArea { SelectionArea() }

    func updateUIView(_ view: SelectionArea, context: Context) {
        // The font `Text` itself draws with here: the text size and Bold Text are in it already.
        let font = Font.body.resolve(in: context.environment.fontResolutionContext).ctFont as UIFont
        view.show(text, font: font, tint: UIColor(tint), item: item)
    }

    /// The frame of the text, which the overlay proposes.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SelectionArea, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions(by: .zero)
    }
}

/// The place of the text view over a text, empty until a finger lands on it.
final class SelectionArea: UIView, UITextViewDelegate {
    private var text = ""
    private var font = UIFont.preferredFont(forTextStyle: .body)
    private var item: MenuText.Item?
    private var textView: UITextView?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        // VoiceOver reads the `Text` underneath, and the row offers "Sources" as an action of its own.
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code only") }

    func show(_ text: String, font: UIFont, tint: UIColor, item: MenuText.Item) {
        self.text = text
        self.font = font
        self.item = item
        tintColor = tint
        guard let textView else { return }
        MenuText.show(text, font: font, in: textView)
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        textView?.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height + MenuText.room(under: font))
    }

    /// The handles of a selection hang outside the lines, and the text view knows where they can be taken.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        if super.point(inside: point, with: event) { return true }
        guard let textView else { return false }
        return textView.point(inside: convert(point, to: textView), with: event)
    }

    /// The first touch on the text makes the text view, before the system decides whom the touch belongs to: the
    /// same touch then selects. Whatever the text view does not take passes through.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if textView == nil, window != nil, bounds.contains(point) { makeTextView() }
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }

    private func makeTextView() {
        let view = MenuText.textView()
        view.delegate = self
        // Into the hierarchy first: the text is aligned by the layout direction, which the view has from its parent.
        addSubview(view)
        MenuText.show(text, font: font, in: view)
        textView = view
        setNeedsLayout()
        layoutIfNeeded()
    }

    func textView(_ textView: UITextView, editMenuForTextInRanges ranges: [NSValue], suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let item else { return nil }
        let own = UIAction(title: item.title, image: UIImage(systemName: item.symbol)) { [weak textView] _ in
            // The selection was the way to the menu and has done its work.
            textView?.selectedTextRange = nil
            item.action()
        }
        // The item stands after the system's own. At an accessibility text size that list is longer than the screen
        // and its end out of sight, so there the item follows the system's first group, which is Copy.
        var actions = suggestedActions
        let large = textView.traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        actions.insert(own, at: large ? min(1, actions.count) : actions.count)
        return UIMenu(children: actions)
    }
}
