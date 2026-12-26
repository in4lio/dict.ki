#!/usr/bin/env python3
"""References the German extract lost, read from the wikitext of the German Wiktionary.

The extract renders the reference of an example with Wiktextract, which cannot expand some templates: for
{{Internetquelle}} it keeps only "Fehlender Parameter (Hilfe) Abgerufen am …", and some references it drops. The
page itself still names the author, the title, the work and the address. This script reads the pages-articles dump
of the German Wiktionary, finds each example line of a German section whose reference the extract lost, and writes
the reference as text, built from the template's parameters the way the page shows it:

    /usr/bin/python3 -I dict-build/wikitext_references.py

It writes dict-build/raw/dewiktionary-dump/references.tsv: the SHA-256 of the sentence as the extract gives it, the
page, and the reference. The build takes a reference from there only for a sentence that has none, after the
reviewed lists (sources_index.index_reference). A template it does not know is left out and counted.
"""
import bz2
import csv
import collections
import gzip
import hashlib
import html
import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from build_dict import SOURCES, clean          # noqa: E402
from sources_index import clean_reference      # noqa: E402

DUMP = HERE / 'raw/dewiktionary-dump/dewiktionary-20261201-pages-articles.xml.bz2'
OUT = HERE / 'raw/dewiktionary-dump/references.tsv'
MONTHS = ('Januar', 'Februar', 'März', 'April', 'Mai', 'Juni', 'Juli', 'August', 'September', 'Oktober',
          'November', 'Dezember')
REF = re.compile(r'<ref(?:\s+name\s*=\s*"?([^">/]+?)"?)?\s*>(.*?)</ref>|<ref\s+name\s*=\s*"?([^">/]+?)"?\s*/>', re.S)


def words(text):
    return tuple(re.findall(r'\w+', text.lower()))


def split_params(body):
    """{name: value} and the positional values of a template's body, nested templates and links kept whole."""
    parts, depth, cur = [], 0, ''
    i = 0
    while i < len(body):
        two = body[i:i + 2]
        if two in ('{{', '[['):
            depth += 1
            cur += two
            i += 2
            continue
        if two in ('}}', ']]') and depth:
            depth -= 1
            cur += two
            i += 2
            continue
        if body[i] == '|' and not depth:
            parts.append(cur)
            cur = ''
        else:
            cur += body[i]
        i += 1
    parts.append(cur)
    named, positional = {}, []
    for p in parts:
        m = re.match(r'\s*([\w -]+?)\s*=(.*)', p, re.S)
        if m:
            named[m.group(1).strip().lower()] = m.group(2).strip()
        else:
            positional.append(p.strip())
    return named, positional


def plain(text):
    """Wikitext as the page reads: links as their text, no markup, entities decoded."""
    t = re.sub(r'<!--.*?-->', '', text, flags=re.S)
    t = re.sub(r'<br\s*/?>', ' ', t)
    t = re.sub(r'<[^>]+>', '', t)
    t = re.sub(r'\[\[(?:[^|\]]*\|)?([^\]]*)\]\]', r'\1', t)
    t = re.sub(r'\[(https?://\S+)\s+([^\]]+)\]', r'\2', t)
    t = re.sub(r'\[(https?://[^\s\]]+)\]', r'\1', t)
    t = t.replace("'''", '').replace("''", '')
    return re.sub(r'\s+', ' ', html.unescape(t)).strip()


def date(value):
    """"2013-12-27" as the page shows it, "27. Dezember 2013"; anything else as written."""
    m = re.fullmatch(r'(\d{4})-(\d{1,2})(?:-(\d{1,2}))?', value.strip())
    if not m or not 1 <= int(m.group(2)) <= 12:
        return value.strip()
    month = MONTHS[int(m.group(2)) - 1]
    return ('%d. %s %s' % (int(m.group(3)), month, m.group(1))) if m.group(3) else '%s %s' % (month, m.group(1))


def sentence(text):
    """A piece that ends as a sentence: a full stop added unless it ends with one already."""
    text = text.strip()
    return text if not text or text[-1] in '.!?…' else text + '.'


def day_month_year(p):
    day, month, year = p.get('tag', '').rstrip('.'), p.get('monat', ''), p.get('jahr', '')
    if month.isdigit() and 1 <= int(month) <= 12:
        month = MONTHS[int(month) - 1]
    return ' '.join(x for x in ((day + '.') if day else '', month, year) if x)


def first(p, *names):
    return next((plain(p[n]) for n in names if p.get(n)), '')


def render(name, body):
    """The reference a template gives, or None for a template this script does not know."""
    p, pos = split_params(body)
    name = name.strip()
    author = first(p, 'autor', 'auor', 'aautor', 'author')
    title = first(p, 'titel', 'title')
    url = first(p, 'url', 'online')
    accessed = date(first(p, 'zugriff', 'abruf'))
    if name == 'Internetquelle':
        head = sentence('%s: %s' % (author, title) if author else title)
        if p.get('titelerg'):
            head += ' ' + sentence(plain(p['titelerg']))
        out = [head]
        if p.get('werk'):
            out.append(sentence('In: ' + plain(p['werk'])))
        tail = ', '.join(x for x in (first(p, 'hrsg'), date(first(p, 'datum')),
                                     ('Seite ' + first(p, 'seiten')) if p.get('seiten') else '') if x)
        if tail:
            out.append(sentence(tail))
        if url:
            out.append(url + (', abgerufen am ' + accessed + '.' if accessed else ''))
        elif accessed:
            out.append('Abgerufen am %s.' % accessed)
        return ' '.join(x for x in out if x) if title or url else None
    if name == 'Literatur':
        out = [sentence('%s: %s' % (author, title) if author else title)]
        if p.get('titelerg'):
            out.append(sentence(plain(p['titelerg'])))
        if p.get('sammelwerk'):
            editors = first(p, 'hrsg')
            out.append(sentence('In: ' + ('%s (Hrsg.): ' % editors if editors else '') + plain(p['sammelwerk'])))
        for key, label in (('band', 'Band '), ('auflage', '')):
            if p.get(key):
                value = plain(p[key])
                out.append(sentence(label + value if label and value.isdigit() else value))
        place = ' '.join(x for x in (first(p, 'ort'), first(p, 'jahr')) if x)
        tail = ', '.join(x for x in (first(p, 'verlag'), place,
                                     ('ISBN ' + first(p, 'isbn')) if p.get('isbn') else '',
                                     ('Seite ' + first(p, 'seiten')) if p.get('seiten') else '') if x)
        if tail:
            out.append(sentence(tail))
        if url.startswith('http'):
            out.append(url)
        return ' '.join(x for x in out if x) if title else None
    if name == 'Wikipedia':
        article = plain(pos[0]) if pos and pos[0] else ''
        return 'Wikipedia-Artikel „%s“' % article if article else None
    if name.startswith('Per-'):
        head = sentence('%s: %s' % (author, title) if author else title)
        out = [head, sentence('In: ' + name[4:].strip())]
        when = day_month_year(p) or date(first(p, 'datum'))
        if when:
            out.append(sentence(when))
        if url.startswith('http'):
            out.append(url + (', abgerufen am ' + accessed + '.' if accessed else ''))
        return ' '.join(x for x in out if x) if title else None
    if name.startswith('Ref-'):
        topic = title or (plain(pos[0]) if pos and pos[0] else '')
        return '%s: „%s“' % (name[4:].strip(), topic) if topic else None
    if name == 'GBS':   # a Google Books link: the book and the page, never a search the editor ran
        book = pos[0] if pos and re.fullmatch(r'[\w-]+', pos[0]) else ''
        page = pos[1] if len(pos) > 1 and re.fullmatch(r'P[AT]\d+|\d+', pos[1]) else ''
        if page.isdigit():
            page = 'PA' + page
        return ('https://books.google.de/books?id=%s' % book + ('&pg=%s' % page if page else '')) if book else None
    if name == 'DiB-Projekt Gutenberg-DE':
        out = [sentence('%s: %s' % (author, title) if author else title)]
        for key in ('band', 'kapitel'):
            if p.get(key):
                out.append(sentence(plain(p[key])))
        out.append('Projekt Gutenberg-DE' + (' ' + url if url.startswith('http') else '') + '.')
        return ' '.join(out) if title else None
    if name.startswith('Lit-'):   # a work cited often, named by the template; its page or column if given
        where = first(p, 'seite', 'seiten', 'spalte') or (plain(pos[0]) if pos and pos[0] else '')
        return sentence(name[4:].strip() + (', Seite ' + where if where and where[:1].isdigit() else ''))
    return None


def reference(wikitext, unknown):
    """A reference's wikitext as text: its templates rendered, the words around them kept."""
    failed = False

    def one(m):
        nonlocal failed
        name, _, body = m.group(1).partition('|')
        text = render(name, body)
        if text is None:
            unknown[name.strip()] += 1
            failed = True
            return ''
        return text

    t = re.sub(r'<!--.*?(?:-->|$)', '', wikitext, flags=re.S)   # a comment, also one the reference leaves open
    for _ in range(3):   # innermost first: a template inside a parameter
        t = re.sub(r'\{\{([^{}]*)\}\}', one, t)
    if '{{' in t or '}}' in t:   # a template this reading cannot take apart, such as one with braces in a value
        unknown['(not parsed)'] += 1
        return None
    t = plain(t)
    t = re.sub(r'(?<!\.)\.\.(?!\.)', '.', t)    # "Seite 658." and the stop after the template
    t = re.sub(r'\s*<\s*$', '', t)                 # the start of a tag the line breaks off
    return None if failed or not t else clean_reference(t)


def example_lines(text):
    """(text, [reference wikitext]) of every example line of the German sections of a page."""
    named = {m.group(1).strip(): m.group(2) for m in REF.finditer(text) if m.group(1) and m.group(2)}
    for section in re.split(r'\n== ', text):
        if '{{Sprache|Deutsch}}' not in section.split('\n', 1)[0]:
            continue
        for block in re.findall(r'\{\{Beispiele\}\}\n(.*?)(?=\n\{\{|\n=|$)', section, re.S):
            for line in block.split('\n'):
                if not line.startswith(':'):
                    continue
                refs = [m.group(2) if m.group(2) is not None else named.get((m.group(3) or '').strip(), '')
                        for m in REF.finditer(line)]
                body = re.sub(r'^:\[[^\]]*\]\s*', '', line)
                body = REF.sub(' ', body)
                body = re.sub(r'\{\{[^{}]*\}\}', ' ', body)
                yield plain(body), [r for r in refs if r.strip()]


def main():
    extract = next(s for s in SOURCES if s['key'] == 'dewikt')
    lost = {}   # (page, words) -> the sentence as the extract gives it, for sentences with no usable reference
    with gzip.open(HERE / extract['path'], 'rt', encoding='utf-8') as f:
        for line in f:
            o = json.loads(line)
            for s in o.get('senses') or ():
                for e in s.get('examples') or ():
                    t = clean(e.get('text'))
                    if t and not clean_reference(clean(e.get('ref')) or None):
                        lost[(o['word'], words(t))] = t
    rows, unknown, counts = {}, collections.Counter(), collections.Counter()
    with bz2.open(DUMP, 'rb') as f:
        for _, el in ET.iterparse(f):
            if not el.tag.endswith('}page'):
                continue
            ns = el.tag[:-4]
            title, text = el.findtext(ns + 'title'), el.findtext('.//' + ns + 'text') or ''
            if el.findtext(ns + 'ns') == '0' and '{{Sprache|Deutsch}}' in text:
                for body, refs in example_lines(text):
                    t = lost.get((title, words(body)))
                    if not t or not refs:
                        continue
                    ref = reference(refs[0], unknown)
                    counts['rendered' if ref else 'left out'] += 1
                    if ref:
                        rows.setdefault(hashlib.sha256(t.encode('utf-8')).hexdigest(), (title, ref))
            el.clear()
    with open(OUT, 'w', encoding='utf-8', newline='') as f:
        w = csv.writer(f, delimiter='\t', lineterminator='\n', quoting=csv.QUOTE_NONE, quotechar=None)
        w.writerow(('sha256', 'page', 'reference'))
        for h in sorted(rows):
            w.writerow((h,) + rows[h])
    print('%s: %d references; %s; templates left out: %s' % (OUT.name, len(rows), dict(counts),
                                                             ', '.join('%s %d' % kv for kv in unknown.most_common(8))))


if __name__ == '__main__':
    main()
