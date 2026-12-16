#!/usr/bin/env python3
"""Writes the list of short spellings of frequent words into the dictionary.

Creates the table `frequent_norm(norm, rank)`: every normalised form, 2 to 10 letters, of the words that have a
frequency rank, with the best rank among the words sharing that spelling. The app compares a mistyped short word with
this list directly, because its trigram index cannot find a short word whose typo sits in the middle
("henen" shares no trigram with "heben" or "haben"). Computing the list on the phone took over a second.

Usage: python3 -I apply_frequent_norms.py <dict.sqlite> [more.sqlite ...]
"""
import sqlite3, sys


def apply(path):
    db = sqlite3.connect(path)
    db.execute('DROP TABLE IF EXISTS frequent_norm')
    db.execute("""
        CREATE TABLE frequent_norm AS
        SELECT f.norm AS norm, MIN(e.freq_rank) AS rank
        FROM entry e CROSS JOIN form f ON f.entry_id = e.id
        WHERE e.freq_rank IS NOT NULL AND length(f.norm) BETWEEN 2 AND 10 AND instr(f.norm, ' ') = 0
        GROUP BY f.norm
    """)
    db.commit()
    n = db.execute('SELECT count(*) FROM frequent_norm').fetchone()[0]
    db.close()
    print('%s: frequent_norm, %d spellings' % (path, n))


if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    for p in sys.argv[1:]:
        apply(p)
