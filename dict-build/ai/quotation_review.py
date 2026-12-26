#!/usr/bin/env python3
"""List the public rows of ai/examples.tsv and ai/government.tsv that may be quotations and are not decided yet.

Run before a release, from the repository root, with the dumps under dict-build/raw/:

    /usr/bin/python3 -I dict-build/ai/quotation_review.py

Each candidate gets a line: its SHA-256, the signs it shows and its text. Read each one and add it to
dict-build/quotations.tsv as `quotation` (ai/assemble.py then keeps its translations private) or `ordinary`, with a
short note. A decided row is not listed again. The signs only point to rows worth reading; none of them decides.

Signs:
  citation   a word or form of a citation: a newspaper, a page, a year, a Bible book, a verse slash
  end        a bracket at the end, words after a quotation, a name after a dash (sources_index._end)
  open       a German quotation mark that is never closed: Wiktextract cut a quotation of several lines
  continued  the German Wiktionary has the sentence with a second line or a credit (the extract's `translation`)
  inside     the sentence stands inside a longer quotation that Wiktionary credits
"""
import csv
import hashlib
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))  # trusted sibling modules under python -I
sys.path.insert(0, HERE)
from build_dict import SOURCES, clean, read_jsonl_gz  # noqa: E402
from sources_index import _end, read_quotations  # noqa: E402

csv.field_size_limit(10 ** 7)
GRAM = 5
CITATION = re.compile(
    r'Zeitung|Seite|Hrsg|Verlag|Gedicht|Lied|Roman|Bibel|Psalm|Mose|Matth|Markus|Lukas|Johannes|Korinther|Jesaja|'
    r'Sprüche|Offenbarung|Weisheit|Quelle|Zitat|Wikisource|Gutenberg|Schlager|Spiegel|FAZ|ZEIT|Tagesspiegel|'
    r'Kapitel|Akt\b|Szene|Vers\b|Strophe|Ausgabe|Nr\.|S\.\s?\d|\b1[4-9]\d\d\b|\b20[0-2]\d\b|\b\d+\s?[,.:]\s?\d+\b| / ')


def words(text):
    return re.findall(r'\w+', text.lower())


def grams(ws):
    return {' '.join(ws[i:i + GRAM]) for i in range(len(ws) - GRAM + 1)}


def public_rows():
    for name, column in (('examples.tsv', 'de'), ('government.tsv', 'example_de')):
        with open(os.path.join(HERE, name), encoding='utf-8', newline='') as f:
            for row in csv.DictReader(f, delimiter='\t', quoting=csv.QUOTE_NONE):
                if row.get(column):
                    yield row[column]


def main():
    reviewed = read_quotations(everything=True)
    rows = {}
    for text in public_rows():
        h = hashlib.sha256(text.encode('utf-8')).hexdigest()
        if h not in reviewed:
            rows[h] = text
    signs = {h: set() for h in rows}
    for h, t in rows.items():
        if CITATION.search(t):
            signs[h].add('citation')
        if _end(t):
            signs[h].add('end')
        if t.count('„') > t.count('“') + t.count('”'):
            signs[h].add('open')
    # The dumps: the German one's continued examples, and every credited quotation, matched by runs of five words.
    by_words = {}
    for h, t in rows.items():
        ws = words(t)
        if len(ws) >= GRAM:
            by_words[h] = (' '.join(ws), grams(ws))
    wanted = set().union(*(g for _, g in by_words.values())) if by_words else set()
    hits = {}
    continued = set()
    for source in SOURCES:
        if not source['key'].endswith('wikt'):
            continue
        for entry in read_jsonl_gz(os.path.join(HERE, '..', source['path'])):
            for sense in entry.get('senses') or ():
                for ex in sense.get('examples') or ():
                    text = clean(ex.get('text'))
                    if not text:
                        continue
                    if source['key'] == 'dewikt' and clean(ex.get('translation')):
                        continued.add(text)
                    if clean(ex.get('ref')) or ex.get('type') == 'quotation':
                        ws = words(text)
                        joined = ' '.join(ws)
                        for g in grams(ws) & wanted:
                            hits.setdefault(g, []).append(joined)
    for h, t in rows.items():
        if clean(t) in continued:
            signs[h].add('continued')
        if h in by_words:
            joined, gs = by_words[h]
            if any(joined in q and joined != q for g in gs for q in hits.get(g, ())):
                signs[h].add('inside')
    found = sorted((h for h in rows if signs[h]), key=lambda h: rows[h])
    for h in found:
        print('%s\t%s\t%s' % (h, ','.join(sorted(signs[h])), rows[h]))
    print('%d rows to read, of %d public rows not yet decided' % (len(found), len(rows)), file=sys.stderr)


if __name__ == '__main__':
    main()
