# Decisions and measurements

A summary, in English, of the project's decision log. The log itself was kept in Russian during the work. This file
holds the decisions that shaped the app, each with the measurement or the reason behind it. Numbers are quoted as
they were measured. Where a later change replaced a number, the later one is given and the earlier one is named as
such.

## 1. The search finds the word, not the model

**Decided on 11 December 2026, after the first measurements.**

The requirements said that the model on the phone consults the dictionary for every query. The prototype measured
that plan against a plain dictionary search on a self-test of 65 inexact inputs, 34 of them held out from tuning.

| Mode | Correct of 65 | Held-out, of 34 | Median time |
|---|---|---|---|
| Search alone (Mac and iPhone 17 Pro) | 59 | 29 | under 1 ms |
| Model decides every query: Gemma 4 E4B (Mac) | 61 | 32 | 1,191 ms |
| Model decides every query: Gemma 4 E2B (Mac) | 54 | 29 | 361 ms |
| Model decides every query: Qwen 3 4B (Mac) | 57 | 28 | 1,787 ms |
| Model decides every query: Qwen 3.5 2B (Mac) | 53 | 27 | 708 ms |
| Model decides every query: the system's model (iPhone) | 56 | 29 | 618 ms |
| Model only when the search is unsure: Gemma 4 E4B | 63 | 32 | 2 to 3 s per unsure input |
| Model only when the search is unsure: the other four | 62 | 31 to 32 | 2 to 3 s per unsure input |

The system's model, deciding every query, scored 0 of 5 on ambiguous spellings: it never asked "verb or noun?".
Where the search was unsure, the model mostly returned the list the search already had. I first chose the
mixed mode and then, the same day, removed the model from word lookup altogether: the search decides, and when it
is unsure it shows its candidates at once. The two modes with a model stay in the code for measurements
(`dicteval --hybrid`, `--always`). The logs of the first day are in `docs/eval/`.

The self-test grew with every miss that was found and fixed: 65 inputs, then 71 (words typed with a preposition),
72, 73 and 75. The current result is **71 of 75, and 30 of 34 on the held-out inputs** (Mac, no model,
16 December). The self-test on the phone has not been run again since the first day.

Time on the iPhone 17 Pro without a model, on the first day: median under 1 ms, 90th percentile 75 ms, maximum
108 ms.

## 2. How the search ranks

- An exact match of the dictionary form or of any inflected form comes first.
- Otherwise similar spellings are searched: up to 1 changed letter for words of up to 4 letters, 2 for words of 5 to
  8 letters, 3 for longer ones. One changed letter scores 60, each further letter costs 6, and how common the word is
  adds 0 to 10. The step is deliberately smaller than the frequency range: a learner who mistypes a word far more
  often means a very common word two letters away than a rare one that happens to be one letter away.
- Short words are also compared with about 108 thousand frequent spellings, so that a typo in a short word is not
  taken for a rare word.
- The candidates within 6 points of the best are shown as a list. The best one opens by itself only when it is
  alone among them, or, for similar spellings, when it leads by 2.5 points.
- A typed article and a capital first letter count as evidence for a noun. Lowercase is no evidence, because
  learners often skip capitals on a phone keyboard.
- A word typed with its preposition ("warten auf") is a lookup of the word, and its prepositions and cases are
  shown at once.
- A spelling that is its own entry and also a form of several pronouns or articles ("denen") opens its own entry.
  The others stay reachable under the card.
- A word typed without an article may be a noun or the same spelling in small letters ("Wiederholen"). The best
  match opens, and the same spelling of another part of speech is listed under the card as another variant.

## 3. Content that does not depend on the query is prepared at build time

**Decided on 11 December.** A large model writes, once, what Wiktionary lacks. The phone only reads it.

| Prepared | Count |
|---|---|
| Translations of fixed expressions | 24,073 |
| Translations of example sentences | 19,929 |
| Meanings for words without one | 11,856 |
| Prepositions and cases | 1,704 patterns for 1,118 words; 2,429 more words checked, nothing to note |
| Order of words with the same spelling | 562 groups |

The work ran in 193 batches. Three models were compared on a batch of idioms and a batch of 280 examples: the
strongest cost about 119 thousand tokens and 9 minutes for the idiom batch, the middle one 80 thousand and
4 minutes, the smallest 65 thousand and 2 minutes. The smallest translated 6 of 6 hard idioms literally and made
2 notable errors in the examples, and was not used. The hard batches went to the strongest model and the rest to
the middle one.

Nobody has reviewed this content line by line. The model marked 690 expressions and 89 meanings as unsure (779
lines, marked `(?)`), and 186 of the 562 groups as disputed. In the app everything prepared this way carries a
sparkle mark inside the dictionary block, and the answers of the model on the phone stand under the word "Model".

**Sources, decided on 26 December.** Most examples are quotations that Wiktionary cites with a reference, and
CC BY-SA asks to credit the pages used. The card carries one button, "Sources", and no list, so the card stays
readable (the owner). The build writes, beside the database, an index of where every entry comes from: its Wiktionary
pages and, for every example and government example, the Wiktionary, the sense and the reference, where the build
could take one from the Wiktionary page. Some quotations have no reference in the index: the page gives none, or
gives one that the build could not carry over. Where the index has no reference, the screen shows a separately
recorded ending if available. Otherwise it says that the source is not listed in this index. It claims nothing
about Wiktionary and invents nothing. Expressions have no references of their own. Entry ids
change with every release, so each release of the dictionary (`meta.release`, the GitHub release
`dictionary-<release>`) has its own index, published beside the database. A manifest names the database it belongs to
and the hash of every file.

**Sources offline, decided on 26 December.** "Sources" first opened a page of our website. The owner moved the sources
into the app. The dictionary works without a network and carries the quotations themselves, so their credits belong
beside them: reading them must not need a connection, and no server should learn that someone looked. The app carries
the index as one file, `dict-sources.sqlite`: the chunks of the published archive, compressed
(`dict-build/sources_sidecar.py`). The screen reads one chunk for an entry. Only the links to Wiktionary's pages and
to their histories, where the authors are listed, open the browser.

- The file must be that of the very dictionary in the app. Hashing the database at every start costs too much, so the
  app compares the release, the size and the build time the file names with those of its dictionary. It also holds
  every chunk it reads to the SHA-256 the manifest names, and shows a record only when it names the word and the part
  of speech of the entry on screen.
- The sources shown must be the published ones. Before an archive for the App Store, `scripts/check-app-resources.sh`
  asks GitHub whether the sources archive and the zip of the database are the files attached to the release, builds
  `dict-sources.sqlite` from the archive again and compares the two files whole, reads the file as the app does
  (`dicteval --check-sources`), and runs the check of the quotation policy. It writes a receipt of what it checked.
  The project archives only with that receipt, and holds the files it is about to copy to it: Xcode's own
  Product > Archive is refused, and so is an archive after a file of `DictKI/Resources` changed. `licenses.json`
  alone is outside the receipt: the script that archives generates it and checks it in the archived app. A receipt
  can be used again while its inputs match: the files of the folder and the lists of `dict-build` that the gate
  names. It records a check and proves none: one written by hand would pass too, so an app for other people goes
  out through the scripts.
- A takedown reaches the app as a new release of the dictionary in an app update. A redaction changes the published
  index, not the database, so the checks refuse to ship a release that anything was taken down from. An app already
  installed keeps the sentence until it updates: an offline dictionary cannot be reached, and we keep it offline.
- A file that is missing or of another dictionary shows no "Sources" at all: never the credits of another release.
  A part of the file that does not read gives one line that says so.
- The way from an example to its source is the system's own selection menu. A long press selects a word, as on any
  text, and the menu that comes up has "Sources" after Copy, Look Up and Translate: the screen opens at that
  example. At an accessibility text size the system's list is longer than the screen, so the item follows Copy
  there. No control is added to the row, and the long press keeps its meaning. A menu of our own in its place was
  tried and dropped: it took the selection of a word away (the owner, 26 December 2026).
- Sources is there to respect the rights of the authors and rights holders, not as a feature for the learner. So it
  gets what that needs and nothing more: the link on every card, the item in the selection menu, and the page
  "Licences and sources" (the owner, 27 December 2026).
- SwiftUI's `Text` gives no way into that menu, and a text view does. So the words of such a row stay drawn by a
  `Text`, and a text view with the same words in no colour lies over them and does the selecting (`MenuText`). It
  is made when a finger first lands on the text: a text view made with every row cost four times a row's time and
  would be felt in a long feed. The two break their lines alike, which was checked on a few thousand example
  sentences at several widths and text sizes.
- The ways into Sources are tried as a finger takes them, in a simulator: `scripts/ui-tests.sh` runs the tests of
  `UITests/`. They are a project of their own that drives the installed app, so the app's project has no test target.

## 4. Which word with the same spelling opens first

For 562 groups of entries that share spelling and part of speech (`die Band`, `das Band`, `der Band`), one has to
open first. A reference was built for 75 groups, where learner word lists for levels A1 to B1 name the main word
clearly. An answer counted only when it was right in both orders of presentation.

| Who picks | Right of 75 | With examples in the prompt |
|---|---|---|
| The build's rule (the richer, more frequent entry) | 63 | |
| Gemma 4 E4B | 63 | 68 |
| Gemma 4 E2B | 52 | 60 |
| Qwen 3 4B | 53 | |
| The system's model (iPhone) | 28 | 42 |
| Qwen 3.5 2B | 21 | |
| A large model, once, blind | 75 | |

The small models are poor at choosing from a list, so the order was prepared at build time by the large model for
all 562 groups (it matched the reference in 73 of 75 on that pass). The experiment's data is not published: its
reference was derived from copyrighted word lists.

## 5. What the model on the phone is for, and which model

Phrases, free questions about a word, and words that are not in the dictionary. Thirty phrases and twelve questions
were answered by each model and judged blind by a large model: 2 points for a right answer, 1 for a partly right
one, 84 at most.

| Model | Phrases: right / partly / wrong | Questions: right / partly / wrong | Score | Memory |
|---|---|---|---|---|
| Gemma 4 E4B (Mac) | 21 / 9 / 0 | 11 / 1 / 0 | 74 | 5.4 GB |
| Gemma 4 E2B (Mac) | 21 / 8 / 1 | 5 / 3 / 4 | 63 | 4.0 GB |
| Qwen 3 4B (Mac) | 12 / 12 / 6 | 9 / 0 / 3 | 54 | 3.3 GB |
| The system's model (iPhone 17 Pro) | 10 / 17 / 3 | 6 / 1 / 5 | 50 | built in |
| Qwen 3.5 2B (Mac) | 7 / 15 / 8 | 3 / 4 / 5 | 39 | 2.35 GB |

An app on the iPhone 17 Pro gets about 3.3 GB of memory, or 6.0 GB with the increased memory entitlement. With
Gemma 4 E4B on the phone the 42 answers came without a refusal, in a median of 1.4 s and 3.3 s at most. That run
was not judged. The models are listed in Settings in the order of this table. The inputs, the reference answers and
the runs are in `experiments/answer-experiment/`.

A phrase gets its translation only (19 December 2026). The prompt asked for one short note on grammar after it, and
the small models made such notes up. Judged again together with the old answers, the whole answer rose from 45 to 54
points of 60 with Gemma 4 E2B and from 48 to 55 with E4B, and the translation alone did not get worse. A question
about the phrase still gets an answer. The instructions still say to answer in the app's language, although a
Russian phrase is translated into German: a role without that line, or one that names the direction of the
translation, made the answers worse (E2B dropped the full stop, echoed the German or listed other wordings), and so
did the phrase in the instructions. A dialogue started anew gets the phrase with the question instead.

Gemma 4 E2B is the recommended model: it is fast and knows German grammar well, and it fits on more phones than E4B.
Settings leaves out a model only when it surely cannot run on the phone: its files, loaded into memory whole, are
larger than all the memory iOS gives the app there. A model that may fit can be tried. A download fetches the files
only, and the model is loaded when it is chosen. Before a download and before a model loads, the app stops an answer
that is being written and unloads the models, so that their memory counts as free. The download and the loading are
refused when the estimate (files × 1.08 + 0.3 GB, in decimal gigabytes like the memory) is more than the memory left,
and the download also when the phone lacks the space. A model that did not load says why in Settings and is not used
until it is chosen again: an answer would load it without the check. Only the iPhone 17 Pro has been measured.
Loads, the unloading and the checks before a download, and the deletion of the chosen model run one after another,
and an answer waits for them: an open model answers only once its load has passed the check, and nothing loads a
model while another operation unloads it. The app also waits until the answers being written have ended, not only
stops them, since an answer holds its model in memory after the model is unloaded.

When other open models are on the phone, Download asks whether to delete them (19 December 2026), in Settings and on
the empty word screen alike. They go after the new model has loaded and written its first word, so a failed download
leaves them working, and when the new model does not load or gives no answer within two minutes, the model chosen
before comes back.
When the phone has no room for both, they go before the download, once the memory check has passed. A download cut
short leaves files of up to several gigabytes in the app's temporary folder; the app removes those of earlier runs
when it starts, unless a download is under way or kept to go on from. A model chosen while a download runs stays
chosen, and then nothing is deleted for that download. Downloading a model again, or keeping it in the question of
another download, takes it off the deletions agreed before, and each deletion checks the agreement again just before
it. A failed download says why on the model's row and keeps its Download button.

The weights download in the background (19 December 2026): a download used to stop when the phone went to sleep. The
library still fetches the small files of a model first, a few megabytes, and the system then downloads the weights
with the screen locked, with the app in the background, and after iOS has ended the app. The file goes into the
library's download folder the way the library stores a file, so loading finds it there. The model is loaded, and what
was agreed for it deleted, only once the app is in front again. Closing the app in the app switcher stops the
download, since iOS ends it then. A downloading row can stop the download, and the next download goes on from what the
system kept of it. A model whose download stopped says how much of it is on the phone and offers Continue and Cancel,
and Cancel deletes what is there. Continue keeps the answer given when the download began and does not ask again; it
asks when another model has come to the phone since, the room has run short, or the answer was to delete and a model
was chosen meanwhile: the choice calls off the deletions, as it does for a download under way, and an answer to keep
stays. The app writes what its model operations do to a short file in its caches, so a
fault on a phone can be traced: the system log of a phone needs administrator rights to read.

The models live in the app's permanent folder, kept out of the iCloud backup (19 December 2026). The library kept them
in the app's caches, which iOS empties when the phone runs short of space, and a model of several gigabytes would then
have to be downloaded again. Models downloaded before move there at the next launch, which takes no extra room.
While they cannot move, the library stays in the caches with them, so a model never looks gone.

A switch that let the model look words up in the dictionary by itself was tried and removed: the model used it in
0 of 4 cases.

## 6. The words of a sentence

**Decided on 15 December, measured on 16 December.** Under a translated sentence stands one card with the words of
the sentence. I wanted the meaning each word has in this sentence, and no second question to the model.

- Which entry: rules. A separable prefix at the end of a clause joins the first verb of the clause. Any capital
  letter and the article before a word tell a noun from another part of speech. Closed-class words keep their own
  entries.
- Which meaning: the translation the model has already written. The meaning whose words occur in the translation
  wins, if it wins clearly. Otherwise the first three meanings are shown.

| | Tuning set: 48 sentences, 74 entries, 59 meanings | Control set, first run, blind: 37 entries, 24 meanings | English: 33 entries, 26 meanings |
|---|---|---|---|
| The earlier list: entries right | 35 | 20 | 12 |
| The rules alone: entries right | 73 | 34 | 32 |
| Gemma 4 E2B: entries; meanings right / wrong / open | 74; 46 / 1 / 12 | 35; 20 / 2 / 2 | 33; 22 / 1 / 3 |
| Gemma 4 E4B | 74; 42 / 0 / 17 | 35; 20 / 1 / 3 | 33; 23 / 0 / 3 |
| Qwen 3 4B | 74; 35 / 0 / 24 | 34; 13 / 2 / 9 | not measured |
| Qwen 3.5 2B | 74; 37 / 0 / 22 | 34; 14 / 0 / 10 | not measured |

A wrongly narrowed meaning repeats a mistake of the translation itself. After three fixes found on the control set
all models reach 37 of 37 entries there, but that set is then no longer blind. The system's model was not measured.
The sets and runs are in `experiments/word-senses/`.

## 7. The trainer

- The trainer's word sets are the learner's own lists and are kept apart from the dictionary. For every unit a
  large model prepares the meaning in both languages and one example sentence with the word marked. The build script
  checks each prepared line.
- Every set is a file of its own, `<set id>.wortschatz`, with a revision that the build raises when the content
  changes (18 December 2026). The app ships with the demo sets and adds any other set from a file opened in Files or
  sent by AirDrop, or chosen in Settings. Of two copies of a set the app shows the higher revision. Settings lists
  every set (19 December 2026, in place of a swipe on the trainer's page): a set the app ships with is only hidden
  and shown again there, a set from a file is deleted, and the progress of its words stays. The first part of
  a set's id, `demo` for the demo sets, keeps the ids of sets from different folders apart. Progress belongs to the id
  of a unit, whichever set brings it, so a set made by hand must not reuse the unit ids of another set.
- A set may name its level, from `level.txt` of its folder: the demo sets are A1, the owner's B2. The trainer's
  first page and Settings show the sets of one level under a heading with it, since titles repeat across levels:
  both have a "Themen" (25 December 2026). The field is optional, so an older app opens such a file, and a set
  without a level stands under no heading.
- Settings lists the catalog of the server too, among the sets of the phone (25 December 2026): a set the phone lacks
  has a button that downloads it, a set the catalog has in a newer revision one that updates it. The catalog is read
  each time Settings opens and a set downloads when its button is tapped; closing Settings stops a download, so a set
  never changes under a study session. Nothing goes to the network in the background, a request carries no cookie and
  no id of the phone, and no redirect is followed. A downloaded file is taken only as the catalog names it, by
  its size and sha256, as that set in that revision, and then as a file opened on the phone is taken: the progress of
  its words stays, a newer copy of a set the app ships with stands in for it, and deleting the set keeps the
  progress. Without a network the trainer works as before.
- A link to sets, `https://mobiusprompt.com/dict.ki/link/<name>/`, opens the app when tapped anywhere: Messages,
  Notes, Mail (25 December 2026, universal links; the site names the app in `/.well-known/apple-app-site-association`).
  The app keeps the link, opens Settings at the word sets and downloads the link's sets that the phone lacks or has
  in an older revision, one after another, as their buttons would. From then on Settings reads the link's catalog
  with the public one, so its updates show and a deleted set is offered again. A link offers no set the app ships
  with. A link the server no longer has (404) is forgotten, and the sets taken from it stay. There is no "add by link"
  row: the link is the way in, as the owner wanted for sets that are not public.
- Each set holds one type of lines so far: topics, irregular verbs, verbs with prepositions or set phrases. A set may
  still mix them. The app picks a word's exercises by what was prepared for it, not by its set, and the build script
  reads a heading that names the type of the lines under it, "{praepositionen}" (18 December 2026).
- New words are first looked through as cards. Looking does not count as a repetition. Then come two multiple-choice
  exercises. In the first a German sentence has the word marked, and the learner chooses the meaning. In the
  second the sentence is in the learner's language, and the learner chooses the German word. The wrong options are
  words of the same kind from the same set: from the same block and group first, and words of a similar spelling.
- In the German sentence the preposition that goes with the word is marked too, in the colour of the word's
  preposition line, as on the card. The meaning to choose includes the preposition, so the learner sees the pair.
  The sentence in the learner's language marks only the word: its preposition often has no counterpart there
  (Russian says "wait" with no preposition for "warten auf").
- In the prepositions set every option of the second exercise names its word's preposition, "führte zu
  (führen)", "die Arbeit an": the set teaches the pair, not the word alone. The wrong options of such a word come
  from the same set, so that each of them has a preposition too.
- A word of the prepositions set has its preposition checked on its own, on a ladder of its own: the German
  sentence with the preposition left out, and four prepositions to choose from. The check opens the day after the
  word's first day. In a session it comes before the word's other exercise, which would show the preposition. The
  wrong prepositions fit the following case so the ending does not rule them out. A model checks each in context.
  The build rules out the word's own prepositions from its line and the dictionary, with one exception. To practise
  different meanings of the same word, it proposes the other units' prepositions first and keeps those judged wrong here.
  A word is learned when all its open checks are learned.
- A fixed preposition can give two questions, “Worauf?” for a thing and “Auf wen?” for a person. A prepared
  question and answer practise that choice on a separate ladder from the next day. Feedback shows how to refer
  back to the answer. Where a literal translation would mislead, a bilingual note explains the Russian construction.
  It shows after a wrong preposition, case or question word, where it explains the mistake; on every card it was one
  more line on most words of the set.
- The same ladder also checks the case so the learner practises both parts of the pair. For now odd rungs ask
  for the preposition and even ones for the form after it. A retry keeps the question. The set gives the case
  even for two-way prepositions. Without a separate form the build can decline, every rung asks for the preposition.
- The verb of a set phrase gets its own ladder from the next day so it can come back even when the meaning
  is familiar. The builder checks the marked form and the model's three alternatives against the dictionary.
  Infinitives and participles stay as written. An unclear verb or a second valid answer rules out the gap.
- The forms for er/sie/es share one ladder. Präteritum comes first and alternates with Perfekt by default.
  A retry keeps the tense. The first variant in the set is the answer. Other er/sie/es forms in the set and dictionary
  are kept out of the wrong options, including a second auxiliary or a form used with another meaning.
- Beginners need “er fährt” early. A sets folder with `present` in `tense.txt` pairs Präsens with Perfekt.
  To practise endings and vowel changes, the wrong choices come from du, ich, ihr and wir of the same verb.
  Similar verbs fill any places left when several persons share a form.
  A verb without three safe Präsens alternatives keeps Präteritum, as does a folder with `past` or no file.
- To practise word order and separable prefixes without typing, the learner builds a short German phrase from
  shuffled words and one or two extra tiles. It has its own ladder from the next day. For now only the reference
  order counts, ignoring final punctuation and the case of the first word. A missing English prompt hides the
  exercise in English and keeps its progress.
  A word is learned when its meaning and its preposition are.
- From the first repetition on, the second exercise is typed. Recognising a word among four is easier than
  recalling it, and active command of the words is the goal. What is typed is short, the dictionary form: a noun
  with its article, a verb with "sich", a word of the prepositions set with its preposition. The first day keeps
  the choice, and so does a unit that is awkward to type on a phone: more than four words, a pair of words, "…" or
  "jdm" in any letter case, a noun whose article neither the set nor the dictionary gives, or a noun the set
  writes in another form with its article ("die Lehrer"). The rung where typing starts is provisional.
- A typed answer is checked part by part (article, "sich", word, preposition), so the feedback names the part that
  was wrong. Letter case and extra spaces do not count, and "ae", "oe", "ue", "ss" stand for "ä", "ö", "ü", "ß". A
  wrong or missing article or preposition makes the answer wrong. One wrong letter in the word is let through with
  a remark, but not an umlaut or ß ("schon" is not "schön"), not in a word under four letters, not in an article,
  a preposition or a pronoun inside a phrase ("einem Antrag stellen", "seitt Jahren"; the build script marks them
  with the dictionary), not a digit, a sign or a hyphen of the word, and not when the letter makes
  another frequent word ("Kopf" for "Topf", "waren" for "warten", "loesen" for "lesen"). The build script lists
  those words for each unit: ranked lemmas of the dictionary and the forms among the 10,000 most frequent words of
  its frequency list, without the forms of the word itself. A learner who disagrees taps "My answer is right too".
  The answer then counts as right and is kept in the progress, so the checker can be corrected; resetting the unit
  forgets it.
- A phrase checks spelling at each position. In "wahr sein", "war" belongs to "sein" but cannot replace "wahr".
  The build compares German text in NFC and warns about other spellings. Progress ids still use the original
  spelling so existing progress stays with the word.
- A right noun typed without its article is not wrong at once: the learner chooses the article among der, die and
  das, and the answer is checked with it. Choosing is easier than recalling, but a forgotten article is the commonest
  slip, and a word typed right should not be lost to it.
- Repetition after 1, 3, 7, 14 and 30 days. A wrong answer brings the unit back in the same session, at most twice.
- Two checks of one word stand at least five checks of other words apart where the session has them, and otherwise
  as far apart as it can. Side by side, the preposition exercise gave away the typed word, and its card the meaning.
  A check answered wrongly comes back after three others, and no nearer to another check of its word.
- To practise recognition without the sentence as a clue, the 7-day and 30-day reviews ask for the meaning
  by ear. The choices and the meaning's ladder stay the same with sound off.
- Sound is chosen for one session. Every session starts without it; the speaker button, or the answer to "Switch the
  sound on?" at the first listening review of a session, turns it on until the session ends. A choice kept between
  sessions would read words aloud on the bus the day after a session at home, past the ring switch. Whoever always
  studies silently turns on "Study without sound" in the settings: nothing is read aloud by itself, listening
  reviews are written, and nothing asks.
- The summary counts each check once. Both first-day exercises must pass on the first try. Across sessions,
  recall is the share of scheduled reviews answered right on the due day. Late answers count in the total.
  Immediate retries would inflate recall, so only the first attempt counts. Older progress starts without a rate.
  The summary also names what the session's first answers got wrong, by kind: article, preposition, case, umlaut,
  "sich", verb form. A meaning not recalled is no such kind.
- To keep a backlog manageable, a session takes the oldest 40 due checks. At 30 or more due across all sets,
  new words wait unless the learner opens a block with nothing due. The extra daily reviews from the newer checks
  are accepted.
- A session introduces one verb per family to keep similar words apart. The build strips common prefixes only
  when the remaining verb has at least five letters and is in the dictionary. Choosing another word or its meaning
  saves the pair and shows both meanings together.
- New words are asked in random order: a block lists its words alphabetically, and that order hinted at the answer.
- "I already know this" is a switch on the word's card. On, the word is learned for good. Off, it is new again.
- The button that starts a session says what the session will be: learn, repeat and learn, repeat, a break until a
  date, everything learned.
- The rules and the data file are checked on a Mac (`dicteval --check-trainer`).

## 8. The screen

- Results collect in a feed. A new lookup comes to the top of the screen and the earlier ones stay above it.
- The source of every block is shown by its icon and fill: a book for the dictionary, sparkles for the model.
- A word is added to the favourites by a swipe on its card, deliberate and long, so that scrolling is never taken
  for it. There is no icon for it on the card.
- A second tap on the speaker reads the word slowly.
- While new words are looked through before a session, the learner can switch on reading each word aloud as its card
  comes up. Only the word with its article is read, not the example. The reading counts as the first tap, so a tap
  after it reads the word slowly. The exercises have no such switch: the sound would give the answer away.
- Two looks, each with its own way of showing gender: Munich 72 as a colour field behind the word, Sapporo 72 as the
  colour of the article. The three variants considered for Sapporo 72 were built in the app and compared on
  screenshots.
- Details and the reasons are in `DESIGN.md`.

## 9. State and known limits

A prototype, verified on one iPhone 17 Pro and in the simulator.

- The content prepared by the large model has not been reviewed by a person. 779 lines are marked as unsure, and 186
  of the 562 same-spelling groups as disputed.
- 70,777 of the 225,698 entries (31%) have neither an English nor a Russian meaning: Wiktionary has none for them,
  and the prepared meanings cover only part of that gap.
- Known misses of the search: English words that are also German words (`go`, `see`, `house`), short irregular
  Russian forms, inflected English forms.
- On the phone only Gemma 4 E4B and the system's model were tested. The other open models were measured on a Mac.
  The open models can invent grammar in their answers (a phrase no longer gets a note nobody asked for), and the
  system's model sometimes refuses harmless words.
- The trainer has two kinds of multiple-choice exercises.
- Not verified: VoiceOver, and the self-test on the phone after the latest changes to the search.
- The app has not been distributed through TestFlight or the App Store.

## 10. Open

- The app says that it adds no restrictions to the dictionary data and the A1 sets beyond CC BY-SA 4.0, and the
  database is published apart from the app (26 December 2026). Whether Apple's terms of distribution count as such a
  restriction has not been settled.
- Typed answers and answers checked by the model in the trainer.
- Word sets downloaded from a server: public sets for everyone, and sets behind a link of their own. The app
  downloads the public sets from the catalog in Settings, and the sets behind a link when the link is tapped
  (25 December 2026). The server holds no code and hands out static files: a catalog (`catalog.json`: id, revision, format,
  title, level, number of units, path, size and sha256 of every set file) and the set files themselves.
  `scripts/make-catalog.py` writes them. Only demo sets go public, and only as committed. Their sources left this
  repository for the private one on 25 December 2026 (the owner's decision); the app still ships with them, and the
  catalog takes a file only as its revision is committed there. There is no key in the
  app (25 December 2026): a key would raise questions at the App Store review, and nothing is sold. Any other set
  lies in a folder named by four random words, which nothing lists, and the link to it is the way in.
- A review of the model-prepared content by a person.
