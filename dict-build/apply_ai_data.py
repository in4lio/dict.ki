#!/usr/bin/env python3
"""Adds the content a large language model prepared in advance to the dictionary.

Sources (dict-build/ai/): expressions.tsv, examples.tsv, glosses.tsv, government.tsv. A missing file is skipped.
Optional *-quotes.tsv files come from private/dict-build/ai/ or, during review, dict-build/ai/.
What it writes, always marked so the app can show where it came from:
  expression.ru/en, example.ru/en   filled where Wiktionary has none; column `ai` (1 = Russian, 2 = English)
  government                        new rows with ai = 1; translations of Wiktionary examples with ai = 2
  gloss_ai                          glosses for entries without a Russian or an English one
  government_none                   entries judged to have no government worth memorising
The step can be repeated: it first removes what an earlier run added.

Usage: python3 -I apply_ai_data.py <dict.sqlite> [more.sqlite ...]
"""
import csv, os, sqlite3, sys

AI = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'ai')
sys.path.insert(0, os.path.dirname(AI))  # trusted sibling modules under python -I
from sources_index import quote_path, read_removed, sentence_hash

csv.field_size_limit(10 ** 7)


def rows(name):
    paths = [os.path.join(AI, name)]
    if name in ('examples.tsv', 'government.tsv', 'expressions.tsv'):
        quotes = name.replace('.tsv', '-quotes.tsv')
        paths.append(quote_path(quotes))
    for path in paths:
        if os.path.isfile(path):
            with open(path, encoding='utf-8', newline='') as f:
                yield from csv.DictReader(f, delimiter='\t', quoting=csv.QUOTE_NONE)


def columns(db, table):
    return {r[1] for r in db.execute('PRAGMA table_info(%s)' % table)}


def entry_ids(db, r):
    """Entries named by their fields (ids change when the dictionary is rebuilt)."""
    want = tuple(r[k] or None for k in ('article', 'key_forms', 'wikt_ru', 'wikt_en'))
    cands = db.execute('SELECT id, article, key_forms, ru, en FROM entry WHERE lemma = ? AND pos = ?', (r['lemma'], r['pos'])).fetchall()
    exact = [c[0] for c in cands if c[1:] == want]
    if exact:
        return exact                # identical duplicate entries all get the same content
    loose = [c[0] for c in cands if c[1:3] == want[:2]]     # glosses changed in a newer dictionary
    return loose if len(loose) == 1 else []


def apply(path):
    removed = read_removed()
    db = sqlite3.connect(path)
    for table in ('expression', 'example'):
        if 'ai' not in columns(db, table):
            db.execute('ALTER TABLE %s ADD COLUMN ai INTEGER NOT NULL DEFAULT 0' % table)
    have = columns(db, 'government')
    for col, kind in (('example_ru', 'TEXT'), ('example_en', 'TEXT'), ('ai', 'INTEGER NOT NULL DEFAULT 0')):
        if col not in have:
            db.execute('ALTER TABLE government ADD COLUMN %s %s' % (col, kind))
    db.execute('CREATE TABLE IF NOT EXISTS gloss_ai (entry_id INTEGER PRIMARY KEY, ru TEXT, en TEXT)')
    db.execute('CREATE TABLE IF NOT EXISTS government_none (entry_id INTEGER PRIMARY KEY)')
    db.execute('CREATE INDEX IF NOT EXISTS government_entry ON government(entry_id)')

    # remove what an earlier run added
    for table in ('expression', 'example'):
        db.execute('UPDATE %s SET ru = NULL WHERE ai & 1' % table)
        db.execute('UPDATE %s SET en = NULL WHERE ai & 2' % table)
        db.execute('UPDATE %s SET ai = 0 WHERE ai != 0' % table)
    db.execute('DELETE FROM government WHERE ai = 1')
    db.execute('UPDATE government SET example_ru = NULL, example_en = NULL, ai = 0 WHERE ai != 0')
    db.execute('DELETE FROM gloss_ai')
    db.execute('DELETE FROM government_none')

    stats = {}
    db.execute('CREATE TEMP TABLE t (de TEXT PRIMARY KEY, ru TEXT, en TEXT)')
    for table, name in (('expression', 'expressions.tsv'), ('example', 'examples.tsv')):
        db.execute('DELETE FROM t')
        db.executemany('INSERT OR REPLACE INTO t VALUES (?, ?, ?)', [(r['de'], r['ru'], r['en']) for r in rows(name)])
        a = db.execute('UPDATE %s SET ai = ai | 1, ru = (SELECT ru FROM t WHERE t.de = %s.de) WHERE ru IS NULL AND de IN (SELECT de FROM t)' % (table, table)).rowcount
        b = db.execute('UPDATE %s SET ai = ai | 2, en = (SELECT en FROM t WHERE t.de = %s.de) WHERE en IS NULL AND de IN (SELECT de FROM t)' % (table, table)).rowcount
        stats[table + ' translations, Russian / English'] = '%d / %d' % (a, b)
        if table == 'example':      # the examples of the Wiktionary government rows share the same translations
            n = db.execute('UPDATE government SET ai = 2, example_ru = (SELECT ru FROM t WHERE t.de = example_de), '
                           'example_en = (SELECT en FROM t WHERE t.de = example_de) WHERE example_de IN (SELECT de FROM t)').rowcount
            stats['government examples translated'] = n

    n = miss = 0
    for r in rows('glosses.tsv'):
        ids = entry_ids(db, r)
        miss += not ids
        for i in ids:
            ru, en = db.execute('SELECT ru, en FROM entry WHERE id = ?', (i,)).fetchone()
            db.execute('INSERT OR REPLACE INTO gloss_ai VALUES (?, ?, ?)', (i, None if ru else r['ru'], None if en else r['en']))
            n += 1
    stats['glosses'] = '%d (rows not matched: %d)' % (n, miss)

    n = miss = 0
    order = {}
    for r in rows('government.tsv'):
        if removed and sentence_hash(r['example_de']) in removed:
            continue
        ids = entry_ids(db, r)
        miss += not ids
        for i in ids:
            if i not in order and db.execute('SELECT 1 FROM government WHERE entry_id = ? AND ai != 1', (i,)).fetchone():
                continue                    # Wiktionary already has patterns for this entry
            order[i] = order.get(i, 0) + 1
            db.execute('INSERT INTO government (entry_id, ord, pattern, example_de, example_ru, example_en, ai) VALUES (?, ?, ?, ?, ?, ?, 1)',
                       (i, order[i], r['pattern'], r['example_de'], r['example_ru'], r['example_en']))
            n += 1
    stats['government patterns'] = '%d for %d entries (rows not matched: %d)' % (n, len(order), miss)

    n = 0
    for r in rows('government-none.tsv'):
        for i in entry_ids(db, r):
            if not db.execute('SELECT 1 FROM government WHERE entry_id = ?', (i,)).fetchone():
                db.execute('INSERT OR REPLACE INTO government_none VALUES (?)', (i,))
                n += 1
    stats['words marked as having no government'] = n

    db.execute('DROP TABLE t')
    db.execute("INSERT OR REPLACE INTO meta VALUES ('ai_data', ?)", ('; '.join('%s: %s' % kv for kv in stats.items()),))
    db.commit()
    db.close()
    print(path)
    for k, v in stats.items():
        print('  %-44s %s' % (k, v))


if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    for p in sys.argv[1:]:
        apply(p)
