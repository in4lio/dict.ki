#!/usr/bin/env python3
"""References the German extract lost, read from the wikitext of the German Wiktionary.

The extract renders the reference of an example with Wiktextract, which cannot expand some templates: for
{{Internetquelle}} it keeps "Fehlender Parameter (Hilfe)" and what it could fill, an access date or an author. Other
references it drops: one that repeats an earlier one by its name, one written over several lines, one that follows
the last line of a verse. Of several references after a sentence it keeps the last, which may be a note on a word
while the one before it names the book. Of a link it keeps the words and not the address: "Internet-Beleg",
"(Stabilversion)". The page itself still names the author, the title, the work and the address. This script reads
the pages-articles dump of the German Wiktionary, finds each example line of a German section whose reference the
extract lost, damaged or gives in part, and writes the reference as text, the way the page shows it:

    /usr/bin/python3 -I dict-build/wikitext_references.py

The templates are the page's own, read from the same dump and expanded as MediaWiki does (wikitext_templates.py): a
field is shown when the template shows it, under the name the template gives it. After the text come the addresses
its links lead to, which a page shows only as links.

It writes dict-build/raw/dewiktionary-dump/references.tsv: the SHA-256 of the sentence as the extract gives it, the
page, and the reference. The reference is "-" where the page cites a source that this reading does not write: a
template it does not know, or one the page itself shows with an error, where a piece would read as the whole. Such a
sentence is a quotation all the same (ai/assemble.py). The build takes a reference from there only for a sentence
of that page (sources_index.index_reference).

Where a page gives the same sentence twice with different references, the script prints both: nothing but a reader
can tell which of them the dictionary's sentence is.
"""
import bz2
import csv
import collections
import difflib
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
from build_dict import SOURCES, clean                      # noqa: E402
from sources_index import WIKITEXT_DUMP as DUMP, WIKITEXT_REFERENCES as OUT, clean_reference, is_damaged  # noqa: E402
from wikitext_templates import Expander, Unknown           # noqa: E402

# <ref>…</ref>, also over several lines, never across the start of another one; and <ref name="…" />.
REF = re.compile(r'<ref(\s[^>]*?)?\s*(?:/>|>((?:(?!<ref[\s>]).)*?)</ref\s*>)', re.S | re.I)
# The name as far as its quotation mark, or the end of the tag where the mark is missing: name="Bericht 2020>.
_REF_NAME = re.compile(r'''\bname\s*=\s*["']?([^"'>/]+)''', re.I)
# A heading inside an entry: "{{Beispiele}}", "==== {{Übersetzungen}} ====".
_HEADING = re.compile(r'\s*(?:\{\{[^{}|]+\}\}|=+.*=+)\s*')
# After the last source of a line only marks may follow, no more words of the sentence.
_ONLY_MARKS = re.compile(r'''[\s.,;:!?…"'“”„«»‘’)\]–—-]*''')
_DEPTH = re.compile(r':*')               # how deep a line of a list stands
_NUMBERED = re.compile(r':+\s*\[[^\]]*\]')   # a line that begins an example: ":[1] …"
_HIDDEN = re.compile(r'<span[^>]*display:\s*none[^>]*>.*?</span>', re.S)
# What a page prints in red where a template or a calculation fails, with its link to the help page.
_ERROR = re.compile(r'<(span|strong) class="error">.*?</\1>(?:(?:\s|&#32;|&nbsp;)*\(\[\[Vorlage:[^\]|]*\|Hilfe\]\]\))?',
                    re.S)
# Marks for editors and for the eye: a red star where an address has moved, the arrow to Wikipedia after a name.
_MARKER = re.compile(r'<span style="color:red">\*</span>|(?:&nbsp;|\s)*\[\[[^\]|]*\|<sup>[^<]*</sup>\]\]')
_SUPERSCRIPT = str.maketrans('0123456789', '⁰¹²³⁴⁵⁶⁷⁸⁹')
_NO_PAGE = re.compile(r'\[\[\s*(?:Kategorie|Category|Datei|File|Bild|Image)\s*:[^\]]*\]\]', re.I)
_LINK = re.compile(r'\[\[([^\[\]|]*)(?:\|((?:[^\]]|\](?!\]))*))?\]\]')   # a label may hold "F[ranz]"
_EXTERNAL = re.compile(r'\[((?:https?:|ftp:)?//[^\s\]]+)(?:\s+([^\]]*))?\]')
# A link to one version of a page of a sister project: "w:Spezial:Permanenter Link/123", "w:en:Special:Permalink/123",
# also to a section of it: "w:Spezial:Permanenter Link/123#Geschichte".
_PERMALINK = re.compile(r':?(w|s|b|q|n|v|voy):(?:([a-z-]{2,12}):)?((?:Spezial:Permanenter Link|Special:Permalink)/\d+)'
                        r'(#.+)?')
_PROJECTS = {'w': 'wikipedia', 's': 'wikisource', 'b': 'wikibooks', 'q': 'wikiquote', 'n': 'wikinews',
             'v': 'wikiversity', 'voy': 'wikivoyage'}
# What the extract shows of such a link: the words, without the address of the version.
_VERSION = re.compile(r'\(Stabilversion\)')
_VERSION_ADDRESS = re.compile(r'Permanenter_Link/|Permalink/|[?&]oldid=')
_ENTITY = re.compile(r'&(?:#\d+|#[xX][0-9A-Fa-f]+|[A-Za-z][A-Za-z0-9]*);')
# A catalogue looked up by a number the text shows already ("ISSN 0044-2070"): its address adds nothing.
_CATALOGUES = re.compile(r'(?:https?:)?//(?:zdb-katalog\.de|d-nb\.info|portal\.dnb\.de|(?:dx\.)?doi\.org)/')


# How alike the words of a sentence and of a line are for the line to be that sentence, and how unlike the next
# line has to be: 1 is the same words in the same order.
LIKE, UNLIKE = 0.85, 0.7


def words(text):
    return tuple(re.findall(r'\w+', text.lower()))


def ref_name(m):
    """The name of a reference a REF match found, or ''."""
    name = _REF_NAME.search(m.group(1) or '')
    return ' '.join(name.group(1).split()) if name else ''


def decoded(text):
    """Character references as MediaWiki reads them: only one that ends with its semicolon. A browser's lenient
    reading would turn "&param=", "&region=", "&section=" of an address into "¶m=", "®ion=", "§ion="."""
    return _ENTITY.sub(lambda m: html.unescape(m.group()), text)


def plain(text):
    """Wikitext as the page reads: links as their text, no markup, entities decoded."""
    return page_text(text)[0]


def unmarked(line):
    """A line without the apostrophes that mark italic and bold, as MediaWiki reads them (Parser::doQuotes). Of four
    the first is text. Where one bold mark and one italic mark are left without a partner, a bold mark is an
    apostrophe beside an italic one: a title in italics that begins or ends with an apostrophe, as "'s Lied" does,
    keeps it."""
    pieces = re.split(r"(''+)", line)
    bold = italic = 0
    for i in range(1, len(pieces), 2):
        n = len(pieces[i])
        if n == 4 or n > 5:
            pieces[i - 1] += "'" * (1 if n == 4 else n - 5)
            n = 3 if n == 4 else 5
            pieces[i] = "'" * n
        italic += n in (2, 5)
        bold += n in (3, 5)
    if bold % 2 and italic % 2:
        # The one after a word of one letter, else after a longer word, else after a space: MediaWiki's order.
        single = multi = space = None
        for i in range(1, len(pieces), 2):
            if len(pieces[i]) == 3:
                before = pieces[i - 1]
                if before[-1:] == ' ':
                    space = space or i
                elif before[-2:-1] == ' ':
                    single = i
                    break
                else:
                    multi = multi or i
        pieces[(single or multi or space) - 1] += "'"
    return ''.join(pieces[::2])


def page_text(wikitext):
    """Expanded wikitext as the page reads, and the addresses its links lead to: (text, [address]). A link shows its
    text; one written "URL" stands for its address, so the address is written there; a bare link is its address."""
    addresses = []

    def internal(m):
        target, label = m.group(1).strip(), m.group(2)
        version = _PERMALINK.fullmatch(target)
        if version:
            project, language, title, section = version.groups()
            addresses.append('https://%s.%s.org/wiki/%s' % (language or 'de', _PROJECTS[project],
                                                             (title + (section or '')).strip().replace(' ', '_')))
        return label if label is not None else target.lstrip(':')

    def external(m):
        address, label = m.group(1), (m.group(2) or '').strip()
        if address.startswith('//'):
            address = 'https:' + address
        if not label or label == 'URL':
            return address   # its entities are read with those of the text, once
        address = decoded(address)
        if not _CATALOGUES.match(address):
            addresses.append(address)
        return label

    t = re.sub(r'<!--.*?(?:-->|\Z)', '', wikitext, flags=re.S)
    t = _MARKER.sub('', _ERROR.sub(' ', _HIDDEN.sub('', t)))
    t = re.sub(r'<br\s*/?>', ' ', t)
    t = re.sub(r'<sup>(\d+)</sup>', lambda m: m.group(1).translate(_SUPERSCRIPT), t)   # the edition: "²1960"
    t = re.sub(r'</?[A-Za-z][^<>]*>', '', t)   # tags; ">Wort<" is the page's own way to quote
    t = _LINK.sub(internal, _NO_PAGE.sub('', t))
    t = _EXTERNAL.sub(external, t)
    t = '\n'.join(unmarked(line) for line in t.split('\n'))
    return ' '.join(decoded(t).split()), addresses


def reference(wikitext, page, expander, unknown):
    """A reference's wikitext as the text of a reference, or None: its templates expanded, the words around them
    kept, the addresses of its links after it."""
    try:
        expanded = expander.expand(wikitext, page)
        if _ERROR.search(expanded):
            # The page prints an error there: what the template still shows is a piece of a reference.
            unknown['(an error on the page)'] += 1
            return None
        text, addresses = page_text(expanded)
    except Unknown as exc:
        unknown[str(exc)] += 1
        return None
    except RecursionError:
        unknown['(too deep)'] += 1
        return None
    text = re.sub(r'(?<!\.)\.\.(?!\.)', '.', text)    # "Seite 658." and the stop after the template
    text = re.sub(r'([?!])\.(?=\s|$)', r'\1', text)      # a title's own mark and the stop the template adds
    text = re.sub(r'\s+([.,;])(?=\s|$)', r'\1', text)   # the space a hidden piece of the template leaves
    text = re.sub(r'\s*<\s*$', '', text)               # the start of a tag the line breaks off
    text = re.sub(r'„\s*([^„“]*?)\s*“', r'„\1“', text)   # "{{Wikipedia|Die Reise |oldid=1}}": „Die Reise “
    return clean_reference(clean(' '.join([text] + [a for a in dict.fromkeys(addresses) if a not in text])))


def several(references):
    """The references of one line as one: each a sentence of its own."""
    return ''.join(r if not i else (' ' if references[i - 1].endswith(('.', '!', '?')) else '; ') + r
                   for i, r in enumerate(references))


def _line_references(line):
    """The references of a line: (the ones after its last word, all of them), as REF matches."""
    matches = list(REF.finditer(line))
    trailing, end = 0, len(line)
    for m in reversed(matches):
        if not _ONLY_MARKS.fullmatch(line, m.end(), end):
            break
        trailing, end = trailing + 1, m.start()
    return matches[len(matches) - trailing:], matches


def introduces(line):
    """Whether a line that begins an example is the editor's word about what follows and no part of it: "Ein
    Beispiel aus Bayern:", "1977:". It ends with a colon, begins with no quotation mark and leaves no quotation
    open. A line of a dialogue ends with a colon too, „Er fragte:, but inside its quotation marks."""
    numbered = _NUMBERED.match(line)
    t = re.sub(r"<[^<>]*>|&nbsp;|''+", ' ', REF.sub(' ', line[numbered.end():] if numbered else '')).strip()
    if not t.endswith(':') or t[0] in '„“»«"':
        return False
    low, high, right = t.count('„'), t.count('“'), t.count('”')
    return not ((low > high + right if low else high != right) or t.count('»') != t.count('«') or t.count('"') % 2)


def example_lines(text):
    """(wikitext of the sentence, [reference wikitext]) of every example line of the German sections of a page that
    gives a source. The references are the ones after the sentence, in their order. A quotation of several lines,
    verse or a dialogue, has its reference after its last line: the lines that follow an example deeper, with no
    number of a sense, continue it, and the one of them that ends with a reference gives it to the example, whose
    sentence in the extract is the first line. Not where the first line only introduces what follows, and not where
    more than one of the deeper lines ends with a reference: those are passages of their own, each with its
    source, and the first line is none of them. Where no reference ends a line, the last one of the first line, as
    the extract takes it: one in the middle of a sentence is a note on a word of it."""
    text = re.sub(r'<!--.*?-->', '', text, flags=re.S)
    text = REF.sub(lambda m: m.group().replace('\n', ' '), text)   # a reference over several lines is one piece
    named = {}
    for m in REF.finditer(text):
        if ref_name(m) and (m.group(2) or '').strip():
            named.setdefault(ref_name(m), m.group(2))   # the first definition, as the page takes it
    for section in re.split(r'\n== ', text):
        if '{{Sprache|Deutsch}}' not in section.split('\n', 1)[0]:
            continue
        examples, lines = False, []
        for line in section.split('\n'):
            if _HEADING.fullmatch(line):
                # The examples run to the next heading of the entry: a template alone on its line.
                examples = line.strip() == '{{Beispiele}}'
            if examples and line.startswith(':'):
                lines.append(line)
        for n, line in enumerate(lines):
            found, every = _line_references(line)
            if not found and not introduces(line):
                depth, below = _DEPTH.match(line).end(), []
                for later in lines[n + 1:]:
                    if _DEPTH.match(later).end() <= depth or _NUMBERED.match(later):
                        break
                    below += [refs for refs in _line_references(later)[:1] if refs]
                if len(below) == 1:
                    found = below[0]
            refs = [m.group(2) if (m.group(2) or '').strip() else named.get(ref_name(m), '')
                    for m in found or every[-1:]]
            refs = [r for r in refs if r.strip()]
            if refs:
                yield REF.sub(' ', re.sub(r'^:+\s*(?:\[[^\]]*\]\s*)?', '', line)), refs


def sentence(wikitext, page, expander):
    """The sentence of an example line as the page reads. A template the sentence is written with is expanded
    ({{L|dass|daß}} reads "daß"); one this reading does not know is left out."""
    try:
        return plain(expander.expand(wikitext, page))
    except (Unknown, RecursionError):
        return plain(re.sub(r'\{\{[^{}]*\}\}', ' ', wikitext))


def matched(lines, sentences, page, expander, whole=()):
    """(sentence, [reference wikitext]) for the sentences of the extract that the example lines of their page give:
    `lines` as example_lines() yields them, `sentences` the texts of the extract.

    A line is a sentence when both have the same words. What is left after that is paired by likeness: the extract
    writes H<sub>2</sub>O as "H₂O" and drops what stands between > and <, so the words differ a little. A sentence
    takes the line that is like it and like no other sentence, and only when no second line comes close. The
    sentences in `whole` have a reference in the extract already: only a line with their very words is theirs."""
    by_words = collections.defaultdict(set)
    for t in set(sentences) | set(whole):
        by_words[words(t)].add(t)
    taken, left = set(), []
    for wikitext, refs in lines:
        text = sentence(wikitext, page, expander)
        same = by_words.get(words(text))
        if same:
            # A page may give a sentence twice, with other marks: each line is its own sentence then.
            for t in sorted({clean(text)} & same or same):
                taken.add(t)
                yield t, refs
        else:
            left.append((words(text), refs))
    for t in sorted(set(sentences) - taken - set(whole)):
        scores = sorted(((difflib.SequenceMatcher(None, words(t), w, autojunk=False).ratio(), i)
                         for i, (w, _) in enumerate(left)), reverse=True)
        if scores and scores[0][0] >= LIKE and (len(scores) == 1 or scores[1][0] < UNLIKE):
            yield t, left[scores[0][1]][1]


def main():
    extract = next(s for s in SOURCES if s['key'] == 'dewikt')
    # page -> the sentences as the extract gives them: those whose reference it lost or damaged, and those it gives
    # a reference, with that reference
    wanted, whole = collections.defaultdict(set), collections.defaultdict(dict)
    with gzip.open(HERE / extract['path'], 'rt', encoding='utf-8') as f:
        for line in f:
            o = json.loads(line)
            for s in o.get('senses') or ():
                for e in s.get('examples') or ():
                    t, ref = clean(e.get('text')), clean(e.get('ref'))
                    kept = None if is_damaged(ref) else clean_reference(ref or None)
                    if t and kept:
                        whole[o['word']].setdefault(t, set()).add(kept)
                    elif t:
                        wanted[o['word']].add(t)
    pages, lines = {}, {}
    with bz2.open(DUMP, 'rb') as f:
        for _, el in ET.iterparse(f):
            if not el.tag.endswith('}page'):
                continue
            ns = el.tag[:-4]
            space, title, text = el.findtext(ns + 'ns'), el.findtext(ns + 'title'), el.findtext('.//' + ns + 'text') or ''
            if space in ('10', '828'):   # the templates and modules the references are written with
                pages[title] = text
            elif space == '0' and (title in wanted or title in whole) and '{{Sprache|Deutsch}}' in text:
                lines[title] = list(example_lines(text))
            el.clear()
    rows, unknown, counts, twice = render(lines, wanted, Expander(pages), whole)
    with open(OUT, 'w', encoding='utf-8', newline='') as f:
        w = csv.writer(f, delimiter='\t', lineterminator='\n', quoting=csv.QUOTE_NONE, quotechar=None)
        w.writerow(('sha256', 'page', 'reference'))
        for key in sorted(rows):
            w.writerow(key + (rows[key],))
    for title, t, first, other, taken in twice:
        print('given twice on %s, %s: %s\n    %s\n    %s' % (title, 'the first taken' if taken else 'none taken',
                                                             t, first, other))
    print('%s: %d rows; %s; not written: %s' % (OUT.name, len(rows), dict(counts),
                                                ', '.join('%s %d' % kv for kv in unknown.most_common(8)) or 'nothing'))


def gives_part(refs, kept):
    """Whether the extract's reference of a sentence is only a part of what its line gives: the line has several
    references after the sentence, or a link to one version of a page, whose address the extract leaves out."""
    return len(refs) > 1 or any(_VERSION.search(r) and not _VERSION_ADDRESS.search(r) for r in kept)


def render(lines, wanted, expander, whole=None):
    """The rows of the list: {(sha256 of the sentence, page): reference or '-'}, what could not be written and why,
    the counts, and the sentences a page gives twice with different references. `lines` are the example lines of
    each page, `wanted` the sentences to find on it, `whole` the sentences the extract gives a reference: {page:
    {sentence: its references there}}. Such a sentence gets a row where the line gives more than the extract kept,
    and the rendering says more than the extract does; else the extract's reference stays."""
    rows, unknown, counts, twice = {}, collections.Counter(), collections.Counter(), []
    dropped = set()
    for title in sorted(lines):
        kept = (whole or {}).get(title, {})
        sentences = set(wanted.get(title, ())) - set(kept)
        if not sentences and not any(gives_part(refs, ()) for _, refs in lines[title]) \
                and not any(gives_part((), r) for r in kept.values()):
            continue
        for t, refs in matched(lines[title], sentences, title, expander, kept):
            if t in kept and not gives_part(refs, kept[t]):
                continue
            if t in kept and len(kept[t]) > 1:
                # The extract gives the sentence twice there, each time with another reference: which of them
                # the line completes is not told by the words.
                counts['more than one reference in the extract, left as it is'] += 1
                continue
            rendered = [reference(r, title, expander, unknown) for r in refs]
            # Every source the line gives, or none: half of them would read as the whole.
            ref = clean_reference(several(rendered)) if all(rendered) else None
            key = (hashlib.sha256(t.encode('utf-8')).hexdigest(), title)
            if t in kept and (not ref or ref in kept[t]):
                counts['no more than the extract has'] += 1
            elif key not in rows:
                rows[key] = ref or '-'
                counts[('more than the extract has' if t in kept else 'rendered') if ref else 'left out'] += 1
            elif rows[key] != (ref or '-'):
                # Two lines with the words of one sentence and different sources. Where the extract has a
                # reference its own stays; else the first line's, as the extract orders its examples.
                twice.append((title, t, rows[key], ref or '-', t not in kept))
                if t in kept:
                    dropped.add(key)
                counts['given twice on a page with another reference, %s' % ('the first taken' if t not in kept
                                                                             else 'none taken')] += 1
    for key in dropped:
        del rows[key]
    return rows, unknown, counts, twice


if __name__ == '__main__':
    main()
