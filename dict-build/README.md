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
reference (`r`). The gloss (`g`) is the sense the example illustrates, in Wiktionary's words. Up to 120 characters it
is whole. A longer one ends before its first semicolon that leaves at least 40 characters, or else after the last
whole word that fits, and "…" follows: never inside a word (`sources_index.short_sense`). A label and its gloss are
joined with one colon, "As a copulative verb: to be", whatever mark ends the label (`joined_sense`). The reference is
never shortened. Where Wiktionary has no reference, the index keeps the end of the sentence, a piece of it exactly as
written (`end`): a bracket, the words after a quotation, a name after a dash, a place and year, or a Bible verse in a
reference line, as in "„…“ (Goethe)". A line that is a reference alone, its quotation lost by the extract ("1932, Anna
Beispiel, …, page 255"), is shown whole: it quotes nothing. Where the rule does not see such a line, a title in
quotation marks or a file number at its end, a person reads it and lists its SHA-256 in `reference-lines.tsv`. The
opening would cut the end off, and it often names the author or the work. `ej` marks an end that follows the opening
with nothing left out; it then holds only what the opening does not show, and the app's screen "Sources" shows the
sentence whole. Otherwise the screen shows the end of the example, never as a source: German capitalises every noun,
and "(Nürnberg)" reads like "(Goethe)". An end of more than ten words is kept only when it reads as a bibliographic
description. `sources_index.sentence_end` decides this.

A reference is Wiktionary's, cleaned by `sources_index.clean_reference`. Editors' prompts and the errors of templates
go. A search the editor ran goes, and an address keeps only what finds the page: the book and the page of a Google
Books link without the words searched for, no tracking parameter, no session (a forum's `sid`, `PHPSESSID`, a
`jsessionid` in the path). A reference that is then an access date alone counts as none, so that the end of the
sentence can show a credit. A template the extract could not fill leaves "Fehlender Parameter (Hilfe)" and what stood
beside the title: an author, a page, an access date. Such a piece is never shown (`is_damaged`): it reads as the whole
reference and is not. The whole one comes from another Wiktionary, from the recovered list or from the wikitext of the
page (below).

Two reviewed lists complete the references, kept in `private/dict-build/` because they name authors and journalists; a
build without them gives the references as Wiktionary has them. `recovered-references.tsv` gives a reference, by the
full SHA-256 of the sentence, where Wiktionary cites the same sentence in another place, or keeps the credit after the
second line of a quotation, in the extract's translation field; each row says where. `reference-fixes.tsv` corrects,
by the SHA-256 of the cleaned reference, a reference that quotes an article's opening lines or a full passage: the
prose goes, the author, title, publication, date and locators stay. After a headline, what a newspaper prints under it
goes when it is a sentence, a question or several sentences; a short subtitle without a verb stays, and so does a note
of the editor about the quotation. A title stays even when it is a sentence of the dictionary too, as in "Anna
Beispiel: Wir warten am Bahnhof. Roman.". The build stops on a row of either list that matches nothing.

The extract also loses references: one whose template it cannot expand, one that repeats an earlier reference by its
name, one written over several lines. The pages still have them. `wikitext_references.py` reads the pages-articles
dump of the German Wiktionary, finds the example lines of German sections whose sentence has no whole reference in the
extract, and writes each reference as the page shows it. It expands the page's own templates, read from the same dump
(`wikitext_templates.py`: MediaWiki's template language as far as these templates use it). So a field is shown when
the template shows it, under the name the template gives it, in its case: the first value of `Ref-*` chooses a part of
the work and is no title, `Literatur` shows its editor and translator, `Per-*` its issue and pages. After the text
come the addresses of its links, which a page shows only as links. A character reference counts with its semicolon
only, as in MediaWiki, so "&param=" of an address stays. A line with several references after the sentence gives all
of them. A quotation of several lines, verse or a dialogue, has its reference after its last line, and the extract
keeps the first line as the sentence: that line takes the reference of the lines that continue it, up to the next line
with the number of a sense. A line is a sentence of the extract when both have the same words; a sentence that differs
a little, as "H₂O" from "H2O", takes the line that is like it when no second line comes close.

Its list, `raw/dewiktionary-dump/references.tsv`, has the SHA-256 of the sentence as the extract gives it, the page
and the reference. The reference is `-` where the page cites a source that the reader does not write: a Lua module
or a template it does not know, or a template that the page itself shows with an error. It writes every source of a
line or none, since a part would read as the whole, and prints how many rows it left out and why. The list is a
release input like the dumps. The build takes a reference from it only where the extracts and the recovered list give
none, and only for a sentence of that very page, by the words the page writes: the same words on another page may be
another book's. The corrections apply to it as well. Every row, `-` too, says that Wiktionary gives the sentence a
source, so the sentence is a quotation for `ai/assemble.py` and `ai/quotation_review.py`. Take the dump of the month
of the extract and check its SHA-1 against the one published with it.

```sh
curl -fL -o dict-build/raw/dewiktionary-dump/dewiktionary-20261201-pages-articles.xml.bz2 \
    https://dumps.wikimedia.org/dewiktionary/20261201/dewiktionary-20261201-pages-articles.xml.bz2
/usr/bin/python3 -I dict-build/wikitext_references.py   # writes dict-build/raw/dewiktionary-dump/references.tsv
```

An expression of an entry whose translation comes from another entry of the same words links to that entry's
sources (`xp`: the expression and the entry's number), not to a Wiktionary page: the entry may come from the
English or the Russian Wiktionary.

`sources_index.read_chunk` reads a chunk without the database, as a reader of the index does: UTF-8 JSON of version
1, each entry in the chunk its number gives. The packer and `sources_sidecar.py` check every chunk with it. A
published release is in `releases.tsv` with the SHA-256 of its database and of the manifest of its sources index, and
its archive is attached to the release `dictionary-<release>` on GitHub. A redaction approved after a check against
the database is in `redactions.tsv`, in order. The manifest approved now is the latest redaction, or else the one
published. The app carries the index as a file built from the published archive (below). Its gate,
`scripts/check-app-resources.sh`, lets an archive of the app through only with the database and the manifest
`releases.tsv` names, the archive attached to the release, and no redaction after it.

The models' translations of quotations stay out of this repository, in `private/dict-build/ai/*-quotes.tsv`, for
examples, prepositions and cases, and expressions alike. `ai/assemble.py` sends a row there when Wiktionary gives
the sentence a reference or marks it as a quotation, in an extract or in the list read from the wikitext, when
`sources_index.names_a_source` sees a credit, a Bible reference or the mark of an excerpt, or when `quotations.tsv`
calls it a quotation. That list holds the full SHA-256 of each public row a person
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
archive, or a sentence of `removed.tsv` that the database still holds. A redaction changes the index and not the
database, so a removal reaches the app as a new release.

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

Before an archive of the app, `scripts/check-app-resources.sh` requires the registers and the lists of the
quotation policy (`quotations.tsv`, `not-examples.tsv`) to be as committed, the app's database to be of the newest
release in `releases.tsv`, and the archive and the zip of the database to be attached
to that release. Then it builds the file again from that archive and compares the SHA-256 of the whole file with the
one in the app's resources: the file that ships is the one this script builds, byte for byte.
`dicteval --check-sources` then reads it as the app does, and `quotation_policy.py` must pass: without that command
nothing ships. What was checked goes into a receipt, a new folder of the caller's. The project archives only with
that folder (`DICTKI_RESOURCES_RECEIPT`) and holds `DictKI/Resources` to it before it copies anything. The file is
not committed. Without it, or with one of another dictionary, the app shows no "Sources".

### Moving the app to another release

The app carries one release, the newest row of `releases.tsv`. A release is built into its own folder,
`dict-build/out/<release>/` (the top of this file). From there to the app, in this order:

```zsh
R=2026-12-27                      # the release, as meta.release and releases.tsv name it
OUT=dict-build/out
RES=DictKI/Resources
```

1. Commit and push every list the release was built with: its row in `releases.tsv`, and `redactions.tsv`,
   `removed.tsv`, `quotations.tsv` and `not-examples.tsv`. The gate takes them as the repository has them, all of them.
2. Put the database into the app and the archive where the checks look for it, then build the app's file of sources.
   The first line stops a database of another release:

   ```zsh
   [[ "$(sqlite3 -readonly "$OUT/$R/dict.sqlite" "SELECT value FROM meta WHERE key = 'release'")" == "$R" ]] &&
     cp "$OUT/$R/dict.sqlite" "$RES/dict.sqlite" &&
     cp "$OUT/$R/dict-sources-$R.zip" "$OUT/dict-sources-$R.zip" &&
     /usr/bin/python3 -I dict-build/sources_sidecar.py --from "$OUT/dict-sources-$R.zip" \
         --db "$RES/dict.sqlite" --out "$RES/dict-sources.sqlite" &&
     /usr/bin/python3 -I dict-build/sources_sidecar.py --check "$RES/dict-sources.sqlite" --db "$RES/dict.sqlite"
   ```

   A build for one's own phone needs no more than this.
3. Publish the release `dictionary-<release>` with both files. The database is zipped once, and that very zip is
   kept as `dict.sqlite-<release>.zip`: it answers for the published file from then on, and a zip made again has
   other bytes. `gh` names an asset after its file, so the upload goes from a copy called `dict.sqlite.zip`, in a
   folder of this run alone:

   ```zsh
   (
     set -euo pipefail
     D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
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
   the database, and prints a row for `redactions.tsv`: add it and commit it with the removal.

   It also reports each reference that still holds a removed sentence and stops. The check finds a sentence of four
   words or more, case and punctuation aside, also without an editor's label such as "[Schlagzeile:]" before it. It
   does not find the passage in translation, in another spelling or inside an encoded address: read the references
   of a takedown. A correction in `private/dict-build/reference-fixes.tsv` changes the next release, not an archive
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
