#!/usr/bin/env python3
"""What changed between two builds of the dictionary, row by row, and whether each change was decided.

    /usr/bin/python3 -I dict-build/release_ledger.py changes --old OLD.sqlite --old-sources OLD.zip \\
        --new NEW.sqlite --new-sources NEW.zip [--rulings FILE]... [--meta KEY]... [--out LEDGER.txt]
    /usr/bin/python3 -I dict-build/release_ledger.py same BUILD_A BUILD_B

`changes` reads two databases, their sources archives (or, of a build not yet packed, its sources folder), the
removal lists (removed.tsv, not-examples.tsv, not-government.tsv), the private lists of references and the rulings
of a reviewer. It lists

  1. every sentence that is gone, with the removal decided for it;
  2. every sentence that is new, with what the card shows of it and what the reviewer checked;
  3. every sentence that stayed and stands at another place, all its other fields being equal;
  4. every sentence that stayed and whose translation or flag changed;
  5. every government row that changed;
  6. every reference of the index that changed, with the correction decided for it;
  7. where a sentence taken down still stands in another form: in other spelling, inside a longer sentence, as an
     expression, a government example or a headword, or in the public lists of the model's translations;
  8. every other table: identical, or how many rows differ.

A change that no list and no ruling covers is marked OPEN, and the exit status is 1 while one is left. The ledger
quotes sentences and references: keep it with the private lists.

What it takes as decided, and no more:

  - An entry that is gone is decided by its row in suppressed-entries.tsv, and by nothing else; every other
    difference of the entries is open. Its rows in the other tables follow it.
  - A table that only one of the databases has is open. A value of `meta` that differs is open unless it follows
    the build by its nature (built_at, release, sources_url, counts) or `--meta KEY` names it: the ledger prints
    what was named.
  - A new sentence is decided by a ruling `entered` whose `card` is the SHA-256 of what the new database and its
    index show of it (card_digest: the German text, the translations, the flag, and of the index the Wiktionaries,
    the sense, the reference and the ending). A record of a reading that names another card, or none, decides
    nothing: what was read is not what is shown. A ruling `changed` or `reference` is bound to the new card in the
    same way, and it names its entry and its section.
  - A row whose ruling is `open` waits for its decision and decides nothing: that is the status for it. A ruling
    whose reason says so in words (NOT DECIDED, UNDECIDED, TO BE DECIDED, PENDING, TBD, however cased and spaced)
    decides nothing either, whatever its name: the words are a net under the status, and a reason that says it in
    other words is not caught.
  - A preposition example is a sentence under a pattern at its place among the rows that show the two: the index
    writes one record for each government row, in the order of the rows, and a record is found by that place
    (government_records). An index that does not answer the rows one for one is open.
  - Every sentence the new database shows has its record in the new index and every record its sentence, in every
    entry, whether the entry changed or not. And each build as a whole: its database and its index hold the same
    entries, the rows of an entry are numbered without a gap or a repeat, and an entry has one record for each
    example and each government row, in their order, of the sentence and the pattern of its row
    (sources_index.index_population). Whatever does not answer is open, in the old build as in the new.
  - A reference is compared for the sentence with the same full SHA-256 in both databases. A reference found by
    hand for this sentence explains a change of the reference and its ending, and so does a correction by hand of
    the very reference the old index shows (reference-fixes.tsv is keyed by the reference it replaces, wherever
    it stands or under this sentence alone); no other change of the record is explained so. Where two rows of an
    entry show one sentence under one pattern, each record is compared with the record of the same place among
    them, and a ruling is held against the card of that place.
  - A sense corrected by hand (sense-fixes.tsv: headword, part of speech, the sense as shown, its correction)
    explains exactly that change: of the table sense, a row of that entry whose sense was the one the list corrects
    and is its correction now, all else equal; of the index, the sense of a card that was the old one and is the
    corrected one now, as the index cuts a sense, with no other field changed. Any other change of a sense, of the
    table or of a card, is open.
  - Government rows are compared one by one: two rows with the same pattern and the same example are two rows. A
    row that is gone is decided by its row in not-government.tsv (the pattern, or this sentence under it), or as
    its sentence is. A new row that shows a pattern alone is explained by an example of that pattern that went,
    one row for one example; a row more than that is open.
  - Another form of a text that was taken down (point 7) is looked for among the texts that have all its words,
    or share a run of three words with it: the same words, a text that holds it or is a part of it, a close one
    by its letters, one that shares half of its runs of four words. A short text that differs in one word of
    three, or a text reworded throughout, is not found here: a person finds it.

A rulings file is a TSV whose columns include sha256, entry_id, section, ruling and reason. `sha256` is the full
SHA-256 of the German text the row is about, `entry_id` the entry or `-` for every entry, `section` one of x
(examples), xp (expressions), gv (government examples) or `-`. The rulings the ledger takes as a decision:

  gone        restored, left-out, removed, not-example, merged, displaced, repaired
  new         entered          (with the card)
  changed     changed          (with the card)
  reference   reference        (the sentence whose reference changed, with the card)
  other form  representation   (the text that was found, in the entry where it was found)

Rows with another ruling are a reviewer's notes and decide nothing here. The column `card` holds the SHA-256 of the
card a ruling `entered`, `changed` or `reference` was read on.

`same` compares two builds of the same sources, each a folder written by build_dict.py --release and packed by
sources_release.py. The schema and every table must be equal, `meta` in everything but built_at, inputs.json in
everything but the commit, and the 226 parts of the index byte for byte. The SHA-256 of the database changes with
built_at, so the README and the manifest of the archive may differ in that value and in nothing else; each README
names its database once, in its field, or it is equal to none.
"""
import argparse
import collections
import csv
import difflib
import hashlib
import json
import re
import sqlite3
import sys
import unicodedata
import zipfile
from contextlib import closing
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))  # trusted sibling modules under python -I
from build_dict import _REQUEST, _TRANSLATION_REQUEST, own_translation   # noqa: E402
from sources_index import (CHUNKS, clean_reference, file_sha256, index_population,   # noqa: E402
                           read_not_government, read_recovered_references, read_reference_fixes, read_sense_fixes,
                           read_suppressed, readme_without_database, readonly, reference_key, sentence_hash,
                           short_sense)

csv.field_size_limit(10 ** 7)
SECTIONS = {'x': ('example', 'de', ('en', 'ru', 'ai')),
            'xp': ('expression', 'de', ('en', 'ru', 'kind', 'ai'))}
GOVERNMENT = ('pattern', 'example_de', 'example_ru', 'example_en', 'ai')
DECIDES = {'gone': {'restored', 'left-out', 'removed', 'not-example', 'merged', 'displaced', 'repaired'},
           'new': {'entered'},
           'changed': {'changed'}, 'reference': {'reference'}, 'other': {'representation'}}
PUBLIC_LISTS = (('ai/examples.tsv', 'de'), ('ai/expressions.tsv', 'de'), ('ai/government.tsv', 'example_de'))
STATISTICS = 'sqlite_stat1'     # the planner's counts: they follow the rows
SEARCH = 'fuzzy'                # the index of misspelt words, and the tables SQLite keeps behind it (fuzzy_…)
META_FOLLOWS = ('built_at', 'release', 'sources_url', 'counts')    # values that follow the build by their nature
# A row of the rulings that decides nothing: its ruling is `open`, the status for it, or its reason says so in
# one of these words, however they are spaced or cased. The words are the net under the status, not the rule.
WAITS = 'open'
UNDECIDED = re.compile(r'\b(?:NOT\s+DECIDED|UNDECIDED|TO\s+BE\s+DECIDED|PENDING|TBD)\b', re.I)
OPEN = 'OPEN'


def columns(db, table):
    return [r[1] for r in db.execute('PRAGMA table_info(%s)' % table)]


def tables(db):
    return [name for (name,) in db.execute("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")]


def select(db, table, wanted):
    """The rows of a table with the wanted columns in order; NULL for a column this build does not have."""
    have = set(columns(db, table))
    return db.execute('SELECT %s FROM %s ORDER BY entry_id, ord' % (
        ', '.join(c if c in have else 'NULL' for c in wanted), table))


class Build:
    """The sentences of a database and the index of its sources archive."""

    def __init__(self, db_path, archive):
        self.path = Path(db_path)
        with closing(readonly(self.path)) as db:
            self.entries = {i: (lemma, pos) for i, lemma, pos in db.execute('SELECT id, lemma, pos FROM entry')}
            self.rows = {}
            for section, (table, key, fields) in SECTIONS.items():
                found = collections.defaultdict(dict)
                for row in select(db, table, ('entry_id', 'ord', key) + fields):
                    if row[2] in found[row[0]]:
                        raise ValueError('%s: entry %d has a %s twice: %s' % (db_path, row[0], table, row[2]))
                    found[row[0]][row[2]] = row[1:2] + row[3:]      # text -> (ord, the other fields)
                self.rows[section] = found
            self.government = collections.defaultdict(list)
            for row in select(db, 'government', ('entry_id', 'ord') + GOVERNMENT):
                self.government[row[0]].append(row[1:])
            self.meta = dict(db.execute('SELECT key, value FROM meta'))
        self.index = {}
        for raw in index_parts(archive):
            for i, record in json.loads(raw)['e'].items():
                self.index[int(i)] = record
        self.paired = {}        # entry -> the records of its government rows, or the error that there are none

    def population(self):
        """Where the database and the index of the build do not answer each other one for one: index_population."""
        with closing(readonly(self.path)) as db:
            return index_population(db, self.index)

    def government_records(self, entry):
        """The record of the index for each government row of the entry, in the order of the rows; ValueError when
        the index does not answer the rows one for one."""
        if entry not in self.paired:
            try:
                self.paired[entry] = government_records([(r[1], r[2]) for r in self.government.get(entry, ())],
                                                        self.index.get(entry, {}).get('gv'))
            except ValueError as error:
                self.paired[entry] = error
        if isinstance(self.paired[entry], ValueError):
            raise self.paired[entry]
        return self.paired[entry]

    def item(self, entry, section, text, pattern=None, nth=1):
        """What the index says of a sentence: its record among the entry's examples, or the record of the `nth`
        government row of the entry that shows the sentence under the pattern. An index that does not answer the
        government rows says nothing of them."""
        if section == 'xp':     # an expression has no record of its own: the index only links it to an entry
            return {}
        if section == 'gv':
            try:
                records = self.government_records(entry)
            except ValueError:
                return {}
            rows = self.government.get(entry, ())
            met = [record for row, record in zip(rows, records) if (row[1], row[2]) == (pattern, text)]
            return met[nth - 1] if 0 < nth <= len(met) else {}
        h = sentence_hash(text)[:16]
        return next((x for x in self.index.get(entry, {}).get(section, ()) if x.get('h') == h), {})


def government_records(rows, records):
    """The record of the index for each government row of an entry: `rows` are (pattern, example or None) in the
    order of the table, `records` the list the index holds for the entry. The index writes one record for each row,
    in that order, with the pattern and, where the row has an example, the first 16 digits of its SHA-256. So a
    preposition example has one identity everywhere: its sentence, its pattern and its place among the rows of the
    entry that show the two. A sentence may stand under two patterns, each with its own sense and source, and its
    record is never found by the sentence alone. ValueError when the index does not answer the rows one for one."""
    records = list(records or ())
    if len(records) != len(rows):
        raise ValueError('%d records of the index for %d government rows' % (len(records), len(rows)))
    for n, ((pattern, text), record) in enumerate(zip(rows, records), 1):
        if record.get('pt') != pattern or record.get('h') != (sentence_hash(text)[:16] if text else None):
            raise ValueError('record %d of the index is of another pattern or another sentence than row %d' % (n, n))
    return records


def card_digest(build, entry, section, text, fields, nth=1):
    """The SHA-256 of what a build shows of a sentence: its text, the other fields of its row (the translations, the
    flag; for a government example its pattern first) and what the index says of it. A record of a reading names it,
    so that the reading holds for this card and for no later one. `nth` tells two government rows of an entry that
    show the same sentence under the same pattern."""
    item = build.item(entry, section, text, fields[0] if section == 'gv' else None, nth) if text else {}
    shown = [section, text] + list(fields) + [item.get(k) for k in ('f', 'g', 'r', 'end')]
    return hashlib.sha256(json.dumps(shown, ensure_ascii=False).encode('utf-8')).hexdigest()


def index_parts(archive):
    """The parts of an index: of a packed archive, or of the folder build_dict.py writes (out/sources)."""
    if Path(archive).is_dir():
        for name in CHUNKS:
            yield (Path(archive) / name).read_bytes()
    else:
        with zipfile.ZipFile(archive) as z:
            folder = z.namelist()[0].split('/')[0]
            for name in CHUNKS:
                yield z.read(folder + '/' + name)


def archive_sha256(archive):
    return 'a folder, not packed' if Path(archive).is_dir() else file_sha256(archive)


def read_tsv(path):
    with open(path, encoding='utf-8', newline='') as f:
        return list(enumerate(csv.DictReader(f, delimiter='\t', quoting=csv.QUOTE_NONE), 2))


class Decisions:
    """The removal lists and the rulings: what was decided for a sentence of an entry."""

    def __init__(self, rulings):
        self.removed = {r['sha256'].lower(): 'removed.tsv:%d %s' % (n, r['reason'])
                        for n, r in read_tsv(HERE / 'removed.tsv')}
        self.not_examples = {(r['lemma'], r['pos'], r['sha256']): 'not-examples.tsv:%d %s' % (n, r['note'])
                             for n, r in read_tsv(HERE / 'not-examples.tsv')}
        read_not_government()       # the list is well formed, or this stops
        # A row of that list leaves out a pattern (its column `sentence` is "-") or one sentence under a pattern.
        self.not_government = {(r['lemma'], r['pos'], r['pattern'], r['sentence']):
                               'not-government.tsv:%d %s' % (n, r['note'])
                               for n, r in read_tsv(HERE / 'not-government.tsv')}
        self.rulings = collections.defaultdict(list)
        self.undecided = collections.defaultdict(list)
        self.texts = {}     # the text of a sentence a ruling removes, where the file gives it: full SHA-256 -> text
        for path in rulings:
            for n, r in read_tsv(path):
                if not re.fullmatch('[0-9a-f]{64}', r.get('sha256') or '') or not (r.get('ruling') or '').strip():
                    raise ValueError('%s:%d: expected a full SHA-256 and a ruling' % (path, n))
                note = '%s:%d %s: %s' % (Path(path).name, n, r['ruling'], r.get('reason') or '')
                if r['ruling'].strip() == WAITS or UNDECIDED.search(r.get('reason') or ''):
                    # A row that says of itself that nothing is decided: kept as a note, never as a decision.
                    self.undecided[r['sha256']].append((r.get('entry_id') or '-', r.get('section') or '-', note))
                    continue
                self.rulings[r['sha256']].append((r.get('entry_id') or '-', r.get('section') or '-', r['ruling'], note,
                                                  (r.get('card') or '').strip('-')))
                if r['ruling'] == 'removed' and sentence_hash(r.get('de') or '') == r['sha256']:
                    self.texts[r['sha256']] = (r['de'], note)
        self.used = set()

    def ruling(self, kind, text, entry, section):
        h = sentence_hash(text)
        for e, s, ruling, note, _ in self.rulings.get(h, ()):
            if ruling in DECIDES[kind] and e in ('-', str(entry)) and s in ('-', section):
                self.used.add((h, e, s, ruling))
                return note
        return None

    def read_on(self, kind, text, entry, section, card):
        """(the ruling of this kind that was read on this card, None); (None, why not) else. `kind` is 'new',
        'changed' or 'reference'. A reading is of one sentence of one entry, so a row for every entry or every
        section is none, and a reading of another card is none: what was read is not what is shown."""
        h = sentence_hash(text)
        rows = [(e, s, ruling, note, read) for e, s, ruling, note, read in self.rulings.get(h, ())
                if ruling in DECIDES[kind] and e == str(entry) and s == section]
        for e, s, ruling, note, read in rows:
            if read == card:
                self.used.add((h, e, s, ruling))
                return note, None
        if rows:
            self.used.update((h, e, s, ruling) for e, s, ruling, _, _ in rows)
            return None, 'it was read on another card (%s): %s' % (
                ', '.join(sorted({read[:16] or 'none named' for _, _, _, _, read in rows})), rows[0][3])
        return None, 'no record of a reading' if kind == 'new' else 'no ruling `%s` for this sentence of this entry' % (
            sorted(DECIDES[kind])[0])

    def entered(self, text, entry, section, card):
        """The record of the reading of a new sentence on this card: see read_on."""
        return self.read_on('new', text, entry, section, card)

    def not_decided(self, text, entry, section):
        return [note for e, s, note in self.undecided.get(sentence_hash(text), ())
                if e in ('-', str(entry)) and s in ('-', section)]

    def gone(self, text, entry, lemma, pos, section):
        h = sentence_hash(text)
        ruled = self.ruling('gone', text, entry, section)       # asked first: a ruling that repeats a list is used too
        return self.removed.get(h) or self.not_examples.get((lemma, pos, h)) or ruled

    def notes(self, text, entry, section):
        """Every ruling about the sentence, the ones that decide nothing here too."""
        return [note for e, s, _, note, _ in self.rulings.get(sentence_hash(text), ())
                if e in ('-', str(entry)) and s in ('-', section)]


def fold(text):
    """The words of a text, case, accents, ß and punctuation aside: "Hab' ich" and "hab ich" are the same."""
    t = unicodedata.normalize('NFKD', text.casefold().replace('ß', 'ss'))
    return re.findall(r'\w+', ''.join(c for c in t if not unicodedata.combining(c)))


def grams(words, n):
    return {' '.join(words[i:i + n]) for i in range(len(words) - n + 1)}


def contains(long, short):
    n = len(short)
    return any(long[i:i + n] == short for i in range(len(long) - n + 1))


def relation(taken, found):
    """How a text that is shown relates to one that was taken down, or None."""
    if taken == found:
        return 'the same words'
    if len(taken) >= 3 and contains(found, taken):
        return 'holds it whole'
    if len(found) >= 4 and len(found) * 2 >= len(taken) and contains(taken, found):
        return 'a part of it'
    a, b = ' '.join(taken), ' '.join(found)
    if len(taken) >= 3 and difflib.SequenceMatcher(None, a, b).ratio() >= 0.75:
        return 'close to it'
    four = grams(taken, 4)
    if four and len(four & grams(found, 4)) * 2 >= len(four):
        return 'shares half of it'
    return None


def other_forms(taken, new_db, lists=True):
    """(text taken down, where a form of it stands, the text there, how they relate) for every hit."""
    words = {text: fold(text) for text in taken}
    whole = collections.defaultdict(list)
    by_gram = collections.defaultdict(list)
    for text, ws in words.items():
        whole[' '.join(ws)].append(text)
        for g in grams(ws, 3):
            by_gram[g].append(text)

    def number(value):
        # A place is printed: it holds nothing but the name of a table and whole numbers.
        if type(value) is not int:
            raise ValueError('a row of the database names its entry or its place with something that is no number')
        return value

    def places():
        with closing(readonly(new_db)) as db:
            for i, o, t in db.execute('SELECT entry_id, ord, de FROM example'):
                yield 'example %d #%d' % (number(i), number(o)), i, 'x', t
            for i, o, t in db.execute('SELECT entry_id, ord, de FROM expression'):
                yield 'expression %d #%d' % (number(i), number(o)), i, 'xp', t
            for i, o, t in db.execute('SELECT entry_id, ord, example_de FROM government WHERE example_de IS NOT NULL'):
                yield 'government %d #%d' % (number(i), number(o)), i, 'gv', t
            for i, t in db.execute('SELECT id, lemma FROM entry'):
                yield 'headword %d' % number(i), i, '-', t
        if lists:
            for name, column in PUBLIC_LISTS:
                if (HERE / name).is_file():
                    for n, r in read_tsv(HERE / name):
                        yield '%s:%d' % (name, n), '-', '-', r[column]

    hits = []
    for where, entry, section, text in places():
        ws = fold(text)
        near = set(whole.get(' '.join(ws), ()))
        for g in grams(ws, 3):
            near.update(by_gram.get(g, ()))
        for t in sorted(near):
            how = relation(words[t], ws)
            if how:
                hits.append((t, where, entry, section, text, how))
    return hits


def show(value):
    return '∅' if value is None else str(value)


def table_digest(db, table):
    """(rows, SHA-256 of the rows in the order of the table)."""
    digest, n = hashlib.sha256(), 0
    # A table without rowid (a part of the full-text index) is read in the order of its key.
    keyed = db.execute('SELECT sql FROM sqlite_master WHERE name = ?', (table,)).fetchone()[0] or ''
    order = '' if 'WITHOUT ROWID' in keyed.upper() else ' ORDER BY rowid'
    for row in db.execute('SELECT * FROM "%s"%s' % (table, order)):
        digest.update(repr(row).encode('utf-8'))
        n += 1
    return n, digest.hexdigest()


def content_digest(db_path, parts):
    """The SHA-256 of what a build holds, whatever the moment it was built: the schema, every table (of `meta`
    everything but built_at) and the parts of its index, {name: SHA-256}. Two builds from the same inputs have the
    same one; `same` compares them piece by piece and says where they differ."""
    digest = hashlib.sha256()
    with closing(readonly(db_path)) as db:
        for row in db.execute('SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name'):
            digest.update(repr(row).encode('utf-8'))
        for table in tables(db):
            if table == 'meta':
                rows = db.execute("SELECT key, value FROM meta WHERE key != 'built_at' ORDER BY key").fetchall()
                digest.update(('meta %r' % (rows,)).encode('utf-8'))
            else:
                digest.update(('%s %d %s' % ((table,) + table_digest(db, table))).encode('utf-8'))
    for name in sorted(parts):
        digest.update(('%s %s' % (name, parts[name])).encode('utf-8'))
    return digest.hexdigest()


def differing(a_path, b_path, table):
    """How many rows of a table one database has and the other has not, both ways."""
    with closing(sqlite3.connect('file:%s?mode=ro' % a_path, uri=True)) as db:
        db.execute('ATTACH DATABASE ? AS other', ('file:%s?mode=ro' % b_path,))
        one = db.execute('SELECT count(*) FROM (SELECT * FROM main."%s" EXCEPT SELECT * FROM other."%s")'
                         % (table, table)).fetchone()[0]
        two = db.execute('SELECT count(*) FROM (SELECT * FROM other."%s" EXCEPT SELECT * FROM main."%s")'
                         % (table, table)).fetchone()[0]
    return one, two


def differing_but(a_path, b_path, table, ids):
    """How many rows differ, both ways, when the rows of the entries `ids` are left aside; None for a table that
    has no column naming its entry."""
    with closing(sqlite3.connect('file:%s?mode=ro' % a_path, uri=True)) as db:
        names = columns(db, table)
        key = 'id' if table == 'entry' else 'entry_id' if 'entry_id' in names else None
        if key is None:
            return None
        db.execute('ATTACH DATABASE ? AS other', ('file:%s?mode=ro' % b_path,))
        aside = ' WHERE %s NOT IN (%s)' % (key, ', '.join(str(int(i)) for i in ids)) if ids else ''
        return tuple(db.execute('SELECT count(*) FROM (SELECT * FROM %s."%s"%s EXCEPT SELECT * FROM %s."%s")'
                                % (one, table, aside, two, table)).fetchone()[0]
                     for one, two in (('main', 'other'), ('other', 'main')))


def search_words(a_path, b_path, ids):
    """(words of the search index only in the first database that are no form of the entries `ids` alone, words
    only in the second): both empty when the index differs by nothing but the forms of the entries left out."""
    with closing(sqlite3.connect('file:%s?mode=ro' % a_path, uri=True)) as db:
        db.execute('ATTACH DATABASE ? AS other', ('file:%s?mode=ro' % b_path,))
        gone = {r[0] for r in db.execute('SELECT norm FROM main.fuzzy EXCEPT SELECT norm FROM other.fuzzy')}
        came = {r[0] for r in db.execute('SELECT norm FROM other.fuzzy EXCEPT SELECT norm FROM main.fuzzy')}
        theirs = {r[0] for r in db.execute('SELECT norm FROM main.form WHERE entry_id IN (%s)'
                                           % ', '.join(str(int(i)) for i in ids))} if ids else set()
        kept = {r[0] for r in db.execute('SELECT norm FROM other.form')} if gone else set()
    return sorted(n for n in gone if n not in theirs or n in kept), sorted(came)


def sense_fixes():
    """{(headword, part of speech): {(the sense as shown, the corrected sense): 'sense-fixes.tsv:N note'}}: the rows of
    dict-build/sense-fixes.tsv, which explain a change of exactly that sense of that entry and of nothing else."""
    read_sense_fixes()      # the list is well formed, or this stops
    found = collections.defaultdict(dict)
    path = HERE / 'sense-fixes.tsv'
    for n, r in read_tsv(path) if path.is_file() else ():
        found[r['lemma'], r['pos']][r['gloss'], r['corrected']] = 'sense-fixes.tsv:%d the sense corrected by hand: %s' % (
            n, r['note'])
    return found


def corrected_senses(a_path, b_path, ids, fixes):
    """(senses that sense-fixes.tsv corrects, rows only in the first database, rows only in the second, the rows of the
    entries `ids` aside and the corrected ones aside): the rows of the table sense that differ. A row is corrected when
    the row of the same entry and number in the other database differs from it in the sense alone, and that sense and
    its correction are a row of the list for the headword and part of speech of the entry."""
    with closing(sqlite3.connect('file:%s?mode=ro' % a_path, uri=True)) as db:
        db.execute('ATTACH DATABASE ? AS other', ('file:%s?mode=ro' % b_path,))
        aside = ' WHERE entry_id NOT IN (%s)' % ', '.join(str(int(i)) for i in ids) if ids else ''
        one, two = ({(r[0], r[1]): r for r in db.execute('SELECT * FROM %s.sense%s EXCEPT SELECT * FROM %s.sense'
                                                          % (x, aside, y))}
                    for x, y in (('main', 'other'), ('other', 'main')))
        heads = {i: (lemma, pos) for i, lemma, pos in db.execute(
            'SELECT id, lemma, pos FROM other.entry WHERE id IN (%s)' % ', '.join(str(int(k[0])) for k in two))} if two else {}
    fixed = [k for k in sorted(set(one) & set(two)) if one[k][3:] == two[k][3:]
             and (one[k][2], two[k][2]) in fixes.get(heads.get(k[0]), {})]
    return len(fixed), len(one) - len(fixed), len(two) - len(fixed)


def compare_tables(a_path, b_path, skip=()):
    """[(table, verdict, rows a, rows b)] for every table of either database but those in `skip`."""
    found = []
    with closing(readonly(a_path)) as a, closing(readonly(b_path)) as b:
        names_a, names_b = tables(a), tables(b)
        for name in sorted(set(names_a) | set(names_b)):
            if name in skip:
                continue
            if name not in names_a or name not in names_b:
                found.append((name, 'only in the %s' % ('first' if name in names_a else 'second'), None, None))
                continue
            (na, da), (nb, db_) = table_digest(a, name), table_digest(b, name)
            found.append((name, 'identical' if (na, da) == (nb, db_) else 'differs', na, nb))
    return found


# ------------------------------------------------------------------ changes

def changes(args):
    old, new = Build(args.old, args.old_sources), Build(args.new, args.new_sources)
    decided = Decisions(args.rulings or ())
    fixes, recovered, senses = read_reference_fixes(), read_recovered_references(), sense_fixes()
    fixed = {value for value in fixes.values() if value}
    out, counts, open_ = [], collections.Counter(), []

    def line(text=''):
        out.append(text)

    def mark(section, what):
        open_.append('%s: %s' % (section, what))
        return OPEN

    def where(build, entry):
        lemma, pos = build.entries[entry]
        return '%d %s|%s' % (entry, lemma, pos)

    def card(build, entry, section, text, fields):
        item = build.item(entry, section, text)
        names = SECTIONS[section][2] if section in SECTIONS else ('ru', 'en', 'ai')
        shown = ['%s: %s' % (n, show(v)) for n, v in zip(names, fields)]
        index = ['%s: %s' % (k, item[k]) for k in ('f', 'g', 'r', 'end') if k in item]
        return '      de: %s\n      %s%s' % (text, ' | '.join(shown),
                                              ('\n      index ' + ' | '.join(index)) if index else '')

    def headword(entry, text):
        lemma = new.entries[entry][0].casefold()
        low = text.casefold()
        stem = lemma[:max(4, len(lemma) - 3)]
        return 'has the headword' if lemma in low else 'has its stem' if stem in low else \
            'the headword is not in the text as it is written: to be read for an inflected, separated or older form'

    line('# Change ledger')
    line()
    line('old: %s (release %s, built %s), SHA-256 %s' % (old.path, old.meta.get('release') or '2026-12-11 (unnamed)',
                                                        old.meta.get('built_at'), file_sha256(old.path)))
    line('     sources %s, SHA-256 %s' % (args.old_sources, archive_sha256(args.old_sources)))
    line('new: %s (release %s, built %s), SHA-256 %s' % (new.path, new.meta.get('release'), new.meta.get('built_at'),
                                                        file_sha256(new.path)))
    line('     sources %s, SHA-256 %s' % (args.new_sources, archive_sha256(args.new_sources)))
    line('rulings: %s' % (', '.join(str(p) for p in args.rulings or ()) or 'none'))
    line()
    for key in args.meta or ():
        line('meta.%s: a change of it is approved on the command line' % key)
    line()
    # An entry that is gone and that suppressed-entries.tsv names keeps its number free: nothing else moves.
    read_suppressed()       # the list is well formed, or this stops
    listed = {(r['sha256'], r['pos']): 'suppressed-entries.tsv:%d %s' % (n, r['reason'])
              for n, r in read_tsv(HERE / 'suppressed-entries.tsv')}
    left_out = {i: listed[sentence_hash(old.entries[i][0]), old.entries[i][1]]
                for i in set(old.entries) - set(new.entries)
                if (sentence_hash(old.entries[i][0]), old.entries[i][1]) in listed}
    line('## 0. Entries')
    line()
    ids = sorted(i for i in set(old.entries) | set(new.entries)
                 if old.entries.get(i) != new.entries.get(i) and i not in left_out)
    if ids:
        line('ENTRIES DIFFER: %d ids, first %s: %s' % (len(ids), ids[:10], mark('entries', 'the ids differ')))
    for i in sorted(left_out):
        line('- %s is left out; its number stays free and no other number moves\n      -> %s'
             % (where(old, i), left_out[i]))
    line('  entries: %d and %d; left out with an approval: %d; every other number names the same headword: %s'
         % (len(old.entries), len(new.entries), len(left_out), 'yes' if not ids else 'NO'))
    line()
    entries = sorted(set(old.entries) & set(new.entries))
    taken = {}      # text -> decision, of what a list or a ruling takes down for good

    # 1 to 4: examples and expressions
    gone, came, moved, changed = [], [], [], []
    for section in SECTIONS:
        for entry in entries:
            a, b = old.rows[section].get(entry, {}), new.rows[section].get(entry, {})
            if a == b:
                continue
            lemma, pos = new.entries[entry]
            for text, fields in a.items():
                if text not in b:
                    why = decided.gone(text, entry, lemma, pos, section)
                    gone.append((section, entry, fields[0], text, fields[1:], why))
                elif fields[1:] != b[text][1:]:
                    changed.append((section, entry, text, fields, b[text]))
                elif fields[0] != b[text][0]:
                    moved.append((section, entry, text, fields[0], b[text][0]))
            for text, fields in b.items():
                if text not in a:
                    why, problem = decided.entered(text, entry, section,
                                                   card_digest(new, entry, section, text, fields[1:]))
                    came.append((section, entry, fields[0], text, fields[1:], why, problem))
        for entry in sorted(left_out):      # the rows of an entry that is left out go with it
            for text, fields in old.rows[section].get(entry, {}).items():
                gone.append((section, entry, fields[0], text, fields[1:], left_out[entry]))

    line('## 1. Sentences that are gone: %d' % len(gone))
    line()
    by_decision = collections.Counter()
    for section, entry, ordinal, text, fields, why in gone:
        by_list = why and why.startswith(('removed.tsv', 'not-examples.tsv', 'suppressed-entries.tsv'))
        kind = why.split(':')[0] if by_list else (why.split(' ')[1].rstrip(':') if why else OPEN)
        by_decision[section, kind] += 1
        if why and (why.startswith('removed.tsv') or ' removed: ' in why):
            taken[text] = why
        line('- %s %s #%d  %s' % (section, where(old, entry), ordinal, sentence_hash(text)))
        line(card(old, entry, section, text, fields))
        line('      -> %s' % (why or mark('gone', '%s %d #%d' % (section, entry, ordinal))))
    line()
    for (section, kind), n in sorted(by_decision.items()):
        line('  %-3s %-22s %d' % (section, kind, n))
    for h, (text, note) in decided.texts.items():      # removed before any database showed it
        if text not in taken:
            taken[text] = note
            decided.used.update((h, e, s, r) for e, s, r, _, _ in decided.rulings[h] if r == 'removed')
    line()

    line('## 2. Sentences that are new: %d' % len(came))
    line()
    for section, entry, ordinal, text, fields, why, problem in came:
        line('- %s %s #%d  %s' % (section, where(new, entry), ordinal, sentence_hash(text)))
        line(card(new, entry, section, text, fields))
        line('      card %s' % card_digest(new, entry, section, text, fields))
        checks = [headword(entry, text)]
        if _REQUEST.search(text) or any(isinstance(v, str) and _TRANSLATION_REQUEST.search(v) for v in fields):
            checks.append(mark('new', 'a request of an editor at %s %d #%d' % (section, entry, ordinal)))
        if section == 'x' and not new.item(entry, 'x', text):
            checks.append(mark('new', 'no record in the index for x %d #%d' % (entry, ordinal)))
        line('      checks: %s' % '; '.join(checks))
        line('      -> %s' % (why or '%s: %s' % (mark('new', '%s %d #%d' % (section, entry, ordinal)), problem)))
    line()

    line('## 3. Sentences that stayed at another place, all other fields equal: %d' % len(moved))
    line()
    for section, entry, text, was, now in moved:
        line('- %s %s #%d -> #%d  %s  %s' % (section, where(new, entry), was, now, sentence_hash(text)[:16], text[:80]))
    line()

    line('## 4. Sentences that stayed and changed in another field: %d' % len(changed))
    line()
    for section, entry, text, was, now in changed:
        names = ('ord',) + SECTIONS[section][2]
        diff = [(n, a, b) for n, a, b in zip(names, was, now) if a != b and n != 'ord']
        # Wiktionary's request for a translation, taken out of the translation: nothing else of it changes.
        request = all(n == 'en' and isinstance(a, str) and own_translation(a) == b for n, a, b in diff)
        digest = card_digest(new, entry, section, text, now[1:])
        why, problem = ('the old translation was, or held, the request of an editor: it is taken out', None) \
            if request else decided.read_on('changed', text, entry, section, digest)
        counts['changed', 'request' if request else 'ruling' if why else OPEN] += 1
        line('- %s %s #%d%s  %s' % (section, where(new, entry), was[0], '' if was[0] == now[0] else ' -> #%d' % now[0],
                                   sentence_hash(text)))
        line('      de: %s' % text)
        for n, a, b in diff:
            line('      %s: %s\n       -> %s' % (n, show(a), show(b)))
        line('      card %s' % digest)
        line('      -> %s' % (why or '%s: %s' % (mark('changed', '%s %d #%d' % (section, entry, was[0])), problem)))
    line()

    # 5: government
    line('## 5. Government rows that changed')
    line()
    # The index answers the government rows of an entry one for one, in both builds: a card is read from the record
    # of its own row.
    for build, name in ((old, 'old'), (new, 'new')):
        unpaired = []
        for entry in sorted(set(build.government) | {i for i, r in build.index.items() if r.get('gv')}):
            try:
                build.government_records(entry)
            except ValueError:
                unpaired.append(entry)
        line('  the %s index answers the government rows of each entry one for one: %s' % (
            name, 'yes' if not unpaired else 'NO, %d entries, first %s: %s' % (
                len(unpaired), unpaired[:10], mark('government', 'the %s index and the rows of %d entries'
                                                   % (name, len(unpaired))))))
    line()
    n_gov = 0
    for entry in entries:
        a, b = old.government.get(entry, []), new.government.get(entry, [])
        if a == b:
            continue
        n_gov += 1
        lemma, pos = new.entries[entry]
        line('- %s' % where(new, entry))
        def one_by_one(rows):
            # Two rows with the same pattern and example are two rows: the second is told from the first.
            met, found = collections.Counter(), {}
            for r in rows:
                met[r[1], r[2]] += 1
                found[r[1], r[2], met[r[1], r[2]]] = r
            return found

        before, after = one_by_one(a), one_by_one(b)
        # A row that shows a pattern alone is explained by an example of that pattern that went, one row for one
        # example: an entry that lost two examples of a pattern and got one new example has one such row to give.
        freed = collections.Counter(k[0] for k in before if k[1] and k not in after)
        freed.subtract(k[0] for k in after if k[1] and k not in before)
        for key, r in before.items():
            if key in after:
                if r[3:] != after[key][3:]:
                    now = after[key]
                    digest = card_digest(new, entry, 'gv', now[2], (now[1],) + tuple(now[3:]), key[2])
                    why, problem = decided.read_on('changed', r[2], entry, 'gv', digest) if r[2] else \
                        (None, 'a row without an example')
                    line('      changed #%d %s | %s: %s -> %s | card %s\n        -> %s' % (
                        r[0], r[1], show(r[2]), r[3:], now[3:], digest,
                        why or '%s: %s' % (mark('government', '%d #%d' % (entry, r[0])), problem)))
                elif r[0] != after[key][0]:
                    line('      moved #%d -> #%d %s | %s' % (r[0], after[key][0], r[1], show(r[2])))
                continue
            # A pattern that is not the word's goes with its row, whatever sentence it showed; a sentence that
            # does not show its pattern goes from that row; any other row goes as its sentence does.
            why = decided.not_government.get((lemma, pos, r[1], '-')) \
                or (r[2] and decided.not_government.get((lemma, pos, r[1], sentence_hash(r[2])))) \
                or (decided.gone(r[2], entry, lemma, pos, 'gv') if r[2] else None)
            if why and (why.startswith('removed.tsv') or ' removed: ' in why):
                taken[r[2]] = why
            line('      gone #%d %s | %s\n        -> %s' % (r[0], r[1], show(r[2]),
                                                           why or mark('government', 'gone %d #%d' % (entry, r[0]))))
        for key, r in after.items():
            if key not in before:
                digest = card_digest(new, entry, 'gv', r[2], (r[1],) + tuple(r[3:]), key[2])
                if r[2]:
                    why, problem = decided.entered(r[2], entry, 'gv', digest)
                elif freed[key[0]] > 0:
                    freed[key[0]] -= 1
                    why, problem = 'the pattern alone: its example is gone', None
                else:
                    why, problem = None, 'a row of the pattern alone, and no example of the pattern went for it'
                item = new.item(entry, 'gv', r[2], r[1], key[2]) if r[2] else {}
                line('      new  #%d %s | %s | ru: %s | en: %s | ai: %s%s%s\n        -> %s' % (
                    r[0], r[1], show(r[2]), show(r[3]), show(r[4]), show(r[5]),
                    ''.join(' | %s: %s' % (k, item[k]) for k in ('f', 'g', 'r', 'end') if k in item),
                    ' | card %s' % digest if r[2] else '',
                    why or '%s: %s' % (mark('government', 'new %d #%d' % (entry, r[0])), problem)))
    for entry in sorted(left_out):
        for r in old.government.get(entry, []):
            line('- %s\n      gone #%d %s | %s\n        -> %s' % (where(old, entry), r[0], r[1], show(r[2]),
                                                                  left_out[entry]))
    line()
    line('  entries whose government rows changed: %d' % n_gov)
    line()

    # 6: the index of the sentences that stayed
    line('## 6. The index of the sentences that stayed')
    line()
    n_ref = collections.Counter()
    # First the whole of each build: its database and its index answer each other one for one, entry by entry and
    # row by row (sources_index.index_population), or what follows compares records that are not of their rows.
    for label, build in (('the old build', old), ('the new build', new)):
        for what in build.population():
            n_ref[OPEN] += 1
            line('- %s: %s: %s' % (label, what, mark('index', '%s: %s' % (label, what))))
    for entry in entries:
        a, b = old.index.get(entry, {}), new.index.get(entry, {})
        for key in ('w', 'p', 'pg'):
            if a.get(key) != b.get(key):
                n_ref['pages'] += 1
                line('- %s  %s: %s -> %s: %s' % (where(new, entry), key, a.get(key), b.get(key),
                                                mark('index', 'the pages of %d' % entry)))
        for section in ('x', 'gv'):
            # The index names a sentence by 16 digits of its SHA-256, and a government example by its pattern too:
            # one sentence may show two patterns, and each row has its record. The names the database gives and
            # the names the index holds are walked together, in every entry: a sentence without its record and a
            # record without its sentence are open, whether the entry changed or not. Then a record is compared
            # with the record of the same sentence, by its full SHA-256 in both databases.
            def name(x):
                return x['h'], (x.get('pt') or '') if section == 'gv' else ''

            def by_name(build):
                found = collections.defaultdict(list)
                if section == 'x':
                    for t, fields in build.rows['x'].get(entry, {}).items():
                        found[sentence_hash(t)[:16], ''].append((t, fields[1:]))
                else:
                    for r in build.government.get(entry, []):
                        if r[2]:
                            found[sentence_hash(r[2])[:16], r[1] or ''].append((r[2], (r[1],) + tuple(r[3:])))
                return found

            def by_record(records):
                found = collections.defaultdict(list)
                for x in records.get(section, ()):
                    if 'h' in x:
                        found[name(x)].append(x)
                return found

            now, after = by_name(new), by_record(b)
            if not now and not after:
                continue
            answered = []
            for key in sorted(set(now) | set(after)):
                rows, records = now.get(key, []), after.get(key, [])
                if len({t for t, _ in rows}) != 1 or len(records) != len(rows):
                    n_ref[OPEN] += 1
                    line('- %s %s  %s: %s' % (section, where(new, entry), key[0], mark(
                        'index', '%s %d %s: %d records of the index for %d sentences in %d rows of the entry' % (
                            section, entry, key[0], len(records), len({t for t, _ in rows}), len(rows)))))
                else:
                    answered.append(key)
            if a.get(section) == b.get(section):
                continue
            was, before = by_name(old), by_record(a)
            for key in answered:
                text = now[key][0][0]
                if {t for t, _ in was.get(key, ())} != {text}:
                    continue        # not a sentence that stayed: it is new, and sections 1, 2 and 5 have it
                if len(before.get(key, ())) != len(was[key]):
                    n_ref[OPEN] += 1
                    line('- %s %s  %s: %s' % (section, where(new, entry), key[0], mark(
                        'index', '%s %d %s: the first index has %d records for the %d rows of this sentence' % (
                            section, entry, key[0], len(before.get(key, ())), len(was[key])))))
                    continue
                h = sentence_hash(text)
                # Two rows of an entry may show one sentence under one pattern, each with its own record: every
                # one is compared with the record of the same place among them, and a ruling is held against the
                # card of that place. A row more than the old build had is new, and section 5 has it.
                for nth, (x, y, (_, fields)) in enumerate(zip(after[key], before[key], now[key]), 1):
                    if x == y:
                        continue
                    diff = sorted(k for k in set(x) | set(y) if x.get(k) != y.get(k))
                    reference_only = set(diff) <= {'r', 'end', 'ej'}
                    # sense-fixes.tsv explains the sense of the card where the old index shows the sense the row
                    # corrects and the new one its correction, as the index cuts a sense, and nothing else changed.
                    corrections = senses.get(new.entries[entry], {})
                    sense_fixed = diff == ['g'] and next((why for (was, now), why in corrections.items()
                                                          if (y.get('g'), x.get('g')) == (short_sense(was), short_sense(now))),
                                                         None)
                    # reference-fixes.tsv is keyed by the reference it replaces, wherever it stands or under this
                    # sentence alone: the correction explains this change when that reference is the one the old
                    # index shows, as it stands or as it is cleaned today.
                    replaced = {reference_key(r, scope) for r in (y.get('r'), clean_reference(y.get('r') or '')) if r
                                for scope in (None, text)}
                    corrected = [fixes[k] for k in sorted(replaced) if k in fixes]
                    digest, problem = None, None
                    if sense_fixed:
                        why = sense_fixed
                    elif reference_only and recovered.get(h) and x.get('r') == recovered[h]:
                        why = 'recovered-references.tsv: found by hand for this sentence'
                    elif reference_only and x.get('r') in corrected:
                        why = 'reference-fixes.tsv: the reference the old index shows, as corrected by hand'
                    else:
                        digest = card_digest(new, entry, section, text, fields, nth)
                        why, problem = decided.read_on('reference', text, entry, section, digest)
                    n_ref[OPEN if not why else 'recovered' if why.startswith('recovered') else
                          'fixed' if why.startswith('reference-fixes') else
                          'sense' if why.startswith('sense-fixes') else 'ruling'] += 1
                    line('- %s %s  %s  %s%s' % (section, where(new, entry), h, text[:100],
                                               '  (row %d of %d that show it)' % (nth, len(now[key]))
                                               if len(now[key]) > 1 else ''))
                    for k in diff:
                        line('      %s: %s\n       -> %s' % (k, show(y.get(k)), show(x.get(k))))
                    if digest:
                        line('      card %s' % digest)
                    line('      -> %s' % (why or '%s: %s' % (mark('index', '%s %d %s' % (section, entry, h[:16])),
                                                            problem)))
        if a.get('xp') != b.get('xp'):
            texts = set(new.rows['xp'].get(entry, {}))
            for pair in b.get('xp', ()):
                if pair not in a.get('xp', ()) and pair[0] in old.rows['xp'].get(entry, {}):
                    n_ref['links'] += 1
                    line('- xp %s  the link of "%s" changed: %s' % (where(new, entry), pair[0],
                                                                    mark('index', 'a link of %d' % entry)))
            for pair in a.get('xp', ()):
                if pair not in b.get('xp', ()) and pair[0] in texts:
                    n_ref['links'] += 1
                    line('- xp %s  the link of "%s" is gone: %s' % (where(new, entry), pair[0],
                                                                    mark('index', 'a link of %d' % entry)))
    line()
    for kind, n in sorted(n_ref.items()):
        line('  %-12s %d' % (kind, n))
    if not n_ref:
        line('  no record of a sentence that stayed differs')
    line()

    # 7: other forms of what was taken down
    line('## 7. Other forms of the %d texts taken down by a list or a ruling' % len(taken))
    line()
    hits = other_forms(taken, new.path)
    by_text = collections.defaultdict(list)
    for t, place, entry, section, text, how in hits:
        by_text[t].append((place, entry, section, text, how))
    for t in sorted(taken):
        line('- %s  %s' % (sentence_hash(t)[:16], t))
        for place, entry, section, text, how in by_text.get(t, ()):
            why = decided.ruling('other', text, entry, section)
            waits = '' if why else ''.join(' | says it is not decided: ' + n
                                            for n in decided.not_decided(text, entry, section))
            line('      %s: %s: %s\n        -> %s' % (place, how, text, why or mark('other forms', place) + waits))
        if t not in by_text:
            line('      nothing: no example, expression, government example or headword, and no row of a public list')
    line()

    # 8: the other tables
    line('## 8. The other tables')
    line()
    search_follows = None
    for name, verdict, na, nb in compare_tables(old.path, new.path,
                                                skip=('example', 'expression', 'government', 'meta')):
        if verdict.startswith('only in'):
            verdict += ': ' + mark('tables', '%s is %s database' % (name, verdict))
        elif verdict == 'differs':
            one, two = differing(old.path, new.path, name)
            verdict = 'differs: %d rows only in the old, %d only in the new' % (one, two)
            rest = differing_but(old.path, new.path, name, sorted(left_out)) if left_out else None
            corrected = corrected_senses(old.path, new.path, sorted(left_out), senses) if name == 'sense' else None
            if name == STATISTICS:
                verdict += ' (the planner\'s counts: they follow the rows)'
            elif name == SEARCH or name.startswith(SEARCH + '_'):
                # The words of the search index are the forms; behind it SQLite keeps its own tables, which follow.
                if search_follows is None:
                    search_follows = search_words(old.path, new.path, sorted(left_out))
                if search_follows == ([], []) and left_out:
                    verdict += ': the forms of the %d entries left out, and nothing else' % len(left_out)
                else:
                    verdict += ': %d words gone that other entries have or that are not theirs, %d new: %s' % (
                        len(search_follows[0]), len(search_follows[1]), mark('tables', name))
            elif rest == (0, 0):
                verdict += ': the rows of the %d entries left out, and nothing else' % len(left_out)
            elif corrected and corrected[0] and corrected[1:] == (0, 0):
                verdict += ': %s%d senses that sense-fixes.tsv corrects, and nothing else' % (
                    'the rows of the %d entries left out and ' % len(left_out) if left_out else '', corrected[0])
            else:
                verdict += ': ' + mark('tables', name)
        line('  %-16s %s%s' % (name, verdict, '' if na is None else ' (%d rows, %d rows)' % (na, nb)))
    line()
    line('  meta:')
    for key in sorted(set(old.meta) | set(new.meta)):
        if old.meta.get(key) != new.meta.get(key):
            follows = key in META_FOLLOWS or key in (args.meta or ())
            line('    %s:%s\n      %s\n   -> %s' % (
                key, ' follows the build' if key in META_FOLLOWS else ' approved on the command line' if follows
                else ' ' + mark('meta', key), show(old.meta.get(key)), show(new.meta.get(key))))
    line()

    unused = sorted((h, e, s, r) for h, rows in decided.rulings.items() for e, s, r, _, _ in rows
                    if any(r in kinds for kinds in DECIDES.values()) and (h, e, s, r) not in decided.used)
    line('## Summary')
    line()
    line('  gone %d, new %d, moved %d, changed %d, entries with changed government rows %d'
         % (len(gone), len(came), len(moved), len(changed), n_gov))
    line('  rulings that decide something and met no change: %d' % len(unused))
    for h, e, s, r in unused[:50]:
        line('    %s %s %s %s' % (h, e, s, r))
    line('  open: %d' % len(open_))
    for what in open_[:200]:
        line('    ' + what)
    text = '\n'.join(out) + '\n'
    if args.out:
        Path(args.out).write_text(text, encoding='utf-8')
        print('\n'.join(out[out.index('## Summary'):]))
    else:
        sys.stdout.write(text)
    return 1 if open_ else 0


# ------------------------------------------------------------------ same

def same(args):
    a, b = Path(args.builds[0]), Path(args.builds[1])
    failed = []

    def check(what, ok, detail=''):
        print('%s  %s%s' % ('PASS' if ok else 'FAIL', what, (': ' + detail) if detail else ''))
        if not ok:
            failed.append(what)

    da, db_ = a / 'dict.sqlite', b / 'dict.sqlite'
    with closing(readonly(da)) as x, closing(readonly(db_)) as y:
        schema = 'SELECT type, name, tbl_name, sql FROM sqlite_master ORDER BY type, name'
        check('schema and indexes', x.execute(schema).fetchall() == y.execute(schema).fetchall())
        for db, path in ((x, da), (y, db_)):
            check('integrity of %s' % path, db.execute('PRAGMA integrity_check').fetchall() == [('ok',)])
        ma, mb = dict(x.execute('SELECT key, value FROM meta')), dict(y.execute('SELECT key, value FROM meta'))
        diff = sorted(k for k in set(ma) | set(mb) if ma.get(k) != mb.get(k))
        check('meta, built_at aside', diff in ([], ['built_at']), ', '.join(k for k in diff if k != 'built_at'))
        print('      built_at: %s and %s' % (ma.get('built_at'), mb.get('built_at')))
    for name, verdict, na, nb in compare_tables(da, db_, skip=('meta',)):
        check('table %s (%s rows)' % (name, na), verdict == 'identical', '' if verdict == 'identical' else verdict)
    ia, ib = (json.loads((p / 'inputs.json').read_text(encoding='utf-8')) for p in (a, b))
    print('      commits: %s and %s' % (ia.pop('git_commit', None), ib.pop('git_commit', None)))
    diff = sorted(k for k in set(ia['files']) | set(ib['files']) if ia['files'].get(k) != ib['files'].get(k))
    check('inputs.json, the commit aside', ia == ib,
          ', '.join(diff) or ('' if ia == ib else 'the release or the dumps'))
    parts = [(a / 'sources' / name).read_bytes() == (b / 'sources' / name).read_bytes() for name in CHUNKS]
    check('the %d parts of the index, as built' % len(CHUNKS), all(parts),
          '%d differ' % parts.count(False) if not all(parts) else '')
    za, zb = sorted(a.glob('dict-sources-*.zip')), sorted(b.glob('dict-sources-*.zip'))
    if len(za) == 1 and len(zb) == 1:
        with zipfile.ZipFile(za[0]) as x, zipfile.ZipFile(zb[0]) as y:
            check('the members of the archives', x.namelist() == y.namelist())
            folder = x.namelist()[0].split('/')[0]
            parts = [x.read(folder + '/' + name) == y.read(folder + '/' + name) for name in CHUNKS]
            check('the %d parts of the index, as packed' % len(CHUNKS), all(parts),
                  '%d differ' % parts.count(False) if not all(parts) else '')
            digests = file_sha256(da), file_sha256(db_)
            ra, rb = (z.read(folder + '/README.txt').decode('utf-8') for z in (x, y))
            ra, rb = readme_without_database(ra, digests[0]), readme_without_database(rb, digests[1])
            check('README.txt names its database once, in its field', ra is not None and rb is not None)
            check('README.txt, the SHA-256 of the database aside', ra is not None and ra == rb)
            ma, mb = (json.loads(z.read(folder + '/manifest.json')) for z in (x, y))
            check('the manifests name their databases', (ma['db_sha256'], mb['db_sha256']) == digests)
            for m in (ma, mb):
                m.pop('db_sha256')
                m['files'].pop('README.txt')
            check('manifest.json, that SHA-256 and the README aside', ma == mb)
    else:
        check('one sources archive in each folder', False, 'pack both with sources_release.py')
    print('database SHA-256: %s and %s' % (file_sha256(da), file_sha256(db_)))
    print('equal in everything but the day of the build' if not failed else '%d checks failed' % len(failed))
    return 1 if failed else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    modes = parser.add_subparsers(dest='mode', required=True)
    p = modes.add_parser('changes')
    for name in ('--old', '--old-sources', '--new', '--new-sources'):
        p.add_argument(name, required=True, type=Path)
    p.add_argument('--rulings', action='append', type=Path)
    p.add_argument('--meta', action='append', metavar='KEY',
                   help='a key of meta whose change is approved; printed at the head of the ledger')
    p.add_argument('--out', type=Path)
    p = modes.add_parser('same')
    p.add_argument('builds', nargs=2, type=Path)
    args = parser.parse_args()
    sys.exit(changes(args) if args.mode == 'changes' else same(args))


if __name__ == '__main__':
    main()
