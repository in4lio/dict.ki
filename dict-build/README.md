# Building the dictionary and sources index

Run these commands from the repository root with the local dumps under `dict-build/raw/`.
A development build uses the available sources and writes an empty `release`: it belongs to no release, the app
shows no Sources link for it, and the packer and the App Store archive refuse it.

```sh
/usr/bin/python3 -I dict-build/build_dict.py
/usr/bin/python3 -I dict-build/build_dict.py --check
/usr/bin/python3 -I dict-build/build_dict.py --check-sources
```

For a release, choose a calendar date, with an optional positive number for another build that day: the day of the
build that is published, so that `meta.release` and `meta.built_at` name the same day.
The build requires all four dumps, the references read from the wikitext and the dump they were read from (below),
all three apply steps and a successful comparison of the index with the final database. Keep `out/inputs.json` with
the release notes. It records the Git revision, dump sizes and hashes, the scripts of this folder, the files under
`ai/`, the editorial and removal lists, the two lists of references, the list read from the wikitext with the dump it
was read from, the private lists of corrections, and any private quotation files used.
`releases.tsv` is not among them: the build does not read it, and the row of a release is written after its build.
The apply step prefers `private/dict-build/ai/*-quotes.tsv` and falls back to ignored copies under `dict-build/ai/`.

`retrieved.tsv` has the day each of the four primary inputs was retrieved, the three Wiktionary extracts and the
frequency list, by the SHA-256 of the file, and `meta.sources` takes it from there: the time of a file says only when
this copy was written. A release stops on one of them that the list does not have. The digest says which file it is;
the day is the one a person wrote down.
`meta.counts` counts the rows of the finished database, after the apply steps: the patterns the model's list adds
are in `government`, and `gloss_ai` counts the entries with a gloss of the model.

```sh
release=2026-12-27
/usr/bin/python3 -I dict-build/build_dict.py --release "$release" --out "dict-build/out/$release"
/usr/bin/python3 -I dict-build/build_dict.py --check --out "dict-build/out/$release"
/usr/bin/python3 -I dict-build/sources_release.py --release "$release" \
    --db "dict-build/out/$release/dict.sqlite" --sources "dict-build/out/$release/sources" \
    --out "dict-build/out/$release/dict-sources-$release.zip"
```

`--out DIR` builds and checks in another folder than `out/`, so a release is built beside the files the app is tested
with. `--check` prints each of its checks with PASS or FAIL and the number that fail, and its exit status is 1 when
one does. Package against the exact database the app ships. The packager checks the entry IDs, headwords,
parts of speech, patterns, row counts, model flags and sentence hashes.

A release has three SHA-256 digests: of the database (`shasum -a 256 dict-build/out/$release/dict.sqlite`), of the
archive and of the manifest inside the archive; the packer prints the last two. Two of them make the row of
`releases.tsv`: the release, the digest of its database and the digest of the manifest. The digest of the archive
goes into the release notes, for whoever downloads the file; the app and the packer go by the manifest, which names
every part of the index and the database it was checked against.

The original release, `2026-12-11`, is the only supported database without `meta.release`: pass
`--release 2026-12-11` and the pinned shipped database to the packager. Its sources are built again with
`build_dict.py --as-of 2026-12-11 --out DIR`: a development build with the removal lists as that release had them.
The rows of `removed.tsv` and `not-examples.tsv` dated after it do not count there, because the packager compares the
index with the database of that release, which still has those sentences. A database changes with every build
(`meta.built_at`), so the SHA-256 of a release is the one of the file that was published, and only the index is
built again for it.

The English extract gives a quotation in two shapes that are no sentence. In one, the work stands where the text
should ("2001, Anna Beispiel, Ein Buch, page 3:") and the sentence is in the field for a second writing, or on a
second line of the text. `build_dict.english_example` reads such a record as the page shows it: the sentence is the
example, the work is its reference. In the other, nothing can be told apart: a work with no sentence, more lines
than a work and a sentence, a passage the extract cut (a reference and a second text: the text is the passage's
first lines, a heading or the note of an edition), or a text that holds a request of the editors ("please add …").
So is a line that is no German sentence: a passage of an English writer who uses the German word, or a verse with
its translation after a dash on the same line.
These are left out before the examples of a sense are counted, so the next example takes the place. After the apply
steps `audit_examples` reads the finished rows: no line that the reader took for a work or left out may be a German
sentence of an example or a preposition example, and no text or translation may hold a request. The build stops
otherwise. `--as-of 2026-12-11` reads the records as that release did, every text as given, so its index can be
built again.

Some quotations of the English Wiktionary stand beside a published translation of the same passage, and the
reference names it: "(with ABC translation)". That English is a parallel text, no translation of the German words,
and the two can differ in what they say. The build writes the name after it, "… (ABC)", and leaves the English out
where the marked text would be longer than an example may be (`build_dict.parallel_translation`).

Other quotations carry the English title of their work in the reference, in square brackets after the German one:
"Ein Buch [A Book]". The extract gives that title as the translation of the sentence. It is the name of a book and
no translation, so the build leaves it out: the example keeps its place, its reference and its Russian, and shows
no English, or the model's English where one was written for the sentence, with its flag
(`build_dict.title_translation`). The test is exact: the English of the record is the whole text of a bracket of
its own reference, spaces at the edges aside. A translation that only begins with the title stays, and so does the
same German sentence at another entry whose record gives a translation.

Each sentence in the index keeps its first six words, the Wiktionary pages it came from, its gloss and Wiktionary's
reference (`r`). The gloss (`g`) is the sense the example illustrates, in Wiktionary's words. Up to 120 characters it
is whole. A longer one ends before its first semicolon that leaves at least 40 characters, or else after the last
whole word that fits, and "…" follows: never inside a word (`sources_index.short_sense`). A label and its gloss are
joined with one colon, "As a copulative verb: to be", whatever mark ends the label (`joined_sense`). The reference is
never shortened. Where Wiktionary has no reference, the index keeps the end of the sentence, a piece of it exactly as
written (`end`): a bracket, the words after a quotation, a name after a dash, a place and year, or a Bible verse in a
reference line, as in "„…“ (Goethe)". The release of 2026-12-11 shows lines that are a reference alone, as its
sentences ("1932, Anna Beispiel, …, page 255": the work of a quotation, see above). Its index shows such a line
whole: it quotes nothing. Where the rule does not see such a line, a title in quotation marks or a file number at
its end, a person reads it and lists its SHA-256 in `reference-lines.tsv`. The opening would cut the end off, and it
often names the author or the work. Later releases have no such line, and the list stays for the index of that one.
`ej` marks an end that follows the opening with nothing left out; it then holds only what the opening does not show,
and the app's screen "Sources" shows the sentence whole.
Otherwise the screen shows the end of the example, never as a source: German capitalises every noun, and "(Nürnberg)"
reads like "(Goethe)". An end of more than ten words is kept only when it reads as a bibliographic description.
`sources_index.sentence_end` decides this.

A reference is Wiktionary's, cleaned by `sources_index.clean_reference`. Editors' prompts and the errors of templates
go. A search the editor ran goes, and an address keeps only what finds the page: the book and the page of a Google Books
link without the words searched for, no tracking parameter, no session (a forum's `sid`, `PHPSESSID`, a `jsessionid` in
the path), no ticket of a login, and not the page the reader came from (a list of articles, a search of the site, a
feed). A link that only passes the reader on gives the address it leads to, and a product of a shop keeps its number
alone. A parameter is told by its name; a name that can be the page's own as well (`sid`, `from`, `source`) is told by
its value too, so "sid=12" stays. A reference that is then an access date alone counts as none, and so does a word that
names no source, "Internet-Beleg" or "Google Books" alone, so that the end of the sentence or the page's own reference
can show a credit. A template the extract could not fill leaves "Fehlender Parameter (Hilfe)" and what stood beside the
title: an author, a page, an access date. Such a piece is never shown (`is_damaged`): it reads as the whole reference
and is not. The whole one comes from another Wiktionary, from the recovered list or from the wikitext of the page
(below).

Two reviewed lists in this folder complete the references. They name the authors, journalists and works that the
sources cite, as the references themselves do. `recovered-references.tsv` gives a reference, by the
full SHA-256 of the sentence, where Wiktionary cites the same sentence in another place, or keeps the credit after the
second line of a quotation, in the extract's translation field; each row says where. `reference-fixes.tsv` corrects,
by the SHA-256 of the cleaned reference, a reference that quotes an article's opening lines or a full passage: the
prose goes, the author, title, publication, date and locators stay. After a headline, what a newspaper prints under it
goes when it is a sentence, a question or several sentences; a short subtitle without a verb stays, and so does a note
of the editor about the quotation. A title stays even when it is a sentence of the dictionary too, as in "Anna
Beispiel: Wir warten am Bahnhof. Roman.". The list also corrects a reference that the page gives damaged or
misspelt, where the right wording is established, and takes out what a dictionary does not show, as the mail
address of a writer. A row holds for the reference wherever it stands. Where the same reference is right under one
sentence and wrong under another (a note on the print that belongs to one passage of the page), the row is keyed
for one sentence alone: by the SHA-256 of the cleaned reference, a line break and the SHA-256 of the sentence
(`sources_index.reference_key`). The build stops on a row of either list that matches nothing. A recovered
reference whose sentence `removed.tsv` takes down stays in its list: the index of a release that shows the sentence,
built again with `--as-of`, still names its source. Such a build of an earlier release does not stop on a row that
matches nothing, it counts them: the lists are today's, and a row written for a later release meets nothing there.

Two more private lists correct what an extract gives, each row read against the page. `text-fixes.tsv` repairs a text,
by the full SHA-256 of the text as the extract gives it: a sentence the extract cut, one with its source joined to it,
one with a mark of the page left in it. The row holds the repaired text and says what becomes of the reference.
`translation-fixes.tsv` corrects a translation of Wiktionary's that is wrong, or leaves it out, for an example or an
expression; the German text is never changed. Where a row leaves the English out and the model wrote one for the text,
that one is shown, with its flag. A row holds the translation that was read, and the build stops when Wiktionary gives
another one by now. A release stops on a row of either list that meets nothing. A build without the private repository
shows these texts and translations as the extracts give them.

`sense-fixes.tsv`, in this folder, corrects a sense of the German Wiktionary that a learner could come to harm by.
The dictionary does not vouch for a mushroom: a sense that calls a mushroom harmless loses those words, and so does
one that calls it edible where its edibility is disputed, or that calls a whole genus edible when some of its
species are poisonous. Nothing new is written in their place, and a warning stays. A warning that names only the raw
mushroom loses that limit where the danger goes further. A poisonous mushroom that the page calls harmless is called
poisonous. A row names the headword, the part of speech, the number of the sense on the page, the sense as the
dictionary shows it and the correction. The entry shows the correction, and so does the sense that the index gives
its examples. The words of a correction are dict.ki's. A release stops on a row that meets no sense: the page may say
something else by now.

The extract also loses references: one whose template it cannot expand, one that repeats an earlier reference by its
name, one written over several lines. Others it gives in part: of several references after a sentence it keeps the last,
which may be a note on a word while the one before it names the book, and of a link to one version of a page it keeps
the words, "(Stabilversion)", without the address. The pages still have all of it. `wikitext_references.py` reads the
pages-articles dump of the German Wiktionary, finds the example lines of German sections whose reference the extract
lost, damaged or gives in part, and writes each reference as the page shows it. A link to one version of a page keeps
the part of the page it points to ("…/Permanenter_Link/123#Geschichte"). It expands the page's own templates, read from
the same dump (`wikitext_templates.py`: MediaWiki's template language as far as these templates use it). So a field is
shown when the template shows it, under the name the template gives it, in its case: the first value of `Ref-*` chooses
a part of the work and is no title, `Literatur` shows its editor and translator, `Per-*` its issue and pages. After the
text come the addresses of its links, which a page shows only as links. A character reference counts with its semicolon
only, as in MediaWiki, so "&param=" of an address stays. A line with several references after the sentence gives all of
them. A quotation of several lines, verse or a dialogue, has its reference after its last line, and the extract keeps
the first line as the sentence: that line takes the reference of the lines that continue it, up to the next line with
the number of a sense. Not where the first line only introduces what follows ("Ein Beispiel aus Bayern:", "1977:": it
ends with a colon and stands outside quotation marks, `introduces`), and not where more than one of the lines that
follow ends with a reference: those are passages of their own, and the first line is none of them. Such a line of
introduction is no example either: a person lists it in `not-examples.tsv`, and the build leaves it out. A line is a
sentence of the extract when both have the same words; a sentence that differs a little, as "H₂O" from "H2O", takes the
line that is like it when no second line comes close.

Its list, `raw/dewiktionary-dump/references.tsv`, has the SHA-256 of the sentence as the extract gives it, the page and
the reference. The reference is `-` where the page cites a source that the reader does not write: a Lua module or a
template it does not know, or a template that the page itself shows with an error. It writes every source of a line or
none, since a part would read as the whole, and prints how many rows it left out and why. The list is a release input
like the dumps. The build takes a reference from it only for a sentence of that very page, by the words the page writes:
the same words on another page may be another book's. Where the extract kept a part of what the page gives, the page's
reading stands in its place; where the extracts give no reference, the recovered list comes first and the page's reading
after it. The corrections apply to it as well. Where a page gives the same sentence twice with different references, the
reader prints both. It writes the first line's, as the extract orders its examples, and none where the extract has a
reference of its own, which stays; a person who reads the two can put the other in its place by a row of the recovered
list. Every row, `-` too, says that Wiktionary gives the sentence a source, so the sentence is a quotation for
`ai/assemble.py` and `ai/quotation_review.py`. Take the dump of the month of the extract and check its SHA-1 against the
one published with it.

```sh
curl -fL -o dict-build/raw/dewiktionary-dump/dewiktionary-20261201-pages-articles.xml.bz2 \
    https://dumps.wikimedia.org/dewiktionary/20261201/dewiktionary-20261201-pages-articles.xml.bz2
/usr/bin/python3 -I dict-build/wikitext_references.py   # writes dict-build/raw/dewiktionary-dump/references.tsv
```

An expression of an entry whose translation comes from another entry of the same words links to that entry's
sources (`xp`: the expression and the entry's number), not to a Wiktionary page: the entry may come from the
English or the Russian Wiktionary.

The index is published as an asset of the GitHub release of its database, at `meta.sources_url`, and the app shows
it offline from a copy it ships (below). There is no website and no server: nothing is deployed.
`sources_index.read_chunk` reads a chunk without the database, as a reader of the index does: UTF-8 JSON of version
1, each entry in the chunk its number gives. The packer and `sources_sidecar.py` check every chunk with it. A
published release is in `releases.tsv` with the SHA-256 of its database and of the manifest of its sources index. A
redaction approved after a check against the database is in `redactions.tsv`, in order. Whoever ships the index
takes the manifest approved now (`sources_index.published`): the latest redaction, or else the one published. The
app's gate, `scripts/check-app-resources.sh`, lets an archive of the app through only with the database and the
manifest `releases.tsv` names, both files attached to the release, and no redaction after it.

The models' translations of quotations stay out of this repository, in `private/dict-build/ai/*-quotes.tsv`, for
examples, prepositions and cases, and expressions alike. `ai/assemble.py` sends a row there when Wiktionary gives
the sentence a reference or marks it as a quotation, in an extract or in the list read from the wikitext, when
`sources_index.names_a_source` sees a credit, a Bible reference or the mark of an excerpt (an omission mark at any
length), or when `quotations.tsv` calls it a quotation. That list holds the full SHA-256 of each public row a person
has read, the verdict (`quotation` or `ordinary`), the signs it showed then and a note. Before a release, list the
rows nobody has decided yet that show a sign of a citation, read each, and add it to the list:

```sh
/usr/bin/python3 -I dict-build/ai/quotation_review.py
```

Its signs are listed at the head of the script: a citation's words, an end as above, a quotation mark never
closed, a second line the extract dropped, verse, a literary or religious sense, a reference that a neighbouring
example may share, a sentence inside or overlapping a longer credited quotation, and a work named in Wiktionary's
translation or the model's, a quotation in guillemets inside the sentence, initials before a name. A kind named in
a translation counts like a work: an advertising slogan, a motto, the title of a novel or a film. An expression
also shows a chapter and verse or a person named in its translation, a variant of an expression kept private
as a quotation, and what a German page says of it: an origin that names a work, on the expression's own page; a
note beside it in a page's list, or the word that follows it there ("Werbeslogan"); and its place among the
proverbs of a page, where a line of a song or of an advertisement stands beside real proverbs. A decided row comes
back when it shows a sign it did not show then. A public row that is a quotation already stops the run. An empty
list says only that no undecided row shows a sign.

The verdict of an expression goes by how people use it. `ordinary`: a proverb or an idiom in general use, also where
it goes back to the Bible, a fable or an old play, and a title used as a set phrase, which is no passage of its
work. `quotation`: words that people cite as someone's, a line of a song, an advertising slogan, a bon mot with an
author, and a saying whose origin nobody could settle. A wrong `quotation` only keeps a translation private.

## What changed between two builds

`release_ledger.py` compares two builds and says of every difference whether it was decided.

```sh
/usr/bin/python3 -I dict-build/release_ledger.py changes \
    --old DictKI/Resources/dict.sqlite --old-sources OLD-SOURCES.zip \
    --new "dict-build/out/$release/dict.sqlite" --new-sources "dict-build/out/$release/dict-sources-$release.zip" \
    --rulings private/dict-build/rulings-$release.tsv --out private/dict-build/ledger-$release.txt
/usr/bin/python3 -I dict-build/release_ledger.py same "dict-build/out/$release" ANOTHER-BUILD-OF-IT
```

The old index is the archive of the old database. For the release of 2026-12-11 take the one built again with
today's reader of references (`build_dict.py --as-of 2026-12-11`, packed against the shipped database): the
comparison then shows what the release changes, not what the reader has learned since. That archive is built
again, not the one published then. Wherever the notes of a release give figures of this comparison, they say which
archive it started from; notes that give no such figures need no word about it.

`changes` lists every sentence that is gone, with the row of `removed.tsv` or `not-examples.tsv` or the ruling
that decided it; every sentence that is new, with what the card shows and what the reviewer checked; every sentence
that only stands at another place; every changed translation, preposition example and reference of the index;
where a sentence taken down still stands in another form (another spelling, inside a longer sentence, as an
expression, a headword, or in a public list under `ai/`); and whether every other table is identical. A rulings
file is a TSV with the full SHA-256 of the German text, the entry, the section and the ruling: a reviewer's
decisions, keyed so that an ordinal that moved changes nothing. A change that no list and no ruling covers is
OPEN, and the exit status is 1 while one is left. The ledger quotes sentences and references, so its output and
the rulings stay in `private/dict-build/`.

What it takes as decided, and no more. A new sentence is decided by a ruling `entered` whose column `card` holds the
SHA-256 of what the new database and its index show of it: the German text, the translations, the model's flag, the
Wiktionaries, the sense, the reference and the ending. A reading of another card decides nothing, because what was read
is not what is shown. A row whose ruling is `open` waits for its decision and decides nothing: that is the status for
it. A ruling whose reason says so in words (NOT DECIDED, UNDECIDED, TO BE DECIDED, PENDING, TBD, however cased and
spaced) decides nothing either, whatever its name; the words are a net under the status, and a reason that says it in
other words is not caught. An entry that is gone is decided by its row in `suppressed-entries.tsv` and by nothing else.
A changed translation and a changed reference are decided by a ruling `changed` or `reference` that names the new card
in the same way. A reference is compared for every sentence that either index holds, with the same full SHA-256: a
record that one index lacks is a difference. A reference found by hand (`recovered-references.tsv`, by the sentence) or
corrected by hand (`reference-fixes.tsv`, by the reference it replaces, which must be the old one) explains a change of
the reference and its ending only. A sense corrected by hand (`sense-fixes.tsv`) explains exactly that change: the row
of the table `sense` whose sense was the one the list corrects and is its correction now, all else equal, and the sense
of a card that was the old one and is the correction now, with no other field of the record changed. Any other change
of a sense is open.

Before any record is compared, each build is held as a whole (`sources_index.index_population`): its database and
its index have the same entries with the same headwords; the examples, government rows and expressions of an entry
are numbered from 1 without a gap or a repeat; an entry has one record for each example and each government row, in
their order; the record of an example names its sentence, the record of a government row its pattern, and its
sentence when the row has one and not otherwise. A line for whatever does not answer is open, in the old build as in
the new. The build and the packer check the same and stop; the ledger and `quotation_policy.py` are given a database
and an archive by hand, so they ask again.

A preposition example has one identity in the ledger, in `quotation_policy.py` and in the private tool that writes
the rulings: its sentence, its pattern and its place among the rows of the entry that show the two. The index holds
one record for each government row, in the order of the rows, and both tools stop when the records do not answer the
rows of the database one for one. So one sentence under two patterns is two rows, each with its record and its card,
and so are two rows with the same pattern and sentence: where the record of the second changes, the ledger compares
it with the record of the second, and a ruling is held against the card of the second. A row that is gone, whether
its sentence still stands under another pattern or not, is decided for itself: by `not-government.tsv` when the list
names its pattern or takes the sentence from under it, or as its sentence is. A new row that shows a pattern alone
is explained by an example of that pattern that went, one row for one example, and a row more than that is open.

Card and pattern are one matter, the words another, and the rulings keep them apart on purpose. A reading of a card
(`entered`, `changed`, `reference`) is bound to the pattern and the place by the digest of the card. A decision
about the words of a preposition example (`kept`, `credited`, `removed`, `representation` and the like) names the
sentence, the entry and the section, and holds for every government row of the entry that shows the sentence, under
whatever pattern: whether a text may be shown is one question for all of them. Whether a sentence shows a pattern
is decided for that pattern alone, in `not-government.tsv`.

A table that one database lacks is open, and so is a value of `meta` that differs, unless it follows the build by its
nature (`built_at`, `release`, `sources_url`, `counts`) or `--meta KEY` names it. `open: 0` says that every
difference the ledger lists has a decision behind it; whether a decision is right is the reviewer's reading of the
rulings.

`same` is for two builds of the same sources, each built with `--release` and packed: the schema, every table,
`meta` in everything but `built_at`, `inputs.json` in everything but the commit, and the 226 parts of the index
byte for byte. The SHA-256 of a database changes with `built_at`, so the manifest and the README of the archive
differ in that value alone. Each README names its database once, in the field `Database SHA-256:`; one that lacks
the value, or has it twice, is equal to none.

## Whether a database may ship

`quotation_policy.py` is the last check before a database goes into the app. This is the command for the one in
`DictKI/Resources/`; a checkout that has `scripts/check-app-resources.sh` runs it from there:

```sh
/usr/bin/python3 -I dict-build/quotation_policy.py --db DictKI/Resources/dict.sqlite --sets DictKI/Resources
```

Its exit status is 0 only when four things hold.

Every example, preposition example and expression that may be a quotation is accounted for. A reference in the sources
index of the release is the account of an example. Without one, a text is a quotation when `quotations.tsv` says so,
when the classifier keeps its translation private, when it carries a credit or an omission mark itself, "(Anna
Beispiel)" at its end, when the index found an ending in it that may be a credit, or when it says only where an editor
found it, as "(Internetbeleg)". Such a text needs a decision in `private/dict-build/rulings-<release>.tsv` that it
stays, for this text in this entry and this section, with the reason. An ending alone accounts for nothing, and an
expression has no reference in the index, so it always needs the decision. A text that opens with a quotation mark and
has no reference needs a verdict in `quotations.tsv`, or the same decision: `ordinary` for invented dialogue,
`quotation` for words that are someone's. The marks are those the builder knows, `„ " » « “ ‚ › ‹`. A text
the rulings take down fails while it is shown, and so does a text with two decisions that contradict each other. A
row whose ruling is `open`, or whose reason says in the words above that it is not decided, keeps nothing.

These are signs, not a recognition of every quotation. A sentence that is someone's words and carries none of them is
not found by this check: a person finds it, and `removed.tsv` takes it down.

Nothing of `removed.tsv` is in the database: not as an example, an expression or a headword, and in no other form
either, unless a ruling `representation` says of that place that it stays. Another form is found by the words alone,
case, accents and punctuation aside: the same words; a text that holds a removed one of three words or more whole; a
part of it that has four words or more and at least half of its words; a text of three words or more that is alike to
three quarters, letter by letter; a text that shares half of its runs of four words. Below these sizes only the exact
text is found. A text is held against a removed one only when it has all the words of it or shares a run of three words
with it: the letters are compared after that, not instead of it. So a short text that differs in one word of three, a
text with a changed word in every run of three, and a text reworded throughout are not found here, though some of them
would count as alike letter by letter. Searches by a person find those, and each form that stays has its
`representation`. The texts are read from the rulings, so every hash of `removed.tsv` needs its `removed` row there. No
line of `not-examples.tsv` is an example of its entry, no pattern of `not-government.tsv` a government row of its entry,
and no sentence of that list the example of its pattern. No entry of `suppressed-entries.tsv` is in the database, and
the numbers that no entry has are the ones that `meta.counts.entry_ids_free` names, one for each row of that list.

No text of a built-in set, `demo.*.wortschatz` in the folder of `--sets`, is a quotation of the dictionary or a
sentence that was taken down. A text is held by its SHA-256, and a text of three words or more also by its words,
case, accents and punctuation aside, against every credited sentence, every other quotation the database shows, every
private translation and every text that `removed.tsv` takes down. The words must be the same: a set text that only
resembles a quotation is not found, and a shorter text is held by its SHA-256 alone, because two words are a phrase of
the language.

And all of this was accepted for exactly this database and these lists. The acceptance of a release,
`private/dict-build/acceptance-<release>.json`, holds the release, the SHA-256 of the database, of the manifest of its
sources index, of the rulings, of the private lists of quotations, of the public lists (`quotations.tsv`,
`removed.tsv`, `not-examples.tsv`, `not-government.tsv`, `suppressed-entries.tsv`) and of the built-in sets, and a
digest of the content of the build. The content is the schema and every table of the database (of `meta` everything
but `built_at`), the 226 parts of the index, the manifest of the archive and its README, the last two without the
SHA-256 of the database, which changes with the time of the build. A list that changed after the acceptance, another
database, other content or other sets fail, and so does an acceptance that lacks one of these fields or holds one of
another kind. The kinds are these: the format is the whole number 2, the release a text, each SHA-256 64 hex digits,
the private lists and the sets a list of names with a SHA-256 each and not empty, the public lists exactly the five
above, the count of the comparison with the extracts a whole number from 0, the day of the acceptance a day of the
calendar. The check holds the shape of these two last values and no more: they say how and when the acceptance was
written, and the digests say of what.

`--accept` writes it, after the same checks and one more, which reads the three extracts and the list of the
references read from the wikitext (`raw/dewiktionary-dump/references.tsv`; without that list nothing is accepted):
every example and every preposition example that an extract gives with a source has a reference in the index or the
decision above. Expressions are not part of this comparison, because the extracts give them no source: the signs
above hold them.

```sh
/usr/bin/python3 -I dict-build/quotation_policy.py --db "dict-build/out/$release/dict.sqlite" \
    --sets DictKI/Resources --sources "dict-build/out/$release/dict-sources-$release.zip" --accept
```

Write it when the review of the release is done and its row stands in `releases.tsv`. It refuses to replace an
acceptance of other content or other lists unless `--replace` says that a new review stands behind it. For a database
built again from the same inputs, equal in everything but the time of its build (`release_ledger.py same`), the same
command writes the acceptance again without it; the count of the comparison with the extracts is the same then, and
another count is refused like other content. The content digest holds the same things as `same` compares, apart from
`inputs.json`, which the acceptance does not read: run `same` as well when a build replaces another.

The index is read from the archive of the release, `dict-sources-<release>.zip` in `out/` or in a folder under it:
the one whose manifest `releases.tsv` and `redactions.tsv` approve, with every part as its manifest names it, whose
README names the database once in its field, and that names this database, which `releases.tsv` names too. The
database and the index answer each other one for one, as the ledger asks it above, or each line of what does not
is a failure. A ruling counts only when its row is whole: the text and its
full SHA-256, the entry, the section, a ruling the tool knows and a reason; a decision to keep a text names its entry
and its section, and one text is not kept and taken down in the same place. A row that is not whole stops the check.
A missing list, a list with another header, an unreadable file, a private repository that is not mounted, a database
that names no release or an invalid one, and an archive that is not the approved one are failures, never a pass. Each
failure is a line with the entry, the section, the ordinal and the first 16 digits of the SHA-256; of one kind the
first fifty are printed and all are counted, and `--all` prints every one. The tool prints no text and no value that
a list, a database or an archive supplies: an error names the file, the line where one is known, and the kind of the
error. The numbers of a line are the whole numbers of the database: a database whose rows name an entry or a place
with anything else, or an entry with a part of speech the builder does not write, is refused with a count before a
line is printed. This holds for what the tool prints itself; an error of Python that it does not catch is not covered.

The rulings come from the review of a release: `kept`, `credited` and `false-match` keep a text; `removed`,
`not-example`, `restored`, `left-out` and `repaired` take it down; `entered`, `changed`, `reference`,
`representation`, `merged` and `displaced` are records of the ledger and keep no quotation.

What a pass does not say. Whether a text with no source, no ending, no quotation mark and no sign the classifier
knows is someone's words: nobody was asked. Whether a reason is right: the tool checks that a decision exists for the
text at its place, and a person reads the reasons. And whether a text is fit for a learner: that is the reading of
the removal lists, not of this check.

## The sources in the app

The app's screen "Sources" reads `DictKI/Resources/dict-sources.sqlite`: the chunks of the release's sources archive,
each compressed with zlib, one row a chunk, beside the manifest and the release, SHA-256, size and build time of the
database. `sources_sidecar.py` builds it from the archive and the database the app ships:

```sh
# The newest release, as scripts/check-app-resources.sh finds it: by its day, then by the number after the dot.
RELEASE=$(awk -F'\t' 'NR > 1 { print $1 }' dict-build/releases.tsv | sort -t. -k1,1 -k2,2n | tail -1)
/usr/bin/python3 -I dict-build/sources_sidecar.py --from dict-build/out/dict-sources-$RELEASE.zip \
    --db DictKI/Resources/dict.sqlite --out DictKI/Resources/dict-sources.sqlite
/usr/bin/python3 -I dict-build/sources_sidecar.py --check DictKI/Resources/dict-sources.sqlite \
    --db DictKI/Resources/dict.sqlite
/usr/bin/python3 -I dict-build/sources_sidecar.py --attached dict-build/out/dict-sources-$RELEASE.zip \
    --db-zip dict-build/out/dict.sqlite-$RELEASE.zip
```

It takes only the archive and the database `releases.tsv` names for the release, checks every file against the
manifest and the whole index against the database (`check_sources`), and reads the written file back. The same
input gives the same file. It refuses a file, a chunk or a manifest larger than the app reads.

It also refuses a release that anything was taken down from: a redaction approved in `redactions.tsv`, a redacted
archive, or a sentence of `removed.tsv` that the database still holds, as an example, an expression, an example of
a preposition or a headword. A redaction changes the index and not the database, so a removal reaches the app as a
new release.

`--check` holds a built file to the same rules without the archive. It proves what the file holds, not its bytes: a
file with the same chunks written another way passes. `--attached` asks GitHub whether the release
`dictionary-<release>` carries both files, each once, by their SHA-256: the archive as `dict-sources-<release>.zip`
and the zip of the database as `dict.sqlite.zip`. `--db-zip` names the zip that was uploaded. Keep it as
`dict-build/out/dict.sqlite-<release>.zip`: nothing is downloaded, so this file answers for the asset. Its one
member must unpack to the database `releases.tsv` names, which is also the one the archive's manifest names. Both
assets must have the size of the files here. `gh release upload` names an asset after its file, so the
zip is uploaded from a copy called `dict.sqlite.zip`. The request uses the public API without credentials.
`--unpublished` builds a file to try from an archive `releases.tsv` does not name yet, and every check refuses that
file.

Before an archive of the app, `scripts/check-app-resources.sh` requires the registers, the lists of the
quotation policy (`quotations.tsv`, `not-examples.tsv`, `not-government.tsv`) and the list of the entries left out
whole (`suppressed-entries.tsv`) to be as committed, the app's database to be of the newest
release in `releases.tsv`, and the archive and the zip of the database to be attached
to that release. Then it builds the file again from that archive and compares the SHA-256 of the whole file with the
one in the app's resources: the file that ships is the one this script builds, byte for byte.
`dicteval --check-sources` then reads it as the app does, and `quotation_policy.py` must pass: without that command
nothing ships. What was checked goes into a receipt, a new folder of the caller's. The project archives only with
that folder (`DICTKI_RESOURCES_RECEIPT`) and holds `DictKI/Resources` to it before it copies anything. The file is
not committed. Without it, or with one of another dictionary, the app shows no "Sources".

### Moving the app to another release

The app carries one release, the newest row of `releases.tsv`. A release is built into a folder of its own under
`dict-build/out/` (the top of this file), and a day can have more than one build: the folder named after the day
may hold one that was turned down. So the folder of the accepted build is named by hand, and its database is held
to the committed row of `releases.tsv` before anything of the app is replaced. In this order:

```zsh
R=2026-12-27                 # the new release, as meta.release and releases.tsv name it
NEW=dict-build/out/r12       # the folder of the accepted build, whatever it is called: dict.sqlite, dict-sources-$R.zip
OLD=2026-12-11               # the release the app carries now
OUT=dict-build/out
RES=DictKI/Resources
KEPT=$OUT/kept               # the databases the app carried before, one a release
sha() { shasum -a 256 "$1" | cut -d' ' -f1 }
# The database releases.tsv names for a release, as committed: a row of the working folder alone pins nothing.
pinned() { git show HEAD:dict-build/releases.tsv | awk -F'\t' -v r="$1" 'NR > 1 && $1 == r { print $2 }' }
```

1. Commit and push every list the release was built with: its row in `releases.tsv`, and `redactions.tsv`,
   `removed.tsv`, `quotations.tsv`, `not-examples.tsv`, `not-government.tsv` and `suppressed-entries.tsv`. The gate
   takes them as the repository has them, all of them.
2. Check the build, keep the old database, and only then replace the app's two files. Nothing in `DictKI/Resources`
   changes before the database of `NEW` has proved to be the one the committed row names and the app's file of
   sources has been built from its archive and checked, in a folder of this run alone. The database the app carried
   so far goes to `dict-build/out/kept/` first, under its release: a takedown from that release needs it (below).

   ```zsh
   (
     set -euo pipefail
     D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
     [[ -n "$(pinned "$R")" && "$(sha "$NEW/dict.sqlite")" == "$(pinned "$R")" ]] ||
       { print -u2 "$NEW/dict.sqlite is not the database that releases.tsv, as committed, names for $R"; exit 1 }
     /usr/bin/python3 -I dict-build/sources_sidecar.py --from "$NEW/dict-sources-$R.zip" \
         --db "$NEW/dict.sqlite" --out "$D/dict-sources.sqlite"
     /usr/bin/python3 -I dict-build/sources_sidecar.py --check "$D/dict-sources.sqlite" --db "$NEW/dict.sqlite"
     if [[ -e "$RES/dict.sqlite" && ! -e "$KEPT/dict-$OLD.sqlite" ]]; then
       [[ -n "$(pinned "$OLD")" && "$(sha "$RES/dict.sqlite")" == "$(pinned "$OLD")" ]] ||
         { print -u2 "$RES/dict.sqlite is not the database of $OLD: name its release in OLD, or move it away by hand if it is of none"; exit 1 }
       mkdir -p "$KEPT"
       cp "$RES/dict.sqlite" "$KEPT/dict-$OLD.sqlite"
     fi
     cp "$NEW/dict-sources-$R.zip" "$OUT/dict-sources-$R.zip"
     cp "$NEW/dict.sqlite" "$RES/dict.sqlite"
     cp "$D/dict-sources.sqlite" "$RES/dict-sources.sqlite"
     /usr/bin/python3 -I dict-build/sources_sidecar.py --check "$RES/dict-sources.sqlite" --db "$RES/dict.sqlite"
   )
   ```

   A build for one's own phone needs no more than this.
3. Publish the release `dictionary-<release>` with both files, after step 2 has passed and not before. The block
   holds itself to that: it builds the app's file again from the two files it is about to publish and compares it
   with the one in the app, so only what was checked goes out. The database is zipped once, and that very zip is
   kept as `dict.sqlite-<release>.zip`: it answers for the published file from then on, and a zip made again has
   other bytes. `gh` names an asset after its file, so the upload goes from a copy called `dict.sqlite.zip`, in a
   folder of this run alone:

   ```zsh
   (
     set -euo pipefail
     D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
     [[ -n "$(pinned "$R")" && "$(sha "$RES/dict.sqlite")" == "$(pinned "$R")" ]] ||
       { print -u2 "$RES/dict.sqlite is not the database of $R: step 2 comes first"; exit 1 }
     /usr/bin/python3 -I dict-build/sources_sidecar.py --from "$OUT/dict-sources-$R.zip" \
         --db "$RES/dict.sqlite" --out "$D/dict-sources.sqlite"
     cmp "$D/dict-sources.sqlite" "$RES/dict-sources.sqlite"
     [[ ! -e "$OUT/dict.sqlite-$R.zip" ]] || { print -u2 "$OUT/dict.sqlite-$R.zip is there already"; exit 1 }
     zip -9 -X -j "$D/dict.sqlite.zip" "$RES/dict.sqlite"
     cp "$D/dict.sqlite.zip" "$OUT/dict.sqlite-$R.zip"
     gh release create "dictionary-$R" "$OUT/dict-sources-$R.zip" "$D/dict.sqlite.zip" --repo in4lio/dict.ki \
         --target "$(git rev-parse HEAD)" --title "Dictionary $R" \
         --notes "$(shasum -a 256 "$OUT/dict-sources-$R.zip" "$OUT/dict.sqlite-$R.zip")"
   )
   ```

   For a release that exists already, `gh release upload "dictionary-$R"` takes the same two files.
4. Ask GitHub whether both are attached, then run the whole gate. The subshell keeps the status of the check and
   removes the receipt's folder whatever it was:

   ```zsh
   /usr/bin/python3 -I dict-build/sources_sidecar.py --attached "$OUT/dict-sources-$R.zip" \
       --db-zip "$OUT/dict.sqlite-$R.zip"
   (
     set -euo pipefail
     D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
     scripts/check-app-resources.sh --receipt "$D"
   )
   ```

When `--attached` says that the attached file is another one than the file here, take the file from the release and
check it. `gh release upload --clobber` deletes the published file before it uploads the new one: it is for a file
that is wrong on GitHub, never for one that is only missing or different here.

The app reads the name of its release from the database, and the link on "Licences and sources" follows it.
`README.md` and `NOTICE.md` link to the release by its name, for a reader. The first database has no name inside,
and three places know it by heart: `DictionaryDB.firstRelease`, `sources_release.SHIPPED` and the gate. None of them
is asked about a database that names its release.

## Takedown

A rights holder asks for the removal of a quotation by writing to the address in the project's
[legal notice](https://mobiusprompt.com/dict.ki/impressum.html) or by opening an issue in this repository. The app
says so on Settings, "Licences and sources", and `NOTICE.md` says it too. Then:

1. Add a row to `dict-build/removed.tsv` with the full SHA-256 of the exact German database text
   encoded as UTF-8, the date (`YYYY-MM-DD`) and a short reason, separated by tabs. Keep sentence
   text out of this public file. Build a new release without the sentence.

   The builder leaves out every example and preposition example with that text, in every entry, before it counts
   the examples of a sense: the next example of the sense takes the place, if Wiktionary has one. It also leaves
   out an expression of that very text. An expression has no sentence in the sources index, so for a line that is
   only an expression the new release is the whole removal: the redaction below finds nothing to take out and says
   so. `not-examples.tsv` is the other list: a line that is no example of one entry, by headword and part of speech,
   which stays wherever else it stands. `not-government.tsv` is the same for a preposition and its case: a pattern
   that the word does not have, by headword, part of speech and pattern, with `-` in the column `sentence`. The row
   of the pattern goes, and its sentence stays wherever else it stands, also in the same entry. With the SHA-256 of
   a sentence in that column, the row says that this sentence holds the preposition in another use: the pattern
   keeps its row, the row takes the next sentence that shows it or stands alone, and the sentence stays an example.
   The build stops on a row that matches nothing.

   A headword is an entry of its own and is decided by hand. Where the entry holds nothing but the text that is
   taken down, a row of `suppressed-entries.tsv` leaves it out: the full SHA-256 of the headword, the part of
   speech, the date and a reason. The entry gets no row in any table and no record in the sources index, and its
   number stays free: every other entry keeps its own number, in the words a user has stored and in the index of
   every release. `meta.counts` has the number of entries and the free numbers (`entry_ids_free`). The build stops
   on a row that names no entry or more than one.

   A public list under `ai/` may not go on translating a sentence that is taken down. The apply step stops on such
   a row: move it to `private/dict-build/ai/…-quotes.tsv` and give the sentence the verdict `quotation` in
   `quotations.tsv`. A line dropped from one entry keeps its row while another entry shows the sentence. Then
   look for the sentence in its other forms with `release_ledger.py` (above): a removal by hash finds the exact
   text only.
2. For every affected published release, start from its **latest** sources ZIP and publish the
   redacted copy under the same release name. The tool matches the 16 hex digits in each item's
   `h`, preserves positions and previous removals, and records the full matched hashes in the manifest.
   It refuses to write a copy when no new item matches, and says which of the hashes are an expression or a headword
   of the database and no sentence of the index. `--replay` redoes a redaction already checked, from the archive it
   replaced and without the database, to see that the result matches the new archive byte for byte.

   `--db` takes the database of that release, so that each full hash in the list is checked against a
   sentence it holds: the index keeps 16 digits only, and a mistyped tail would pass there. A replay relies on that
   check. The build checks the list too: a sentence whose
   hash starts as a removal's and ends otherwise stops it. A removal that matches no sentence of the release is
   reported and left out; a cumulative list holds such rows, and a typo in the first 16 digits looks the same.
   With `--db` the packer starts only from the archive approved now, checks every removal of the manifest against
   the database, and prints a row for `redactions.tsv`: add it and commit it before the redacted archive replaces
   the asset of the release, since only a redaction approved there counts.

   It also reports each reference that still holds a removed sentence and stops. The check finds a sentence of four
   words or more, case and punctuation aside, also without an editor's label such as "[Schlagzeile:]" before it. It
   does not find the passage in translation, in another spelling or inside an encoded address: read the references
   of a takedown. A correction in `dict-build/reference-fixes.tsv` changes the next release, not an archive
   already published as a release asset on GitHub. For that archive, by what the reference holds:

   - It quotes the removed sentence, and the example can go: remove the example that cites it as well. Add its hash
     to `removed.tsv` and redact both in one run.
   - It quotes the removed sentence, and the example should stay: publish a corrected archive. Correct the reference
     in `reference-fixes.tsv`. Build the sources of that release again, with `removed.tsv` as it was then, because
     the packer compares them with the release's database, which still has the sentence. Pack them against that
     database and have the changed references reviewed. Put the new manifest SHA-256 in `releases.tsv` and take the
     rows of that release out of `redactions.tsv`: they belong to the archive replaced. Then redact the corrected
     archive with the whole list and replace the asset.
   - The sentence is the title of the work cited: run again with `--titles-checked`. Only then. The flag says that
     a person read every reference reported and found a title in each.

   With `--db` the packer also names each entry of the database that still shows a removed sentence whole, as an
   expression or as its headword, word by word. It changes nothing there. A redaction takes examples out of the
   index; the index has an expression only as a link to an entry (`xp`) and a headword as `w`, without a hash, and
   the database of a published release stays as it is. The next build drops an expression with the very text of a
   removed sentence. A headword is an entry of its own: decide on it by hand.

   The database of a release the app no longer carries is the copy kept when the app moved on
   (`dict-build/out/kept/`, "Moving the app to another release"):

   ```sh
   /usr/bin/python3 -I dict-build/sources_release.py --redact dict-build/removed.tsv \
       --db dict-build/out/kept/dict-2026-12-11.sqlite \
       --from dict-build/out/dict-sources-2026-12-11.zip \
       --out dict-build/out/dict-sources-2026-12-11-redacted.zip
   ```

3. The database of a published release is never replaced: `releases.tsv` pins its SHA-256, the manifest of its
   sources index names it, and the builds of the app that carry it check both. A sentence leaves the dictionary
   with a new release, built as in step 1 and published under its own name beside the old one, with its own
   sources archive and its own row in `releases.tsv`. Ship an app update with the new database. An installed app
   keeps the sentence until it updates. Where the database of an old release must itself come down, there are two
   cases, and the question between them is whether anybody may hold a copy that the release is the source of.

   - Copies were distributed: a copy of the app that carried the database was given to somebody, or other work was
     published that builds on the release. Remove the database from that release on GitHub and say so in its
     notes. The release, its notes and its redacted sources archive stay: they are the credit and the licence
     notice of every copy that exists, and the manifest still names the digest of the database it was checked
     against.
   - Nothing was distributed with it: no copy of the app that carried the database was given to anybody, and the
     app is first published with a later release. Then the release is deleted on GitHub, with its notes and its
     assets, once the new release is published: no copy depends on it for its credit. A release that was
     published without a sources archive is deleted the same way. Its tag stays in the repository, where it marks
     the commit the database was built from, and its row in `releases.tsv` stays: the tools tell that database by
     its digest, and the ledgers of later releases start from it. Change the links that pointed to the deleted
     release (the root `README.md`, `NOTICE.md`) in the same step.

   The release of 2026-12-11 is of the second kind: it is deleted once the release that follows it is published.
4. The app update carries the database of the new release and the file `dict-sources.sqlite` built from its
   archive. No other way leads there: once the removal is in `removed.tsv`, or the redaction in `redactions.tsv`,
   `sources_sidecar.py` builds no file for the old database and `scripts/check-app-resources.sh` lets no archive of
   the app through with it.

What a takedown does not reach: an app that is already installed. It keeps the sentence, in its database and on
its screens, until it updates to a version with the new release. The dictionary works offline and asks no server
what to show, so nothing can be taken out of an installed copy from outside.
