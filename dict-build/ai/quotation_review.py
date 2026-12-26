#!/usr/bin/env python3
"""List the public rows of ai/examples.tsv, ai/government.tsv and ai/expressions.tsv that may be quotations and that
nobody has decided on yet, with what points to it.

Run before a release, from the repository root, with the dumps under dict-build/raw/:

    /usr/bin/python3 -I dict-build/ai/quotation_review.py

Each candidate gets a line: its SHA-256, its file, the signs it shows and its text. Read each one and add it to
dict-build/quotations.tsv as `quotation` (ai/assemble.py then keeps its translations private) or `ordinary`, with the
signs it showed and a short note. A decided row comes back when it shows a sign it did not show then: new evidence.
A public row that is a quotation already (by Wiktionary's marks, the rules or the list) stops the run: run
ai/assemble.py again. The signs only point to rows worth reading; none of them decides, and an empty list means only
that no undecided row shows one.

Signs of a sentence (examples and government):
  citation   a word or form of a citation: a newspaper, a page, a year, a Bible book, a verse slash
  end        a bracket at the end, words after a quotation, a name after a dash (sources_index._end)
  open       a German quotation mark that is never closed: Wiktextract cut a quotation of several lines
  continued  the German Wiktionary gives the sentence a second line or a credit (the extract's `translation`)
  lines      Wiktionary has the sentence on several lines: verse
  literary   five words or more in a sense marked literary, poetic, archaic or obsolete
  religion   a sense of religion or Christianity
  quoted     in quotation marks, without a reference, where another example of the same sense has one: the
             reference may belong to both
  inside     the sentence stands inside a longer quotation that Wiktionary credits
  shared     seven words in a row in common with a quotation that Wiktionary credits
  named      Wiktionary's translation of it, or the model's, names a work or its kind: a poem, a song, the Bible
  embedded   a quotation in guillemets inside the sentence, after words that introduce it
  initials   two initials and a name: "A. B. Beispiel", "a. D. Beispiel"
Signs of an expression: citation, end, inside (of six words or more), named, and
  verse      a chapter and verse in a translation: "Galatians 6:2"
  person     the English translation names a person in brackets: "(Anna Beispiel)", for five words or more
  variant    four words in a row, or nearly all of it, in common with an expression kept private as a quotation
"""
import csv
import hashlib
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))  # trusted sibling modules under python -I
sys.path.insert(0, HERE)
from build_dict import SOURCES, clean, norm_de, read_jsonl_gz  # noqa: E402
from sources_index import _end, quote_path, read_verdicts, read_wikitext_citations, sentence_hash  # noqa: E402
import difflib  # noqa: E402
import assemble  # noqa: E402

csv.field_size_limit(10 ** 7)
GRAM, SHARED = 5, 7
CITATION = re.compile(
    r'Zeitung|Seite|Hrsg|Verlag|Gedicht|Lied|Roman|Bibel|Psalm|Mose|Matth|Markus|Lukas|Johannes|Korinther|Jesaja|'
    r'Sprüche|Offenbarung|Weisheit|Quelle|Zitat|Wikisource|Gutenberg|Schlager|Spiegel|FAZ|ZEIT|Tagesspiegel|'
    r'Kapitel|Akt\b|Szene|Vers\b|Strophe|Ausgabe|Nr\.|S\.\s?\d|\b1[4-9]\d\d\b|\b20[0-2]\d\b|\b\d+\s?[,.:]\s?\d+\b| / ')
NAMED = re.compile(
    r'(?i)\b(?:poem|poetry|verses?|songs?|lyrics?|hymn|rhyme|nursery|ballad|psalm|prayer|bible|biblical|gospel|'
    r'scripture|commandment|quot(?:e|ed|es|ation)|shakespeare|goethe|schiller|heine|brecht|busch|luther|faust|hamlet|'
    r'opera|anthem|carol|liturgy|liturgical|catechism)\b|'
    r'(?:\bстих(?:и|а|ов|ах|отворени\w*)?\b|\bпесн[яиюеё]\w*|\bгимн(?:а|у|ом|е|ы|ов)?\b|\bбаллад\w*|\bпсал\w*|'
    r'\bмолитв\w*|\bбибли(?:я|и|ю|ей|йск\w*)\b|\bевангели\w*|\bзаповед\w*|\bцитат\w*|\bг[её]те\b|\bшиллер\w*|'
    r'\bгейне\b|\bбрехт\w*|\bлютер\w*|\bфауст\w*|\bгамлет\w*|\bколыбельн\w*|\bсчиталк\w*|\bлитурги\w*|'
    r'\bкатехизис\w*)')
VERSE = re.compile(r'\b[A-ZÄÖÜ][a-zäöü]+\.?\s\d+\s?:\s?\d+|\b\d\s?[A-Z][a-z]+\.?\s\d+:\d+')
PERSON = re.compile(r'\((?:[A-ZÄÖÜ][a-zäöüß]+\s){1,2}(?:(?:von|van|de|der)\s)?[A-ZÄÖÜ][a-zäöüß]+\)')
EMBEDDED = re.compile(r'\S.*?[»«][^»«]{12,}[«»]')
INITIALS = re.compile(r'\b[A-Za-zÄÖÜ]\.\s?[A-ZÄÖÜ]\.\s?(?:von\s)?[A-ZÄÖÜ][a-zäöüß]{2,}')
LITERARY = {'literary', 'poetic', 'archaic', 'obsolete'}
RELIGION = {'religion', 'christianity', 'Christianity', 'theology', 'biblical'}
SENTENCE_SIGNS = ('citation', 'end', 'open', 'continued', 'lines', 'literary', 'religion', 'quoted', 'inside',
                  'shared', 'named', 'embedded', 'initials')
EXPRESSION_SIGNS = ('citation', 'end', 'inside', 'named', 'verse', 'person', 'variant')


def private_quotations():
    """The expressions kept private as quotations (private/dict-build/ai/expressions-quotes.tsv), or none."""
    path = quote_path('expressions-quotes.tsv')
    if not os.path.exists(path):
        print('note: no expressions-quotes.tsv, so no variant is looked for', file=sys.stderr)
        return []
    with open(path, encoding='utf-8', newline='') as f:
        return [r['de'] for r in csv.DictReader(f, delimiter='\t', quoting=csv.QUOTE_NONE) if r.get('de')]


def words(text):
    return re.findall(r'\w+', text.lower())


def grams(ws, n=GRAM):
    return {' '.join(ws[i:i + n]) for i in range(len(ws) - n + 1)}


def public_rows():
    """(file, kind, German text, model translations) of every public row."""
    for name, kind, de, ru, en in (('examples.tsv', 'example', 'de', 'ru', 'en'),
                                   ('government.tsv', 'example', 'example_de', 'example_ru', 'example_en'),
                                   ('expressions.tsv', 'expression', 'de', 'ru', 'en')):
        with open(os.path.join(HERE, name), encoding='utf-8', newline='') as f:
            for row in csv.DictReader(f, delimiter='\t', quoting=csv.QUOTE_NONE):
                if row.get(de):
                    yield name, kind, row[de], (row.get(ru) or '') + ' ' + (row.get(en) or '')


def collect():
    """Every public row with its signs, and the keys of the sentences Wiktionary credits (assemble.quotation_keys)."""
    rows = {}
    for name, kind, text, model in public_rows():
        h = hashlib.sha256(text.encode('utf-8')).hexdigest()
        rows.setdefault(h, (name, kind, text, set()))[3].add(model)
    signs = {h: set() for h in rows}
    by_clean = {}
    for h, (_, kind, text, model) in rows.items():
        by_clean.setdefault(clean(text), []).append(h)
        if CITATION.search(text):
            signs[h].add('citation')
        if _end(text):
            signs[h].add('end')
        if kind == 'example' and text.count('„') > text.count('“') + text.count('”'):
            signs[h].add('open')
        if any(NAMED.search(m) for m in model):
            signs[h].add('named')
        if kind == 'example':
            if EMBEDDED.match(text):
                signs[h].add('embedded')
            if INITIALS.search(text):
                signs[h].add('initials')
        else:
            if any(VERSE.search(m) for m in model):
                signs[h].add('verse')
            if len(text.split()) >= 5 and any(PERSON.search(m) for m in model):
                signs[h].add('person')
    private = [words(t) for t in private_quotations()]
    private4 = set().union(*(grams(ws, 4) for ws in private if len(ws) >= 5)) if private else set()
    by_length = {}
    for ws in private:
        by_length.setdefault(len(ws), []).append(' '.join(ws))
    for h, (_, kind, text, _) in rows.items():
        ws = words(text)
        if kind != 'expression' or len(ws) < 3:
            continue
        joined = ' '.join(ws)
        close = (q for n in range(len(ws) - 2, len(ws) + 3) for q in by_length.get(n, ()))
        if (len(ws) >= 5 and grams(ws, 4) & private4) or any(
                difflib.SequenceMatcher(None, joined, q).ratio() >= 0.85 for q in close):
            signs[h].add('variant')
    gram_rows = {}
    for h, (_, kind, text, _) in rows.items():
        ws = words(text)
        if len(ws) >= GRAM and (kind == 'example' or len(ws) >= 6):
            gram_rows[h] = (' '.join(ws), grams(ws), grams(ws, SHARED))
    wanted = set().union(*(g for _, g, _ in gram_rows.values())) if gram_rows else set()
    hits, keys, cited = {}, set(), read_wikitext_citations()
    for source in SOURCES:
        if not source['key'].endswith('wikt'):
            continue
        for entry in read_jsonl_gz(os.path.join(HERE, '..', source['path'])):
            for sense in entry.get('senses') or ():
                examples = sense.get('examples') or ()
                tags = set(sense.get('tags') or ()) | set(sense.get('raw_tags') or ())
                topics = set(sense.get('topics') or ())
                referenced = any(clean(ex.get('ref')) or sentence_hash(clean(ex.get('text'))) in cited
                                 for ex in examples)
                for ex in examples:
                    raw = ex.get('text') or ''
                    text = clean(raw)
                    if not text:
                        continue
                    credited = assemble.credited(ex, cited)
                    if credited:
                        keys.add(norm_de(text))   # what assemble.quotation_keys() collects
                        ws = words(text)
                        joined = ' '.join(ws)
                        for g in grams(ws) & wanted:
                            hits.setdefault(g, set()).add(joined)
                    found = by_clean.get(text)
                    if not found:
                        continue
                    translation = clean(ex.get('translation') or ex.get('english'))
                    for h in found:
                        if translation and NAMED.search(translation):
                            signs[h].add('named')
                        if rows[h][1] != 'example':
                            continue
                        if source['key'] == 'dewikt' and translation:
                            signs[h].add('continued')
                        if '\n' in raw.strip():
                            signs[h].add('lines')
                        if tags & LITERARY and len(text.split()) >= 5:
                            signs[h].add('literary')
                        if topics & RELIGION:
                            signs[h].add('religion')
                        if referenced and not credited and text[:1] in '„»"':
                            signs[h].add('quoted')
    for h, (joined, gs, gs7) in gram_rows.items():
        near = set().union(*(hits.get(g, ()) for g in gs))
        if any(joined in q and joined != q for q in near):
            signs[h].add('inside')
        elif rows[h][1] == 'example' and any(gs7 & grams(q.split(), SHARED) for q in near if q != joined):
            signs[h].add('shared')
    return rows, signs, keys


def main():
    verdicts = read_verdicts()   # sha256 -> (verdict, signs)
    rows, signs, keys = collect()
    # A public row that is a quotation already: the split is out of date, or the list was not applied.
    stale = [h for h, (_, _, text, _) in rows.items() if assemble.is_quotation(text, keys)]
    if stale:
        for h in stale:
            print('%s\t%s\tQUOTATION ALREADY\t%s' % (h, rows[h][0], rows[h][2]))
        sys.exit('%d public rows are quotations already: run ai/assemble.py again' % len(stale))
    found = []
    for h, (name, kind, text, _) in rows.items():
        allowed = SENTENCE_SIGNS if kind == 'example' else EXPRESSION_SIGNS
        shown = {s for s in signs[h] if s in allowed}
        decided = verdicts.get(h)
        if shown and (decided is None or shown - decided[1]):
            found.append((name, text, h, shown, decided))
    found.sort()
    for name, text, h, shown, decided in found:
        again = ' (decided %s with %s)' % (decided[0], ','.join(sorted(decided[1])) or 'no sign') if decided else ''
        print('%s\t%s\t%s%s\t%s' % (h, name, ','.join(sorted(shown)), again, text))
    print('%d rows to read, of %d public rows' % (len(found), len(rows)), file=sys.stderr)


if __name__ == '__main__':
    main()
