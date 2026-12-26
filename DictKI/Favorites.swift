import DictCore
import SwiftUI
import UIKit

/// The words the learner keeps. A word opens its card in the feed; a swipe takes it out of the list.
struct FavoritesScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @Binding var path: NavigationPath

    var body: some View {
        List {
            if !model.favorites.isEmpty {
                Section {
                    ForEach(model.favorites) { favorite in
                        Button { open(favorite) } label: { FavoriteLine(favorite: favorite) }
                            .buttonStyle(.plain)
                            .listRowBackground(theme.surface)
                    }
                    .onDelete { model.removeFavorites(at: $0) }
                } footer: {
                    // Only how a word is added: how it is taken out the owner found superfluous here
                    // (16 December 2026). The card shows "Remove" under itself when it is swiped again, and a
                    // line of this list is swiped away as in any list.
                    Text(model.t("Чтобы добавить слово, смахните его карточку в ленте влево.",
                                 "To add a word, swipe its card in the feed to the left."))
                        .foregroundStyle(theme.secondaryInk)
                }
            }
        }
        .themedList(theme)
        .overlay {
            // The star and how a word gets here, in one short sentence of the owner's wording. It names the feed,
            // because on this page no card is in sight; the learner knows the word from the line "Feed cleared".
            // That the list is empty is seen without the words "nothing here yet"; the star in the middle the owner
            // wanted back (all on 16 December 2026).
            if model.favorites.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "star").font(.system(size: 48)).foregroundStyle(theme.placeholder)
                        .accessibilityHidden(true)
                    Text(model.t("Смахните карточку слова в ленте влево, и оно появится здесь.",
                                 "In the feed, swipe a word's card to the left, and it will appear here."))
                        .foregroundStyle(theme.secondaryInk)
                        .multilineTextAlignment(.center)
                }
                .padding(.horizontal, 40)
            }
        }
        .navigationTitle(model.t("Избранное", "Favourites"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func open(_ favorite: Favorite) {
        guard let entry = model.entry(for: favorite) else {
            model.say(model.t("Этого слова больше нет в словаре", "This word is no longer in the dictionary"))
            return
        }
        model.open(entry)
        path = NavigationPath()
    }
}

/// One favourite word: the word and, under it, what the dictionary says it means.
struct FavoriteLine: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let favorite: Favorite

    var body: some View {
        let entry = model.entry(for: favorite)
        VStack(alignment: .leading, spacing: 2) {
            theme.worded(favorite.headword, gender: entry?.gender).font(.body.weight(.semibold))
            if let entry, let gloss = model.engine?.db.displayGloss(entry, model.lang) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(gloss.text).font(.subheadline).foregroundStyle(theme.secondaryInk).lineLimit(2)
                    if gloss.ai { PreparedMark() }
                }
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A dictionary card that is swiped to the left adds its word to the favourites, or takes it out when it is there.
/// The card carries no mark of its own (the owner did not want one more icon on it), so what the swipe will do shows
/// under the card while it moves, and a short line confirms it afterwards.
/// The swipe has to be meant: it starts only on a movement to the left that is clearly more sideways than up or down,
/// and it counts only when the card is let go beyond `trigger`; before that the card goes back and nothing happens.
struct FavoriteSwipe: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    let entry: Entry
    @State private var pull: CGFloat = FavoriteSwipe.pullFromArguments
    @State private var armed = FavoriteSwipe.pullFromArguments >= FavoriteSwipe.trigger

    /// How far the card has to be pulled before letting go counts.
    static let trigger: CGFloat = 110
    /// `-autoswipe <points>` draws the card as if it were pulled that far, for a screenshot.
    private static var pullFromArguments: CGFloat { Automation.value("-autoswipe").flatMap(Double.init).map { CGFloat($0) } ?? 0 }

    func body(content: Content) -> some View {
        let isFavorite = model.isFavorite(entry)
        content
            .offset(x: -pull)
            .background(alignment: .trailing) {
                VStack(spacing: 4) {
                    Image(systemName: isFavorite ? "star.slash.fill" : "star.fill").font(.title2)
                    Text(isFavorite ? model.t("Убрать", "Remove") : model.t("В избранное", "Keep")).font(.caption2.weight(.semibold))
                }
                .foregroundStyle(theme.tint)
                .scaleEffect(armed ? 1.15 : 0.9)
                .opacity(armed ? 1 : Double(min(pull / Self.trigger, 1)) * 0.6)
                // As tall as the card, so that the enlarged icon and its caption are cut only at the sides.
                .frame(width: max(pull, 0))
                .frame(maxHeight: .infinity)
                .clipped()
                .accessibilityHidden(true)
            }
            .gesture(LeftSwipe { distance in
                // Past the trigger the card follows the finger more slowly, so the trigger is felt.
                pull = distance <= Self.trigger ? distance : Self.trigger + (distance - Self.trigger) * 0.35
                armed = distance >= Self.trigger
            } ended: { distance, cancelled in
                if !cancelled, distance >= Self.trigger { model.toggleFavorite(entry) }
                armed = false
                withAnimation(.spring(duration: 0.3)) { pull = 0 }
            })
            .sensoryFeedback(.impact(weight: .medium), trigger: armed) { _, now in now }
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: Text(isFavorite ? model.t("Убрать из избранного", "Remove from favourites")
                                                        : model.t("Добавить в избранное", "Add to favourites"))) {
                model.toggleFavorite(entry)
            }
    }
}

/// A drag to the left with one finger. It begins only when the finger moves leftwards and much more sideways than
/// vertically, and the scroll view around it waits for that decision, so scrolling the feed is never taken for a swipe
/// and a swipe never scrolls the feed.
private struct LeftSwipe: UIGestureRecognizerRepresentable {
    /// How far to the left the finger has moved, in points; never negative.
    let changed: (CGFloat) -> Void
    /// The distance at the end, and whether the system broke the gesture off.
    let ended: (CGFloat, Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let distance = max(0, -pan.translation(in: pan.view).x)
        switch pan.state {
        case .began, .changed: changed(distance)
        case .ended: ended(distance, false)
        case .cancelled, .failed: ended(0, true)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// Leftwards, and at least three times more sideways than vertical.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return velocity.x < 0 && abs(velocity.x) > 3 * abs(velocity.y)
        }

        /// The scroll view's own drag waits until this one has begun or given up.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }
    }
}
