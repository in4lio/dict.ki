#!/usr/bin/env python3
"""Whether a database may ship: every quotation it shows has a credit or a recorded decision, nothing that was taken
down is in it in any form, no sentence of the built-in sets is a quotation of the dictionary, and all of this was
accepted for exactly this database and these lists.

    /usr/bin/python3 -I dict-build/quotation_policy.py --db DictKI/Resources/dict.sqlite --sets DictKI/Resources

The exit status is 0 only when all of this holds:

  1. Every example, preposition example and expression that may be a quotation is accounted for.
     An example or a preposition example with a reference in the sources index of the release is a credited
     quotation: that is its account. Without a reference, a text is a quotation when quotations.tsv says so, when
     the classifier keeps its translation private (private/dict-build/ai/*-quotes.tsv, written by ai/assemble.py),
     when it carries a credit or an omission mark itself (sources_index.names_a_source), when the index found an
     ending in it that may be a credit, or when it says only where an editor found it ("Internetbeleg"). Such a
     text needs a decision that it stays, in the rulings of the release, for this text in this entry and this
     section: `kept`, `credited` or `false-match`. An ending alone accounts for nothing. An expression has no
     reference in the index, so it always needs the decision.
     A text that opens with a quotation mark and has no reference needs a verdict in quotations.tsv, or the same
     decision: `ordinary` for invented dialogue, `quotation` for words that are someone's.
     A text that the rulings take down and that is still shown fails, and so does a text with two decisions that
     contradict each other. A record that a sentence entered (`entered`) is no decision to keep a quotation. A
     row whose ruling is `open` says that the decision is still to come and decides nothing, and so does a
     decision whose reason says so in words (NOT DECIDED, UNDECIDED, TO BE DECIDED, PENDING, TBD, however cased
     and spaced): it keeps nothing.
     A decision on a preposition example names the sentence, the entry and the section, and holds for every
     government row of the entry that shows the sentence, under whatever pattern: whether the words may be shown
     is one question for all of them. Whether a sentence shows a pattern is decided for that pattern alone, in
     not-government.tsv (point 2).
     These are signs, not a recognition of every quotation: a sentence that is someone's and carries none of them
     is not found here. A person finds it, and removed.tsv takes it down.
  2. No sentence of removed.tsv is in the database: not as an example, an expression or a headword, and no other
     form of it either (the same words in another spelling, a text that holds it or is a part of it, a close
     one), unless a ruling `representation` says of that place that it stays. The texts are read from the
     rulings, so every hash of removed.tsv needs its `removed` row there. No line of not-examples.tsv is an example
     of its entry, no pattern of not-government.tsv a government row of its entry and no sentence of that list the
     example of its pattern, no entry of suppressed-entries.tsv an entry of the database, and the numbers that no
     entry has are the ones that meta.counts.entry_ids_free names, one for each row of that list.
  3. No text of a built-in set (--sets: the folder with demo.*.wortschatz) is a quotation of the dictionary or a
     sentence that was taken down: by its SHA-256, and, for a text of three words or more, by its words (case,
     accents and punctuation aside) against every credited sentence, every other quotation the database shows,
     every private translation and every text that removed.tsv takes down. A shorter text is held by its SHA-256
     alone: two words are a phrase of the language.
  4. The acceptance of the release, private/dict-build/acceptance-<release>.json, names this database, the sources
     archive, the rulings, the private lists of quotations, the public lists and the built-in sets by their
     SHA-256, and the content of the build by one more. A list that changed after the acceptance, another database,
     other content or other sets fail, and so does an acceptance that lacks one of its fields.

The sources index is the archive of the release, dict-sources-<release>.zip in dict-build/out/ or in a folder
under it: the one whose manifest releases.tsv and redactions.tsv approve, whose members are the ones its manifest
names, whose README names the database once in its field, and that names this database, which releases.tsv names
too. The database and the index must answer each other one for one (sources_index.index_population): the same
entries, rows numbered without a gap or a repeat, one record for each example and each government row in their
order, each record of the sentence and the pattern of its row. The
rulings are private/dict-build/rulings-<release>.tsv, keyed by the full SHA-256 of the German text
(release_ledger.py reads the same file). `--sources` and `--rulings` name other files; they are held to the same
SHA-256.

`--accept` writes the acceptance after the same checks and one more, which needs the three extracts under
dict-build/raw/ and the list of the references read from the wikitext (raw/dewiktionary-dump/references.tsv; without
it nothing is accepted): every example and every preposition example that an extract gives with a source (a
reference, the mark of a quotation, a reference in the wikitext of the German page) has a reference in the index or
the decision of point 1. Expressions are not part of this comparison: the extracts give them no source, and point 1
holds them by their signs. It refuses to replace an acceptance of other content or other lists unless `--replace`
says that a new review stands behind it. The content is the schema and every table of the database (of `meta`
everything but built_at), the parts of the index, the manifest of the archive and its README, in both the SHA-256 of
the database aside. The acceptance of a database built again from the same inputs, equal in everything but the time
of its build, is written without `--replace`:

    /usr/bin/python3 -I dict-build/quotation_policy.py --db BUILD/dict.sqlite --sets DictKI/Resources \\
        --sources BUILD/dict-sources-RELEASE.zip --accept

Whatever is missing or cannot be read is a failure, never a pass. Each failure is one line with the entry, the
section (x an example, gv a preposition example, xp an expression), the ordinal and the first 16 digits of the
SHA-256 of the text. Of one kind the first fifty are printed and all are counted; `--all` prints every one. No text
is printed, and no value that a list, a database or an archive supplies: an error names the file, the line where
one is known, and the kind of the error. The numbers of a line are whole numbers of the database: a database whose
rows name an entry or a place with anything else, or an entry with a part of speech the builder does not write, is
refused before a line is printed.
"""
import argparse
import collections
import csv
import datetime
import hashlib
import json
import re
import sqlite3
import sys
import zipfile
from contextlib import closing
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))  # trusted sibling modules under python -I
from build_dict import POS_ORDER   # noqa: E402
from release_ledger import UNDECIDED, WAITS, content_digest, fold, government_records, other_forms   # noqa: E402
from sources_index import (CHUNKS, OPENING_MARKS, WIKITEXT_REFERENCES, _NAMES_NOTHING,   # noqa: E402
                           check_removal_tails, file_sha256, index_population, names_a_source, private_list,
                           published, quote_path, read_not_examples, read_not_government, read_removed,
                           read_suppressed, read_verdicts, read_wikitext_citations, readme_without_database,
                           readonly, registered, release_name, sentence_hash)
from sources_release import read_manifest   # noqa: E402

csv.field_size_limit(10 ** 7)
ROWS = (('x', 'example', 'de'), ('gv', 'government', 'example_de'), ('xp', 'expression', 'de'))
# The private lists of the classifier, the column of the German text and the header; the last may be absent.
QUOTES = (('examples-quotes.tsv', 'de', ['de', 'ru', 'en'], True),
          ('expressions-quotes.tsv', 'de', ['de', 'ru', 'en'], True),
          ('government-quotes.tsv', 'example_de', None, False))
PUBLIC = ('quotations.tsv', 'removed.tsv', 'not-examples.tsv', 'not-government.tsv', 'suppressed-entries.tsv')
KEEPS = {'kept', 'credited', 'false-match'}                           # a decision that a quotation stays
TAKES_DOWN = {'removed', 'not-example', 'restored', 'left-out', 'repaired'}   # a decision that it is not shown
NOTES = {'entered', 'changed', 'reference', 'representation', 'merged', 'displaced'}   # records, no decision here
NOTES |= {WAITS}                 # `open`: the decision is still to come
SECTIONS = ('x', 'gv', 'xp')
FIRST_RELEASE = '2026-12-11'     # the only release whose database has no meta.release
OPENING = OPENING_MARKS          # a text that opens with one of these is in quotation marks
FORMAT = 2                       # of an acceptance: 2 binds the manifest and the README of the archive too
HEX64 = re.compile('[0-9a-f]{64}')
DAY = re.compile(r'\d{4}-\d{2}-\d{2}')
LINE = re.compile(r'\bline (\d+)\b|\.tsv:(\d+)')


def kind(error):
    """The kind of an error and the line it names, and nothing of its message: a message can repeat what a file
    holds, and a file can hold a sentence."""
    found = LINE.search(str(error))
    line = next((g for g in found.groups() if g), None) if found else None
    return '%s%s' % (type(error).__name__, ', line %s' % line if line else '')


SHOWN = 50      # the failures of one kind that are printed; every one is counted


class Policy:
    def __init__(self, every=False):
        self.failures = collections.Counter()
        self.every = every

    def fail(self, kind_, what):
        # A database without its index, or one of another release, fails in every example: the first rows of a kind
        # say what is wrong, the count at the end has them all, and --all prints them all.
        self.failures[kind_] += 1
        if self.every or self.failures[kind_] <= SHOWN:
            print('FAIL  %s: %s' % (kind_, what))
        elif self.failures[kind_] == SHOWN + 1:
            print('FAIL  %s: more of this kind are counted and not printed (--all prints every one)' % kind_)

    def row(self, kind_, entry, section, ordinal, text, what):
        self.fail(kind_, 'entry %s %s #%s %s: %s' % (entry, section, ordinal, sentence_hash(text)[:16], what))


class Rulings:
    """The rulings of a release: {full SHA-256: [(entry or '-', section or '-', ruling, undecided)]}, and the texts
    that the rows `removed` take down. A row that cannot be a ruling stops the reading: `problem` says where."""

    def __init__(self, path):
        self.rows = collections.defaultdict(list)
        self.removed = {}       # full SHA-256 -> the text, of the rows `removed`
        seen = {}
        with open(path, encoding='utf-8', newline='') as f:
            reader = csv.DictReader(f, delimiter='\t', quoting=csv.QUOTE_NONE)
            if not {'sha256', 'entry_id', 'section', 'ruling', 'reason', 'de'} <= set(reader.fieldnames or ()):
                raise ValueError('header: expected sha256, entry_id, section, ruling, reason and de')
            for n, r in enumerate(reader, 2):
                h, ruling = r['sha256'] or '', r['ruling'] or ''
                entry, section = r['entry_id'] or '-', r['section'] or '-'
                if not HEX64.fullmatch(h) or sentence_hash(r['de'] or '') != h:
                    raise ValueError('line %d: the first column is not the SHA-256 of the text of the row' % n)
                if ruling not in KEEPS | TAKES_DOWN | NOTES:
                    raise ValueError('line %d: not a ruling this check knows' % n)
                if not (entry == '-' or entry.isdigit()) or section not in ('-',) + SECTIONS:
                    raise ValueError('line %d: not an entry and a section' % n)
                if not (r['reason'] or '').strip():
                    raise ValueError('line %d: a ruling takes a reason' % n)
                if ruling in KEEPS and (entry == '-' or section == '-'):
                    raise ValueError('line %d: a decision to keep a text names its entry and its section' % n)
                side = 'keep' if ruling in KEEPS else 'down' if ruling in TAKES_DOWN else None
                if side and seen.setdefault((h, entry, section), side) != side:
                    raise ValueError('line %d: the text is kept and taken down in the same place' % n)
                self.rows[h].append((entry, section, ruling,
                                     ruling == WAITS or bool(UNDECIDED.search(r['reason']))))
                if ruling == 'removed':
                    self.removed[h] = r['de']

    def decision(self, text, entry, section):
        """'keep', 'down', 'both' or None for a text of an entry: what the rulings say of it there. To keep, a row
        names this entry and this section and has decided it; to take down, a row may speak for every entry, and it
        takes down also where its reason says that the decision is still to come. A row names no pattern: for
        the section gv it speaks of every government row of the entry that shows the text. That is meant: these
        decisions are about the words. Whether a sentence shows a pattern is decided in not-government.tsv, and
        a reading of a card (`entered`, `changed`, `reference`) is bound to its pattern and its place by the
        digest of the card, which the ledger holds."""
        said = set()
        for e, s, ruling, undecided in self.rows.get(sentence_hash(text), ()):
            if ruling in KEEPS and e == str(entry) and s == section:
                if not undecided:       # "kept: NOT DECIDED" is a note that somebody has to decide, no decision
                    said.add('keep')
            elif ruling in TAKES_DOWN and e in ('-', str(entry)) and s in ('-', section):
                said.add('down')
        return 'both' if len(said) == 2 else said.pop() if said else None

    def represents(self, text, entry, section):
        """Whether a ruling says of a form of a text taken down that it stays in this place, and has decided it."""
        return any(ruling == 'representation' and not undecided and e in ('-', str(entry)) and s in ('-', section)
                   for e, s, ruling, undecided in self.rows.get(sentence_hash(text), ()))


def archive_parts(manifest, readme):
    """{name: SHA-256} of what an archive holds beside the database it names: the parts of the index, the manifest
    without the SHA-256 of the database and of the README, and the README without the SHA-256 of the database that
    the manifest names. Two builds of the same inputs differ in the moment of the build, so in the SHA-256 of the
    database, and in nothing else here: counts, the format, redactions and the words of the README are content.
    A README that does not name that database once, in its field, has no part here (None): it is equal to none
    that the packer wrote, with the field emptied or without it."""
    parts = {name: manifest['files'][name] for name in CHUNKS}
    rest = {key: value for key, value in manifest.items() if key != 'db_sha256'}
    rest['files'] = {name: digest for name, digest in manifest['files'].items() if name != 'README.txt'}
    parts['manifest.json'] = hashlib.sha256(json.dumps(rest, sort_keys=True).encode('utf-8')).hexdigest()
    readme = readme_without_database(readme, manifest.get('db_sha256'))
    parts['README.txt'] = None if readme is None else hashlib.sha256(readme.encode('utf-8')).hexdigest()
    return parts


def read_index(policy, archive, release, db_path):
    """({entry id: its record}, SHA-256 of the manifest, {part: its SHA-256}) of the sources archive of the release;
    (None, None, None) when there is none that can be trusted. The parts are those of archive_parts."""
    approved = None
    try:
        approved = published(release) if release else None
    except (OSError, ValueError) as error:
        policy.fail('sources', 'dict-build/releases.tsv or redactions.tsv cannot be read (%s)' % kind(error))
    name = 'dict-sources-%s.zip' % release
    places = [archive] if archive else [] if not release else [HERE / 'out' / name] + sorted(
        (HERE / 'out').glob('*/' + name))
    if not approved:
        policy.fail('sources', 'the release of the database is not in dict-build/releases.tsv: nothing says which '
                    'index is its own')
        return None, None, None
    actual = file_sha256(db_path)
    if approved['db'] != actual:
        policy.fail('sources', 'releases.tsv names another database for this release than the one that is read')
    for place in places:
        if Path(place).is_dir():    # the folder of a build that is not packed: no manifest, never a pass
            policy.fail('sources', 'the sources are a folder, not a packed archive: no manifest says which database '
                        'they are of')
            return None, None, None
        if not Path(place).is_file():
            continue
        try:
            with zipfile.ZipFile(place) as z:
                manifest = read_manifest(z)             # the members, the release, the parts, the redactions
                folder = manifest['release']
                raw = z.read(folder + '/manifest.json')
                digest = hashlib.sha256(raw).hexdigest()
                if digest != approved['now'] and not archive:
                    continue        # an archive of the release, and not the one approved now: look on
                index = {}
                for name, wanted in sorted(manifest['files'].items()):
                    part = z.read(folder + '/' + name)
                    if hashlib.sha256(part).hexdigest() != wanted:
                        raise ValueError('a member is not the one its manifest names')
                    if name in CHUNKS:
                        for i, record in json.loads(part)['e'].items():
                            index[int(i)] = record
                parts = archive_parts(manifest, z.read(folder + '/README.txt').decode('utf-8'))
        except (OSError, KeyError, TypeError, ValueError, zipfile.BadZipFile) as error:
            policy.fail('sources', 'the sources archive cannot be read as one (%s)' % kind(error))
            return None, None, None
        ok = True
        if parts['README.txt'] is None:
            policy.fail('sources', 'the README of the sources archive does not name the database of its manifest '
                        'once, in its field')
            return None, None, None
        if manifest['release'] != release:
            ok = False
            policy.fail('sources', 'the sources archive is of another release than the database')
        if digest != approved['now']:
            ok = False
            policy.fail('sources', 'the sources archive is not the one approved for the release of the database')
        if manifest.get('db_sha256') != actual:
            ok = False
            policy.fail('sources', 'the sources archive was checked against another database than the one that is '
                        'read')
        return index, digest if ok else None, parts
    policy.fail('sources', 'no approved sources archive of the release of the database%s' % (
        '' if archive else ': looked in dict-build/out/ and in the folders under it'))
    return None, None, None


def strings(value):
    """Every text of a built-in set, whatever its field."""
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for v in value.values():
            yield from strings(v)
    elif isinstance(value, list):
        for v in value:
            yield from strings(v)


def extract_quotations():
    """The German texts that an extract gives with a source, as build_dict.norm_de writes them: a reference, the
    English Wiktionary's mark of a quotation, a reference in the wikitext of the German page. The same test as
    ai/assemble.py makes for the translations it keeps private. Reads the three extracts: a minute."""
    import build_dict as build
    cited, keys = read_wikitext_citations(), set()
    for source in build.SOURCES:
        if not source['key'].endswith('wikt'):
            continue
        for page in build.read_jsonl_gz(str(HERE / source['path'])):
            for sense in page.get('senses') or ():
                for ex in sense.get('examples') or ():
                    given = build.clean(ex.get('text'))
                    if not given or not (build.clean(ex.get('ref')) or ex.get('type') == 'quotation'
                                         or sentence_hash(given) in cited):
                        continue
                    keys.add(build.norm_de(given))
                    parts = build.english_example(ex) if source['key'] == 'enwikt' else None
                    if parts and parts[0] != given:
                        keys.add(build.norm_de(parts[0]))
    return keys, build.norm_de


def acceptance(release, db_path, manifest_digest, rulings_path, sets):
    """What an acceptance binds, read from the files as they are now. A file that is missing is None."""
    def digest(path):
        return file_sha256(path) if path and Path(path).is_file() else None

    return {
        'format': FORMAT,
        'release': release,
        'db_sha256': file_sha256(db_path),
        'sources_manifest_sha256': manifest_digest,
        'rulings_sha256': digest(rulings_path),
        'private': {'ai/' + name: digest(quote_path(name)) for name, _, _, required in QUOTES
                    if required or quote_path(name).is_file()},
        'public': {name: digest(HERE / name) for name in PUBLIC},
        'sets': {path.name: file_sha256(path) for path in sets},
    }


def check(args):
    policy = Policy(args.all)
    # ---- the lists
    lists = {}
    for name, read in (('quotations.tsv', read_verdicts), ('removed.tsv', read_removed),
                       ('not-examples.tsv', read_not_examples), ('not-government.tsv', read_not_government),
                       ('suppressed-entries.tsv', read_suppressed)):
        try:
            lists[name] = read()
        except (OSError, ValueError) as error:
            policy.fail('lists', 'dict-build/%s cannot be read (%s)' % (name, kind(error)))
    verdicts = lists.get('quotations.tsv', {})
    quotations = {h for h, (verdict, _) in verdicts.items() if verdict == 'quotation'}
    removed = lists.get('removed.tsv', set())
    not_examples = lists.get('not-examples.tsv', {})
    private = {}      # text -> the list that holds it
    if not private_list('').is_dir():
        policy.fail('lists', 'the private repository is not mounted at private/: the translations of quotations '
                    '(private/dict-build/ai/*-quotes.tsv), the rulings and the acceptance of the release are read '
                    'from it')
    else:
        for name, column, header, required in QUOTES:
            path = quote_path(name)
            if not required and not path.is_file():
                continue
            try:
                with open(path, encoding='utf-8', newline='') as f:
                    reader = csv.DictReader(f, delimiter='\t', quoting=csv.QUOTE_NONE)
                    if column not in (reader.fieldnames or ()) or (header and reader.fieldnames != header):
                        raise ValueError('header')
                    for r in reader:
                        private.setdefault(r[column], name)
            except (OSError, KeyError, TypeError, ValueError) as error:
                policy.fail('lists', 'private/dict-build/ai/%s cannot be read (%s)' % (name, kind(error)))

    # ---- the database and its release
    try:
        with closing(readonly(args.db)) as db:
            meta = dict(db.execute('SELECT key, value FROM meta'))
            entries = {i: (lemma, pos) for i, lemma, pos in db.execute('SELECT id, lemma, pos FROM entry')}
            rows = {section: db.execute('SELECT entry_id, ord, %s FROM %s WHERE %s IS NOT NULL ORDER BY entry_id, ord'
                                        % (column, table, column)).fetchall() for section, table, column in ROWS}
            government = db.execute('SELECT entry_id, ord, pattern, example_de FROM government '
                                    'ORDER BY entry_id, ord').fetchall()
    except (OSError, sqlite3.Error) as error:
        policy.fail('database', 'the database cannot be read (%s)' % kind(error))
        return finish(policy)
    # What a line of this check prints of the database is the number of an entry and of a place. A column of SQLite
    # holds whatever was written into it, so the numbers are held to be numbers, and the parts of speech to be the
    # builder's, before anything is printed: a count says how many are not, and nothing of what they are.
    odd = sum(type(i) is not int or pos not in POS_ORDER for i, (_, pos) in entries.items()) \
        + sum(type(r[0]) is not int or type(r[1]) is not int for section in rows for r in rows[section]) \
        + sum(type(r[0]) is not int or type(r[1]) is not int for r in government)
    if odd:
        policy.fail('database', '%d rows name an entry or a place with something that is no whole number, or an '
                    'entry with a part of speech that the builder does not write: nothing more is read' % odd)
        return finish(policy)
    release = meta.get('release')
    if release:     # a development build has an empty one, the first release none
        try:
            release = release_name(release)     # before it is printed or used in a path
        except (TypeError, ValueError):
            policy.fail('database', 'meta.release is not the name of a release (YYYY-MM-DD or YYYY-MM-DD.N)')
            return finish(policy)
    else:
        first = registered(FIRST_RELEASE)
        known = first and first[0] == file_sha256(args.db)
        policy.fail('database', 'the database names no release (meta.release)%s' % (
            ': by its SHA-256 it is the database of %s, which is read on as such' % FIRST_RELEASE
            if known else ': a development build'))
        release = FIRST_RELEASE if known else None

    # ---- the index and the rulings of that release
    index, manifest_digest, parts = read_index(policy, args.sources, release, args.db)
    if index is not None:
        # The whole of the two first: an index that does not answer the database one for one says nothing reliable
        # of a row, and the lookups below would take a missing record for a sentence without a reference.
        with closing(readonly(args.db)) as db:
            for what in index_population(db, index):
                policy.fail('sources', 'the database and the index: %s' % what)
    rulings_path = args.rulings or (private_list('rulings-%s.tsv' % release) if release else None)
    rulings = None
    try:
        if not rulings_path:
            raise ValueError('no release names the list of the rulings')
        rulings = Rulings(rulings_path)
    except (OSError, ValueError) as error:
        policy.fail('rulings', 'the rulings of the release cannot be read (%s)' % kind(error))

    def decision(text, entry, section):
        return rulings.decision(text, entry, section) if rulings else None

    # ---- 1. quotations
    counted = collections.Counter()
    credited = set()    # the quotations the database shows, as words: with a reference, or kept by a decision
    undecided = []      # (section, entry, ordinal, text) with neither a reference nor a sign: for --accept
    # A preposition example is found in the index as release_ledger.government_records finds it: by its row, which
    # is a sentence under a pattern at a place, never by the sentence alone. An index that does not answer the rows
    # of an entry one for one says nothing of them.
    of_row = {}     # (entry, ordinal) -> the record of the index for that government row
    if index is not None:
        by_entry = collections.defaultdict(list)
        for entry, ordinal, pattern, text in government:
            by_entry[entry].append((ordinal, pattern, text))
        for entry in sorted(set(by_entry) | {i for i, record in index.items() if record.get('gv')}):
            own = by_entry.get(entry, [])
            try:
                records = government_records([(pattern, text) for _, pattern, text in own],
                                             index.get(entry, {}).get('gv'))
            except ValueError:
                policy.fail('sources', 'entry %d: the index does not answer its government rows one for one' % entry)
                continue
            of_row.update(((entry, ordinal), record) for (ordinal, _, _), record in zip(own, records))
    for section, _, _ in ROWS:
        items = {}
        for entry, ordinal, text in rows[section]:
            h = sentence_hash(text)
            said = decision(text, entry, section)
            if said == 'both':
                policy.row('rulings', entry, section, ordinal, text, 'one ruling keeps it and another takes it down')
            elif said == 'down':
                policy.row('taken down', entry, section, ordinal, text, 'the rulings take it down, and it is shown')
            item = {}
            if section == 'gv':
                item = of_row.get((entry, ordinal), {})
            elif section == 'x' and index is not None:
                if entry not in items:
                    items[entry] = {x.get('h'): x for x in index.get(entry, {}).get(section, ())}
                item = items[entry].get(h[:16], {})
            if item.get('r'):
                counted[section, 'quotations'] += 1
                counted[section, 'with a reference'] += 1
                credited.add(' '.join(fold(text)))
                continue
            why = 'quotations.tsv' if h in quotations else 'a private translation' if text in private else \
                'a credit or an omission mark in the text' if names_a_source(text) else \
                'a label in the text' if _NAMES_NOTHING.search(text) else \
                'an ending that may be a credit' if item.get('end') else None
            if not why:
                opens = text.lstrip()[:1]
                if opens and opens in OPENING and h not in verdicts and said != 'keep':
                    policy.row('no verdict', entry, section, ordinal, text, 'opens with a quotation mark and has no '
                               'reference, no verdict in quotations.tsv and no decision in the rulings')
                elif opens and opens in OPENING:
                    counted[section, 'in quotation marks, read as ordinary'] += 1
                undecided.append((section, entry, ordinal, text, said))
                continue
            counted[section, 'quotations'] += 1
            credited.add(' '.join(fold(text)))
            if said == 'keep':
                counted[section, 'kept by a ruling'] += 1
            elif said is None and (section == 'xp' or index is not None):
                policy.row('no decision', entry, section, ordinal, text,
                           'a quotation (%s) with no %sdecision in the rulings that it stays here' % (
                               why, '' if section == 'xp' else 'reference and no '))
    if index is None:
        policy.fail('sources', 'the references of the examples were not checked: there is no index to read')

    # ---- 2. what was taken down
    shown = {sentence_hash(text) for section in rows for _, _, text in rows[section]}
    try:
        check_removal_tails((text for section in rows for _, _, text in rows[section]), removed - shown)
    except ValueError:
        policy.fail('removed', 'a hash of removed.tsv shares its first 16 digits with a sentence that is shown and '
                    'is not its SHA-256: a mistyped tail')
    for section, _, _ in ROWS:
        for entry, ordinal, text in rows[section]:
            h = sentence_hash(text)
            if h in removed:
                policy.row('removed', entry, section, ordinal, text, 'removed.tsv takes this text down')
            elif section != 'xp' and h in not_examples.get(entries.get(entry), ()):
                policy.row('removed', entry, section, ordinal, text, 'not-examples.tsv: no example of this entry')
    for entry, (lemma, _) in sorted(entries.items()):
        if sentence_hash(lemma) in removed:
            policy.fail('removed', 'entry %d: its headword is a text that removed.tsv takes down' % entry)
    # A pattern that is not the word's is no row of its entry; an entry that is left out is not in the database, its
    # number is free, and meta says so.
    not_government = lists.get('not-government.tsv', {})
    try:
        unfit = read_not_government(sentences=True) if 'not-government.tsv' in lists else {}
    except (OSError, ValueError):
        unfit = {}      # the list could not be read, and that has failed above
    for entry, ordinal, pattern, text in government:
        if pattern in not_government.get(entries.get(entry), ()):
            policy.fail('removed', 'entry %d gv #%d: not-government.tsv: no pattern of this entry' % (entry, ordinal))
        elif text and sentence_hash(text) in unfit.get(entries.get(entry), {}).get(pattern, ()):
            policy.fail('removed', 'entry %d gv #%d: not-government.tsv: no sentence of this pattern'
                        % (entry, ordinal))
    suppressed = lists.get('suppressed-entries.tsv', set())
    for entry, (lemma, pos) in sorted(entries.items()):
        if (sentence_hash(lemma), pos) in suppressed:
            policy.fail('suppressed', 'entry %d: suppressed-entries.tsv leaves this entry out, and it is in the '
                        'database' % entry)
    free = sorted(set(range(1, max(entries, default=0) + 1)) - set(entries))
    try:
        named = json.loads(meta.get('counts') or '{}').get('entry_ids_free', [])
    except (AttributeError, TypeError, ValueError):
        named = None
    if named != free:
        policy.fail('suppressed', 'meta.counts.entry_ids_free does not name the %d numbers that no entry has'
                    % len(free))
    if 'suppressed-entries.tsv' in lists and len(free) != len(suppressed):
        policy.fail('suppressed', '%d numbers have no entry, and suppressed-entries.tsv leaves out %d entries'
                    % (len(free), len(suppressed)))
    if rulings:
        unknown = sorted(removed - set(rulings.removed))
        if unknown:
            policy.fail('removed', '%d texts of removed.tsv have no row `removed` in the rulings, first %s: their '
                        'other forms cannot be looked for' % (len(unknown), unknown[0][:16]))
        taken = [text for h, text in sorted(rulings.removed.items()) if h in removed]
        for _, where, entry, section, text, how in other_forms(taken, args.db):
            if sentence_hash(text) in removed and section in SECTIONS + ('-',) and entry != '-':
                continue    # the text itself, shown: reported above
            if not rulings.represents(text, entry, section):
                # `where` names a table and numbers, or a public list and a line
                policy.fail('removed', '%s %s: %s a text that was taken down, and no ruling `representation` '
                            'has decided that it stays' % (where, sentence_hash(text)[:16], {
                                'the same words': 'has the same words as', 'holds it whole': 'holds',
                                'a part of it': 'is a part of'}.get(how, 'is close to')))

    # ---- 3. the built-in sets
    files = sorted(Path(args.sets).glob('demo.*.wortschatz')) if Path(args.sets).is_dir() else []
    if not files:
        policy.fail('sets', 'no built-in set in the folder of the sets (demo.*.wortschatz)')
    hashes = quotations | removed | {sentence_hash(text) for text in private}
    # By their words: the quotations that are shown, the private translations, and the texts that were taken down,
    # which the rulings hold (a text of removed.tsv without its row there has failed above).
    words = credited | {' '.join(fold(text)) for text in private}
    if rulings:
        words |= {' '.join(fold(text)) for h, text in rulings.removed.items() if h in removed}
    texts = 0
    for path in files:
        try:
            found = set(strings(json.loads(path.read_bytes())))
        except (OSError, ValueError) as error:
            policy.fail('sets', 'set %d of the folder cannot be read (%s)' % (files.index(path) + 1, kind(error)))
            continue
        texts += len(found)
        for text in sorted(found):
            h = sentence_hash(text)
            folded = fold(text)
            if h in hashes or sentence_hash(text.strip()) in hashes or (len(folded) >= 3 and ' '.join(folded) in words):
                policy.fail('sets', 'set %d of the folder holds a text that is a quotation of the dictionary or was '
                            'taken down: %s' % (files.index(path) + 1, h[:16]))

    for section, name in (('x', 'examples'), ('gv', 'preposition examples'), ('xp', 'expressions')):
        print('%-20s %6d quotations: %d with a reference, %d kept by a ruling; %d more in quotation marks, read as '
              'ordinary' % (name, counted[section, 'quotations'], counted[section, 'with a reference'],
                            counted[section, 'kept by a ruling'],
                            counted[section, 'in quotation marks, read as ordinary']))
    print('%-20s %6d texts of %d sets' % ('built-in sets', texts, len(files)))

    # ---- 4. the acceptance
    now = acceptance(release, args.db, manifest_digest, rulings_path, files) if release else None
    path = private_list('acceptance-%s.json' % release) if release else None
    old, unread = None, None    # the acceptance on file; why the file is none
    if path and path.is_file():
        try:
            old = json.loads(path.read_text(encoding='utf-8'))
            if not well_formed(old):
                old, unread = None, 'it lacks a field that an acceptance of format %d holds, or a field is of ' \
                    'another kind' % FORMAT
        except (OSError, ValueError) as error:
            old, unread = None, 'it cannot be read (%s)' % kind(error)
    if args.accept:
        return accept(policy, args, now, old, unread, path, parts, undecided)
    if not release:
        policy.fail('acceptance', 'no release, so no acceptance')
    elif unread:
        policy.fail('acceptance', 'the acceptance of release %s is none: %s' % (release, unread))
    elif old is None:
        policy.fail('acceptance', 'release %s has no acceptance (private/dict-build/acceptance-%s.json): '
                    'quotation_policy.py --accept writes it after the review' % (release, release))
    else:
        for part in differing(old, now):
            policy.fail('acceptance', '%s: not what was accepted for release %s' % (part, release))
        # The content is held too, not the SHA-256 of the database alone: an acceptance names what was read.
        if parts is not None and old['content_sha256'] != content_digest(args.db, parts):
            policy.fail('acceptance', 'the content of the database and its archive: not what was accepted for '
                        'release %s' % release)
    return finish(policy)


def well_formed(record):
    """Whether a record is an acceptance as this check writes one: every field it binds is there and of its kind.
    A record without one of them, or of an earlier format, binds less than a pass says. The format is a whole
    number (2, not 2.0), the day a day of the calendar, the count of the extract comparison a whole number from 0."""
    def digest(value):
        return isinstance(value, str) and bool(HEX64.fullmatch(value))

    def digests(value, names=None):
        return isinstance(value, dict) and bool(value) and all(isinstance(k, str) and digest(v)
                                                               for k, v in value.items()) \
            and (names is None or set(value) == set(names))

    def day(value):
        try:
            return isinstance(value, str) and bool(DAY.fullmatch(value)) and bool(datetime.date.fromisoformat(value))
        except ValueError:
            return False

    def count(value):
        return type(value) is int and value >= 0

    return isinstance(record, dict) and type(record.get('format')) is int and record['format'] == FORMAT \
        and isinstance(record.get('release'), str) \
        and all(digest(record.get(key)) for key in ('db_sha256', 'sources_manifest_sha256', 'rulings_sha256',
                                                    'content_sha256')) \
        and digests(record.get('private')) and digests(record.get('public'), PUBLIC) and digests(record.get('sets')) \
        and count(record.get('extract_quotations')) and day(record.get('accepted'))


PARTS = {'release': 'the release', 'db_sha256': 'the database', 'sources_manifest_sha256': 'the sources archive',
         'rulings_sha256': 'the list of the rulings', 'format': 'the format of the acceptance'}


def differing(old, now, build=True):
    """The parts of an acceptance that differ from the files as they are now, by their names. `build=False` leaves
    aside what follows the moment of a build: the database and the manifest of its archive."""
    parts = []
    for key in ('format', 'release', 'db_sha256', 'sources_manifest_sha256', 'rulings_sha256'):
        if old.get(key) != now.get(key) or now.get(key) is None:
            if build or key not in ('db_sha256', 'sources_manifest_sha256'):
                parts.append(PARTS[key])
    for group, name in (('private', 'private/dict-build/%s'), ('public', 'dict-build/%s')):
        a, b = old.get(group) or {}, now[group]
        for key in sorted(set(a) | set(b)):
            if a.get(key) != b.get(key) or b.get(key) is None:
                parts.append(name % key if key in b else 'a list that is gone')
    if (old.get('sets') or {}) != now['sets'] or not now['sets']:
        parts.append('the built-in sets')
    return parts


def accept(policy, args, now, old, unread, path, parts, undecided):
    """Write the acceptance of the release: after every check above, and after the examples and the preposition
    examples that the extracts give with a source are held against the index and the rulings. The list of the
    references read from the wikitext is one of the three signs of a source: without it the comparison would pass
    for every sentence that only the page cites, so without it nothing is accepted."""
    keys = None
    if not WIKITEXT_REFERENCES.is_file():
        policy.fail('extracts', 'dict-build/raw/dewiktionary-dump/references.tsv is missing: the sentences that only '
                    'the wikitext cites cannot be told (wikitext_references.py writes the list)')
    else:
        try:
            keys, norm = extract_quotations()
        except (OSError, ValueError, KeyError) as error:
            policy.fail('extracts', 'the extracts under dict-build/raw/ cannot be read (%s): the acceptance is not '
                        'written' % kind(error))
    found = 0
    if keys is not None:
        for section, entry, ordinal, text, said in undecided:
            if section != 'xp' and norm(text) in keys:
                found += 1
                if said != 'keep':
                    policy.row('no decision', entry, section, ordinal, text, 'an extract gives it with a source, the '
                               'index has no reference for it, and no decision in the rulings says that it stays here')
        print('%-20s %6d more examples that an extract gives with a source and the index without: each kept by a '
              'ruling' % ('extracts', found))
    if sum(policy.failures.values()) or now is None or parts is None:
        return finish(policy, 'the acceptance is not written')
    now['content_sha256'] = content_digest(args.db, parts)
    now['extract_quotations'] = found
    now['accepted'] = datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%d')
    if unread:      # a file that is no acceptance says nothing of what was accepted: only a new review replaces it
        if not args.replace:
            policy.fail('acceptance', 'the acceptance on file is none: %s' % unread)
            return finish(policy, 'the acceptance is not written: --replace says that a new review stands behind it')
        print('acceptance: replaced, after a new review: the acceptance on file was none')
    elif old is not None:
        parts = differing(old, now, build=False)
        if old.get('content_sha256') != now['content_sha256']:
            parts.insert(0, 'the content of the database and its archive')
        if old['extract_quotations'] != found:
            # The same content and the same lists give the same count: another one says that an extract, or the
            # list of the references read from the wikitext, is not the one of the acceptance on file.
            parts.append('the count of the quotations that only an extract gives with a source (%d accepted before, '
                         '%d now)' % (old['extract_quotations'], found))
        if parts and not args.replace:
            for part in parts:
                policy.fail('acceptance', '%s: not what was accepted for this release before' % part)
            return finish(policy, 'the acceptance is not written: --replace says that a new review stands behind it')
        print('acceptance: %s' % ('replaced, after a new review: %s' % ', '.join(parts) if parts else
                                  'the same content and the same lists as accepted before; it names this build now'))
    path.write_text(json.dumps(now, indent=1, sort_keys=True) + '\n', encoding='utf-8')
    print('acceptance: written to private/dict-build/%s' % path.name)
    return finish(policy)


def finish(policy, note=None):
    total = sum(policy.failures.values())
    if total:
        print('%d failures: %s' % (total, ', '.join('%s %d' % kv for kv in sorted(policy.failures.items()))))
    else:
        print('0 failures: the database may ship as far as its quotations go')
    if note:
        print(note)
    return 1 if total else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0], allow_abbrev=False)
    parser.add_argument('--db', required=True, type=Path)
    parser.add_argument('--sets', required=True, type=Path)
    parser.add_argument('--sources', type=Path, help='the sources archive, when it is not under dict-build/out/')
    parser.add_argument('--rulings', type=Path, help='the rulings, when not private/dict-build/rulings-RELEASE.tsv')
    parser.add_argument('--accept', action='store_true',
                        help='write the acceptance of the release for this database, when every check passes')
    parser.add_argument('--replace', action='store_true',
                        help='with --accept: replace an acceptance of other content or other lists')
    parser.add_argument('--all', action='store_true', help='print every failure, not the first %d of a kind' % SHOWN)
    args = parser.parse_args()
    if args.replace and not args.accept:
        parser.error('--replace goes with --accept')
    sys.exit(check(args))


if __name__ == '__main__':
    main()
