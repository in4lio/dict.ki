#!/usr/bin/env python3
"""Writes the editorial order of same-spelling words into the dictionary.

Reads homonym-order.tsv (next to this script) and creates the table `homonym_main` in the SQLite dictionary:
one row per group of entries that share spelling and part of speech, naming the entry shown first.
Entries are named by their fields, not by id, because ids change when the dictionary is rebuilt.

Usage: python3 -I apply_homonym_order.py <dict.sqlite> [more.sqlite ...]
"""
import csv, os, sqlite3, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ORDER = os.path.join(HERE, 'homonym-order.tsv')
USABLE = "freq_rank IS NOT NULL AND (ru IS NOT NULL OR en IS NOT NULL)"


def apply(path):
    rows = list(csv.DictReader(open(ORDER, encoding='utf-8'), delimiter='\t'))
    db = sqlite3.connect(path)
    db.execute('DROP TABLE IF EXISTS homonym_main')
    db.execute('CREATE TABLE homonym_main (entry_id INTEGER PRIMARY KEY, sure INTEGER NOT NULL)')
    done, missing = 0, []
    for r in rows:
        cands = db.execute(f"SELECT id, article, key_forms, ru, en FROM entry WHERE lemma = ? AND pos = ? AND {USABLE}",
                           (r['lemma'], r['pos'])).fetchall()
        want = tuple(r[k] or None for k in ('article', 'key_forms', 'ru', 'en'))
        hit = sorted(c for c in cands if c[1:] == want)[:1]    # several identical entries: any of them will do
        if not hit:             # glosses may have changed in a newer dictionary: fall back to article and key forms
            hit = [c for c in cands if c[1:3] == want[:2]]
        if len(hit) != 1 or len(cands) < 2:
            missing.append('%s (%s)' % (r['lemma'], r['pos']))
            continue
        db.execute('INSERT OR REPLACE INTO homonym_main VALUES (?, ?)', (hit[0][0], 1 if r['sure'] == 'sure' else 0))
        done += 1
    db.execute("INSERT OR REPLACE INTO meta VALUES ('homonym_order', ?)", ('%d groups' % done,))
    db.commit()
    db.close()
    print('%s: %d of %d groups written' % (path, done, len(rows)))
    if missing:
        print('  not matched: ' + ', '.join(missing[:40]) + (' …' if len(missing) > 40 else ''))
    return not missing


if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    ok = all([apply(p) for p in sys.argv[1:]])
    sys.exit(0 if ok else 1)
