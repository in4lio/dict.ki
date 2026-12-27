#!/usr/bin/env python3
"""Whether a database may ship: every quotation it shows has a credit or a recorded decision, nothing that was taken
down is in it, and no sentence of the built-in sets is a quotation of the dictionary.

    /usr/bin/python3 -I dict-build/quotation_policy.py --db DictKI/Resources/dict.sqlite --sets DictKI/Resources

The exit status is 0 only when all of this holds:

  1. Every example, preposition example and expression that the project counts as a quotation is accounted for.
     A quotation is a text with the verdict `quotation` in quotations.tsv, a text whose translation the classifier
     keeps private (private/dict-build/ai/*-quotes.tsv, written by ai/assemble.py), or a text that carries a credit
     itself (sources_index.names_a_source). An example or a preposition example is accounted for by a reference or
     an ending in the sources index of the release, or by a decision to keep it in the rulings of the release. An
     ending that says only where an editor found the line ("Internetbeleg", "Google Books") names no source, so
     such a text needs the decision. An expression has no reference in the index, linked to an entry or not, so it
     always needs the decision. A text that the rulings take down and that is still shown fails, and so does one
     with no decision.
  2. No sentence of removed.tsv is in the database, and no line of not-examples.tsv is an example of its entry.
  3. No text of a built-in set (--sets: the folder with demo.*.wortschatz) is a quotation of the dictionary or a
     sentence that was taken down: by its SHA-256, and by its words against the quotations the database shows.

The sources index is the archive of the release, dict-build/out/dict-sources-<release>.zip or
dict-build/out/<release>/dict-sources-<release>.zip: the one whose manifest releases.tsv and redactions.tsv approve
and that names this database. The rulings are private/dict-build/rulings-<release>.tsv, keyed by the full SHA-256 of
the German text (release_ledger.py reads the same file). `--sources` and `--rulings` name other files.

A list that is missing, a file that cannot be read, a database without meta.release and a private repository that
is not mounted at private/ are failures, never a pass. Each failure is one line with the entry, the section (x an
example, gv a preposition example, xp an expression), the ordinal and the first 16 digits of the SHA-256 of the
text; no text is printed. The last line counts them.
"""
import argparse
import collections
import csv
import hashlib
import json
import sqlite3
import sys
import zipfile
from contextlib import closing
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))  # trusted sibling modules under python -I
from release_ledger import fold   # noqa: E402
from sources_index import (CHUNKS, _NAMES_NOTHING, check_removal_tails, file_sha256, names_a_source,   # noqa: E402
                           private_list, published, quote_path, read_not_examples, read_removed, read_verdicts,
                           readonly, registered, sentence_hash)

csv.field_size_limit(10 ** 7)
ROWS = (('x', 'example', 'de'), ('gv', 'government', 'example_de'), ('xp', 'expression', 'de'))
# The private lists of the classifier and the column of the German text; the last may be absent, as there is none yet.
QUOTES = (('examples-quotes.tsv', 'de', True), ('expressions-quotes.tsv', 'de', True),
          ('government-quotes.tsv', 'example_de', False))
KEEPS = {'kept', 'credited', 'false-match', 'entered'}                 # a decision that the text stays
TAKES_DOWN = {'removed', 'not-example', 'restored', 'left-out'}       # a decision that it is not shown
FIRST_RELEASE = '2026-12-11'     # the only release whose database has no meta.release


class Policy:
    def __init__(self):
        self.failures = collections.Counter()

    def fail(self, kind, what):
        self.failures[kind] += 1
        print('FAIL  %s: %s' % (kind, what))

    def row(self, kind, entry, section, ordinal, text, what):
        self.fail(kind, 'entry %d %s #%d %s: %s' % (entry, section, ordinal, sentence_hash(text)[:16], what))


def read_rulings(path):
    """{full SHA-256: [(entry or '-', section or '-', ruling)]} of a rulings file."""
    found = collections.defaultdict(list)
    with open(path, encoding='utf-8', newline='') as f:
        reader = csv.DictReader(f, delimiter='\t', quoting=csv.QUOTE_NONE)
        if not {'sha256', 'entry_id', 'section', 'ruling', 'reason'} <= set(reader.fieldnames or ()):
            raise ValueError('expected sha256, entry_id, section, ruling and reason columns')
        for n, r in enumerate(reader, 2):
            if len(r['sha256']) != 64 or not r['ruling'] or (r['ruling'] in KEEPS and not (r['reason'] or '').strip()):
                raise ValueError('line %d: expected a full SHA-256, a ruling and, to keep a text, the reason' % n)
            found[r['sha256']].append((r['entry_id'] or '-', r['section'] or '-', r['ruling']))
    return found


def decision(rulings, text, entry, section):
    """'keep', 'down' or None for a text of an entry: what the rulings say of it there."""
    said = {ruling for e, s, ruling in rulings.get(sentence_hash(text), ())
            if e in ('-', str(entry)) and s in ('-', section)}
    return 'down' if said & TAKES_DOWN else 'keep' if said & KEEPS else None


def read_index(policy, archive, release, db_path):
    """{entry id: its record} of the sources archive of the release, or None when it cannot be trusted."""
    approved = published(release) if release else None
    places = [archive] if archive else [] if not release else [
        HERE / 'out' / ('dict-sources-%s.zip' % release), HERE / 'out' / release / ('dict-sources-%s.zip' % release)]
    if not approved:
        policy.fail('sources', 'release %s is not in dict-build/releases.tsv: nothing says which index is its own'
                    % (release or '(none)'))
    for place in places:
        if archive and Path(place).is_dir():    # the folder of a build that is not packed: read, and never a pass
            policy.fail('sources', '%s is not a packed archive: no manifest says which database it is of' % place)
            try:
                return {int(i): record for name in CHUNKS
                        for i, record in json.loads((Path(place) / name).read_bytes())['e'].items()}
            except (OSError, KeyError, ValueError) as error:
                policy.fail('sources', '%s cannot be read as the parts of an index: %s' % (place, error))
                return None
        if not Path(place).is_file():
            continue
        try:
            with zipfile.ZipFile(place) as z:
                folder = z.namelist()[0].split('/')[0]
                raw = z.read(folder + '/manifest.json')
                manifest = json.loads(raw)
                if approved and hashlib.sha256(raw).hexdigest() != approved['now'] and not archive:
                    continue        # an archive of the release, and not the one approved now: look on
                index = {}
                for name in CHUNKS:
                    part = z.read(folder + '/' + name)
                    if hashlib.sha256(part).hexdigest() != manifest['files'][name]:
                        raise ValueError('%s is not the part its manifest names' % name)
                    for i, record in json.loads(part)['e'].items():
                        index[int(i)] = record
        except (OSError, KeyError, TypeError, ValueError, zipfile.BadZipFile) as error:
            policy.fail('sources', '%s cannot be read as a sources archive: %s' % (place, error))
            return None
        if approved and hashlib.sha256(raw).hexdigest() != approved['now']:
            policy.fail('sources', '%s is not the archive approved for release %s' % (place, release))
        if manifest.get('db_sha256') != file_sha256(db_path):
            policy.fail('sources', '%s was checked against another database than %s' % (place, db_path))
        return index
    policy.fail('sources', 'no approved sources archive of release %s%s'
                % (release or '(none)', ': looked for ' + ', '.join(str(p) for p in places) if places else ''))
    return None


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


def check(args):
    policy = Policy()
    # ---- the lists
    lists = {}
    for name, read in (('quotations.tsv', read_verdicts), ('removed.tsv', read_removed),
                       ('not-examples.tsv', read_not_examples)):
        try:
            lists[name] = read()
        except (OSError, ValueError) as error:
            policy.fail('lists', 'dict-build/%s: %s' % (name, error))
    verdicts = {h for h, (verdict, _) in lists.get('quotations.tsv', {}).items() if verdict == 'quotation'}
    removed = lists.get('removed.tsv', set())
    not_examples = lists.get('not-examples.tsv', {})
    private = {}      # text -> the list that holds it
    if not private_list('').is_dir():
        policy.fail('lists', 'the private repository is not mounted at private/: the translations of quotations '
                    '(private/dict-build/ai/*-quotes.tsv) and the rulings of the release are read from it')
    else:
        for name, column, required in QUOTES:
            path = quote_path(name)
            if not required and not path.is_file():
                continue
            try:
                with open(path, encoding='utf-8', newline='') as f:
                    for r in csv.DictReader(f, delimiter='\t', quoting=csv.QUOTE_NONE):
                        private.setdefault(r[column], name)
            except (OSError, KeyError, ValueError) as error:
                policy.fail('lists', '%s: %s' % (path, error))

    # ---- the database and its release
    try:
        db = readonly(args.db)
        meta = dict(db.execute('SELECT key, value FROM meta'))
        entries = {i: (lemma, pos) for i, lemma, pos in db.execute('SELECT id, lemma, pos FROM entry')}
        rows = {section: db.execute('SELECT entry_id, ord, %s FROM %s WHERE %s IS NOT NULL ORDER BY entry_id, ord'
                                    % (column, table, column)).fetchall() for section, table, column in ROWS}
    except (OSError, sqlite3.Error) as error:
        policy.fail('database', '%s cannot be read: %s' % (args.db, error))
        return finish(policy)
    with closing(db):
        pass
    release = meta.get('release')
    if not release:
        first = registered(FIRST_RELEASE)
        known = first and first[0] == file_sha256(args.db)
        policy.fail('database', '%s names no release (meta.release)%s' % (
            args.db, ': by its SHA-256 it is the database of %s, which is read on as such' % FIRST_RELEASE
            if known else ': a development build'))
        release = FIRST_RELEASE if known else None

    # ---- the index and the rulings of that release
    index = read_index(policy, args.sources, release, args.db)
    rulings_path = args.rulings or (private_list('rulings-%s.tsv' % release) if release else None)
    rulings = {}
    try:
        if not rulings_path:
            raise ValueError('no release names the list of the rulings')
        rulings = read_rulings(rulings_path)
    except (OSError, ValueError) as error:
        policy.fail('rulings', '%s: %s' % (rulings_path or 'private/dict-build/rulings-(none).tsv', error))

    # ---- 1. quotations
    counted = collections.Counter()
    shown = set()       # the quotations the database shows, as words
    for section, _, _ in ROWS:
        credits = {}
        for entry, ordinal, text in rows[section]:
            h = sentence_hash(text)
            label = bool(_NAMES_NOTHING.search(text))       # the editor's word for "found on the web"
            why = 'quotations.tsv' if h in verdicts else private.get(text) or \
                ('a credit in the text' if names_a_source(text) else 'a label in the text' if label else None)
            said = decision(rulings, text, entry, section)
            if said == 'down':
                policy.row('taken down', entry, section, ordinal, text, 'the rulings take it down, and it is shown')
            if not why:
                continue
            counted[section, 'quotations'] += 1
            shown.add(' '.join(fold(text)))
            if section != 'xp' and index is not None:
                if entry not in credits:
                    credits[entry] = {x.get('h'): x for x in index.get(entry, {}).get(section, ())}
                item = credits[entry].get(h[:16], {})
                if item.get('r') or (item.get('end') and not label):
                    counted[section, 'with a reference or an ending'] += 1
                    continue
            if said == 'keep':
                counted[section, 'kept by a ruling'] += 1
            elif said is None and not (section != 'xp' and index is None):
                policy.row('no decision', entry, section, ordinal, text,
                           'a quotation (%s) with no %sdecision in the rulings' % (
                               why, '' if section == 'xp' else 'reference, no ending that names a source and no '))
    if index is None:
        policy.fail('sources', 'the references of the examples were not checked: there is no index to read')

    # ---- 2. what was taken down
    try:
        check_removal_tails((text for section in rows for _, _, text in rows[section]), removed - {
            sentence_hash(text) for section in rows for _, _, text in rows[section]})
    except ValueError as error:
        policy.fail('removed', str(error))
    for section, _, _ in ROWS:
        for entry, ordinal, text in rows[section]:
            h = sentence_hash(text)
            if h in removed:
                policy.row('removed', entry, section, ordinal, text, 'removed.tsv takes this text down')
            elif section != 'xp' and h in not_examples.get(entries.get(entry), ()):
                policy.row('removed', entry, section, ordinal, text, 'not-examples.tsv: no example of this entry')

    # ---- 3. the built-in sets
    files = sorted(Path(args.sets).glob('demo.*.wortschatz')) if Path(args.sets).is_dir() else []
    if not files:
        policy.fail('sets', 'no built-in set in %s (demo.*.wortschatz)' % args.sets)
    hashes = verdicts | removed | {sentence_hash(text) for text in private}
    words = shown | {' '.join(fold(text)) for text in private}
    texts = 0
    for path in files:
        try:
            found = set(strings(json.loads(path.read_bytes())))
        except (OSError, ValueError) as error:
            policy.fail('sets', '%s cannot be read: %s' % (path.name, error))
            continue
        texts += len(found)
        for text in sorted(found):
            h = sentence_hash(text)
            folded = fold(text)
            if h in hashes or sentence_hash(text.strip()) in hashes or (len(folded) >= 3 and ' '.join(folded) in words):
                policy.fail('sets', '%s holds a text that is a quotation of the dictionary or was taken down: %s'
                            % (path.name, h[:16]))

    for section, name in (('x', 'examples'), ('gv', 'preposition examples'), ('xp', 'expressions')):
        print('%-20s %6d quotations: %d with a reference or an ending, %d kept by a ruling' % (
            name, counted[section, 'quotations'], counted[section, 'with a reference or an ending'],
            counted[section, 'kept by a ruling']))
    print('%-20s %6d texts of %d sets' % ('built-in sets', texts, len(files)))
    return finish(policy)


def finish(policy):
    total = sum(policy.failures.values())
    if total:
        print('%d failures: %s' % (total, ', '.join('%s %d' % kv for kv in sorted(policy.failures.items()))))
    else:
        print('0 failures: the database may ship as far as its quotations go')
    return 1 if total else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--db', required=True, type=Path)
    parser.add_argument('--sets', required=True, type=Path)
    parser.add_argument('--sources', type=Path, help='the sources archive, when it is not under dict-build/out/')
    parser.add_argument('--rulings', type=Path, help='the rulings, when not private/dict-build/rulings-RELEASE.tsv')
    sys.exit(check(parser.parse_args()))


if __name__ == '__main__':
    main()
