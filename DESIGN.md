---
name: dict.ki
description: Offline German dictionary with a word trainer for iPhone. Two looks, Munich 72 and Sapporo 72.
colors:
  munich-ground: "#EAF4FB"
  munich-ground-dark: "#0C1820"
  munich-surface: "#FFFFFF"
  munich-surface-dark: "#172530"
  munich-well: "#EAF4FB"
  munich-well-dark: "#0C1820"
  munich-tint: "#1C6FB8"
  munich-tint-dark: "#7FC0EE"
  munich-button-fill: "#1C6FB8"
  munich-model: "#6A4C9C"
  munich-model-dark: "#A88EE0"
  munich-secondary-ink: "#3C4B58"
  munich-secondary-ink-dark: "#A9B8C4"
  munich-started: "#4FA3DA"
  munich-started-dark: "#4C8DB8"
  munich-empty: "#D3DEE7"
  munich-field-der: "#7CC0E8"
  munich-field-die: "#F08A24"
  munich-field-das: "#7DBB4E"
  munich-field-none: "#CBD8E2"
  munich-field-none-dark: "#9FB0BE"
  munich-field-ink: "#14202B"
  sapporo-ground: "#FFFFFF"
  sapporo-ground-dark: "#04070B"
  sapporo-surface: "#EAF2FA"
  sapporo-surface-dark: "#1D2A3A"
  sapporo-well: "#D6E4F2"
  sapporo-well-dark: "#2D3F56"
  sapporo-tint: "#1F5FBF"
  sapporo-tint-dark: "#6FA8FF"
  sapporo-button-fill: "#1F5FBF"
  sapporo-button-fill-dark: "#2F6FD6"
  sapporo-model: "#7A3FC4"
  sapporo-model-dark: "#C39BFF"
  sapporo-secondary-ink: "#475569"
  sapporo-secondary-ink-dark: "#A6B4C6"
  sapporo-started: "#5C97E6"
  sapporo-started-dark: "#3F6FA8"
  sapporo-empty: "#CBD8E6"
  sapporo-article-der: "#0B4EA2"
  sapporo-article-der-dark: "#8DBBFF"
  sapporo-article-die: "#BE1E2D"
  sapporo-article-die-dark: "#FF8A8A"
  sapporo-article-das: "#55657A"
  sapporo-article-das-dark: "#B4C0CE"
  placeholder: "#5B6B78"
  placeholder-dark: "#8494A3"
  empty-stroke-dark: "#6F86A3"
typography:
  headword-munich:
    fontFamily: "system"
    fontSize: "34px"
    fontWeight: 700
  headword-sapporo:
    fontFamily: "system"
    fontSize: "28px"
    fontWeight: 700
  headword-compact:
    fontFamily: "system"
    fontSize: "22px"
    fontWeight: 700
rounded:
  square: "2px"
  form-cell: "6px"
  block-munich: "10px"
  field-sapporo: "12px"
  block-sapporo: "14px"
  toast: "22px"
spacing:
  speaker-gap: "3px"
  capsule-gap: "6px"
  block: "12px"
  screen-margin: "16px"
components:
  capsule-button:
    height: "36px"
    padding: "0 11px"
  clear-button:
    size: "44px"
  search-field:
    padding: "11px 14px"
  question-field:
    padding: "8px 14px"
  option-button:
    padding: "13px 14px"
    height: "48px"
  progress-square:
    size: "12px"
    rounded: "{rounded.square}"
---

# Design System: dict.ki

This file describes the interface as it ships. Every value comes from the Swift sources in `DictKI/` (mainly `Theme.swift`) and the colour sets in `DictKI/Assets.xcassets`. Lengths are SwiftUI points; the frontmatter writes them as `px` only because its format asks for it. "The owner" is the person who decides on the product.

## Overview

dict.ki is an offline German dictionary with a word trainer for iPhone (SwiftUI, iOS 27, portrait). The interface is in English and Russian. A learner types a word or a phrase, reads the dictionary's card, opens forms or examples, may ask the language model on the phone, and learns words from sets in the trainer.

The decisions follow six principles:

- **The source of every text is visible.** Dictionary content stands in a block with a book icon. What the model wrote stands in a violet-tinted block with sparkles. The icon always accompanies the fill, so colour never carries the source alone.
- **Gender is shown before the word is read**, and never by colour alone: the article is always written.
- **Few controls on screen.** A new function gets a gesture or a place in an existing control before it gets an icon.
- **One main action per screen.** Only that action is a filled prominent button.
- **Proportions are not squeezed to fit.** Padding and text size stay as designed. A row scrolls instead.
- **System parts stay system parts**: navigation bars, lists, forms, dialogs, switches and segmented pickers are the platform's own.

The app has two looks, chosen in Settings. The stored value is `munich` (the default) or `standard` (Sapporo 72, a historical name).

| | Munich 72 | Sapporo 72 |
|---|---|---|
| Ground | light blue | white |
| Blocks | white | icy blue |
| Gender of a noun | a flat coloured field behind the headword | the ink of the written article |
| Standing off the ground | outlines, no shadow anywhere | fills; one soft shadow, under the clear button |
| Corner radius of a block | 10 | 14 |
| Secondary button | outlined capsule, semibold | filled capsule (well colour), regular |
| Headword on a card | 34, bold, without the article (the article is in the line above) | 28, bold, with the article |

## Colors

Each look has its own set. `Theme` returns the value for the current look and appearance. Blue marks what can be tapped and dictionary content, violet marks the model. The repetition mark is a dot in the same blue.

### Shared roles

| Token (`Theme`) | Munich 72 light | Munich 72 dark | Sapporo 72 light | Sapporo 72 dark | Used for |
|---|---|---|---|---|---|
| `ground` | `#EAF4FB` | `#0C1820` | `#FFFFFF` | `#04070B` | behind everything |
| `surface` | `#FFFFFF` | `#172530` | `#EAF2FA` | `#1D2A3A` | a block of content, list rows, the search field |
| `well` | `#EAF4FB` | `#0C1820` | `#D6E4F2` | `#2D3F56` | a form cell inside a block; the fill of Sapporo's capsule buttons |
| `bubble` | = `surface` | = `surface` | = `well` | = `well` | the learner's own question, a notice |
| `tint` | `#1C6FB8` | `#7FC0EE` | `#1F5FBF` | `#6FA8FF` | everything tappable, icons, a full progress square |
| `buttonFill`, `toastFill` | `#1C6FB8` | `#1C6FB8` | `#1F5FBF` | `#2F6FD6` | prominent buttons and the confirmation line, with white text |
| `dictionary` | = `tint` | = `tint` | `#1F5FBF` | `#6FA8FF` | the book icon and title of a dictionary block |
| `model` | `#6A4C9C` | `#A88EE0` | `#7A3FC4` | `#C39BFF` | sparkles, title, outline and (at 10 % opacity) fill of model content |
| `secondaryInk` | `#3C4B58` | `#A9B8C4` | `#475569` | `#A6B4C6` | translations, notes, captions |
| `startedFill` | `#4FA3DA` | `#4C8DB8` | `#5C97E6` | `#3F6FA8` | progress square: started |
| `emptyFill` | `#D3DEE7` | not drawn | `#CBD8E6` | not drawn | progress square: not started, light appearance |
| `emptyStroke` | not drawn | `#6F86A3` | not drawn | `#6F86A3` | progress square: not started, dark appearance (outline) |
| `placeholder` | `#5B6B78` | `#8494A3` | `#5B6B78` | `#8494A3` | prompt text and icons of the fields, the star of the empty favourites |
| `due` | = `tint` | = `tint` | = `tint` | = `tint` | the repetition mark |

Sapporo's `tint`, `buttonFill`, `dictionary` and `model` are the asset colours `AccentColor`, `ButtonFill`, `DictTint` and `ModelTint`. `Theme` also defines a dark `emptyFill` (`#2A3A46`, `#2C3A4C`) and a light `emptyStroke` (`#8FA3B8`); no view draws them.

### Gender

| Gender | Munich 72: field behind the headword | Sapporo 72: ink of the article, light | Sapporo 72: ink of the article, dark |
|---|---|---|---|
| der | `#7CC0E8` | `#0B4EA2` | `#8DBBFF` |
| die | `#F08A24` | `#BE1E2D` | `#FF8A8A` |
| das | `#7DBB4E` | `#55657A` | `#B4C0CE` |
| none (not a noun, plural only) | `#CBD8E2` light, `#9FB0BE` dark | plain ink | plain ink |

Munich's der, die and das fields have the same value in both appearances, and the ink on every field is `#14202B` in both. Sapporo's three inks are a proposal of the style reviewer after the emblem of the 1972 Winter Games; the code notes that no exact historical values are on record.

### System colours in use

The verdict of an exercise and the right and wrong states of an option use the system green and red. The government line of a trainer word (preposition and case) and its highlight in a sentence use the system orange. Errors in the trainer's list use the system red, and so does the caption of a word set in trouble. The line of a model row that says why its download or deletion failed is red too, in `errorInk`: the reds of Sapporo's "die" (`#BE1E2D` in light, `#FF8A8A` in dark), at 5.4:1 or more on the rows' `surface` in both looks, where the system red stood near 3.4:1 in light. That line goes when Settings is closed. A download that has no network says "waiting for the network" in place of "downloading", and its bar turns the grey of a download that stopped: the system holds it and goes on by itself. The line under the question field says it in the row's words and stays one line long ("Gemma 4 E4B: waiting for the network, 37%"). The empty word screen shows the same grey bar then, and does not say that the download goes on. The unselected radio circle in the model list uses the system secondary colour, and the chevron of a choice row the tertiary one.

### Named Rules

**The Source Rule.** Dictionary text stands on `surface` with the book icon. Model text stands on the model colour at 10 % opacity with sparkles. A translation the model wrote inside a dictionary block carries small sparkles of its own, and a row of prepositions whose German the model wrote carries them beside its pattern too. No text is shown without one of the two marks.

**The One Colour Rule.** What can be tapped has the look's `tint`, and so have icons that only inform (the "ready" tick, the session's tick, the repetition dot, the icons of the model list). Exceptions, each with a meaning: source icons, green and red for a right and a wrong answer, dark ink on a gender field.

## Typography

The only typeface is the system font, set through SwiftUI text styles, so all text follows Dynamic Type. The point sizes of the text styles are the system's and are not written in the code. Explicit sizes appear in five places: the headword (34, 28, 22), the glyph of the clear button (17, medium), the tick of the summary (56), the star of the empty favourites (48).

| Role | Style in code | Where |
|---|---|---|
| Headword | 34 bold relative to `largeTitle` (Munich card), 28 bold relative to `title` (Sapporo card), 22 bold relative to `title2` (feedback) | dictionary card, trainer card, feedback |
| Meaning on a card | `title3` (Munich), `body` (Sapporo) | under the headword |
| Sentence of an exercise | `title3` medium | exercise |
| Summary title | `title2` semibold | "Session finished" |
| Row and button titles | `headline` | trainer rows, study button, "Which one did you mean?", the toolbar title |
| Body | `body`; semibold for a German word in a list, medium for a trainer word or an example sentence | rows, words of a sentence, favourites |
| Secondary line | `subheadline`, mostly in `secondaryInk` | translations, form cells, hints, the confirmation line (medium), capsule buttons |
| Line above the headword | `footnote` semibold (Munich field), `caption` semibold (block header) | gender or part of speech, block titles |
| Small print | `footnote`, `caption`, `caption2` | notes, the model line, progress counts, the small sparkles |

A headword stays on one line: `FittedWord` tries 100, 90, 80, 70 and 60 % of its size and wraps at 60 % only when nothing fits. Counts that change in place use monospaced digits (progress line, session heading, summary).

## Layout

- Screen margin: 16 at the sides of the feed, the fields, the bottom bar and the trainer's pages.
- A block has 12 of padding inside and 12 of air above it. The air belongs to the block, so a lookup brought to the top of the screen keeps it.
- Inside a block: 8 between the header line and the content, 6 between the icon and the title of a header.
- A headword and its speaker are 3 apart (`Theme.speakerGap`). The speaker has 6 of padding of its own, so the icon stands 9 from the word. At 14 it looked detached.
- Word header on a Munich gender field: 12 horizontal, 10 vertical, 2 between the label line and the word.
- Capsule button: 36 high, 11 of horizontal padding (16 for the large variant), 6 between buttons in a row; the row of section buttons is at least 40 high.
- Search field: 14 horizontal, 11 vertical inside. Question field: 14 horizontal, 8 vertical, which gives the same height because its send button is taller than a line of text.
- Toolbar icons are drawn into boxes 27 high (27 wide; the graduation cap 32 wide and 3 lower, so that its board is level with the star). The title is set 2 lower than the system puts it.
- Round clear button: 44 by 44, 16 from the right edge and 12 from the bottom of the feed. The feed ends with 76 of empty room so the last lines can be scrolled clear of it.
- Trainer: progress squares 12 by 12 with 3 between them, wrapping to as many lines as needed; 16 between the parts of an exercise, 10 between options, 8 between the options and the verdict.

## Elevation & Depth

Munich 72 is flat: no shadow anywhere. A shape stands off the ground by its fill and, where it can be tapped or belongs to the model, by an outline: 2 for the search field, the question field and a model block; 1.5 for capsule buttons and the clear button; 1 at 40 % opacity for an answer option.

Sapporo 72 has no outlines of its own. Blocks stand off the white ground by their icy fill. There is exactly one shadow: under the round clear button, black at 18 % opacity, radius 6, offset 2 down. In the dark appearance a shadow cannot be seen on the nearly black ground, so there the button takes the fill `#2D3F56` (white in light). An answer option carries the system separator colour at 50 % opacity as a 1-point edge.

## Shapes

| Shape | Radius |
|---|---|
| Block, card, bubble, notice (drawn by the app) | 10 in Munich 72, 14 in Sapporo 72 |
| Search field, question field, answer option | 10 in Munich 72, 12 in Sapporo 72 |
| Form cell inside a Munich card | 6 |
| Progress square | 2 |
| Confirmation line | 22 (a capsule while the text is one line) |
| Secondary buttons | capsule |
| Clear button | circle |
| List rows, forms, prominent buttons, pickers | the system's own |

## Components

### Word card

- Munich 72: a gender field from edge to edge (book icon and a label such as "die · feminine" in `footnote` semibold, the headword without article at 34, the speaker at `title2`), then on white the meaning in `title3` and the key forms as cells (label in `tint`, value in ink, `well` fill). The cells stand in a row, or in a column when the row does not fit. The whole card is clipped to the block radius.
- Sapporo 72: one dictionary block. Header line: book icon and "noun · feminine" or the part of speech. Then the headword with its article at 28, the article in the ink of its gender, the speaker at `title3`; the meaning in `body`; the key forms as one grey line.
- A plural-only noun has no gender: silver field in Munich 72, plain ink in Sapporo 72.
- Other words with the same spelling follow in one block, "Other translations". A row opens that word.
- A swipe to the left adds the word to the favourites or removes it (see Favourites).
- The last line of the card is "Sources" in `footnote` and `tint`, at the right edge. It opens the sheet of that name (see Sources). The card shows it only when the app carries the sources of its dictionary.
- Rule: the same header construction is used on the dictionary card, the trainer's card and the feedback. The article is always written. The colour only repeats it.

### Dictionary and model blocks

- Structure: a header line (`caption` semibold, source icon, optional title) and the content, 12 of padding, the block radius.
- Dictionary: `surface` fill, header in the `dictionary` colour. Model: the `model` colour at 10 % opacity, header in `model`; Munich 72 adds a 2-point violet outline.
- States: a model block shows a spinner until the first text arrives. A sentence waiting for the model's translation shows "translating…" with small sparkles. "Translate more" is a capsule button inside the block.
- Related shapes on the ground: the learner's question (right-aligned, `bubble` fill), a notice (info icon, `footnote`, `bubble` fill), a list of choices (one `surface` row per candidate with a chevron), the words of a sentence (a two-column grid, German in `body` semibold, meaning in `secondaryInk`).
- Rule: never show model text in a dictionary block without the sparkles, and never mark the source by colour without its icon.

### Feed and clear button

- The feed keeps everything found since it was last cleared. A new lookup is added below and brought to the top of the screen. While the model writes, the screen follows the text.
- The clear button is a 44-point circle over the lower right corner of the feed with an eraser symbol (`eraser.line.dashed`, 17, medium) in `tint`. Munich 72: `surface` fill and a 1.5 outline. Sapporo 72: white fill (`#2D3F56` in dark) and the shadow. It is shown only when the feed has content.
- Rule: clearing asks nothing. The undo line is the safety. The symbol is an eraser, not a bin: nothing kept is thrown away.

### Confirmation and undo line

- A line at the bottom of the feed: white `subheadline` medium text on `toastFill`, radius 22. It appears and leaves with a 0.2 s ease-out fade and a move from the bottom.
- Plain confirmation ("Added to favourites"): 76 from each side, clear of the round button, gone after 1.8 s.
- After a clearing ("Feed cleared"): 16 from each side with a bold "Undo" button at least 44 high, gone after 5 s.
- At large text sizes the text wraps between words and the line grows downwards. The button stays whole.
- Rule: the line has the fill of the look's main button, never a black shape. It stands at the bottom, because at the top it covered the header of the card it spoke about.

### Search and question fields

- Search field: magnifier and prompt in `placeholder`, `surface` fill; Munich 72 adds a 2-point `tint` outline. A clear-text button appears when there is text. It stands 6 under the toolbar, with a divider under it.
- Question field: sparkles in `model` on the left, one to three lines of text, a send button (`arrow.up.circle.fill`, `title2`, `model`), disabled while empty or while the model is busy. Fill: `model` at 10 % opacity; Munich 72 adds the 2-point violet outline.
- The question field lives in the bottom bar, which stands on `surface` in Munich 72 and on `ground` in Sapporo 72. A quiet line under it names the model that answers (`footnote`, `secondaryInk`); it is hidden while the keyboard is up.
- Rule: the two fields have the same shape and height. The question field has the model's colours because what is typed there goes to the model.

### Section buttons

- Four capsule buttons above the question field when a word is open: Forms, Examples, Prepositions, Expressions. They are disabled (40 % opacity) while the model is busy.
- Capsule style: `subheadline` (`body` for the large variant used by the examples on the empty screen), text in `tint`. Munich 72: semibold, 1.5 outline, clear fill, `tint` at 15 % when pressed. Sapporo 72: regular weight, `well` fill, 60 % of it when pressed.
- Rule: the row scrolls horizontally. Padding and text size are never reduced to make it fit.

### Favourites

- Adding: a dictionary card is swiped to the left. Under the moving card a star with "Keep" (or a crossed star with "Remove") appears in `tint`. Letting go beyond 110 points toggles the favourite; before that the card returns and nothing happens. Past 110 the card follows the finger at 35 % of its speed, the icon grows from 0.9 to 1.15 and a medium haptic fires. The swipe begins only on a leftward movement at least three times more sideways than vertical, so it never competes with scrolling. The card returns with a 0.3 s spring.
- The list page is a system list: the word in `body` semibold (article inked in Sapporo 72), the meaning in `subheadline`, system swipe-to-delete, a footer that says how a word is added. A row opens the card in the feed.
- Empty list: a 48-point outline star in `placeholder` and one sentence. On the word screen, an empty feed shows the ten newest favourites in one block.
- Rule: the card carries no favourites icon.

### Sources

- A sheet on the look's `ground` with "Done" in the toolbar: where an entry comes from. Nothing on it asks the network. The navigation bar reads "Sources" with the word under it as the subtitle: opened at a row, the page starts in its middle and still says whose it is.
- Top: the word in `title2` bold, then the part of speech and the dictionary release in `footnote`, `secondaryInk`.
- Sections are dictionary blocks with the usual header line: "Wiktionary pages", "Examples", "Prepositions and cases", "Expressions". A section with nothing to show is left out.
- "Wiktionary pages" has one `footnote` line under its header, "Links open Wiktionary in the browser.", and one row a page. The name of the Wiktionary, in `tint`, opens the page. "Page authors" at the trailing edge opens its history. Each has the small arrow that says it opens the browser. The page's title follows the name only when it is not the headword ("German Wiktionary · Arbeit"). A row that does not fit on one line falls into a column.
- An example row, from top to bottom. Its number in `secondaryInk` beside the opening of the sentence in quotation marks, in `body`. Then the source, in `subheadline`: "Source:" in `secondaryInk` and the reference in ink, never shortened. Without a reference the same line reads "Source: not listed in this index", all in `secondaryInk`: it speaks of the index, since a Wiktionary page can cite a source that the build could not carry over. Where the index keeps the end of the sentence instead, the line reads "Ends with: …", because the end is never called a source. Last, one `footnote` line in `secondaryInk`: the Wiktionary and "Meaning:" with the meaning the example stands under. A meaning of up to 80 characters is whole. A longer one is cut after a whole word at about 60, and never inside a bracket: it runs to the closing mark when that is within 80, and ends before the bracket otherwise. A row of prepositions leads with its pattern in `subheadline` semibold.
- An opening with a quotation mark of its own that was cut gets the closing mark after its "…".
- A sentence a model wrote has, in place of the source line, the small sparkles and a line in the `model` colour. For a row of prepositions and cases it reads "Pattern and example prepared by a language model": the model wrote the whole row, and many of these patterns have no preposition or no case. For any other sentence, "Written by a language model".
- "Expressions" lists all of the entry, in the card's order. One that the index links to a dictionary entry of the same words is a row in `tint` with a chevron and opens that entry's sources one page deeper. Any other, also one whose words are an entry the index does not link, is a plain row in ink that cannot be tapped: under it "From the Wiktionary pages used for this entry" in `footnote`, and the sparkles with "Translation prepared by a language model" where that is so of the translation the card shows. When at least one row opens, a `footnote` line above the list says "Open an expression with a chevron to see its sources."
- The row the sheet was opened at stands on `markedFill` with a 3-point bar in the `dictionary` colour at its leading edge. `markedFill` is the `well`, and in dark Sapporo one step darker (`#2B3D53`), so that `tint` on it reaches 4.6:1. No outline, no animation.
- The row the sheet was opened at comes to the middle of the screen. One taller than the screen begins at the top, under the navigation bar, where its sentence is.
- The foot is three short `footnote` paragraphs: the licence, what language models prepared, and the one hint at the selection menu ("On a dictionary card, select a word in an example and choose Sources from the menu. The list opens at that example.").
- If the sources of an entry cannot be read, a notice says so and to check for an app update. It never advises to reinstall: the trainer's progress lives in the app's folder.
- The way in from a row of the feed is the system's own selection menu. A long press on the German of an example, of a row of prepositions or of an expression selects a word, as on any text, and the menu (Copy, Look Up, Translate, …) has one more item at its end, "Sources". It opens the sheet at that row. At an accessibility text size the system's list is longer than the screen, and the item follows "Copy" there. The words stay drawn as everywhere in the feed. From the first touch a text view with the same words in no colour lies over them and gives the selection, its handles and the menu (`MenuText`).
- Rule: no control is added to a row of the feed for its sources, and the long press keeps the meaning the system gives it.
- Rule: only one layout. A second one, a card a row, was built for comparison and removed (the owner, 26 December 2026).

### Settings

- A sheet with a system form on the look's `ground`, rows on `surface`, "Done" in the toolbar.
- Language and look are two segmented pickers in one section, each with a `footnote` line under it that names it.
- Trainer: one switch, "Study without sound", with a section footer that says what it does.
- Model list: a radio icon (`tint` when chosen), the name with a `tint` tick when the model is ready, details in `caption`, and icons in 32-by-32 slots at the right edge so they line up from row to row. A model not downloaded has Download (a cloud), one downloading has Stop (a cross) beside its bar, and one on the phone has Delete (a bin). A model whose download stopped has Continue (a circular arrow) and Cancel (a cross), the line "Not downloaded in full: 31 MB of 3.6 GB" and a still bar in `secondaryInk` (the owner, 19 December 2026: a Download and a Delete icon on such a row said nothing). The questions of the rows are asked by the list, one dialog for all of them. The slot grows with the text size (`@ScaledMetric`), and its tap area is 44 by 44 (`tapArea(6)`). When other open models are on the phone, Download first asks (19 December 2026): "Download and delete X" in red, "Download and keep both" and "Cancel"; the message gives the size of X and says that it goes once the new model has downloaded and works. When the phone has no room for both, the choice is "Delete X and download". The Download button of the empty word screen asks the same. A model that did not load shows the reason in `caption` instead of its size, and a tap on its row tries again. A failed download or deletion adds a `caption` line with the reason, and the row keeps its buttons. The line is in `errorInk`.
- Word sets, between the trainer's switch and the model list, built like the model list (19 December 2026). A row: the set's German title, a `caption` line that says "built-in", "from a file" or "hidden" and the number of words, and one icon in the same slot: `eye.slash` hides a built-in set, `eye` shows a hidden one again, `trash` deletes a set from a file after a confirmation that names its number of words and says the progress is kept. A hidden set stays in its place, title and caption in `placeholder`. A set left out because its words are another set's, or a file that did not open, has its reason in red in the caption. Two rows that would read the same show the set's id in the caption; two sets of one kind with one title name it in the question and for VoiceOver. The last row, "+ Add a set from a file", opens the system's choice of a file; an alert says what became of it. A footer says that a built-in set can only be hidden and that a deleted set comes back with its progress when its file is added again.
- Rule: every icon of the model list and of the word sets has the colour of the look. Delete is not red; the confirmation dialog that follows has the red button. The actions are icons, not words: words broke at the largest text sizes and squeezed the titles.

### Trainer tree, progress squares and repetition mark

- Sets, groups and blocks are system list pages. A row: the German title in `headline`, the repetition mark on the right when words are due, the title in the learner's language in `subheadline`, the squares, and a `caption` line "started 3 of 12 · learned 1".
- Squares: on a block one square is one word; on a group or set one square is one block. Full: `tint`. Started: `startedFill`. Not started: `emptyFill` in light, a 1.5 outline in `emptyStroke` in dark. In a block's word list each row starts with the same square, so the strip is the index of the list.
- The page of a set, group or block opens with the squares and one prominent button whose title is the status: Study, Repeat and study, Repeat, All learned, Break until a date. It is disabled when there is nothing to do. When words are due, the first trainer page opens with a block built the same way: a line with the repetition mark, "Due for repetition" and the number of words ("6 words"), and under it the prominent button "Repeat today". It counts all due words and starts a session of up to 40 checks across sets, the longest overdue first, without new words.
- When 30 or more checks are due across sets, new words wait and the button says Repeat. No note explains it: one did, and it puzzled more than it helped.
- Repetition mark: a small filled dot, `circle.fill` at the small image scale, in `due`; `subheadline` in a tree row and on the first page's block, `footnote` in a word row.
- A "…" menu on every page holds one action, the reset of the progress below that page, confirmed by a system dialog.
- The first page puts the sets of one level under a system section heading with the level, "B2", "A1" (the owner, 25 December 2026); sets without a level stand under none. Settings does the same with "Word sets · B2", "Word sets · A1", and "Other sets" for sets of no level after those.
- Sets are not taken away on the trainer's pages: no swipe, no menu item. Settings adds, hides and deletes them (the owner, 19 December 2026). With no set shown the first page says so and points to Settings.
- Rule: progress is always drawn as these squares, on every level and during a session. The study button has no status line under it.

### Trainer word card

- The word block is built like the dictionary card of the look (Munich 72: gender field with the word at 34; Sapporo 72: label line, the word with inked article at 28), followed by the form as the set writes it, the forms, the government line and the meaning.
- A second block holds the example sentence with the studied word highlighted (bold on a wash of the accent colour at 18 % opacity), its speaker and the translation.
- "I already know this" is a labelled system switch in a block of its own.
- Rule: one inked article per card, on the headword. The lines under it are plain.

### Exercise, verdict and feedback

- A session is a full-screen cover. Toolbar: a close cross and a heading in `subheadline` semibold ("New words · 2 of 7", "Left: 9"). While new words are looked through, a speaker on the right switches on reading each word aloud as its card comes up: `speaker.wave.2.fill` when on, `speaker.slash` when off. Listening reviews share this switch so the learner can mute a session without new cards. The choice holds for one session; every session starts without sound. With "Study without sound" on in the settings the speaker is not shown.
- The first listening review of a session with the sound off shows a question in place of the exercise: "This is a listening exercise" in `title3` medium, what it is and "Switch the sound on?" in body, a line in `subheadline` `secondaryInk` on how long the choice holds and the setting, and at the bottom a prominent "Switch the sound on" over a plain `tint` "Without sound".
- A listening review plays the word once. A large blue "Play again" on `surface` replaces the sentence so the spelling waits until feedback. With sound off, speech unavailable or VoiceOver running, the written question keeps the same four choices.
- Exercise: the session's squares, a prompt in `secondaryInk`, the sentence in `title3` medium with the word highlighted and, in a German sentence, the preposition with its case in orange, as on the card; then the options. The preposition exercise asks "Which preposition is missing?" over the German sentence with `___` in place of the preposition (the article after it stays; a contracted form such as "zum" goes as a whole), and the sentence in the learner's language under it in `subheadline` `secondaryInk`.
- "Which form fits after the preposition?" keeps the preposition in orange and replaces just the article or pronoun with `___`. The translation stays below to make the intended meaning clear. Four distinct forms use the same buttons and verdict as the preposition gap.
- "Which verb is missing?" leaves `___` in place of the verb, the rest of the phrase highlighted and the translation below. All four options match the missing form so the learner has to recall which verb goes with the phrase.
- “___ wartest du noch? — Auf das Paket.” gives the clue for choosing between “Worauf” and “Auf wen”. The completed question and “Ich warte noch darauf” wait until the verdict. A Russian usage note, when present, shows in `footnote` `secondaryInk` under the verdict after a wrong preposition, case or question word, and nowhere else.
- The verb form exercise shows “gehen → er … (Perfekt)” in `title3` medium and the meaning below in `subheadline` `secondaryInk`. The example sentence waits until feedback because it may give away the form.
- For beginners the first prompt can be “fahren → er … (Präsens)” so they practise the vowel change in “fährt”. The preview uses the same tense. Perfekt alternates with it as it does with Präteritum in other sets.
- Option: `surface` fill, at least 48 high, padding 14 by 13. Open: 1-point edge. Right: system green edge of 2, green fill at 14 % opacity, a tick. Wrong choice: system red edge of 2, red fill at 12 %, a cross. The other options drop to 50 % opacity. After the choice the options stop taking taps but are not disabled, so the right answer stays readable.
- To build a short phrase, tap a word to add it to the answer or tap it in the answer to put it back. Both rows of blue capsules wrap with the text size. "Check" appears at the target word count so the last tap can still be undone. After a mistake the right phrase follows the verdict.
- Verdict: 8 under the options, a filled green tick or red cross and the word "Right" or "Wrong" in ink (`subheadline` semibold).
- Feedback: 16 under the verdict, the word as a compact card (headword at 22), the sentence and its translation. "Next" appears as a large prominent button at the bottom.
- When the learner chose another word or its meaning, a `well` inset under the right meaning shows that word and its meaning. The label "Your choice" distinguishes the two without relying on colour.
- Typed exercise: the sentence in the learner's language as in the second exercise, under "Type the highlighted part in German, in its dictionary form". The field, the letters ä ö ü ß and the main button stand at the bottom, where "Next" stands after the answer, so the keyboard pushes them up and never covers them. The field has the search field's shape (`surface`, a 2-point `tint` outline in Munich 72), no autocorrection, capitals or writing tools, and a placeholder that names the parts to type ("Article and word") without giving "sich" away. The letters are capsule buttons and insert at the cursor. They stand beside the main button while they fit and above it at large text sizes. The main button says "Check", or "I don't know" while the field is empty; it takes no tap in the first half second, which would be the second tap of a quick double tap on "Next". Return checks too, but not an empty field. VoiceOver reads the sentence and then names the highlighted words, and reads out the verdict after "Check" and after "My answer is right too". After the check: the verdict as after a choice, then "Your answer:" with wrong parts struck through on a red wash (an accepted typo underlined), "Right answer:" with the parts that differ bold on a green wash, one `footnote` line in `secondaryInk` per remark, and a capsule button "My answer is right too" when the answer was judged wrong. Then the word's card and "Next".
- A right noun typed without its article: the field goes down with the keyboard, "The word is right. Which article does it take?" in body medium, and three option buttons, der, die and das each with the typed word. The choice is checked as if it had been typed.
- Typed feedback ignores extra spaces and final punctuation on both sides. VoiceOver and saved answers collapse spaces before shortening long text so the first words remain available. "My answer is right too" keeps the time of "Check" so crossing midnight cannot change the review day.
- Rule: the verdict belongs to the options and stands apart from the word's card. The colour of the verdict is carried by the icon; its word stays in ink. Options are not inked by gender in Sapporo 72: a red "die" beside the red wrong state would read as the mistake.

### Session summary

- Centred: a 56-point tick in `tint`, "Session finished" in `title2` semibold, the first-try score, words marked as known and on-time recall across sessions in `secondaryInk`, and a large prominent "Done". The navigation heading is empty, because the page says it itself.
- Show up to four missed words with their meanings on one `surface` block and count the rest. The summary scrolls above "Done" so long meanings and large text fit.
- If reviews remain, the summary gives the number of words still due across all sets so the learner knows there is more to do.
- "Mistakes in: article 2, preposition 1" names the kinds of mistakes in the session's first answers, the commonest first, in the same `secondaryInk` lines.
- Rule: the tick has the look's colour. Green is kept for a right answer.

## Accessibility

Contrast figures recorded in the code comments (measured during the style reviews, not recomputed here):

| Pair | Figure |
|---|---|
| White text on `buttonFill`, both looks and appearances | at least 4.5:1 |
| `fieldInk` on Munich's gender fields | 6.7:1 to 8.5:1 |
| Sapporo's article inks on ground, block and well, both appearances | 4.6:1 or more |
| `emptyStroke` on the dark block | 4.2:1 in Munich 72, 3.9:1 in Sapporo 72 |

The code also records what was replaced: the system placeholder (1.7:1 on the light fields), green letters for the verdict (2.2:1 on white), and a filled empty square in dark (about 1.3:1 on its block).

- **Tap areas.** Capsule buttons are 36 high and take taps over 44. Small glyphs get an invisible larger area through `tapArea`, without moving their neighbours: the clear-text button (12 extra on each side), the send button (8), the speaker (9, on top of its own padding). The clear button is 44 by 44, "Undo" at least 44 high, an answer option at least 48.
- **Bold Text.** Text follows the system setting. Icons deliberately keep a thin line (`thinLine`): the toolbar icons, the speaker, the clear button, the trainer's "…" and the session's close cross. The model line steps one weight down when the setting is on, to stay quiet. The system's back chevron follows the system.
- **Dynamic Type.** All text uses text styles. The headword scales with its style and shrinks to fit one line. The form cells of a Munich card fall into a column. The confirmation line wraps and grows. After an answer the verdict is scrolled into view. Fixed on purpose: the glyph and circle of the clear button, the toolbar icons, the progress squares, the summary's tick, the empty-favourites star. The model line stops growing at `xxLarge`, because its strip has a fixed height.
- **Never colour alone.** Source: icon and fill. Gender: the written article, and its name in the line above the headword. Right and wrong: tick and cross. Progress in a word list: each square has a spoken label.
- **VoiceOver labels set in code.** Source icons ("Dictionary", "Model") and the small sparkles ("prepared by AI", "translated by the model"); the toolbar buttons; "Clear the feed", "Clear text", "Ask"; the speaker ("Pronounce: …", with the hint that a second tap reads slowly); the "ready" tick; the icons of the model list with the model's name; the trainer menu ("Actions") and "End the session"; the switch that reads new words aloud, with its state; the repetition mark with the number of words due; the square of a word row ("not started", "in progress", "learned"); the marks of a right and wrong option. The favourites swipe is offered as a named custom action on the card, and "Sources" as one on a row of the feed, beside the item in the selection menu. On the sheet "Sources" each row is read as one element ("Example 2", the sentence, its source), a link names its page and its Wiktionary, and the row the sheet was opened at is marked as selected. Confirmation lines are posted as announcements. The strip of squares, the summary's tick and the hint under a swiped card are hidden from VoiceOver.

Not verified: VoiceOver has not been tested on a device. The final review did not judge the swipe, the tap areas, motion, colours on a real screen, the English interface at large sizes, or Bold Text and large text in the dark appearance. The code does not read the Reduce Motion setting. No accessibility standard has been set as a requirement.

## Do's and Don'ts

### Do:

- **Do** read colours and the block radius from `Theme` through the environment. A new view must work in both looks and both appearances.
- **Do** mark every new piece of content with its source: `SourceFrame` for a block, `PreparedMark` for a single line the model wrote.
- **Do** use `CapsuleButtonStyle` for secondary actions and one system prominent button in `buttonFill` for a screen's main action.
- **Do** give a small glyph its tap area with `tapArea`, and its thin line with `thinLine` when it stands beside the existing icons.
- **Do** keep the written article wherever gender is shown.

### Don't:

These look like omissions or defects. Each was decided on purpose or settled in review.

- **Don't** add a favourites icon to the word card. The screen is full enough. A swipe was chosen instead.
- **Don't** add a number or a badge behind the repetition dot. It should not shout. VoiceOver still reads the number.
- **Don't** tighten the section row to fit the screen. On narrow screens the last button is cut by the edge and the row scrolls. A row that reduced its padding and text was tried and rejected.
- **Don't** restyle the lists of the trainer, the favourites and Settings. They keep the system's list form and corner radius. Only blocks drawn by the app use the look's radius. In dark the two looks therefore differ little on these pages.
- **Don't** make the capsule buttons 44 high. At 44 and at 40 they looked heavy around one word. The tap area is 44.
- **Don't** let the icons follow Bold Text. The thin line was preferred in both looks.
- **Don't** fill the empty progress square in dark. Filled, it could hardly be told from its block.
- **Don't** add a confirmation dialog to the clear button or move the button. The undo line covers a wrong tap, and scrolling uncovers what the button hides.
- **Don't** colour the delete icon of a model red, or bring green ticks back for "ready" and "finished".
- **Don't** add a "not checked" tag to model blocks. Standing in the model block already says who wrote the text.
- **Don't** ink more than one article per card in Sapporo 72, and do not ink the answer options.
- **Don't** add a shadow to Munich 72 or an outline to Sapporo 72 to separate a shape. Each look has one way of standing off the ground.

## Open points

Facts about the build that are not rules of the system:

- The trainer's government line and its highlight use the system orange. On a light block it stands at about 2.2:1; the repetition mark had the same problem when it was orange.
- The highlight of the studied word is written as `Color.accentColor` at 18 % opacity, not `Theme.tint`. How it resolves in Munich 72 was not determined from the code.
- The two fills of Sapporo's clear button are literals in `LookupScreen.swift`, not `Theme` tokens.
- No contrast figure is recorded for `placeholder`, `secondaryInk`, `startedFill` or the system green, red and orange in their places.
- The point sizes of the system text styles and the metrics of system lists, forms and prominent buttons are not in the code.
