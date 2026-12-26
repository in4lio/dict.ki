# Building the dictionary and sources index

Run these commands from the repository root with the local dumps under `dict-build/raw/`.
A development build uses the available sources and writes an empty `release`: it belongs to no release, the app shows no sources for it, and the packer and the App Store archive refuse it.

```sh
/usr/bin/python3 -I dict-build/build_dict.py
/usr/bin/python3 -I dict-build/build_dict.py --check
/usr/bin/python3 -I dict-build/build_dict.py --check-sources
```

For a release, choose a calendar date, with an optional positive number for another build that day.
The build requires all four dumps, the references read from the wikitext (below), all three apply steps and a successful comparison of the index
with the final database. Keep `out/inputs.json` with the release notes. It records the Git revision,
dump sizes and hashes, the files under `ai/`, the editorial and removal lists, and any private quotation
files used. The apply step prefers `private/dict-build/ai/*-quotes.tsv` and falls back to ignored copies
under `dict-build/ai/`.

```sh
release=2026-12-26.2
/usr/bin/python3 -I dict-build/build_dict.py --release "$release"
/usr/bin/python3 -I dict-build/sources_release.py --release "$release" \
    --db dict-build/out/dict.sqlite --sources dict-build/out/sources \
    --out "dict-build/out/dict-sources-$release.zip"
```

Package against the exact database the app ships. The packager checks the entry IDs, headwords,
parts of speech, patterns, row counts, model flags and sentence hashes. For the original release,
pass `--release 2026-12-11` and the pinned shipped database. This is the only supported database
without `meta.release`. Record both printed SHA-256 values.

Each sentence in the index keeps its first six words, the Wiktionary pages it came from, its gloss and Wiktionary's
reference (`r`). Where Wiktionary has no reference, the index keeps the end of the sentence, a piece of it exactly
as written (`end`): a bracket, the words after a quotation, a name after a dash, a place and year, or a Bible verse
in a reference line, as in "„…“ (Goethe)". A line that is a reference alone, its quotation lost by the extract
("1932, Anna Beispiel, …, page 255"), is shown whole: it quotes nothing. The opening would cut the end off, and it
often names the author or the work. `ej` marks an end that follows the opening with nothing left out; it then holds
only what the opening does not show, and the page shows the sentence whole. Otherwise the page shows the end of the
example, never as a source: German capitalises every noun, and "(Nürnberg)" reads like "(Goethe)". An end of more
than ten words is kept only when it reads as a bibliographic description. `sources_index.sentence_end` decides this.

A reference is Wiktionary's, cleaned by `sources_index.clean_reference`: a template the extract could not fill leaves
"Fehlender Parameter (Hilfe)" before what it did fill. The error goes, and a reference that is then an access date
alone counts as none, so that the end of the sentence can show a credit. Two reviewed lists complete it, kept in
`private/dict-build/` because they name authors and journalists; a build without them gives the references as
Wiktionary has them. `recovered-references.tsv` gives a reference, by the full SHA-256 of the sentence, where
Wiktionary cites the same sentence in another place, or keeps the credit after the second line of a quotation, in the
extract's translation field; each row says where. `reference-fixes.tsv` corrects, by the SHA-256 of the cleaned
reference, a reference that quotes an article's opening lines or a full passage: the prose goes, the author, title,
publication, date and locators stay. A title stays even when it is a sentence of the dictionary too, as in "Anna
Beispiel: Wir warten am Bahnhof. Roman.". The build stops on a row of either list that matches nothing.

The extract also loses references it cannot expand: for `{{Internetquelle}}` it keeps only the access date, and some
it drops. The pages still have them. `wikitext_references.py` reads the pages-articles dump of the German Wiktionary,
finds the example lines of German sections whose sentence has no reference left, and writes the reference from the
template's parameters the way the page shows it: author, title, work, publisher, date, address, access date. It
knows the templates these lines use most (`Internetquelle`, `Literatur`, `Per-*`, `Ref-*`, `Lit-*`, `GBS`,
`Wikipedia`, Projekt Gutenberg) and leaves the rest out, counted. Its list is a release input like the dumps: the
build takes a reference from there only where Wiktionary's own and the recovered list give none, and the corrections
apply to it as well. Take the dump of the month of the extract and check its SHA-1 against the one published with it.

```sh
curl -fL -o dict-build/raw/dewiktionary-dump/dewiktionary-20261201-pages-articles.xml.bz2 \
    https://dumps.wikimedia.org/dewiktionary/20261201/dewiktionary-20261201-pages-articles.xml.bz2
/usr/bin/python3 -I dict-build/wikitext_references.py   # writes dict-build/raw/dewiktionary-dump/references.tsv
```

An expression of an entry whose translation comes from another entry of the same words links to that entry's
sources (`xp`: the expression and the entry's number), not to a Wiktionary page: the entry may come from the
English or the Russian Wiktionary.

`sources_index.read_chunk` is what the page needs of a chunk, without the database; the deploy and the smoke test
of the website check every chunk they see with it. A published release is in `releases.tsv` with the SHA-256 of
its database and of the manifest of its sources index. A redaction approved after a check against the database is
in `redactions.tsv`, in order. The deploy and the smoke test require the manifest approved now: the latest
redaction, or else the one published. The App Store archive requires the database and the published manifest.

The models' translations of quotations stay out of this repository, in `private/dict-build/ai/*-quotes.tsv`, for
examples, prepositions and cases, and expressions alike. `ai/assemble.py` sends a row there when Wiktionary marks
the sentence as a quotation, when `sources_index.names_a_source` sees a credit, a Bible reference or the mark of an
excerpt, or when `quotations.tsv` calls it a quotation. That list holds the full SHA-256 of each public row a person
has read, the verdict (`quotation` or `ordinary`), the signs it showed then and a note. Before a release, list the
rows nobody has decided yet that show a sign of a citation, read each, and add it to the list:

```sh
/usr/bin/python3 -I dict-build/ai/quotation_review.py
```

Its signs are listed at the head of the script: a citation's words, an end as above, a quotation mark never
closed, a second line the extract dropped, verse, a literary or religious sense, a reference that a neighbouring
example may share, a sentence inside or overlapping a longer credited quotation, and a work named in Wiktionary's
translation or the model's, a quotation in guillemets inside the sentence, initials before a name. An expression
also shows a chapter and verse or a person named in its translation, and a variant of an expression kept private
as a quotation. A decided row comes back when it shows a sign it did not show then. A public row that is a
quotation already stops the run. An empty list says only that no undecided row shows a sign.

## The sources in the app

The app's screen "Sources" reads `DictKI/Resources/dict-sources.sqlite`: the chunks of the release's sources archive,
each compressed with zlib, one row a chunk, beside the manifest and the release, SHA-256, size and build time of the
database. `sources_sidecar.py` builds it from the archive and the database the app ships:

```sh
/usr/bin/python3 -I dict-build/sources_sidecar.py --from dict-build/out/dict-sources-2026-12-11.zip \
    --db DictKI/Resources/dict.sqlite --out DictKI/Resources/dict-sources.sqlite
/usr/bin/python3 -I dict-build/sources_sidecar.py --check DictKI/Resources/dict-sources.sqlite \
    --db DictKI/Resources/dict.sqlite
/usr/bin/python3 -I dict-build/sources_sidecar.py --attached dict-build/out/dict-sources-2026-12-11.zip
```

It takes only the archive and the database `releases.tsv` names for the release, checks every file against the
manifest and the whole index against the database (`check_sources`), and reads the written file back. The same
input gives the same file. It refuses a file, a chunk or a manifest larger than the app reads.

It also refuses a release that anything was taken down from: a redaction approved in `redactions.tsv`, a redacted
archive, or a sentence of `removed.tsv` that the database still holds. A redaction changes the index and not the
database, so a removal reaches the app as a new release.

`--check` holds a built file to the same rules without the archive. It proves what the file holds, not its bytes: a
file with the same chunks written another way passes. `--attached` asks GitHub whether the archive is the file
attached to the release `dictionary-<release>` under the name `dict-sources-<release>.zip`, by its SHA-256. It uses
the public API without credentials. `--unpublished` builds a file to try from an archive `releases.tsv` does not name
yet, and every check refuses that file.

Before an archive of the app, `scripts/check-app-resources.sh` requires the registers to be as committed and the
archive to be attached to the release. Then it builds the file again from that archive and compares the SHA-256 of
the whole file with the one in the app's resources: the file that ships is the one this script builds, byte for
byte. `dicteval --check-sources` then reads it as the app does. The file is not committed. Without it, or with one of
another dictionary, the app shows no "Sources".

## Takedown

1. Add a row to `dict-build/removed.tsv` with the full SHA-256 of the exact German database text
   encoded as UTF-8, the date (`YYYY-MM-DD`) and a short reason, separated by tabs. Keep sentence
   text out of this public file. Build a new release without the sentence.
2. For every affected published release, start from its **latest** sources ZIP and make the
   redacted copy under the same release name. The tool matches the 16 hex digits in each item's
   `h`, preserves positions and previous removals, and records the full matched hashes in the manifest.
   It refuses to write a copy when no new item matches. On the GitHub release the redacted archive takes the place
   of the one before it: the old archive is replaced, not kept beside the new one.

   `--db` takes the database of that release, so that each full hash in the list is checked against a
   sentence it holds: the index keeps 16 digits only, and a mistyped tail would pass there. The build checks the
   list too: a sentence whose hash starts as a removal's and ends otherwise stops it. A removal that matches no
   sentence of the release is reported and left out; a cumulative list holds such rows, and a typo in the first 16
   digits looks the same.
   With `--db` the packer starts only from the archive approved now, checks every removal of the manifest against
   the database, and prints a row for `redactions.tsv`: add it and commit it with the removal. It also reports each
   reference that still holds a removed sentence and stops: a quotation there goes into
   `private/dict-build/reference-fixes.tsv` for the next release; where it is the title of the work cited, run it
   again with `--titles-checked`. The check finds a sentence of four words or more, case and punctuation aside,
   also without an editor's label such as "[Schlagzeile:]" before it. It does not find the passage in translation,
   in another spelling or inside an encoded address: read the references of a takedown.

   ```sh
   /usr/bin/python3 -I dict-build/sources_release.py --redact dict-build/removed.tsv \
       --db DictKI/Resources/dict.sqlite \
       --from dict-build/out/dict-sources-2026-12-11.zip \
       --out dict-build/out/dict-sources-2026-12-11-redacted.zip
   ```

3. Have the release maintainer replace the database archive for each affected release on GitHub too, so that the
   sentence can no longer be downloaded there. Redacting the sources ZIP leaves its original database digest
   unchanged.
4. Ship an app update with the database of the new release and the file `dict-sources.sqlite` built from its
   archive. No other way leads there: once the removal is in `removed.tsv`, or the redaction in `redactions.tsv`,
   `sources_sidecar.py` builds no file for the old database and `scripts/check-app-resources.sh` lets no archive of
   the app through with it.

What a takedown does not reach: an app that is already installed. It keeps the sentence, in its database and on
its screens, until it updates to a version with the new release. The dictionary works offline and asks no server
what to show, so nothing can be taken out of an installed copy from outside.
