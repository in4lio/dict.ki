# Building the dictionary and sources index

Run these commands from the repository root with the local dumps under `dict-build/raw/`.
A development build uses the available sources and writes an empty `release`: it belongs to no release, the app shows no Sources link for it, and the packer and the App Store archive refuse it.

```sh
/usr/bin/python3 -I dict-build/build_dict.py
/usr/bin/python3 -I dict-build/build_dict.py --check
/usr/bin/python3 -I dict-build/build_dict.py --check-sources
```

For a release, choose a calendar date, with an optional positive number for another build that day.
The build requires all four inputs, all three apply steps and a successful comparison of the index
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

Each sentence in the index keeps its first six words, the Wiktionary pages it came from, its gloss and
Wiktionary's reference (`r`). Where Wiktionary has no reference, the index keeps the end of the sentence, a piece
of it exactly as written (`end`): a bracket, the words after a quotation, a name after a dash, a place and year, or
a Bible verse in a reference line, as in "„…“ (Goethe)". The opening would cut it off, and it often names the
author or the work. `ej` marks an end that follows the opening with nothing left out; it then holds only what the
opening does not show, and the page shows the sentence whole. Otherwise the page shows the end of the example,
never as a source: German capitalises every noun, and "(Nürnberg)" reads like "(Goethe)". An end of more than ten
words is kept only when it reads as a bibliographic description. `sources_index.sentence_end` decides this.

`sources_index.read_chunk` is what the page needs of a chunk, without the database; the deploy and the smoke test
of the website check every chunk they see with it. A published release is in `releases.tsv` with the SHA-256 of
its database and of the manifest of its sources index. The deploy and the smoke test require that manifest, or a
redaction of it, and the App Store archive requires both.

The models' translations of quotations stay out of this repository, in `private/dict-build/ai/*-quotes.tsv`.
`ai/assemble.py` sends a row there when Wiktionary marks the sentence as a quotation, when
`sources_index.names_a_source` sees a credit, a Bible reference or the mark of an excerpt, or when
`quotations.tsv` calls it a quotation. That list holds the full SHA-256 of each public row a person has read, the
verdict (`quotation` or `ordinary`) and a note. Before a release, list the rows nobody has decided yet that show a
sign of a citation, read each, and add it to the list:

```sh
/usr/bin/python3 -I dict-build/ai/quotation_review.py
```

It marks a citation's words, an end as above, a quotation mark never closed, a sentence that the German Wiktionary
continues on a second line (Wiktextract keeps only the first) and a sentence inside a longer credited quotation.

## Takedown

1. Add a row to `dict-build/removed.tsv` with the full SHA-256 of the exact German database text
   encoded as UTF-8, the date (`YYYY-MM-DD`) and a short reason, separated by tabs. Keep sentence
   text out of this public file. Build a new release without the sentence.
2. For every affected published release, start from its **latest** sources ZIP and publish the
   redacted copy under the same release name. The tool matches the 16 hex digits in each item's
   `h`, preserves positions and previous removals, and records the full matched hashes in the manifest.
   It refuses to write a copy when no new item matches. The deploy to the website takes the redacted archive with
   the archive it replaces, checks that the server holds the latter, redoes the redaction from it and requires the
   result to match the new archive byte for byte.

   `--db` takes the database of that release, so that each full hash in the list is checked against a
   sentence it holds: the index keeps 16 digits only, and a mistyped tail would pass there. The deploy redoes the
   redaction without the database, so it relies on that check. The build checks the list too: a sentence whose
   hash starts as a removal's and ends otherwise stops it. A removal that matches no sentence of the release is
   reported and left out; a cumulative list holds such rows, and a typo in the first 16 digits looks the same.

   ```sh
   /usr/bin/python3 -I dict-build/sources_release.py --redact dict-build/removed.tsv \
       --db DictKI/Resources/dict.sqlite \
       --from dict-build/out/dict-sources-2026-12-11.zip \
       --out dict-build/out/dict-sources-2026-12-11-redacted.zip
   ```

3. Have the release maintainer replace the database archive for each affected release on GitHub too.
   Redacting the sources ZIP leaves its original database digest unchanged. Ship an app update with
   the new database. An installed app keeps the sentence until it updates.
