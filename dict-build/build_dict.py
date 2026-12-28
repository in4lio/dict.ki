#!/usr/bin/python3 -I
# -*- coding: utf-8 -*-
"""Build out/dict.sqlite (offline German dictionary) from Wiktextract dumps + a frequency list.

    /usr/bin/python3 -I build_dict.py            # build out/dict.sqlite from raw/
    /usr/bin/python3 -I build_dict.py --release YYYY-MM-DD  # require all inputs and verify the index
    /usr/bin/python3 -I build_dict.py --as-of YYYY-MM-DD    # the sources of a published release again
    /usr/bin/python3 -I build_dict.py --check    # run the acceptance checks on out/dict.sqlite
    /usr/bin/python3 -I build_dict.py --check-sources  # compare out/sources with the database
    Each takes --out DIR for another folder than out/.

Standard library only.  Everything under raw/ is read strictly as data (JSON lines / text).
"""
import argparse
import collections
from contextlib import closing
import datetime
import gzip
import json
import math
import os
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import tempfile
import time
import unicodedata
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, 'out', 'dict.sqlite')
SOURCE_DIR = os.path.join(HERE, 'out', 'sources')
sys.path.insert(0, HERE)  # trusted sibling modules under python -I
from sources_index import (CHUNKS, SOURCE_FOOTER, SOURCE_PARTS, WIKITEXT_DUMP, WIKITEXT_REFERENCES,
                           check_removal_tails, check_sources, file_sha256, government_query, index_reference,
                           joined_sense, json_bytes, opening, private_list, quote_path, read_not_examples,
                           read_not_government,
                           read_recovered_references, read_reference_fixes, read_removed, read_sense_fixes, read_suppressed,
                           read_text_fixes, read_translation_fixes, read_wikitext_references, readonly, release_name,
                           sentence_end,
                           sentence_hash, short_sense, write_member)

SOURCES = [
    {'key': 'dewikt', 'name': 'German Wiktionary (de.wiktionary.org), German entries, Wiktextract JSONL from kaikki.org',
     'url': 'https://kaikki.org/dewiktionary/Deutsch/kaikki.org-dictionary-Deutsch.jsonl.gz',
     'path': 'raw/dewiktionary-de/kaikki.org-dictionary-Deutsch.jsonl.gz',
     'licence': 'CC BY-SA 4.0 (Wiktionary content licence)'},
    {'key': 'enwikt', 'name': 'English Wiktionary (en.wiktionary.org), German entries, Wiktextract JSONL from kaikki.org',
     'url': 'https://kaikki.org/dictionary/German/kaikki.org-dictionary-German.jsonl.gz',
     'path': 'raw/enwiktionary-de/kaikki.org-dictionary-German.jsonl.gz',
     'licence': 'CC BY-SA 4.0 (Wiktionary content licence)'},
    {'key': 'ruwikt', 'name': 'Russian Wiktionary (ru.wiktionary.org), German entries, Wiktextract JSONL from kaikki.org',
     'url': 'https://kaikki.org/ruwiktionary/%D0%9D%D0%B5%D0%BC%D0%B5%D1%86%D0%BA%D0%B8%D0%B9/'
            'kaikki.org-dictionary-%D0%9D%D0%B5%D0%BC%D0%B5%D1%86%D0%BA%D0%B8%D0%B9.jsonl.gz',
     'path': 'raw/ruwiktionary-de/kaikki.org-dictionary-Nemeckij.jsonl.gz',
     'licence': 'CC BY-SA 4.0 (Wiktionary content licence)'},
    {'key': 'freq', 'name': 'FrequencyWords (hermitdave), German 50k list from OpenSubtitles 2018',
     'url': 'https://raw.githubusercontent.com/hermitdave/FrequencyWords/master/content/2018/de/de_50k.txt',
     'path': 'raw/frequencywords-de/de_50k.txt',
     'licence': 'CC BY-SA 4.0 (content, per repository README); MIT (code)'},
]

# The day each input was retrieved, by the SHA-256 of the file. The time of a file says only when this copy was
# written: a second download of the frequency list, the same bytes, moved it to 16 December. A release needs each
# of its inputs in the list; a development build of another file takes the file's time.
RETRIEVED = os.path.join(HERE, 'retrieved.tsv')


def read_retrieved():
    """{SHA-256 of an input: the day it was retrieved} from retrieved.tsv."""
    days = {}
    with open(RETRIEVED, encoding='utf-8') as f:
        if f.readline().rstrip('\n') != 'sha256\tdate\tfile':
            raise ValueError('retrieved.tsv: expected sha256, date and file columns')
        for n, line in enumerate(f, 2):
            fields = line.rstrip('\n').split('\t')
            if len(fields) != 3 or not re.fullmatch('[0-9a-f]{64}', fields[0]):
                raise ValueError('retrieved.tsv:%d: expected a full SHA-256, a day and the file' % n)
            day = datetime.date.fromisoformat(fields[1]).isoformat()
            if days.setdefault(fields[0], day) != day:
                raise ValueError('retrieved.tsv:%d: this file has another day above' % n)
    return days


# Read by whoever takes the database alone (CC BY-SA 4.0 §3(a)): the sources, the licence with its address, what was
# changed, the warranty, and where the authors of each entry are named. The second review (26 December 2026) found the
# first text short of these; it reaches the next release, as the database of 2026-12-11 stays as it was published.
# It promises no reference: the index gives the ones that were recovered, and says that some are incomplete or
# missing (the tenth review). NOTICE.md says the same of the app.
ATTRIBUTION = (
    'Dictionary data is derived from Wiktionary (de.wiktionary.org, en.wiktionary.org, ru.wiktionary.org), written by '
    'its contributors, extracted with Wiktextract and published at kaikki.org, and used under the Creative Commons '
    'Attribution-ShareAlike 4.0 licence (CC BY-SA 4.0, https://creativecommons.org/licenses/by-sa/4.0/). '
    'Word frequencies come from FrequencyWords by Hermit Dave (github.com/hermitdave/FrequencyWords), '
    'built from OpenSubtitles 2018 of the OPUS corpus (opus.nlpl.eu), CC BY-SA 4.0. '
    'dict.ki selected and combined the entries, ranked them by frequency, and had language models write some glosses, '
    'translations, prepositions and cases and the order of homonyms. Many examples are quotations from books, '
    'newspapers and other works cited by Wiktionary contributors. Rights in these quotations remain with their '
    'respective rights holders. The sources index of this release lists, under the id of each entry, the Wiktionary '
    'pages used for the entry. For usage examples, it identifies the contributing Wiktionary and the relevant sense, '
    'together with recovered bibliographic references where available. Some examples have incomplete or missing '
    'source information. Expressions may link to another dictionary entry and do not have individual bibliographic '
    'references. The index is the archive at meta.sources_url, published alongside this database; the app includes '
    'it for offline use. This database is an adaptation of those works. dict.ki shares it under CC BY-SA 4.0, to the '
    'extent that it holds the rights, as is and without warranty. Wiktionary is a trademark of the Wikimedia '
    'Foundation; dict.ki is not affiliated with it.'
)

SCHEMA = """
CREATE TABLE entry (
  id INTEGER PRIMARY KEY,
  lemma TEXT NOT NULL,
  pos TEXT NOT NULL,
  gender TEXT,
  article TEXT,
  key_forms TEXT,
  freq_rank INTEGER,
  en TEXT,
  ru TEXT
);
CREATE TABLE sense (
  entry_id INTEGER NOT NULL, n INTEGER NOT NULL,
  de TEXT,
  en TEXT, ru TEXT,
  tags TEXT
);
CREATE TABLE form (
  form TEXT NOT NULL,
  norm TEXT NOT NULL,
  entry_id INTEGER NOT NULL,
  tags TEXT
);
CREATE TABLE forms_table (
  entry_id INTEGER NOT NULL, ord INTEGER NOT NULL,
  label TEXT NOT NULL,
  value TEXT NOT NULL
);
CREATE TABLE example (
  entry_id INTEGER NOT NULL, ord INTEGER NOT NULL,
  de TEXT NOT NULL, en TEXT, ru TEXT
);
CREATE TABLE expression (
  entry_id INTEGER NOT NULL, ord INTEGER NOT NULL,
  de TEXT NOT NULL, en TEXT, ru TEXT,
  kind TEXT
);
CREATE TABLE government (
  entry_id INTEGER NOT NULL, ord INTEGER NOT NULL,
  pattern TEXT NOT NULL,
  example_de TEXT
);
CREATE TABLE rev (
  lang TEXT NOT NULL,
  norm TEXT NOT NULL,
  entry_id INTEGER NOT NULL,
  weight REAL NOT NULL
);
CREATE VIRTUAL TABLE fuzzy USING fts5(norm, tokenize='trigram', detail='none');
CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
"""

INDEXES = """
CREATE INDEX entry_lemma ON entry(lemma);
CREATE INDEX sense_entry ON sense(entry_id);
CREATE INDEX form_norm ON form(norm);
CREATE INDEX form_entry ON form(entry_id);
CREATE INDEX forms_table_entry ON forms_table(entry_id);
CREATE INDEX example_entry ON example(entry_id);
CREATE INDEX expression_entry ON expression(entry_id);
CREATE INDEX government_entry ON government(entry_id);
CREATE INDEX rev_idx ON rev(lang, norm);
"""

POS_ORDER = ['noun', 'verb', 'adj', 'adv', 'prep', 'conj', 'pron', 'det', 'num', 'intj', 'particle', 'phrase', 'other']
DE_POS = {'noun': 'noun', 'verb': 'verb', 'adj': 'adj', 'adv': 'adv', 'prep': 'prep', 'postp': 'prep', 'conj': 'conj',
          'pron': 'pron', 'det': 'det', 'num': 'num', 'intj': 'intj', 'particle': 'particle', 'phrase': 'phrase',
          'abbrev': 'other', 'unknown': 'other'}
EN_POS = {'noun': 'noun', 'verb': 'verb', 'adj': 'adj', 'adv': 'adv', 'prep': 'prep', 'postp': 'prep',
          'circumpos': 'prep', 'conj': 'conj', 'pron': 'pron', 'det': 'det', 'article': 'det', 'num': 'num',
          'intj': 'intj', 'particle': 'particle', 'phrase': 'phrase', 'proverb': 'phrase', 'prep_phrase': 'phrase',
          'contraction': 'other'}
RU_POS = {'noun': 'noun', 'verb': 'verb', 'adj': 'adj', 'adv': 'adv', 'prep': 'prep', 'conj': 'conj', 'pron': 'pron',
          'article': 'det', 'num': 'num', 'intj': 'intj', 'particle': 'particle', 'phrase': 'phrase', 'abbrev': 'other'}
# when a lemma+pos has no exact counterpart in the primary source, these pos pairs may merge
POS_ALT = {'det': ('pron',), 'pron': ('det',), 'particle': ('adv',), 'adv': ('particle',)}


def log(*a):
    print(time.strftime('%H:%M:%S'), *a, file=sys.stderr, flush=True)


# ------------------------------------------------------------------ normalisation (contract with the app)

_NON_DE = re.compile(r'[^a-z0-9 ]')
_NON_RU = re.compile('[^Ѐ-ҁҊ-ӿ0-9 ]')
_NON_EN = re.compile(r'[^a-z0-9 ]')


def norm_de(s):
    s = unicodedata.normalize('NFC', s).lower()
    s = s.replace('ä', 'a').replace('ö', 'o').replace('ü', 'u').replace('ß', 'ss')
    return ' '.join(_NON_DE.sub(' ', s).split())


def norm_ru(s):
    s = unicodedata.normalize('NFC', s).lower().replace('ё', 'е')
    return ' '.join(_NON_RU.sub(' ', s).split())


def norm_en(s):
    s = unicodedata.normalize('NFC', s).lower()
    if s.startswith('to '):
        s = s[3:]
    return ' '.join(_NON_EN.sub(' ', s).split())


# ------------------------------------------------------------------ text helpers

_INVIS = dict.fromkeys([0x00AD, 0x200B, 0x200C, 0x200D, 0x200E, 0x200F, 0x2060, 0xFEFF])
_STRESS = dict(_INVIS)
_STRESS.update(dict.fromkeys([0x0300, 0x0301]))
_PAREN = re.compile(r'\([^()]*\)|\[[^\[\]]*\]')


def clean(s):
    if not s:
        return ''
    return ' '.join(unicodedata.normalize('NFC', s).translate(_INVIS).split())


def clean_ru(s):
    """Russian text: additionally drop stress marks (combining acute/grave)."""
    if not s:
        return ''
    return ' '.join(unicodedata.normalize('NFC', s).translate(_STRESS).split())


def strip_paren(s):
    prev = None
    while prev != s:
        prev = s
        s = _PAREN.sub(' ', s)
    return ' '.join(s.split())


def first(lst):
    return lst[0] if lst else None


def uniq(seq):
    seen = set()
    out = []
    for x in seq:
        if x not in seen:
            seen.add(x)
            out.append(x)
    return out


_BAD_SURFACE = re.compile(r'[\[\](){}…<>=:;,/\\|*#0-9„“”"!?]')


def ok_surface(s):
    return (bool(s) and len(s) <= 48 and not _BAD_SURFACE.search(s) and s not in ('-', '–', '—')
            and any(c.isalpha() for c in s) and len(s.split()) <= 4)


_EN_META = re.compile(
    r'^(?:synonym|alternative|obsolete|archaic|dated|rare|nonstandard|misspelling|abbreviation|initialism|acronym|'
    r'clipping|ellipsis|diminutive|augmentative|female equivalent|male equivalent|feminine|masculine|plural|singular|'
    r'genitive|nominalization|gerund|agent noun|verbal noun|short|contraction|superseded|standard|eye dialect|'
    r'pronunciation spelling|former|informal|formal|only used|used|inflection|comparative|superlative|past participle|'
    r'present participle|apocopic|syncopic|elative)\b[^,;]*\b(?:of|for|in)\b', re.I)
_EN_ART = re.compile(r'^(?:an?|the)\s+', re.I)


def en_items(text, pos):
    """Split an English gloss / translation string into individual short translations."""
    g = strip_paren(text).strip(' .;,:')
    if not g or _EN_META.match(g):
        return []
    out = []
    for part in g.split(';'):
        part = part.strip()
        if not part:
            continue
        sub = [x.strip() for x in part.split(',')]
        cand = sub if len(sub) > 1 and all(0 < len(x.split()) <= 3 for x in sub) else [part]
        for x in cand:
            x = x.strip(' .:!?')
            if pos == 'verb' and x.lower().startswith('to '):
                x = x[3:].strip()
            x = _EN_ART.sub('', x)
            if x and re.search(r'[A-Za-z]', x) and not re.search('[Ѐ-ӿ]', x):
                out.append(x)
    return out


_RU_LABEL = re.compile(r'^(?:[А-Яа-яЁё\-]+\.\s*,?\s*)+')
_RU_INDEF = re.compile(r'\b(?:кто|кого|чего|что|кому|чему|кем|чем|ком|чём|чей|какой|где|куда|откуда)-(?:либо|нибудь|л\.|н\.|л\b)')


def ru_items(text):
    """Split a Russian gloss / translation string into individual short translations."""
    g = strip_paren(clean_ru(text))
    if ':' in g:
        head, tail = g.split(':', 1)
        g = tail.strip() or head
    g = _RU_LABEL.sub('', g)
    out = []
    for p in re.split(r'[;,]', g):
        p = _RU_INDEF.sub(' ', p)
        p = ' '.join(p.split()).strip(' .!?—–-')
        p = _RU_LABEL.sub('', p).strip()
        if not p or '.' in p or re.search(r'[A-Za-zÄÖÜäöüß0-9]', p) or not re.search('[а-яё]', p, re.I):
            continue
        if len(p) <= 40 and len(p.split()) <= 4:
            out.append(p)
    return out


def parse_idx(s):
    out = []
    for part in re.split(r'[,;]\s*', s or ''):
        part = part.strip()
        m = re.match(r'^(\d+)\s*[–-]\s*(\d+)$', part)
        if m:
            a, b = int(m.group(1)), int(m.group(2))
            if 0 < b - a < 30:
                out.extend(str(i) for i in range(a, b + 1))
                continue
        if part:
            out.append(part)
    return out


def read_jsonl_gz(path):
    with gzip.open(path, 'rt', encoding='utf-8') as f:
        for line in f:
            if len(line) > 2:
                try:
                    o = json.loads(line)
                except ValueError:
                    continue
                if isinstance(o, dict):
                    yield o


# ------------------------------------------------------------------ morphology

PERSON = {1: 'first-person', 2: 'second-person', 3: 'third-person'}
NUMW = {'sg': 'singular', 'pl': 'plural'}
NUM_DE = {'sg': 'Singular', 'pl': 'Plural'}
SLOTS = [((1, 'sg'), 'ich'), ((2, 'sg'), 'du'), ((3, 'sg'), 'er/sie/es'),
         ((1, 'pl'), 'wir'), ((2, 'pl'), 'ihr'), ((3, 'pl'), 'sie')]
REFL = {'mich', 'dich', 'sich', 'uns', 'euch', 'mir', 'dir'}
CASES = ['nominative', 'genitive', 'dative', 'accusative']
CASE_DE = {'nominative': 'Nominativ', 'genitive': 'Genitiv', 'dative': 'Dativ', 'accusative': 'Akkusativ'}
GENDERS = {'masculine': 'm', 'feminine': 'f', 'neuter': 'n'}
GENDER_DE = {'masculine': 'Maskulinum', 'feminine': 'Femininum', 'neuter': 'Neutrum'}
ART = {('m', 'nominative'): 'der', ('m', 'genitive'): 'des', ('m', 'dative'): 'dem', ('m', 'accusative'): 'den',
       ('f', 'nominative'): 'die', ('f', 'genitive'): 'der', ('f', 'dative'): 'der', ('f', 'accusative'): 'die',
       ('n', 'nominative'): 'das', ('n', 'genitive'): 'des', ('n', 'dative'): 'dem', ('n', 'accusative'): 'das',
       ('pl', 'nominative'): 'die', ('pl', 'genitive'): 'der', ('pl', 'dative'): 'den', ('pl', 'accusative'): 'die'}
ART2G = {'der': 'm', 'die': 'f', 'das': 'n'}
DETERMINERS = set('der die das des dem den ein eine einen einem einer eines kein keine keinen keinem keiner keines'.split())
BADVAR = {'obsolete', 'archaic', 'abbreviation', 'symbol', 'diminutive', 'augmentative', 'rare', 'outdated', 'dated',
          'nonstandard', 'proscribed', 'misspelling', 'uncommon', 'dialectal', 'regional', 'colloquial', 'jargon',
          'Bavarian', 'Swabian', 'Alemannic', 'error-unrecognized-form', 'error-unknown-tag', 'canonical',
          'pronunciation-spelling', 'hypercorrect', 'romanization', 'transcription'}
EN_SKIP = {'table-tags', 'inflection-template', 'class', 'multiword-construction'}
DE_COMPOUND = {'perfect', 'pluperfect', 'future-i', 'future-ii', 'processual-passive', 'statal-passive',
               'honorific', 'statal-reflexive'}
_PRON_PREFIX = re.compile(r'^(?:ich|du|er/sie/es|er, sie, es|er|sie|es|wir|ihr|Sie)\s+')


class Morph(object):
    __slots__ = ('forms', 'table', 'key_forms', 'gender', 'article', 'sig')

    def __init__(self):
        self.forms = []       # [(surface, tag or None)]
        self.table = []       # [(label, value)]
        self.key_forms = None
        self.gender = None
        self.article = None
        self.sig = {}


class VerbB(object):
    def __init__(self):
        self.cells = {}
        self.forms = []
        self.aux = []

    def add(self, cat, slot, surface, tag, show=True):
        surface = clean(surface)
        if not ok_surface(surface):
            return
        self.forms.append((surface, tag))
        if show:
            lst = self.cells.setdefault((cat, slot), [])
            if surface not in lst:
                lst.append(surface)

    def finite(self, person, number, tense, mood, surface, sub=False):
        if mood == 'ind':
            cat = tense
            tag = '%s %s %s indicative' % (PERSON[person], NUMW[number], 'present' if tense == 'pres' else 'preterite')
        elif mood == 'subj1':
            cat = 'subj1'
            tag = '%s %s subjunctive-i' % (PERSON[person], NUMW[number])
        else:
            cat = 'subj2'
            tag = '%s %s subjunctive-ii' % (PERSON[person], NUMW[number])
        if sub:
            tag += ' subordinate-clause'
        self.add(cat, (person, number), surface, tag, show=not sub)

    def finish(self):
        m = Morph()
        m.forms = self.forms
        c = self.cells
        aux = []
        for a in self.aux:
            a = clean(a).lower()
            if a in ('haben', 'sein') and a not in aux:
                aux.append(a)
        auxw = '/'.join({'haben': 'hat', 'sein': 'ist'}[a] for a in aux)
        p3 = first(c.get(('pres', (3, 'sg'))))
        pt3 = first(c.get(('past', (3, 'sg'))))
        pp = first(c.get(('part2', None)))
        parts = [x for x in (p3, pt3) if x]
        perf = None
        if pp:
            refl = ' sich' if p3 and 'sich' in p3.split() else ''
            perf = ('%s%s %s' % (auxw, refl, pp)).strip() if auxw else pp
            parts.append(perf)
        m.key_forms = ' · '.join(parts) if parts else None
        rows = []
        for cat, lab in (('pres', 'Präsens'), ('past', 'Präteritum'), ('subj2', 'Konjunktiv II')):
            for slot, pl in SLOTS:
                v = c.get((cat, slot))
                if v:
                    rows.append(('%s · %s' % (lab, pl), ' / '.join(v)))
        for slot, lab in (('sg', 'Imperativ · du'), ('pl', 'Imperativ · ihr')):
            v = c.get(('imp', slot))
            if v:
                rows.append((lab, ' / '.join(v)))
        for cat, lab in (('part1', 'Partizip I'), ('part2', 'Partizip II')):
            v = c.get((cat, None))
            if v:
                rows.append((lab, ' / '.join(v)))
        if aux:
            rows.append(('Hilfsverb', ' / '.join(aux)))
        if perf and auxw:
            rows.append(('Perfekt · er/sie/es', perf))
        m.table = rows
        m.sig = {'pp': set(c.get(('part2', None), ())[:1]), 'past': set(c.get(('past', (3, 'sg')), ())[:1]),
                 'aux': set(aux)}
        return m


AUX_TOK = set('habe hast hat haben habt hatte hattest hatten hattet hätte hättest hätten hättet habest habet '
              'werde wirst wird werden werdet wurde wurdest wurden wurdet würde würdest würden würdet werdest '
              'bin bist ist sind seid war warst waren wart wäre wärst wärest wären wärt wäret sei seist seiest seien '
              'seiet worden gewesen Sie'.split())
_TABLE_TAGS = {'regular', 'irregular', 'separable', 'inseparable', 'transitive', 'intransitive', 'reflexive',
               'impersonal', 'auxiliary verb'}
_BROKEN_ROW = re.compile(r'^(?:Sg|Pl)\. \d\. Pers\.$|^Höflichkeitsform$')


def verb_de(lemma, fl):
    b = VerbB()
    aux_lemma = lemma.endswith(('haben', 'sein', 'werden'))

    def compound(form):
        toks = form.replace('!', ' ').split()
        return len(toks) > 1 and not aux_lemma and any(t in AUX_TOK for t in toks)

    flex = []
    for f in fl:
        if 'source' in f:
            flex.append(f)
            continue
        form = f.get('form') or ''
        T = set(f.get('tags') or ())
        pr = f.get('pronouns') or ()
        if 'auxiliary' in T:
            b.aux.append(form)
        elif 'participle-2' in T:
            b.add('part2', None, form, 'participle past')
        elif 'imperative' in T:
            n = 'pl' if 'plural' in T else 'sg'
            b.add('imp', n, form.rstrip('!'), 'imperative ' + NUMW[n])
        elif pr and 'present' in T:
            b.finite({'ich': 1, 'du': 2}.get(pr[0], 3), 'sg', 'pres', 'ind', form)
        elif pr and 'past' in T:
            b.finite(1, 'sg', 'past', 'ind', form)
            b.finite(3, 'sg', 'past', 'ind', form)
        elif pr and 'subjunctive-ii' in T:
            b.finite(1, 'sg', 'past', 'subj2', form)
            b.finite(3, 'sg', 'past', 'subj2', form)
        elif T & {'variant', 'alternative'} and not T & BADVAR:
            b.add('var', None, form, 'variant', show=False)
    head_pp = set(b.cells.get(('part2', None), ()))
    if any(_BROKEN_ROW.match(clean(f.get('form') or '')) for f in flex):
        # the inflection table was extracted with shifted columns: keep surface forms, ignore their tags
        for f in flex:
            form = clean(f.get('form') or '')
            T = set(f.get('tags') or ())
            if _BROKEN_ROW.match(form) or compound(form):
                continue
            if 'participle' in T and 'present' in T:
                b.add('part1', None, form, 'participle present')
            elif 'participle' in T and 'perfect' in T:
                b.add('part2', None, form, 'participle past')
            elif 'infinitive' in T:
                if 'perfect' not in T and ' zu ' not in ' %s ' % form:
                    b.add('inf', None, form, 'infinitive', show=False)
            elif form.endswith('!'):
                b.add('x', None, form.rstrip('!'), 'imperative', show=False)
            elif _PRON_PREFIX.match(form):
                b.add('x', None, _PRON_PREFIX.sub('', form), None, show=False)
        return b.finish()
    groups = collections.OrderedDict()
    for f in flex:
        groups.setdefault(frozenset(set(f.get('tags') or ()) & _TABLE_TAGS), []).append(f)
    if len(groups) > 1 and head_pp:
        # one inflection page can hold several conjugations (homographs): keep those matching the headword line
        ok = [k for k, fs in groups.items()
              if any(clean(f.get('form') or '') in head_pp for f in fs if {'participle', 'perfect'} <= set(f.get('tags') or ()))]
        if ok:
            flex = [f for k in ok for f in groups[k]]
    for f in flex:
        form = f.get('form') or ''
        T = set(f.get('tags') or ())
        if 'participle' in T:
            if 'gerundive' in T:
                continue
            if 'present' in T:
                b.add('part1', None, form, 'participle present')
            elif 'perfect' in T:
                b.add('part2', None, form, 'participle past')
            continue
        if T & DE_COMPOUND:
            continue
        if 'infinitive' in T:
            if 'extended' in T:
                if ' ' not in form.strip():
                    b.add('zuinf', None, form, 'infinitive zu', show=False)
            else:
                b.add('inf', None, form, 'infinitive', show=False)
            continue
        if compound(form):
            continue
        if 'imperative' in T:
            n = 'pl' if 'plural' in T else 'sg'
            b.add('imp', n, form.rstrip('!'), 'imperative ' + NUMW[n])
            continue
        person = 1 if 'first-person' in T else 2 if 'second-person' in T else 3 if 'third-person' in T else None
        number = 'sg' if 'singular' in T else 'pl' if 'plural' in T else None
        mood = 'ind' if 'indicative' in T else 'subj1' if 'subjunctive-i' in T else 'subj2' if 'subjunctive-ii' in T else None
        tense = 'pres' if 'present' in T else 'past' if 'past' in T else None
        if not (person and number and mood and tense):
            continue
        b.finite(person, number, tense, mood, _PRON_PREFIX.sub('', form.strip()), sub='subordinate-clause' in T)
    return b.finish()


def verb_en(fl):
    b = VerbB()
    for f in fl:
        form = f.get('form') or ''
        T = set(f.get('tags') or ())
        if 'auxiliary' in T:
            b.aux.append(form)
            continue
        if T & EN_SKIP or T & BADVAR:
            continue
        if 'source' not in f:
            if 'participle' in T and 'past' in T:
                b.add('part2', None, form, 'participle past')
            elif {'present', 'third-person', 'singular'} <= T:
                b.finite(3, 'sg', 'pres', 'ind', form)
            elif 'past' in T or 'preterite' in T:
                b.finite(1, 'sg', 'past', 'ind', form)
                b.finite(3, 'sg', 'past', 'ind', form)
            elif 'alternative' in T:
                b.add('var', None, form, 'variant', show=False)
            continue
        if 'participle' in T:
            if 'present' in T:
                b.add('part1', None, form, 'participle present')
            elif 'past' in T:
                b.add('part2', None, form, 'participle past')
            continue
        if 'infinitive' in T:
            if 'infinitive-zu' in T:
                if ' ' not in form.strip():
                    b.add('zuinf', None, form, 'infinitive zu', show=False)
            else:
                b.add('inf', None, form, 'infinitive', show=False)
            continue
        if 'imperative' in T:
            n = 'pl' if 'plural' in T else 'sg'
            b.add('imp', n, form.rstrip('!'), 'imperative ' + NUMW[n])
            continue
        person = 1 if 'first-person' in T else 2 if 'second-person' in T else 3 if 'third-person' in T else None
        number = 'sg' if 'singular' in T else 'pl' if 'plural' in T else None
        if not (person and number):
            continue
        sub = 'subordinate-clause' in T
        if 'subjunctive-i' in T:
            b.finite(person, number, 'pres', 'subj1', form, sub)
        elif 'subjunctive-ii' in T:
            b.finite(person, number, 'past', 'subj2', form, sub)
        elif 'indicative' in T and 'present' in T:
            b.finite(person, number, 'pres', 'ind', form, sub)
        elif 'indicative' in T and ('preterite' in T or 'past' in T):
            b.finite(person, number, 'past', 'ind', form, sub)
    return b.finish()


def verb_ru(fl):
    b = VerbB()
    for f in fl:
        form = f.get('form') or ''
        raw = ' '.join(f.get('raw_tags') or ())
        m = re.match(r'^(\d) л\., (ед|мн)', raw)
        if m:
            b.finite(int(m.group(1)), 'sg' if m.group(2) == 'ед' else 'pl', 'pres', 'ind', form)
        elif 'Претерит' in raw:
            b.finite(1, 'sg', 'past', 'ind', form)
            b.finite(3, 'sg', 'past', 'ind', form)
        elif 'Причастие II' in raw:
            b.add('part2', None, form, 'participle past')
        elif 'Вспомогательный' in raw:
            b.aux.append(form)
    return b.finish()


def finish_noun(cells, forms, genders):
    """cells: {(case, num): [(article or None, form)]}"""
    m = Morph()
    m.forms = forms
    has_sg = any(k[1] == 'sg' for k in cells)
    has_pl = any(k[1] == 'pl' for k in cells)
    if not genders and has_pl and not has_sg:
        genders = ['pl']
    if genders:
        m.gender = '/'.join(genders)
        m.article = 'die' if genders[0] == 'pl' else {'m': 'der', 'f': 'die', 'n': 'das'}[genders[0]]
    g0 = genders[0] if genders else None

    def with_art(case, num):
        out = []
        for art, form in cells.get((case, num), ()):
            if not art:
                art = ART.get(('pl' if num == 'pl' else g0, case))
            s = ('%s %s' % (art, form)) if art else form
            if s not in out:
                out.append(s)
        return out

    gen = first(with_art('genitive', 'sg'))
    npl = first(with_art('nominative', 'pl'))
    kf = [x for x in (gen, npl) if x]
    m.key_forms = ' · '.join(kf) if kf else None
    for num in ('sg', 'pl'):
        for case in CASES:
            v = with_art(case, num)
            if v:
                m.table.append(('%s %s' % (CASE_DE[case], NUM_DE[num]), ' / '.join(v)))
    m.sig = {'g': g0, 'pl': set(f for _, f in cells.get(('nominative', 'pl'), ())),
             'gen': set(f for _, f in cells.get(('genitive', 'sg'), ()))}
    return m


def noun_de(fl, toptags):
    cells = {}
    forms = []
    genders = []
    for f in fl:
        form = clean(f.get('form') or '')
        T = set(f.get('tags') or ())
        case = next((c for c in CASES if c in T), None)
        if case is None:
            if T & {'variant', 'alternative'} and not T & BADVAR and ok_surface(form):
                forms.append((form, 'variant'))
            continue
        num = 'pl' if 'plural' in T else 'sg' if 'singular' in T else None
        if not num or not ok_surface(form):
            continue
        art = f.get('article')
        toks = form.split()
        if len(toks) > 1 and toks[0].lower() in DETERMINERS:
            art, form = art or toks[0], ' '.join(toks[1:])
        forms.append((form, '%s %s' % (case, NUMW[num])))
        raw = ' '.join(f.get('raw_tags') or ())
        if 'starke Deklination' in raw or 'gemischte Deklination' in raw:
            continue    # adjectival nouns: show the weak (definite article) paradigm only
        if art not in ('der', 'die', 'das', 'des', 'dem', 'den'):
            art = None
        if case == 'nominative' and num == 'sg' and art in ART2G and ART2G[art] not in genders:
            genders.append(ART2G[art])
        lst = cells.setdefault((case, num), [])
        if (art, form) not in lst:
            lst.append((art, form))
    if not genders:
        genders = [g for t, g in (('masculine', 'm'), ('feminine', 'f'), ('neuter', 'n')) if t in toptags]
    return finish_noun(cells, forms, genders)


def noun_generic(fl, genders, skip):
    """enwiktionary / ruwiktionary noun forms: case+number tags, head 'genitive' / 'plural'."""
    cells = {}
    forms = []
    head_gen, head_pl = [], []
    for f in fl:
        form = clean(f.get('form') or '')
        T = set(f.get('tags') or ())
        if T & skip or T & BADVAR or not ok_surface(form):
            continue
        case = next((c for c in CASES if c in T), None)
        num = 'pl' if 'plural' in T else 'sg' if 'singular' in T else None
        if case and num:
            forms.append((form, '%s %s' % (case, NUMW[num])))
            lst = cells.setdefault((case, num), [])
            if (None, form) not in lst:
                lst.append((None, form))
        elif case == 'genitive':
            head_gen.append(form)
        elif num == 'pl' and not case:
            head_pl.append(form)
        elif 'alternative' in T:
            forms.append((form, 'variant'))
    if head_gen and ('genitive', 'sg') not in cells:
        cells[('genitive', 'sg')] = [(None, x) for x in uniq(head_gen)]
        forms.extend((x, 'genitive singular') for x in uniq(head_gen))
    if head_pl and ('nominative', 'pl') not in cells and genders != ['pl']:
        cells[('nominative', 'pl')] = [(None, x) for x in uniq(head_pl)]
        forms.extend((x, 'nominative plural') for x in uniq(head_pl))
    return finish_noun(cells, forms, list(genders))


def finish_adj(deg, forms, key=True):
    m = Morph()
    m.forms = forms
    comp, sup = first(deg['comparative']), first(deg['superlative'])
    if key:
        kf = [x for x in (comp, sup) if x]
        m.key_forms = ' · '.join(kf) if kf else None
    for d, lab in (('positive', 'Positiv'), ('comparative', 'Komparativ'), ('superlative', 'Superlativ')):
        if deg[d] and (comp or sup):
            m.table.append((lab, ' / '.join(deg[d])))
    return m


def adj_de(fl, key=True):
    deg = {'positive': [], 'comparative': [], 'superlative': []}
    forms = []
    for f in fl:
        form = clean(f.get('form') or '')
        T = set(f.get('tags') or ())
        if not ok_surface(form) or (' ' in form and not form.startswith('am ')):
            continue
        d = next((x for x in ('positive', 'comparative', 'superlative') if x in T), None)
        if d:
            forms.append((form, d))
            if 'source' not in f and form not in deg[d]:
                deg[d].append(form)
        elif 'source' not in f and T & {'variant', 'alternative'} and not T & BADVAR:
            forms.append((form, 'variant'))
    return finish_adj(deg, forms, key)


def adj_en(lemma, fl, key=True):
    deg = {'positive': [lemma], 'comparative': [], 'superlative': []}
    forms = []
    for f in fl:
        form = clean(f.get('form') or '')
        T = set(f.get('tags') or ())
        if T & EN_SKIP or T & BADVAR:
            continue
        d = 'comparative' if 'comparative' in T else 'superlative' if 'superlative' in T else 'positive'
        if 'source' not in f:
            if 'alternative' in T:
                if ok_surface(form):
                    forms.append((form, 'variant'))
                continue
            if d != 'positive' and ok_surface(form) and form not in deg[d]:
                deg[d].append(form)
        if 'includes-article' in T and ' ' in form:
            form = form.split(' ', 1)[1]
        if ok_surface(form) and (' ' not in form or form.startswith('am ')):
            forms.append((form, d))
    return finish_adj(deg, forms, key)


def generic_morph(fl, src, lemma=None, own_number=False):
    """pronouns, determiners, numerals ...: declension rows keyed by case / number / gender."""
    m = Morph()
    rows = collections.OrderedDict()
    keep_num = None
    if own_number:
        # personal / reflexive pronouns: dewiktionary prints one table for the whole person (ich, mir, wir, uns ...)
        # under every member; keep only the row set of the headword itself, and nothing for oblique headwords
        found = False
        for f in fl:
            T = f.get('tags') or ()
            if clean(f.get('form') or '') == lemma and 'nominative' in T:
                keep_num = 'pl' if 'plural' in T else 'sg' if 'singular' in T else None
                found = True
                break
        if not found:
            fl = [f for f in fl if not (set(f.get('tags') or ()) & set(CASES))]
    for f in fl:
        form = clean(f.get('form') or '')
        T = set(f.get('tags') or ())
        if T & EN_SKIP or T & BADVAR or not ok_surface(form):
            continue
        if src == 'en' and ('includes-article' in T or 'personal' in T):
            continue        # 'personal': enwiktionary repeats the whole personal-pronoun table in every pronoun entry
        if ' ' in form and form.split()[0].lower() in DETERMINERS:
            continue
        case = next((c for c in CASES if c in T), None)
        if case:
            num = 'pl' if 'plural' in T else 'sg' if 'singular' in T else None
            if keep_num and num and num != keep_num:
                continue
            gen = next((g for g in GENDERS if g in T), None)
            m.forms.append((form, ' '.join(x for x in (case, NUMW.get(num), gen) if x)))
            label = ' '.join(x for x in (CASE_DE[case], NUM_DE.get(num), GENDER_DE.get(gen)) if x)
            lst = rows.setdefault(label, [])
            if form not in lst:
                lst.append(form)
        elif T & {'variant', 'alternative'}:
            m.forms.append((form, 'variant'))
    if src == 'de':
        m.table = [(k, ' / '.join(v)) for k, v in list(rows.items())[:40]]
    return m


def en_genders(o, lemma):
    gs = []
    for ht in o.get('head_templates') or []:
        head = (ht.get('expansion') or '').split('(')[0].replace(',', ' ')
        for t in head.split()[len(lemma.split()):]:
            if t in ('m', 'f', 'n', 'pl') and t not in gs:
                gs.append(t)
    if not gs:
        for s in o.get('senses') or []:
            T = s.get('tags') or ()
            if 'form-of' in T:
                continue
            for t, g in (('masculine', 'm'), ('feminine', 'f'), ('neuter', 'n'), ('plural-only', 'pl')):
                if t in T and g not in gs:
                    gs.append(g)
            if gs:
                break
    if 'pl' in gs and len(gs) > 1:
        gs.remove('pl')
    return gs


def morph_for(src, o, lemma, pos):
    fl = o.get('forms') or []
    if src == 'de':
        if pos == 'verb':
            return verb_de(lemma, fl)
        if pos == 'noun':
            return noun_de(fl, o.get('tags') or ())
        if pos == 'adj':
            return adj_de(fl)
        if pos == 'adv':
            return adj_de(fl, key=False)
        return generic_morph(fl, 'de', lemma, own_number=(o.get('pos_title') in ('Personalpronomen', 'Reflexivpronomen', 'Reziprokpronomen')))
    if src == 'en':
        if pos == 'verb':
            return verb_en(fl)
        if pos == 'noun':
            return noun_generic(fl, en_genders(o, lemma), EN_SKIP)
        if pos == 'adj':
            return adj_en(lemma, fl)
        if pos == 'adv':
            return adj_en(lemma, fl, key=False)
        return generic_morph(fl, 'en')
    if pos == 'verb':
        return verb_ru(fl)
    if pos == 'noun':
        gs = [g for t, g in (('masculine', 'm'), ('feminine', 'f'), ('neuter', 'n')) if t in (o.get('tags') or ())]
        return noun_generic(fl, gs, set())
    return Morph()


def de_formof_tag(g, pos):
    """Grammatical description from a dewiktionary form-of gloss such as
    '3. Person Singular Indikativ Präsens Aktiv der Nebensatzkonjugation des Verbs abhängen'."""
    if 'Partizip Perfekt' in g:
        return 'participle past'
    if 'Partizip Präsens' in g:
        return 'participle present'
    if 'Gerundiv' in g:
        return 'gerundive'
    if 'Infinitiv' in g and 'zu' in g:
        return 'infinitive zu'
    m = re.search(r'(\d)\. Person (Singular|Plural) (Imperativ|Indikativ|Konjunktiv II|Konjunktiv I)(?: (Präsens|Präteritum))?', g)
    if m:
        person = PERSON[int(m.group(1))]
        number = 'singular' if m.group(2) == 'Singular' else 'plural'
        mood = m.group(3)
        if mood == 'Imperativ':
            tag = 'imperative ' + number
        elif mood == 'Indikativ':
            tag = '%s %s %s indicative' % (person, number, 'preterite' if m.group(4) == 'Präteritum' else 'present')
        elif mood == 'Konjunktiv I':
            tag = '%s %s subjunctive-i' % (person, number)
        else:
            tag = '%s %s subjunctive-ii' % (person, number)
        if 'Nebensatzkonjugation' in g:
            tag += ' subordinate-clause'
        return tag
    if pos == 'adj' or 'des Adjektivs' in g:
        if 'Komparativ' in g:
            return 'comparative'
        if 'Superlativ' in g:
            return 'superlative'
        if 'Positiv' in g:
            return 'positive'
    m = re.search(r'(Nominativ|Genitiv|Dativ|Akkusativ) (Singular|Plural)', g)
    if m:
        case = {'Nominativ': 'nominative', 'Genitiv': 'genitive', 'Dativ': 'dative', 'Akkusativ': 'accusative'}[m.group(1)]
        return '%s %s' % (case, 'singular' if m.group(2) == 'Singular' else 'plural')
    return None


def en_formof_tag(T, pos):
    T = set(T)
    if 'participle' in T:
        return 'participle present' if 'present' in T else 'participle past'
    if 'gerund' in T:
        return 'gerund'
    if 'infinitive-zu' in T:
        return 'infinitive zu'
    if 'imperative' in T:
        return 'imperative ' + ('plural' if 'plural' in T else 'singular')
    person = 'first-person' if 'first-person' in T else 'second-person' if 'second-person' in T else \
        'third-person' if 'third-person' in T else None
    number = 'singular' if 'singular' in T else 'plural' if 'plural' in T else None
    if person and number:
        if 'subjunctive-i' in T:
            tag = '%s %s subjunctive-i' % (person, number)
        elif 'subjunctive-ii' in T:
            tag = '%s %s subjunctive-ii' % (person, number)
        else:
            tag = '%s %s %s indicative' % (person, number, 'preterite' if 'preterite' in T or 'past' in T else 'present')
        if 'dependent' in T or 'subordinate-clause' in T:
            tag += ' subordinate-clause'
        return tag
    if 'comparative' in T:
        return 'comparative'
    if 'superlative' in T:
        return 'superlative'
    case = next((c for c in CASES if c in T), None)
    if case and pos == 'adj':
        return 'positive'
    if case:
        return '%s %s' % (case, number or 'singular')
    if number == 'plural':
        return 'plural'
    if 'alt-of' in T or 'alternative' in T:
        return 'variant'
    return None


EN_DERIV = {'diminutive', 'augmentative', 'gerund', 'agent', 'abbreviation', 'initialism', 'acronym', 'clipping',
            'ellipsis', 'contraction', 'nominalization', 'endearing', 'pejorative'}


_EN_INFL_GLOSS = re.compile(r'^(?:inflection|genitive|dative|accusative|nominative|plural|singular|strong|weak|mixed|'
                            r'first|second|third|past participle|present participle|imperative|comparative|'
                            r'superlative|preterite|subjunctive|zu-infinitive)\b[^;:]* of ', re.I)


def en_sense_kind(s, pos):
    """('infl', tag): inflected form of another lemma; ('variant', tag): spelling variant; ('lemma', None)."""
    T = set(s.get('tags') or ())
    if s.get('form_of') or 'form-of' in T:
        if T & EN_DERIV:
            return 'lemma', None
        tag = en_formof_tag(T - {'alt-of', 'alternative'}, pos)
        if tag or _EN_INFL_GLOSS.match(first(s.get('glosses') or []) or ''):
            return 'infl', tag
        return 'lemma', None
    if s.get('alt_of') or 'alt-of' in T:
        return ('lemma', None) if T & EN_DERIV else ('variant', 'variant')
    return 'lemma', None


# ------------------------------------------------------------------ government (prepositions / cases)

PREPS = ['an', 'auf', 'aus', 'bei', 'durch', 'für', 'gegen', 'hinter', 'in', 'mit', 'nach', 'neben', 'über', 'um',
         'unter', 'von', 'vor', 'zu', 'zwischen', 'wegen', 'trotz', 'ohne', 'seit', 'gegenüber', 'als', 'bis',
         'entlang', 'statt', 'während', 'wider']
PREP_SET = set(PREPS)
# prepositions that govern exactly one case in standard German (used only when the source names the preposition
# without a case)
FIXED_CASE = {'aus': 'Dativ', 'bei': 'Dativ', 'mit': 'Dativ', 'nach': 'Dativ', 'seit': 'Dativ', 'von': 'Dativ',
              'zu': 'Dativ', 'gegenüber': 'Dativ', 'durch': 'Akkusativ', 'für': 'Akkusativ', 'gegen': 'Akkusativ',
              'ohne': 'Akkusativ', 'um': 'Akkusativ', 'wider': 'Akkusativ'}
CASE_ABBR = {'acc': 'Akkusativ', 'dat': 'Dativ', 'gen': 'Genitiv', 'nom': 'Nominativ',
             'A': 'Akkusativ', 'D': 'Dativ', 'G': 'Genitiv',
             'Akkusativ': 'Akkusativ', 'Dativ': 'Dativ', 'Genitiv': 'Genitiv',
             'Akk.': 'Akkusativ', 'Dat.': 'Dativ', 'Gen.': 'Genitiv'}
_PREP_ALT = '|'.join(PREPS)
_RE_DE_PLUS = re.compile(r'\b(%s)\s*\+\s*(Akkusativ|Dativ|Genitiv)\b' % _PREP_ALT)
_RE_DE_MIT_CASE = re.compile(r'\bmit\s+(?:dem\s+)?(Genitiv|Dativ|Akkusativ)(?:objekt)?\b')
_RE_DE_MIT_PREP = re.compile(r'\bmit\s+[„"»]?(%s)[“"«]?\s+und\s+(Akkusativ|Dativ|Genitiv)\b' % _PREP_ALT)
_RE_DE_PREP = re.compile(r'(?<![\wäöüß])(%s)(?![\wäöüß])' % _PREP_ALT)
_RE_DE_CASE_AFTER = re.compile(r'^(?:[\wäöüß/.]+\s+){0,3}?\((Akkusativ|Dativ|Genitiv|Akk\.|Dat\.|Gen\.)\)')
_RE_DE_OBJ = re.compile(r'^(jemanden|jemandem|jemandes|jemand|jmdn\.?|jmdm\.?|etwas|etw\.?|einer Sache|eine Sache)')
_RE_DE_CAT = re.compile(r'Verb mit Präposition (\S+) \+ (Akkusativ|Dativ|Genitiv)')
_RE_RU_GOV = re.compile(r'\((?:(%s)\s+)?([ADG])\)' % _PREP_ALT)
_RE_EN_TOKEN = re.compile(r'^(:)?([A-Za-zäöüß]+)(?:\(([a-z&]+)\))?$')


def gov_pattern(prep, case):
    if prep and not case:
        case = FIXED_CASE.get(prep)
    if prep and case:
        return '%s + %s' % (prep, case)
    if prep:
        return prep
    return '+ ' + case if case else None


def gov_en_obj(spec):
    """Parse the argument of the enwiktionary {{+obj}} template, e.g. 'acc<someone> + :auf(acc)<x>/:zu(dat)<y>'."""
    out = []
    spec = re.sub(r'<[^<>]*>', '', spec or '')
    for tok in re.split(r'\s*\+\s*|/', spec):
        m = _RE_EN_TOKEN.match(tok.strip())
        if not m:
            continue
        colon, word, arg = m.groups()
        if colon:
            w = word.lower()
            if w not in PREP_SET:
                continue
            if arg == 'inf':
                out.append('zu + Infinitiv' if w == 'zu' else None)
            elif arg in CASE_ABBR:
                out.append(gov_pattern(w, CASE_ABBR[arg]))
            elif arg is None:
                out.append(gov_pattern(w, None))
        elif word in ('acc', 'dat', 'gen') and arg is None:
            out.append(gov_pattern(None, CASE_ABBR[word]))
    return [x for x in out if x]


def gov_de_sense(lemma, s):
    out = []
    for c in s.get('categories') or []:
        name = c.get('name', '') if isinstance(c, dict) else str(c)
        m = _RE_DE_CAT.search(name)
        if m and m.group(1) in PREP_SET:
            out.append(gov_pattern(m.group(1), m.group(2)))
    T = s.get('tags') or ()
    for t, case in (('with-dative', 'Dativ'), ('with-accusative', 'Akkusativ'), ('with-genitive', 'Genitiv')):
        if t in T:
            out.append(gov_pattern(None, case))
    low = lemma.lower()
    for r in s.get('raw_tags') or []:
        if not r or len(r) > 90:
            continue
        for m in _RE_DE_PLUS.finditer(r):
            out.append(gov_pattern(m.group(1), m.group(2)))
        for m in _RE_DE_MIT_PREP.finditer(r):
            out.append(gov_pattern(m.group(1), m.group(2)))
        for m in _RE_DE_MIT_CASE.finditer(r):
            out.append(gov_pattern(None, m.group(1)))
        if re.search(r'(?<![\wäöüß])%s(?![\wäöüß])' % re.escape(low), r.lower()):
            for m in re.finditer(r'(?<![\wäöüß])(\S+ )?(jemandem|jemanden)(?![\wäöüß])', r):
                if (m.group(1) or '').strip(' (').lower() not in PREP_SET:
                    out.append(gov_pattern(None, 'Dativ' if m.group(2) == 'jemandem' else 'Akkusativ'))
            for m in _RE_DE_PREP.finditer(r):
                prep = m.group(1)
                if prep == low:
                    continue
                rest = r[m.end():].lstrip(' (')
                mc = _RE_DE_CASE_AFTER.match(rest)
                mo = _RE_DE_OBJ.match(rest)
                case = None
                if mc:
                    case = CASE_ABBR[mc.group(1)]
                elif mo and mo.group(1) in ('jemanden', 'jmdn', 'jmdn.'):
                    case = 'Akkusativ'
                elif mo and mo.group(1) in ('jemandem', 'jmdm', 'jmdm.'):
                    case = 'Dativ'
                elif not mo and rest.strip(' )'):
                    continue        # preposition followed by ordinary words: not a government note
                out.append(gov_pattern(prep, case))
    return [x for x in out if x]


def gov_ru_sense(gloss, raw_tags):
    out = []
    for m in _RE_RU_GOV.finditer(gloss):
        out.append(gov_pattern(m.group(1), CASE_ABBR[m.group(2)]))
    for r in raw_tags or ():
        r = r.lower()
        if 'дат' in r and ('с дат' in r or '+ дат' in r):
            out.append('+ Dativ')
        if ('с вин' in r) or ('аккузатив' in r):
            out.append('+ Akkusativ')
        if ('с род' in r) or ('+ генитив' in r):
            out.append('+ Genitiv')
    return [x for x in out if x]


# ------------------------------------------------------------------ source record extraction

MAX_EX = 200
DE_TAG_DROP = {'form-of', 'no-gloss'}
EN_TAG_DROP = {'strong', 'weak', 'mixed', 'masculine', 'feminine', 'neuter', 'irregular', 'preterite-present',
               'class-1', 'class-2', 'class-3', 'class-4', 'class-5', 'class-6', 'class-7', 'form-of', 'alt-of'}


def join_tags(*lists):
    out = []
    for lst in lists:
        for t in lst or ():
            t = clean(t)
            if t and len(t) <= 60 and t not in out:
                out.append(t)
    return ', '.join(out) if out else None


# Where a sentence comes from. `text` is the sentence as the German page writes it: the dictionary may take the same
# sentence from another Wiktionary with other marks, and the page's own reference is found by this text.
Source = collections.namedtuple('Source', 'lang page gloss ref text', defaults=(None,))
Candidate = collections.namedtuple('Candidate', 'text source translation is_example', defaults=(None, False))


# {SHA-256 of a text as an extract gives it: (the text repaired, its reference or None, whether the reference is
# replaced)}: private/dict-build/text-fixes.tsv, set by build() for a release that does not read its records as
# given. A text that an extract cut, joined to its source or left with a mark of the page is repaired here, before
# anything compares, counts or hashes it.
TEXT_FIXES = {}
# {(headword, part of speech, sense number, sense as shown): the sense corrected by hand}: dict-build/sense-fixes.tsv,
# set by build() like TEXT_FIXES. SENSES_MET holds the rows that a sense of a record met.
SENSE_FIXES = {}
SENSES_MET = set()


def repaired(text, ref):
    """The text and the reference of a record, with the repair that text-fixes.tsv holds for this text."""
    fix = TEXT_FIXES.get(sentence_hash(text)) if TEXT_FIXES and text else None
    if not fix:
        return text, ref
    fix[3].add(sentence_hash(text))
    return fix[0], fix[1] if fix[2] else ref


def extract_de(o, lemma, pos, removed):
    senses = []
    for s in o.get('senses') or []:
        gl = [clean(g) for g in (s.get('glosses') or []) if g]
        if not gl:
            continue
        fix = (lemma, pos, clean(s.get('sense_index') or ''), ': '.join(gl))
        if fix in SENSE_FIXES:
            gl = [SENSE_FIXES[fix]]
            SENSES_MET.add(fix)
        ex = []
        for e in s.get('examples') or []:
            given = clean(e.get('text'))
            t, ref = repaired(given, clean(e.get('ref')) or None)
            if removed and (sentence_hash(t) in removed or sentence_hash(given) in removed):
                continue
            if 0 < len(t) <= MAX_EX and len(ex) < 3:
                ex.append(Candidate(t, Source('de', o['word'], joined_sense(gl), ref, given)))
        senses.append({'idx': clean(s.get('sense_index') or ''), 'de': ': '.join(gl),
                       'tags': join_tags([t for t in (s.get('tags') or ()) if t not in DE_TAG_DROP],
                                         s.get('topics'), s.get('raw_tags')),
                       'ex': ex, 'gov': gov_de_sense(lemma, s)})
    tr = {'en': [], 'ru': []}
    for t in o.get('translations') or []:
        lc = t.get('lang_code')
        if lc in tr and not t.get('uncertain') and t.get('word'):
            tr[lc].append((t['word'], parse_idx(t.get('sense_index'))))
    expr = []
    for x in o.get('expressions') or []:
        w = clean(x.get('word'))
        if w:
            expr.append(w)
    prov = [clean(x.get('word')) for x in o.get('proverbs') or [] if x.get('word')]
    derived = [clean(x.get('word')) for x in o.get('derived') or [] if x.get('word')]
    return {'word': o['word'], 'senses': senses, 'tr': tr, 'expr': expr, 'prov': prov, 'derived': derived}


# What the English Wiktionary shows where a quotation has no translation yet. The extract gives it as the
# translation; it is a request to the editors and says nothing about the sentence.
_TRANSLATION_REQUEST = re.compile(
    r'\s*\(please add an English translation of this (?:quotation|quote|usage example)\)\s*')


def own_translation(text):
    """The translation of an example without Wiktionary's request for one; None when nothing else is left."""
    return _TRANSLATION_REQUEST.sub(' ', text).strip() or None if text else text


# A reference that says whose English stands beside the quotation: "(with ABC translation)", "(with Anna Beispiel's
# translation)". The English is then the same passage in that translation, a parallel text, and no translation of the
# German words: the two can differ in what they say.
_PARALLEL = re.compile(r"\(with ([^()]{1,40}?)(?:['’]s)? translation\)")


def parallel_translation(translation, ref):
    """The English of a quotation whose reference names the translation it is taken from, with that name after it:
    "… (ABC)". As given where the reference names none; None where the marked text would pass the length an example
    may have, so that an unmarked parallel text is never shown as the translation."""
    named = _PARALLEL.search(ref or '') if translation else None
    if not named:
        return translation
    mark = ' (%s)' % named.group(1).strip()
    marked = translation if translation.endswith(mark) else translation + mark
    return marked if len(marked) <= MAX_EX else None


def title_translation(translation, ref):
    """None where the English of a quotation is the English title of its work and no translation of the sentence.
    The English Wiktionary writes that title in square brackets after the German one, "Ein Buch [A Book]", and where
    the quotation has no translation the extract gives the title as the translation: with the brackets closed on the
    title, or with a space before the closing one. Read as given, the name of a book stands under a German sentence
    as what the sentence says. The sentence stays an example with its credit; it has no English."""
    if not translation or not ref:
        return translation
    return None if re.search(r'\[\s*%s\s*\]' % re.escape(translation.strip()), ref) else translation


# A request of Wiktionary's editors that the extract leaves in a text: for a translation, for the German text itself,
# for the title of the work. "(please add the primary text of this usage example)" stands where the sentence is not.
_REQUEST = re.compile(r'\((?:please add [^()]{1,70}|Please provide [^()]{1,40})\)')

# The commonest words of English and of German: enough to tell a passage of an English writer, cited for a German
# word in it, from a German sentence. A dialect line with "a" for "ein" has German words beside it.
_ENGLISH = frozenset('the and of to a that was is it his her with for as had he she be at by on not this which from '
                     'were are have has but they you an or their one all would there been its into than them then '
                     'some what when who will no more out up only can so said if about my me do very our your '
                     'we'.split())
_GERMAN = frozenset('der die das und zu den von mit sich des auf für ist im dem nicht ein eine als auch es an er sie '
                    'wir war daß dass ich du ihr ihm ihn einen einem einer eines noch nur wie so aber oder wenn was '
                    'wird werden hat haben sind bei nach aus um über vor durch man mir mich dir dich uns euch kein '
                    'keine zum zur am'.split())
# A verse and its translation written after it on the same line: "… die Tat. — We are …".
_BESIDE = re.compile(r'\S(?:\s+\S+){3,} — \S+(?:\s+\S+){3,}')


def reads_english(text):
    """Whether a text is English by its commonest words: three of them or more, and over twice the German ones."""
    words = re.findall(r'[a-zäöüß]+', text.lower())
    english = sum(w in _ENGLISH for w in words)
    return english >= 3 and english > 2 * sum(w in _GERMAN for w in words)


# The last release that took an example of the English extract as the extract gives it. `--as-of` builds the sources
# of such a release as it read them: its index must name the sentences its database shows.
AS_GIVEN_UNTIL = '2026-12-11'


def english_example(e, as_given=False):
    """An example of the English extract as (sentence, reference, translation, text as given), or None where the
    record holds no sentence that can be told from the rest.

    The English Wiktionary writes a quotation in lines: the work, the passage, its translation. The extract files
    them one field too far in two cases, and `roman`, a romanisation that German does not have, is the sign.

    Where the page uses no quotation template, the extract gives the work as the text and the sentence as `roman`,
    or the work and the sentence as two lines of the text, which `clean` joins. Read as given, the name of a book
    stands in the dictionary as a German sentence, beside the translation of a sentence that is not there. Here the
    work is the reference and the sentence the text. Such a record is left out when its lines cannot be told apart:
    a work alone, or more lines than a work and a sentence (a verse, or the translation written under it). It is
    left out too when the line that would be the sentence is no German one: a passage of an English writer who uses
    the German word, or a verse with its translation after a dash on the same line.

    Where the record has a reference of its own and `roman` as well, the extract cut the passage: the text is its
    first lines, its heading, or the words "Translation:" with the English edition, and the last line stands in
    `roman`. What is German and what is not cannot be told there, so the record is left out.

    A text that holds a request of Wiktionary's editors is left out too: the extract joined the request to the
    sentence, or the request stands for a sentence that nobody wrote.

    `as_given` reads the record as the release of 2026-12-11 did. The text as given is the line that release
    showed: a removal may name it (removed.tsv, not-examples.tsv)."""
    given = clean(e.get('text'))
    ref = clean(e.get('ref')) or None
    translation = clean(e.get('translation') or e.get('english'))
    if as_given:
        return given, ref, translation, given
    text, second = given, clean(e.get('roman'))
    if e.get('type') == 'quotation' and not ref:
        lines = [line for line in map(clean, (e.get('text') or '').split('\n')) if line]
        if len(lines) == 1 and second:
            text, ref = second, lines[0]
        elif len(lines) == 2 and not second:
            ref, text = lines
        else:
            return None
        if reads_english(text) or _BESIDE.search(text):
            return None
    elif ref and second:
        return None
    if _REQUEST.search(text):
        return None
    return text, ref, translation, given


def english_leftovers(path):
    """The SHA-256 of every line of the English extract that english_example does not take as a sentence: the text
    as given of a record it reads otherwise or leaves out, and the work of a quotation that stands where the text
    should. None of them may be a sentence of the database (audit_examples)."""
    left = set()
    for o in read_jsonl_gz(path):
        for s in o.get('senses') or ():
            for e in s.get('examples') or ():
                given = clean(e.get('text'))
                parts = english_example(e)
                if not given or (parts and parts[0] == given):
                    continue
                left.add(sentence_hash(given))
                if e.get('type') == 'quotation' and not clean(e.get('ref')):
                    left.add(sentence_hash(clean(e['text'].split('\n')[0])))   # the work: the first line
    return left


def audit_examples(db, left):
    """Stop when the database shows, as a German sentence, a line that is the work of a quotation (`left`, from
    english_leftovers), or a text or translation that holds a request of Wiktionary's editors. Whatever extract or
    rule brought it there: this reads the finished rows."""
    found = []
    for table, columns in (('example', ('de', 'en', 'ru')), ('government', ('example_de', 'example_en', 'example_ru')),
                           ('expression', ('de', 'en', 'ru'))):
        for row in db.execute('SELECT entry_id, ord, %s FROM %s' % (', '.join(columns), table)):
            texts = [t for t in row[2:] if t]
            if row[2] and sentence_hash(row[2]) in left:
                found.append('%s %d #%d: the work of a quotation as its sentence: %s' % (table, *row[:3]))
            elif any(_REQUEST.search(t) for t in texts):
                found.append('%s %d #%d: a request of an editor: %s' % (table, *row[:2], ' | '.join(texts)))
    if found:
        raise ValueError('%d rows are no sentences, first: %s' % (len(found), found[0][:300]))
    return len(left)


def extract_en(o, lemma, pos, removed, as_given=False):
    senses = []
    for s in o.get('senses') or []:
        T = s.get('tags') or ()
        if en_sense_kind(s, pos)[0] != 'lemma':
            continue
        gl = [clean(g) for g in (s.get('glosses') or []) if g]
        if not gl:
            continue
        ex = []
        for e in s.get('examples') or []:
            parts = english_example(e, as_given)
            if not parts:
                continue
            t, ref, tr, given = parts
            if removed and (sentence_hash(t) in removed or sentence_hash(given) in removed):
                continue
            # Eligible: an example or a quotation that Wiktionary translates, and a quotation whose translation it
            # still asks for. The second is a German sentence with a credit: it is taken like the first, by its
            # place on the page, and it carries no translation. What the request stood for is decided here, before
            # the examples are ranked.
            if 0 < len(t) <= MAX_EX and tr and len(tr) <= MAX_EX and len(ex) < 3:
                page = o.get('original_title') or o['word']
                own = own_translation(tr)
                if not as_given:
                    own = parallel_translation(title_translation(own, ref), ref)
                ex.append(Candidate(t, Source('en', page, joined_sense(gl), ref), own, e.get('type') == 'example'))
        gov = []
        for it in s.get('info_templates') or []:
            if it.get('name') == '+obj':
                gov.extend(gov_en_obj((it.get('args') or {}).get('2')))
        for r in s.get('raw_tags') or []:
            m = re.match(r'^with (\w+)$', r)
            if m and m.group(1) in PREP_SET:
                gov.append(gov_pattern(m.group(1), None))
        senses.append({'en': ': '.join(gl), 'item_src': gl[-1],
                       'tags': join_tags([t for t in T if t not in EN_TAG_DROP], s.get('topics'), s.get('raw_tags')),
                       'ex': ex, 'gov': gov})
    derived = []
    for key in ('derived', 'related'):
        for x in o.get(key) or []:
            w = clean(x.get('word'))
            if w:
                derived.append((w, clean(x.get('english') or x.get('translation') or '') or None))
    return {'word': o['word'], 'original_title': o.get('original_title'), 'senses': senses, 'derived': derived}


_RU_NAME_CAT = re.compile(r'^(Топонимы|Имена собственные|Мужские имена|Женские имена|Немецкие мужские имена|'
                          r'Немецкие женские имена|Фамилии|Города|Названия городов|Названия рек|Названия морей|'
                          r'Страны|Названия стран)')


def ru_is_name(o):
    for c in o.get('categories') or []:
        name = c.get('name', '') if isinstance(c, dict) else str(c)
        if _RU_NAME_CAT.match(name):
            return True
    return False


def extract_ru(o, lemma, pos, removed):
    senses = []
    for s in o.get('senses') or []:
        T = s.get('tags') or ()
        if 'form-of' in T or s.get('form_of'):
            continue
        gl = [clean_ru(g) for g in (s.get('glosses') or []) if g and 'Шаблон:' not in g]
        if not gl:
            continue
        ex = []
        for e in s.get('examples') or []:
            given = clean(e.get('text'))
            t, ref = repaired(given, clean(e.get('ref')) or None)
            if removed and (sentence_hash(t) in removed or sentence_hash(given) in removed):
                continue
            tr = clean_ru(e.get('translation'))
            if 0 < len(t) <= MAX_EX and tr and len(tr) <= MAX_EX and len(ex) < 3:
                ex.append(Candidate(t, Source('ru', o['word'], gl[-1], ref), tr))
        g = gl[-1]
        senses.append({'ru': g if len(g) <= 300 else g[:299] + '…', 'tags': join_tags(s.get('raw_tags')), 'ex': ex,
                       'gov': gov_ru_sense(g, s.get('raw_tags'))})
    phrases = []
    for x in o.get('derived') or []:
        w = clean(x.get('word'))
        m = re.match('^[^Ѐ-ӿ:]+', w)       # German part before a colon / the Russian translation
        w = m.group(0).strip() if m else ''
        if w and ' ' in w and len(w) <= 60 and ok_surface(w):
            phrases.append(w)
    return {'word': o['word'], 'senses': senses, 'phrases': phrases}


# ------------------------------------------------------------------ entries

class Entry(object):
    __slots__ = ('lemma', 'pos', 'de', 'en', 'ru', 'mde', 'men', 'mru', 'id', 'gender', 'article', 'key_forms',
                 'table', 'forms', 'freq', 'en_items', 'ru_items', 'en_txt', 'ru_txt', 'solo', 'rich',
                 'examples', 'government', 'suppressed')

    def __init__(self, lemma, pos):
        self.lemma = lemma
        self.pos = pos
        self.de = None
        self.en = []
        self.ru = []
        self.mde = None
        self.men = []
        self.mru = []
        self.id = None
        self.freq = None
        self.forms = None
        self.solo = True
        self.suppressed = False

    def morph(self):
        ms = []
        if self.mde:
            ms.append(self.mde)
        ms.extend(self.men)
        ms.extend(self.mru)
        return ms


def sig_score(a, b):
    sc = 0
    for k, w in (('pp', 2), ('past', 1), ('aux', 1), ('pl', 1), ('gen', 1)):
        if a.get(k) and b.get(k) and a[k] & b[k]:
            sc += w
    if a.get('g') and a.get('g') == b.get('g'):
        sc += 2
    return sc


def best_homograph(cands, m):
    """Among entries with the same lemma and part of speech pick the one whose inflection matches `m`;
    ties go to the entry with more senses and translations."""
    if len(cands) == 1:
        return cands[0]

    def key(c):
        ms = c.morph()
        d = c.de
        rich = (len(d['senses']) + len(d['tr']['en']) + len(d['tr']['ru']) if d else 0) + sum(len(x['senses']) for x in c.en)
        return (sig_score(ms[0].sig if ms else {}, m.sig), rich)

    return max(cands, key=key)


CHAIN_OK = {'participle past', 'participle present', 'comparative', 'superlative', 'old spelling', 'gerundive'}


class _Dropped(object):
    """The sentences an entry must not show: those taken down everywhere and the lines listed for it alone
    (not-examples.tsv). It notes each line of the entry's own list that it meets."""

    def __init__(self, removed, own, met):
        self.removed, self.own, self.met = removed, own, met

    def __contains__(self, h):
        if h in self.own:
            self.met.add(h)
            return True
        return h in self.removed


class Builder(object):
    def __init__(self, removed, not_examples=None, as_given=False):
        self.removed = removed
        self.not_examples = not_examples or {}
        self.as_given = as_given    # english_example: the English records as the release of 2026-12-11 read them
        self.met = collections.defaultdict(set)   # (lemma, pos) -> the lines of not-examples.tsv found in a record
        self.entries = []
        self.by_key = collections.defaultdict(list)      # (lemma, pos) -> [Entry]
        self.by_lemma = collections.defaultdict(list)
        self.names = set()
        self.links = []           # (surface, pos or None, target lemma, tag or None)
        self.stats = collections.Counter()

    def dropped(self, lemma, pos):
        own = self.not_examples.get((lemma, pos))
        return _Dropped(self.removed, own, self.met[(lemma, pos)]) if own else self.removed

    def check_not_examples(self):
        """A row that no record of its entry met is mistyped or out of date: the line it means would stay."""
        stale = sorted((key, h) for key, own in self.not_examples.items() for h in own - self.met[key])
        if stale:
            raise ValueError('not-examples.tsv: %d rows match no example of their entry, first %s %s…'
                             % (len(stale), ' '.join(stale[0][0]), stale[0][1][:16]))

    def new_entry(self, lemma, pos):
        e = Entry(lemma, pos)
        self.entries.append(e)
        self.by_key[(lemma, pos)].append(e)
        self.by_lemma[lemma].append(e)
        return e

    def candidates(self, lemma, pos):
        c = self.by_key.get((lemma, pos))
        if c:
            return c
        for p in POS_ALT.get(pos, ()):
            c = self.by_key.get((lemma, p))
            if c:
                return c
        return []

    # ---- source 1: dewiktionary
    def load_dewikt(self, path):
        for o in read_jsonl_gz(path):
            word = clean(o.get('word'))
            if not word:
                continue
            tags = o.get('tags') or ()
            pos0 = o.get('pos')
            if 'form-of' in tags:
                p = DE_POS.get(pos0)
                if pos0 == 'unknown':
                    p = None
                for s in o.get('senses') or []:
                    g = first(s.get('glosses') or []) or ''
                    for t in (s.get('form_of') or [])[:2]:
                        tw = clean(t.get('word'))
                        if tw and tw != word:
                            self.links.append((word, p, tw, de_formof_tag(g, p)))
                self.stats['dewikt form-of records'] += 1
                continue
            if 'alt-of' in tags:
                for s in o.get('senses') or []:
                    for t in (s.get('alt_of') or [])[:2]:
                        tw = clean(t.get('word'))
                        if tw and tw != word:
                            self.links.append((word, None, tw, 'old spelling'))
                self.stats['dewikt old-spelling records'] += 1
                continue
            if pos0 == 'name':
                self.names.add(word)
                self.stats['dewikt proper names skipped'] += 1
                continue
            pos = DE_POS.get(pos0)
            if not pos or not norm_de(word):
                self.stats['dewikt other records skipped'] += 1
                continue
            d = extract_de(o, word, pos, self.dropped(word, pos))
            if not d['senses']:
                self.stats['dewikt lemma records without gloss skipped'] += 1
                continue
            e = self.new_entry(word, pos)
            e.de = d
            e.mde = morph_for('de', o, word, pos)
            self.stats['dewikt lemma records'] += 1

    # ---- source 2: enwiktionary
    def load_enwikt(self, path):
        pending = collections.defaultdict(list)
        for o in read_jsonl_gz(path):
            word = clean(o.get('word'))
            if not word:
                continue
            pos0 = o.get('pos')
            if pos0 == 'name':
                self.names.add(word)
                self.stats['enwikt proper names skipped'] += 1
                continue
            pos = EN_POS.get(pos0)
            for s in o.get('senses') or []:
                kind, tag = en_sense_kind(s, pos)
                if kind == 'lemma':
                    continue
                for t in ((s.get('form_of') or []) + (s.get('alt_of') or []))[:2]:
                    tw = clean(t.get('word'))
                    if tw and tw != word and pos:
                        self.links.append((word, pos, tw, tag))
            if not pos or not norm_de(word):
                self.stats['enwikt other records skipped'] += 1
                continue
            d = extract_en(o, word, pos, self.dropped(word, pos), self.as_given)
            if not d['senses']:
                self.stats['enwikt form-of records'] += 1
                continue
            self.stats['enwikt lemma records'] += 1
            m = morph_for('en', o, word, pos)
            cands = self.candidates(word, pos)
            if cands:
                best = best_homograph(cands, m)
                best.en.append(d)
                best.men.append(m)
                self.stats['enwikt lemma records merged into dewikt entries'] += 1
            else:
                pending[(word, pos)].append((d, m))
        for (word, pos), recs in pending.items():
            groups = []
            for d, m in recs:
                for g in groups:
                    if (g.men[0].gender, g.men[0].key_forms) == (m.gender, m.key_forms):
                        g.en.append(d)
                        g.men.append(m)
                        break
                else:
                    e = self.new_entry(word, pos)
                    e.en.append(d)
                    e.men.append(m)
                    groups.append(e)
                    self.stats['entries only in enwikt'] += 1

    # ---- source 3: ruwiktionary
    def load_ruwikt(self, path):
        for o in read_jsonl_gz(path):
            word = clean(o.get('word'))
            if not word:
                continue
            pos = RU_POS.get(o.get('pos'))
            for s in o.get('senses') or []:
                for t in (s.get('form_of') or [])[:2]:
                    tw = clean(t.get('word'))
                    if tw and tw != word and pos:
                        self.links.append((word, pos, tw, None))
            if not pos or not norm_de(word):
                self.stats['ruwikt other records skipped'] += 1
                continue
            if ru_is_name(o):
                self.stats['ruwikt proper names skipped'] += 1
                continue
            d = extract_ru(o, word, pos, self.dropped(word, pos))
            if not d['senses']:
                self.stats['ruwikt records without gloss skipped'] += 1
                continue
            self.stats['ruwikt lemma records'] += 1
            m = morph_for('ru', o, word, pos)
            cands = self.candidates(word, pos)
            if cands:
                best = best_homograph(cands, m)
                best.ru.append(d)
                best.mru.append(m)
                self.stats['ruwikt lemma records merged into existing entries'] += 1
            elif word in self.names and word not in self.by_lemma:
                self.stats['ruwikt proper names skipped'] += 1
            elif pos == 'noun' and word[:1].islower() and word.capitalize() in self.by_lemma:
                self.stats['ruwikt lower-case duplicates of nouns skipped'] += 1
            else:
                e = self.new_entry(word, pos)
                e.ru.append(d)
                e.mru.append(m)
                self.stats['entries only in ruwikt'] += 1

    # ---- morphology per entry
    def finalize_morph(self):
        for key, lst in self.by_key.items():
            if len(lst) > 1:
                for e in lst:
                    e.solo = False
        for e in self.entries:
            ms = e.morph()
            e.gender = e.article = e.key_forms = None
            e.table = []
            if e.pos == 'noun':
                for m in ms:
                    if m.gender:
                        e.gender, e.article = m.gender, m.article
                        break
            if e.pos in ('noun', 'verb', 'adj'):
                for m in ms:
                    if m.key_forms:
                        e.key_forms = m.key_forms
                        break
            for m in ms:
                if m.table and (not e.table or (e.pos == 'verb' and len(e.table) < 18 and len(m.table) > len(e.table))):
                    e.table = m.table
            forms = collections.OrderedDict()
            forms[e.lemma] = []
            for m in ms:
                for surface, tag in m.forms:
                    lst = forms.setdefault(surface, [])
                    if tag and tag not in lst:
                        lst.append(tag)
                    if e.pos == 'verb' and ' ' in surface:
                        toks = surface.split()
                        if any(t in REFL for t in toks):
                            bare = ' '.join(t for t in toks if t not in REFL)
                            if bare:
                                lst2 = forms.setdefault(bare, [])
                                if tag and tag not in lst2:
                                    lst2.append(tag)
            e.forms = forms
            e.mde = None
            e.men = e.mru = ()

    # ---- inflected-form records -> form rows
    def resolve_links(self):
        by_word = collections.defaultdict(list)
        for surface, pos, target, tag in self.links:
            by_word[surface].append((pos, target, tag))

        def resolve(target, pos, depth, seen):
            ents = [e for e in self.by_lemma.get(target, ()) if pos is None or e.pos == pos]
            if ents:
                return ents, None
            if depth < 2 and target not in self.names:
                for p2, t2, tag2 in by_word.get(target, ()):
                    if t2 == target or t2 in seen or tag2 not in CHAIN_OK:
                        continue
                    r, _ = resolve(t2, p2, depth + 1, seen + (target,))
                    if r:
                        return r, tag2
            return list(self.by_lemma.get(target, ())), None

        added = 0
        unresolved = 0
        for surface, pos, target, tag in self.links:
            if not ok_surface(surface) and not norm_de(surface):
                continue
            ents, hop = resolve(target, pos, 0, ())
            if not ents:
                unresolved += 1
                continue
            if hop and hop.startswith('participle'):
                tag = hop + ' declined'
            elif hop in ('comparative', 'superlative'):
                tag = hop
            elif hop and not tag:
                tag = hop
            if any(surface in e.forms for e in ents):
                for e in ents:
                    lst = e.forms.get(surface)
                    if lst is not None and tag and not lst and surface != e.lemma:
                        lst.append(tag)
                continue
            for e in ents:
                e.forms[surface] = [tag] if tag else []
                added += 1
        self.stats['form-of links'] = len(self.links)
        self.stats['form-of links unresolved (target lemma not an entry)'] = unresolved
        self.stats['form rows added from form-of links'] = added
        self.links = None

    # ---- frequency
    def assign_freq(self, path):
        """Lemma frequency estimated from a lower-cased list of surface forms.

        Entries sharing lemma and part of speech form one unit.  A list word that belongs to exactly one unit is
        credited to it.  An ambiguous word is split in proportion to (evidence from other words + prior * count);
        the prior favours function words, units whose lemma is the word itself, and richer dictionary entries.
        """
        freq = []
        with open(path, encoding='utf-8') as f:
            for line in f:
                parts = line.split()
                if len(parts) == 2 and parts[1].isdigit():
                    freq.append((unicodedata.normalize('NFC', parts[0]).lower(), int(parts[1])))
        unit_of = {}
        units = []                 # [lemma, pos, rich, [entry indexes]]
        for i, e in enumerate(self.entries):
            k = (e.lemma, e.pos)
            u = unit_of.get(k)
            if u is None:
                u = unit_of[k] = len(units)
                units.append([e.lemma, e.pos, e.rich, []])
            units[u][3].append(i)
            units[u][2] = max(units[u][2], e.rich)
        cand = collections.defaultdict(list)
        for i, e in enumerate(self.entries):
            u = unit_of[(e.lemma, e.pos)]
            acronym = len(e.lemma) > 1 and e.lemma.isupper()
            for surface in e.forms:
                if ' ' in surface:
                    continue
                low = surface.lower()
                if acronym and low.capitalize() in self.names:
                    continue            # 'TOM' must not collect the count of the first name 'tom'
                lst = cand[low]
                if u not in lst:
                    lst.append(u)
        uniq_ev = collections.Counter()
        matched = 0
        scaled = []
        for w, c in freq:
            us = cand.get(w) if len(w) > 1 else None      # one-letter tokens of the list are clitics ('s, 'n)
            if us:
                matched += 1
                if w.capitalize() in self.names:
                    c = c * min(1.0, max(units[u][2] for u in us) / 20.0)
                scaled.append((w, c))
                if len(us) == 1:
                    uniq_ev[us[0]] += c
        freq_all, freq = freq, scaled
        score = collections.Counter(uniq_ev)
        contrib = {}
        for _ in range(3):
            new_score = collections.Counter(uniq_ev)
            new_contrib = {}
            for w, c in freq:
                us = cand.get(w)
                if not us or len(us) == 1:
                    continue
                rmax = float(max(units[u][2] for u in us))

                def strong(u):      # a function word that plausibly owns the list word
                    lemma, pos, rich = units[u][0], units[u][1], units[u][2]
                    if pos in ('pron', 'det'):
                        return True
                    if pos in ('conj', 'particle'):
                        return rich >= 8
                    return pos == 'prep' and lemma == w and rich >= 8 and rich == rmax

                is_strong = [strong(u) for u in us]
                has_closed = any(is_strong)
                prev = contrib.get(w)
                weights = []
                for k, u in enumerate(us):
                    lemma, pos, rich = units[u][0], units[u][1], units[u][2]
                    share = rich / rmax
                    capped = pos == 'verb'      # a verb whose own forms are rare cannot own a frequent word
                    if has_closed:
                        if is_strong[k]:
                            prior = 1.0
                        elif lemma == w:
                            prior = share * share           # same lower-case word, other part of speech
                        elif lemma.lower() == w:
                            prior = 0.02 * min(1.0, rich / 40.0) ** 2    # capitalised homograph of a function word
                        else:
                            prior = 0.01 * share            # inflected form of another lemma
                    elif lemma == w:
                        prior = 0.5 * share
                    elif lemma.lower() == w:
                        prior = 0.5 * share * share         # capitalised homograph (the list is lower-cased)
                    else:
                        prior = 0.02 * share * share
                    if len(lemma) > 1 and lemma.isupper():
                        prior *= 0.01                       # acronyms rarely are the lower-case word of the list
                    pw = prior * c
                    if capped:
                        pw = min(pw, 5.0 * uniq_ev[u] + 1.0)
                    # evidence = what the unit earned from all other words in the previous round
                    weights.append(max(score[u] - (prev[k] if prev else 0.0), 0.0) + pw)
                tot = sum(weights)
                parts = [c * wt / tot for wt in weights]
                new_contrib[w] = parts
                for u, part in zip(us, parts):
                    new_score[u] += part
            score, contrib = new_score, new_contrib
        ranked = sorted((u for u in score if score[u] > 0), key=lambda u: (-score[u], u))
        r = 0
        for u in ranked:
            for i in sorted(units[u][3], key=lambda i: (-self.entries[i].rich, i)):
                r += 1
                self.entries[i].freq = r
        self.stats['frequency list words'] = len(freq_all)
        self.stats['frequency list words matched to a form'] = matched
        self.stats['entries with freq_rank'] = r


# ------------------------------------------------------------------ per-entry content

def de_tr_items(e, lang):
    """dewiktionary translations as [(item, sense_position)] ordered by sense."""
    d = e.de
    if not d:
        return []
    order = {}
    for i, s in enumerate(d['senses']):
        order.setdefault(s['idx'], i)
    out = []
    for n, (word, idxs) in enumerate(d['tr'][lang]):
        si = min([order[i] for i in idxs if i in order] or [len(order)])
        items = en_items(word, e.pos) if lang == 'en' else ru_items(word)
        for it in items:
            out.append((si, n, it, idxs))
    out.sort(key=lambda x: (x[0], x[1]))
    return out


def interleave(sources):
    """sources: [[items of sense 0], [items of sense 1], ...] per source -> [(item, sense_i, pos_i, source_i)]."""
    out = []
    for si in range(max([len(s) for s in sources] or [0])):
        for k, s in enumerate(sources):
            if si < len(s):
                for pi, it in enumerate(s[si]):
                    out.append((it, si, pi, k))
    return out


def build_translations(e):
    """Sets e.en_items / e.ru_items = [(item, sense_i, pos_i)] and the short strings e.en_txt / e.ru_txt."""
    def by_sense(lang):
        groups = collections.defaultdict(list)
        for si, n, it, idxs in de_tr_items(e, lang):
            groups[si].append(it)
        return [groups[k] for k in sorted(groups)]

    en_wikt = [en_items(s['item_src'], e.pos) for d in e.en for s in d['senses']]
    de_ru = by_sense('ru')
    ru_wikt = []
    if e.solo or not de_ru:
        ru_wikt = [ru_items(s['ru']) for d in e.ru for s in d['senses']]

    def merge(sources, norm, ok):
        seen = set()
        items = []
        for it, si, pi, k in interleave(sources):
            key = norm(it)
            if key and key not in seen:
                seen.add(key)
                items.append((it, si, pi, k))
        short, used = [], collections.Counter()
        for it, si, pi, k in items:              # at most two per source sense, most common sense first
            if ok(it) and used[(k, si)] < 2 and len(short) < 6:
                used[(k, si)] += 1
                short.append(it)
        for it, si, pi, k in items:
            if ok(it) and it not in short and len(short) < 6:
                short.append(it)
        return [(it, si, pi) for it, si, pi, k in items], short

    e.en_items, short_en = merge([en_wikt, by_sense('en')], norm_en, lambda it: len(it) <= 40 and len(it.split()) <= 5)
    e.ru_items, short_ru = merge([de_ru, ru_wikt], norm_ru, lambda it: True)
    if not short_en:
        for d in e.en:
            for s in d['senses']:
                g = strip_paren(s['item_src']).strip(' .;,:')
                if g and len(g) <= 90 and not _EN_META.match(g):
                    short_en = [g]
                    break
            if short_en:
                break
    e.en_txt = '; '.join(short_en) if short_en else None
    e.ru_txt = '; '.join(short_ru) if short_ru else None
    d = e.de
    e.rich = (1 + (len(d['senses']) + min(20, len(d['expr']) + len(d['derived'])) if d else 0)
              + len(e.en_items) + len(e.ru_items))


def build_senses(e):
    rows = []
    d = e.de
    en_senses = [s for x in e.en for s in x['senses']]
    ru_senses = [s for x in e.ru for s in x['senses']]
    have_en = have_ru = False
    if d:
        by_idx_en = collections.defaultdict(list)
        by_idx_ru = collections.defaultdict(list)
        for si, n, it, idxs in de_tr_items(e, 'en'):
            for i in idxs:
                if it not in by_idx_en[i]:
                    by_idx_en[i].append(it)
        for si, n, it, idxs in de_tr_items(e, 'ru'):
            for i in idxs:
                if it not in by_idx_ru[i]:
                    by_idx_ru[i].append(it)
        for s in d['senses']:
            en = '; '.join(by_idx_en.get(s['idx'], [])[:8]) or None
            ru = '; '.join(by_idx_ru.get(s['idx'], [])[:8]) or None
            have_en = have_en or bool(en)
            have_ru = have_ru or bool(ru)
            rows.append([s['de'], en, ru, s['tags']])
        if len(rows) == 1:          # single sense on both sides: safe to put the gloss on the same row
            if not rows[0][1] and len(en_senses) == 1:
                rows[0][1] = en_senses[0]['en'][:300]
                have_en = True
            if not rows[0][2] and len(ru_senses) == 1 and e.solo:
                rows[0][2] = ru_senses[0]['ru']
                have_ru = True
    if not have_en:
        for s in en_senses:
            rows.append([None, s['en'][:300], None, s['tags']])
    if not have_ru and (e.solo or not d):
        for s in ru_senses:
            rows.append([None, None, s['ru'], s['tags']])
    return rows


def build_examples(e):
    def translated(records, prefer_examples):
        ranked = []
        for d in records:
            for si, sense in enumerate(d['senses']):
                for xi, candidate in enumerate(sense['ex']):
                    rank = (prefer_examples and not candidate.is_example, xi, si, candidate.text,
                            candidate.translation or '')
                    ranked.append((rank, candidate))
        # Equal ranking keys retain dump order. Page, gloss and ref never break ties.
        return [c for _, c in sorted(ranked, key=lambda x: x[0])]

    de_list = []
    if e.de:
        for rnd in range(3):
            for sense in e.de['senses']:
                if len(sense['ex']) > rnd:
                    de_list.append(sense['ex'][rnd])
    de_list.sort(key=lambda c: len(c.text) > 140)
    en_list = translated(e.en, True)
    ru_list = translated(e.ru, False)
    rows = collections.OrderedDict()     # norm text -> [de, en, ru, sources in merge order]
    for c in en_list[:2] + ru_list[:2] + de_list + en_list[2:] + ru_list[2:]:
        key = norm_de(c.text)
        if not key:
            continue
        if key not in rows:
            if len(rows) >= 5:
                continue
            rows[key] = [c.text, None, None, []]
        row = rows[key]
        if c.source.lang == 'en' and not row[1]:
            row[1] = c.translation
        if c.source.lang == 'ru' and not row[2]:
            row[2] = c.translation
        row[3].append(c.source)
    return list(rows.values())


PREP_CONTR = {('an', 'Dativ'): ('am',), ('an', 'Akkusativ'): ('ans',), ('auf', 'Akkusativ'): ('aufs',),
              ('bei', 'Dativ'): ('beim',), ('in', 'Dativ'): ('im',), ('in', 'Akkusativ'): ('ins',),
              ('von', 'Dativ'): ('vom',), ('zu', 'Dativ'): ('zum', 'zur'), ('für', 'Akkusativ'): ('fürs',),
              ('um', 'Akkusativ'): ('ums',), ('über', 'Akkusativ'): ('übers',), ('durch', 'Akkusativ'): ('durchs',),
              ('vor', 'Dativ'): ('vorm',), ('vor', 'Akkusativ'): ('vors',), ('unter', 'Dativ'): ('unterm',),
              ('unter', 'Akkusativ'): ('unters',), ('hinter', 'Dativ'): ('hinterm',),
              ('hinter', 'Akkusativ'): ('hinters',)}


def gov_example(pattern, texts, more, unfit=(), met=None):
    """The sentence that shows a pattern: the first of the sense, or the first of the entry, that holds the
    preposition. A sentence holds it in another use too ("Auf dem Internat ..." for "auf + Akkusativ"): `unfit` are
    the SHA-256 of the sentences a person has read and found not to show the pattern (not-government.tsv). They
    are passed over, and `met` notes each one that would have been taken."""
    def fits(candidate):
        if unfit and sentence_hash(candidate.text) in unfit:
            if met is not None:
                met.add(sentence_hash(candidate.text))
            return False
        return True

    if pattern.startswith('+'):
        return next((c for c in texts if fits(c)), None)
    prep, _, case = pattern.partition(' + ')
    alts = set((prep, 'da' + prep, 'dar' + prep, 'wo' + prep, 'wor' + prep))
    for (p, c), words in PREP_CONTR.items():
        if p == prep and (not case or c == case):
            alts.update(words)
    for candidate in texts + more:
        if alts & set(re.findall(r'[a-zäöüß]+', candidate.text.lower())) and fits(candidate):
            return candidate
    return None


def build_government(e, wrong=(), met=None, unfit=None, met_unfit=None):
    """The patterns of government of an entry, each with a sentence that shows it where one is found. `wrong` are the
    patterns that not-government.tsv says are not the word's: they get no row, and `met` notes each one found.
    `unfit` are, for a pattern, the sentences that the list says do not show it: {pattern: {SHA-256}}; `met_unfit`
    notes each (headword, part of speech, pattern, SHA-256) that was passed over."""
    rows = []        # (pattern, selected candidate or None)
    de = [e.de] if e.de else []
    pool = [c for d in de + e.en + e.ru for sense in d['senses'] for c in sense['ex'] if len(c.text) <= 120]

    def add(records):
        for d in records:
            for sense in d['senses']:
                for pattern in sense['gov']:
                    if not any(r[0] == pattern for r in rows):
                        local = [c for c in sense['ex'] if len(c.text) <= 120]
                        passed = set()
                        rows.append((pattern, gov_example(pattern, local, pool, (unfit or {}).get(pattern, ()),
                                                          passed)))
                        if met_unfit is not None:
                            met_unfit.update((e.lemma, e.pos, pattern, h) for h in passed)

    add(e.en)
    add(de)
    if e.solo or not rows:
        add(e.ru)
    full = set(r[0].split(' + ')[0] for r in rows if ' + ' in r[0] and not r[0].startswith('+'))
    rows = [r for r in rows if not (r[0] in full)]       # drop bare 'auf' when 'auf + Akkusativ' exists
    if wrong:
        if met is not None:
            met.update((e.lemma, e.pos, r[0]) for r in rows if r[0] in wrong)
        rows = [r for r in rows if r[0] not in wrong]
    return rows[:8]


EN_STOP = set('a an the of to in on at for with by from and or as is be it its not no out up off into onto over '
              'about than that this these those one someone something somebody oneself etc eg ie'.split())
RU_STOP = set('в во на с со и не по за к ко о об от из у до для при что кто как или а но же бы ли то это его ее '
              'их себя либо нибудь чего кого кому чему чем кем под над без про через между'.split())


def freq_factor(rank):
    if not rank:
        return 0.4
    return 0.4 + 0.6 * max(0.0, 1.0 - math.log10(rank) / 5.0)


def build_rev(e):
    out = {}
    ff = freq_factor(e.freq)
    for lang, items, norm, stop in (('en', e.en_items, norm_en, EN_STOP), ('ru', e.ru_items, norm_ru, RU_STOP)):
        for it, si, pi in items[:30]:
            k = norm(it)
            if not k or len(k) > 60:
                continue
            words = k.split()
            if len(words) > 5:
                continue
            w = ff / (1.0 + 0.5 * si) / (1.0 + 0.2 * pi)
            if out.get((lang, k), 0) < w:
                out[(lang, k)] = w
            if 1 < len(words) <= 4:
                for word in words:
                    if len(word) >= 3 and word not in stop and out.get((lang, word), 0) < w * 0.3:
                        out[(lang, word)] = w * 0.3
    return [(lang, k, round(w, 4)) for (lang, k), w in out.items()]


def build_expressions(e, lookup, removed=frozenset()):
    """lookup(lemma) -> (en_txt, ru_txt, freq) of the entry with that lemma, or None."""
    idioms, collocs, derived = [], [], []
    seen = set([norm_de(e.lemma)])

    def push(lst, text, en=None):
        # A sentence taken down (removed.tsv) can be an expression or a proverb of an entry too: it goes there too.
        if not text or len(text) > 120 or (removed and sentence_hash(text) in removed):
            return
        k = norm_de(text)
        if not k or k in seen:
            return
        seen.add(k)
        hit = lookup(text)
        ten = (hit[0] if hit else None) or en
        tru = hit[1] if hit else None
        lst.append((0 if (ten or tru) else 1, (hit[2] if hit and hit[2] else 10 ** 9), len(lst), text, ten, tru))

    if e.de:
        for w in e.de['expr']:
            push(idioms, w)
        for w in e.de['prov']:
            push(idioms, w)
    for d in e.ru:
        for w in d['phrases']:
            push(collocs, w)
    for d in e.en:
        for w, en in d['derived']:
            push(collocs if ' ' in w else derived, w, en)
    if e.de:
        for w in e.de['derived']:
            push(collocs if ' ' in w else derived, w)
    idioms.sort(key=lambda x: (x[0], x[2]))
    collocs.sort(key=lambda x: (x[0], x[2]))
    derived.sort(key=lambda x: (x[1], x[2]))
    out = []
    quota = (('idiom', idioms, 6), ('collocation', collocs, 3), ('derived', derived, 3))
    taken = {}
    for kind, lst, q in quota:
        taken[kind] = lst[:q]
    left = 12 - sum(len(v) for v in taken.values())
    for kind, lst, q in quota:
        extra = lst[q:q + left]
        taken[kind] = taken[kind] + extra
        left -= len(extra)
    for kind, lst, q in quota:
        for x in taken[kind]:
            out.append((x[3], x[4], x[5], kind))
    return out[:12]


# ------------------------------------------------------------------ source index

class _Counted(dict):
    """A reviewed list that remembers which of its rows the build used: a row that matches nothing is stale."""

    def __init__(self, rows):
        super().__init__(rows)
        self.used = set()

    def get(self, key, default=None):
        if key in self:
            self.used.add(key)
        return super().get(key, default)

    def __getitem__(self, key):
        self.used.add(key)
        return super().__getitem__(key)


class References:
    """index_reference with the two reviewed lists."""

    def __init__(self):
        self.fixes = _Counted(read_reference_fixes())
        self.recovered = _Counted(read_recovered_references())
        self.wikitext = read_wikitext_references()

    def __call__(self, sources, text):
        return index_reference(sources, text, self.fixes, self.recovered, self.wikitext)

    def check_used(self, as_of=None):
        """A row that matches nothing is stale, and the build stops. Not a recovered reference whose sentence was
        taken down: that row stays for the index of the releases that show the sentence. And not in a build of an
        earlier release (`as_of`): the lists are today's, and a row written for a later release meets nothing
        there. Such a build says how many rows that is."""
        down = read_removed()
        for name, rows in (('reference-fixes.tsv', self.fixes), ('recovered-references.tsv', self.recovered)):
            stale = sorted(set(rows) - rows.used - (down if rows is self.recovered else set()))
            if stale and as_of:
                log('  %s: %d rows meet nothing in the release of %s' % (name, len(stale), as_of))
            elif stale:
                raise ValueError('%s: %d rows match nothing, first %s' % (name, len(stale), stale[0]))


def source_record(e, db, gov_sql, chosen, references, stats):
    pages = {}
    for lang, records in (('de', [e.de] if e.de else []), ('en', e.en), ('ru', e.ru)):
        titles = []
        for d in records:
            titles.append(d['word'])
            if d.get('original_title'):
                titles.append(d['original_title'])
        if titles:
            pages[lang] = uniq(titles)

    def sentence(text, counter, sources):
        item = {'s': opening(text), 'h': sentence_hash(text)[:16]}
        stats[counter] += 1
        if sources is None:
            item['ai'] = 1
            stats['government_examples_ai'] += 1
            return item
        if not sources or any(src.page not in pages[src.lang] for src in sources):
            raise ValueError('entry %d: missing sentence provenance' % e.id)
        item['f'] = uniq(src.lang for src in sources)
        gloss = short_sense(sources[0].gloss or '')
        if gloss:
            item['g'] = gloss
        ref = references(sources, text)
        if ref:
            item['r'] = ref
            stats[counter + '_with_ref'] += 1
        elif sentence_end(text):
            # The end of the sentence, which the opening cuts off and which often names its author or work.
            item['end'], joined = sentence_end(text)
            if joined:
                item['ej'] = 1
            stats[counter + '_with_end'] += 1
        return item

    record = {'w': e.lemma, 'p': e.pos, 'pg': pages}
    examples = []
    for n, text in db.execute('SELECT ord, de FROM example WHERE entry_id = ? ORDER BY ord', (e.id,)):
        selected = e.examples[n - 1]
        if text != selected[0]:
            raise ValueError('entry %d example %d changed after selection' % (e.id, n))
        examples.append(sentence(text, 'examples', selected[3]))
    government = []
    for n, pattern, text, ai in db.execute(gov_sql, (e.id,)):
        row = {'pt': pattern}
        if ai == 1:
            if text:
                row.update(sentence(text, 'government_examples', None))
        else:
            selected_pattern, candidate = e.government[n - 1]
            if (pattern, text) != (selected_pattern, candidate.text if candidate else None):
                raise ValueError('entry %d government %d changed after selection' % (e.id, n))
            if candidate:
                row.update(sentence(text, 'government_examples', [candidate.source]))
        government.append(row)
    reused = []
    for text, in db.execute('SELECT de FROM expression WHERE entry_id = ? ORDER BY ord', (e.id,)):
        hit = chosen.get(text)
        if hit and (hit[1] or hit[2]):
            reused.append([text, hit[0]])   # the entry whose translation it shows, whose sources are its own
    for key, items in (('x', examples), ('gv', government), ('xp', reused)):
        if items:
            record[key] = items
    return record


def write_sources(entries, chosen, out_dir, as_of=None):
    stats = dict(entries=sum(1 for e in entries if not e.suppressed), examples=0, examples_with_ref=0,
                 examples_with_end=0,
                 government_examples=0, government_examples_with_ref=0, government_examples_with_end=0,
                 government_examples_ai=0, sentences_without_source=0, total_bytes=0)
    directory = out_dir / 'sources'
    directory.mkdir(exist_ok=True)
    db = readonly(out_dir / 'dict.sqlite')
    db.execute('BEGIN')
    gov_sql = government_query(db)
    references = References()
    with zipfile.ZipFile(out_dir / 'sources.zip.tmp', 'w') as archive:
        def write(name, data):
            (directory / name).write_bytes(data)
            stats['total_bytes'] += len(data)
            write_member(archive, 'sources/' + name, data)

        for part, name in enumerate(CHUNKS):
            # Entries are in id order starting at 1, so an entry stands in the part its number gives, also beside
            # a suppressed entry, which has no record. Keep only one file in memory.
            records = {str(e.id): source_record(e, db, gov_sql, chosen, references, stats)
                       for e in entries[part::SOURCE_PARTS] if not e.suppressed}
            write(name, json_bytes({'v': 1, 'e': records}))
        write('README.txt', SOURCE_FOOTER.encode('utf-8'))
    references.check_used(as_of)
    db.close()
    os.replace(out_dir / 'sources.zip.tmp', out_dir / 'sources.zip')
    with (out_dir / 'sources-stats.json').open('w', encoding='utf-8') as f:
        json.dump(stats, f, sort_keys=True, indent=2)
        f.write('\n')
    log('sources:', stats)


# ------------------------------------------------------------------ main build

_CASE_TAG = re.compile(r'^(nominative|genitive|dative|accusative) (.+)$')


def compact_tags(tags, limit=2):
    """'nominative plural; accusative plural' -> 'nominative/accusative plural'; at most `limit` descriptions."""
    if not tags:
        return None
    groups = collections.OrderedDict()
    out = []
    for t in tags:
        m = _CASE_TAG.match(t)
        if m:
            if m.group(2) not in groups:
                groups[m.group(2)] = []
                out.append(('case', m.group(2)))
            if m.group(1) not in groups[m.group(2)]:
                groups[m.group(2)].append(m.group(1))
        else:
            out.append(('tag', t))
    res = []
    for kind, v in out:
        if kind == 'tag':
            res.append(v)
        else:
            cs = groups[v]
            res.append(v if len(cs) == 4 else '%s %s' % ('/'.join(cs), v))
    return '; '.join(res[:limit])


def short_tr(txt, n=3):
    if not txt:
        return None
    return '; '.join(txt.split('; ')[:n])


COUNTED = ('entry', 'sense', 'form', 'forms_table', 'example', 'expression', 'government', 'rev', 'fuzzy',
           'gloss_ai', 'government_none', 'homonym_main', 'frequent_norm')


def table_counts(db):
    """The rows of each table the app reads, of those the database has so far."""
    have = {name for (name,) in db.execute("SELECT name FROM sqlite_master WHERE type = 'table'")}
    return {t: db.execute('SELECT count(*) FROM %s' % t).fetchone()[0] for t in COUNTED if t in have}


def inventory(release):
    root = Path(HERE)
    commit = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=HERE, text=True).strip()
    dumps = {s['path']: {'sha256': file_sha256(s['abs']), 'size': os.path.getsize(s['abs'])} for s in SOURCES}
    # Not releases.tsv: the build does not read it, and the row of this very release is written after it. As an
    # input it made the same sources two builds, one before the row and one after.
    files = [root / name for name in ('homonym-order.tsv', 'removed.tsv', 'not-examples.tsv', 'not-government.tsv',
                                      'quotations.tsv', 'reference-lines.tsv', 'redactions.tsv', 'retrieved.tsv',
                                      'suppressed-entries.tsv')]
    files.extend(p for p in (root / 'reference-fixes.tsv', root / 'recovered-references.tsv', root / 'sense-fixes.tsv')
                 if p.is_file())
    files.extend(p for p in map(private_list, ('text-fixes.tsv', 'translation-fixes.tsv')) if p.is_file())
    # The rules themselves, and the dump the references were read from: a commit names them only when the tree is
    # clean, and the list of references alone does not say which dump it is of.
    files.extend(sorted(root.glob('*.py')))
    files.extend(p for p in (WIKITEXT_REFERENCES, WIKITEXT_DUMP) if p.is_file())
    files.extend(p for p in (root / 'ai').rglob('*') if p.is_file() and '__pycache__' not in p.parts)
    for name in ('examples-quotes.tsv', 'government-quotes.tsv', 'expressions-quotes.tsv'):
        path = quote_path(name)
        if path.is_file() and path.parent != root / 'ai':
            files.append(path)
    return {'release': release, 'git_commit': commit, 'dumps': dumps,
            'files': {str(p.relative_to(root.parent)): file_sha256(p) for p in files}}


def fix_translations(entry, rows, fixes, fixed):
    """Apply translation-fixes.tsv to the chosen examples of an entry, or to its expressions: rows of a text, its
    English and its Russian. A row of the list holds for the translation that was read: where Wiktionary gives
    another one by now, the row is out of date and the build stops."""
    for row in rows if fixes else ():
        for column, lang in ((1, 'en'), (2, 'ru')):
            fix = fixes.get((sentence_hash(row[0]), lang))
            if fix:
                if row[column] != fix[0]:
                    raise ValueError('translation-fixes.tsv: entry %d, %s of %s…: the translation is no longer the '
                                     'one the row corrects' % (entry, lang, sentence_hash(row[0])[:16]))
                row[column] = fix[1]
                fixed.add((sentence_hash(row[0]), lang))


def build(release=None, as_of=None):
    out_dir = Path(OUT).parent
    out_dir.mkdir(parents=True, exist_ok=True)
    if not release:
        build_database(out_dir, None, as_of)
        return
    # Failed apply steps and index checks must leave the previous build in place.
    with tempfile.TemporaryDirectory(dir=out_dir) as work:
        stage = Path(work)
        build_database(stage, release)
        print('Sources PASS', check_sources(stage / 'dict.sqlite', stage / 'sources'))
        (out_dir / 'sources').mkdir(exist_ok=True)
        for chunk in (stage / 'sources').iterdir():
            chunk.replace(out_dir / 'sources' / chunk.name)
        for name in ('sources.zip', 'sources-stats.json', 'inputs.json', 'dict.sqlite'):
            (stage / name).replace(out_dir / name)


def build_database(out_dir, release, as_of=None):
    """`as_of`, the name of a published release, for a development build: the removal lists as that release had
    them, so that its sources can be built again and packed against its database."""
    t0 = time.time()
    output = str(out_dir / 'dict.sqlite')
    for s in SOURCES:
        s['abs'] = os.path.join(HERE, s['path'])
    src = {s['key']: s for s in SOURCES}
    available = {k: os.path.isfile(s['abs']) for k, s in src.items()}
    retrieved = read_retrieved()
    if release:
        missing = [s['path'] for s in SOURCES if not available[s['key']]]
        # The references the extract lost (wikitext_references.py), and the dump they were read from: the list
        # alone does not say which dump it is of, and the inventory of a release names both.
        missing.extend(str(p.relative_to(HERE)) for p in (WIKITEXT_REFERENCES, WIKITEXT_DUMP) if not p.is_file())
        if missing:
            raise ValueError('missing release inputs: ' + ', '.join(missing))
        inputs = inventory(release)
        undated = [path for path, dump in sorted(inputs['dumps'].items()) if dump['sha256'] not in retrieved]
        if undated:
            raise ValueError('retrieved.tsv has no day of retrieval for: ' + ', '.join(undated))
    removed = read_removed(until=as_of)
    b = Builder(removed, read_not_examples(until=as_of), bool(as_of) and as_of[:10] <= AS_GIVEN_UNTIL)
    met = set()     # the rows of text-fixes.tsv that a record met
    TEXT_FIXES.clear()
    SENSE_FIXES.clear()
    SENSES_MET.clear()
    if not b.as_given:
        TEXT_FIXES.update({h: fix + (met,) for h, fix in read_text_fixes().items()})
        SENSE_FIXES.update(read_sense_fixes(until=as_of))
    if available['dewikt']:
        log('reading dewiktionary ...')
        b.load_dewikt(src['dewikt']['abs'])
    if available['enwikt']:
        log('reading enwiktionary ...')
        b.load_enwikt(src['enwikt']['abs'])
    if available['ruwikt']:
        log('reading ruwiktionary ...')
        b.load_ruwikt(src['ruwikt']['abs'])
    if all(available[k] for k in ('dewikt', 'enwikt', 'ruwikt')):
        b.check_not_examples()
        if set(TEXT_FIXES) - met:
            raise ValueError('text-fixes.tsv: %d rows match no text of an extract, first %s…'
                             % (len(set(TEXT_FIXES) - met), min(set(TEXT_FIXES) - met)[:16]))
        if set(SENSE_FIXES) - SENSES_MET:
            raise ValueError('sense-fixes.tsv: %d rows match no sense of the German extract, first %s'
                             % (len(set(SENSE_FIXES) - SENSES_MET), min(set(SENSE_FIXES) - SENSES_MET)))
    b.stats['texts repaired by hand (text-fixes.tsv)'] = len(met)
    b.stats['senses corrected by hand (sense-fixes.tsv)'] = len(SENSES_MET)
    log('entries:', len(b.entries), '- morphology ...')
    b.finalize_morph()
    log('resolving %d inflected-form links ...' % len(b.links))
    b.resolve_links()
    log('translations ...')
    for e in b.entries:
        build_translations(e)
    if available['freq']:
        log('frequency ranks ...')
        b.assign_freq(src['freq']['abs'])

    pos_rank = {p: i for i, p in enumerate(POS_ORDER)}
    order = sorted(range(len(b.entries)),
                   key=lambda i: (norm_de(b.entries[i].lemma), b.entries[i].lemma, pos_rank[b.entries[i].pos], i))
    entries = [b.entries[i] for i in order]
    # An entry a release leaves out (suppressed-entries.tsv) keeps its number and gets no row: the numbers of all
    # other entries stay what they are, in the app's stored words and in the sources index of every release.
    suppressed = read_suppressed(until=as_of)
    for n, e in enumerate(entries, 1):
        e.id = n
        e.suppressed = (sentence_hash(e.lemma), e.pos) in suppressed
    left_out = [e for e in entries if e.suppressed]
    if all(available[k] for k in ('dewikt', 'enwikt', 'ruwikt')) and len(left_out) != len(suppressed):
        raise ValueError('suppressed-entries.tsv: %d rows, %d entries: each row names one entry by the SHA-256 of '
                         'its headword and its part of speech' % (len(suppressed), len(left_out)))
    b.stats['entries suppressed, their numbers kept free'] = len(left_out)
    fixes, fixed = ({}, set()) if b.as_given else (read_translation_fixes(), set())
    not_government, met_government = read_not_government(until=as_of), set()
    unfit, met_unfit = read_not_government(until=as_of, sentences=True), set()
    best = {}
    chosen = {}   # lemma -> (id, en, ru) of the entry whose translation an expression of these words shows
    for e in entries:
        if e.suppressed:
            continue
        cur = best.get(e.lemma)
        score = (0 if (e.en_txt or e.ru_txt) else 1, e.freq or 10 ** 9)
        if cur is None or score < cur[0]:
            best[e.lemma] = (score, short_tr(e.en_txt), short_tr(e.ru_txt), e.freq)
            chosen[e.lemma] = (e.id,) + best[e.lemma][1:3]

    def lookup(lemma):
        hit = best.get(lemma)
        return hit[1:] if hit else None

    tmp = output + '.tmp'
    for p in (tmp, tmp + '-journal'):
        if os.path.exists(p):
            os.remove(p)
    db = sqlite3.connect(tmp)
    db.execute('PRAGMA journal_mode=OFF')
    db.execute('PRAGMA synchronous=OFF')
    db.executescript(SCHEMA)
    log('writing rows ...')
    r_entry, r_sense, r_form, r_table, r_ex, r_expr, r_gov, r_rev = [], [], [], [], [], [], [], []
    trimmed_tables = 0

    def flush(force=False):
        for sql, rows in (('INSERT INTO entry VALUES (?,?,?,?,?,?,?,?,?)', r_entry),
                          ('INSERT INTO sense VALUES (?,?,?,?,?,?)', r_sense),
                          ('INSERT INTO form VALUES (?,?,?,?)', r_form),
                          ('INSERT INTO forms_table VALUES (?,?,?,?)', r_table),
                          ('INSERT INTO example VALUES (?,?,?,?,?)', r_ex),
                          ('INSERT INTO expression VALUES (?,?,?,?,?,?)', r_expr),
                          ('INSERT INTO government VALUES (?,?,?,?)', r_gov),
                          ('INSERT INTO rev VALUES (?,?,?,?)', r_rev)):
            if rows and (force or len(rows) >= 50000):
                db.executemany(sql, rows)
                del rows[:]

    for e in entries:
        if e.suppressed:
            continue
        r_entry.append((e.id, e.lemma, e.pos, e.gender, e.article, e.key_forms, e.freq, e.en_txt, e.ru_txt))
        for n, row in enumerate(build_senses(e), 1):
            r_sense.append((e.id, n, row[0], row[1], row[2], row[3]))
        for surface, tags in e.forms.items():
            nrm = norm_de(surface)
            if nrm:
                r_form.append((surface, nrm, e.id, None if surface == e.lemma else compact_tags(tags)))
        if TRIM_TABLES_WITHOUT_RANK and available['freq'] and not e.freq:
            trimmed_tables += 1 if e.table else 0
        else:
            for n, (label, value) in enumerate(e.table, 1):
                r_table.append((e.id, n, label, value))
        e.examples = build_examples(e)
        fix_translations(e.id, e.examples, fixes, fixed)
        for n, row in enumerate(e.examples, 1):
            r_ex.append((e.id, n, row[0], row[1], row[2]))
        expressions = [list(row) for row in build_expressions(e, lookup, b.removed)]
        fix_translations(e.id, expressions, fixes, fixed)
        for n, row in enumerate(expressions, 1):
            r_expr.append((e.id, n, row[0], row[1], row[2], row[3]))
        e.government = build_government(e, not_government.get((e.lemma, e.pos), ()), met_government,
                                        unfit.get((e.lemma, e.pos)), met_unfit)
        for n, (pattern, candidate) in enumerate(e.government, 1):
            r_gov.append((e.id, n, pattern, candidate.text if candidate else None))
        for lang, k, w in build_rev(e):
            r_rev.append((lang, k, e.id, w))
        flush()
    flush(True)
    db.commit()
    if release and len(fixed) != len(fixes):
        first = min(set(fixes) - fixed)
        raise ValueError('translation-fixes.tsv: %d rows correct no translation that is shown, first %s… (%s)'
                         % (len(fixes) - len(fixed), first[0][:16], first[1]))
    b.stats['translations of Wiktionary corrected or left out (translation-fixes.tsv)'] = len(fixed)
    stale = sorted((lemma, pos, pattern) for (lemma, pos), own in not_government.items() for pattern in own
                   if (lemma, pos, pattern) not in met_government)
    if stale and all(available[k] for k in ('dewikt', 'enwikt', 'ruwikt')):
        raise ValueError('not-government.tsv: %d rows match no pattern of their entry, first %s' % (
            len(stale), ' | '.join(stale[0])))
    b.stats['patterns of government left out as wrong (not-government.tsv)'] = len(met_government)
    stale = sorted((lemma, pos, pattern, h) for (lemma, pos), own in unfit.items() for pattern, hashes in own.items()
                   for h in hashes if (lemma, pos, pattern, h) not in met_unfit)
    if stale and all(available[k] for k in ('dewikt', 'enwikt', 'ruwikt')):
        raise ValueError('not-government.tsv: %d rows name a sentence that their pattern would not show, first %s…'
                         % (len(stale), ' | '.join(stale[0])[:-48]))
    b.stats['sentences passed over for a pattern of government (not-government.tsv)'] = len(met_unfit)
    log('indexes ...')
    db.executescript(INDEXES)
    log('fuzzy index ...')
    db.execute("INSERT INTO fuzzy(norm) SELECT DISTINCT norm FROM form WHERE length(norm) >= 3 ORDER BY norm")
    db.execute("INSERT INTO fuzzy(fuzzy) VALUES('optimize')")
    db.commit()

    counts = table_counts(db)
    counts['entry_by_pos'] = dict(db.execute('SELECT pos, count(*) FROM entry GROUP BY pos ORDER BY 2 DESC').fetchall())
    counts['build_stats'] = dict(b.stats)
    counts['entry_ids_free'] = [e.id for e in left_out]
    counts['forms_table_trimmed_entries'] = trimmed_tables
    sources = []
    for s in SOURCES:
        if available[s['key']]:
            st = os.stat(s['abs'])
            digest = inputs['dumps'][s['path']]['sha256'] if release else file_sha256(s['abs'])
            sources.append({'name': s['name'], 'url': s['url'], 'licence': s['licence'],
                            'retrieved': retrieved.get(digest) or datetime.date.fromtimestamp(st.st_mtime).isoformat(),
                            'bytes': st.st_size})
    meta = {'built_at': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
            'sources': json.dumps(sources, ensure_ascii=False),
            'attribution': ATTRIBUTION,
            'counts': json.dumps(counts, ensure_ascii=False),
            'schema_version': '1'}
    # A development build is of no release: an empty value keeps the app from linking its entry ids into the sources
    # index of one (DictionaryDB.release), and the archive for the App Store refuses it.
    meta['release'] = release or ''
    if release:
        # The sources index, an asset of the GitHub release of this database: an entry stands there under its id.
        meta['sources_url'] = ('https://github.com/in4lio/dict.ki/releases/download/dictionary-%s/dict-sources-%s.zip'
                               % (release, release))
    db.executemany('INSERT INTO meta VALUES (?,?)', sorted(meta.items()))
    db.commit()
    log('vacuum / analyze ...')
    db.execute('VACUUM')
    db.execute('ANALYZE')
    db.commit()
    db.close()
    os.replace(tmp, output)
    for k, v in sorted(b.stats.items()):
        log('  %-62s %d' % (k, v))
    for k, ok in available.items():
        if not ok:
            log('  SOURCE MISSING:', k)
    for script in ('apply_homonym_order.py', 'apply_ai_data.py', 'apply_frequent_norms.py'):
        step = Path(HERE) / script
        if not release and (not step.exists() or
                            (script == 'apply_homonym_order.py' and not step.with_name('homonym-order.tsv').exists())):
            continue
        # The model's examples of a preposition or case are taken down by the list of the release that is built.
        dated = ['--as-of', as_of] if as_of and script == 'apply_ai_data.py' else []
        subprocess.run([sys.executable, '-I', step, output] + dated, check=bool(release))
    # The apply steps add rows and tables (the model's patterns and glosses): meta.counts is of the finished database.
    with closing(sqlite3.connect(output)) as db:
        counts.update(table_counts(db))
        db.execute("UPDATE meta SET value = ? WHERE key = 'counts'", (json.dumps(counts, ensure_ascii=False),))
        db.commit()
    if available['enwikt'] and not b.as_given:
        log('audit: the lines of the English extract that are no sentences ...')
        with closing(readonly(out_dir / 'dict.sqlite')) as db:
            log('  none of %d is shown, and no request of an editor' % audit_examples(
                db, english_leftovers(src['enwikt']['abs'])))
    # The model adds government rows after the Wiktionary rows are final.
    log('writing sources ...')
    with closing(readonly(out_dir / 'dict.sqlite')) as db:
        check_removal_tails((t for (t,) in db.execute('SELECT de FROM example UNION ALL SELECT de FROM expression '
                                                      'UNION ALL SELECT example_de FROM government '
                                                      'WHERE example_de IS NOT NULL')), removed)
    write_sources(entries, chosen, out_dir, as_of)
    if release:
        if inventory(release) != inputs:
            raise ValueError('release inputs changed during the build')
        (out_dir / 'inputs.json').write_text(json.dumps(inputs, sort_keys=True, indent=2) + '\n', encoding='utf-8')
    log('done in %.0f s -> %s (%.1f MB)' % (time.time() - t0, output, os.path.getsize(output) / 1e6))


# ------------------------------------------------------------------ acceptance checks

def check():
    """Print the acceptance checks of the database and return how many of them fail: the exit status of --check."""
    db = sqlite3.connect('file:%s?mode=ro' % OUT, uri=True)
    failed = []

    def q(sql, *a):
        return db.execute(sql, a).fetchall()

    def show(title, rows):
        print(title)
        for r in rows:
            print('   ', ' | '.join('' if x is None else str(x) for x in r))

    def verdict(ok, title):
        print('    ->', 'PASS' if ok else 'FAIL')
        if not ok:
            failed.append(title)

    show('1. abhängen (verb)', q("SELECT id, lemma, pos, key_forms, en, ru FROM entry WHERE lemma='abhängen' AND pos='verb'"))
    r = q("SELECT key_forms, en, ru FROM entry WHERE lemma='abhängen' AND pos='verb'")
    ok = any(k and 'hängt ab' in k and 'hing ab' in k and 'abgehangen' in k and en and 'depend' in en
             and ru and 'зависеть' in ru for k, en, ru in r)
    verdict(ok, '1. abhängen')
    for nrm, want in (('gegangen', 'gehen'), ('hausern', 'Haus')):
        r = q("SELECT DISTINCT e.id, e.lemma, e.pos, f.form, f.tags FROM form f JOIN entry e ON e.id=f.entry_id "
              "WHERE f.norm=? ORDER BY e.id", nrm)
        show("2. form.norm = '%s'" % nrm, r)
        verdict(any(x[1] == want for x in r), "2. form.norm = '%s'" % nrm)
    r = q("SELECT id, lemma, pos, gender, article, key_forms FROM entry WHERE lemma='Mädchen'")
    show('3. Mädchen', r)
    verdict(any(x[4] == 'das' and x[5] == 'des Mädchens · die Mädchen' for x in r), '3. Mädchen')
    r = q("SELECT id, lemma, pos, key_forms, en, ru FROM entry WHERE lemma IN ('essen','Essen') ORDER BY id")
    show('4. essen / Essen', r)
    verdict(any(x[1] == 'essen' and x[2] == 'verb' for x in r)
            and any(x[1] == 'Essen' and x[2] == 'noun' for x in r), '4. essen / Essen')
    for lang, nrm in (('ru', 'зависеть'), ('en', 'depend')):
        r = q("SELECT e.lemma, e.pos, r.weight FROM rev r JOIN entry e ON e.id=r.entry_id WHERE r.lang=? AND r.norm=? "
              "ORDER BY r.weight DESC LIMIT 5", lang, nrm)
        show("5. rev lang='%s' norm='%s' (top 5 by weight)" % (lang, nrm), r)
        verdict(any(x[0] == 'abhängen' for x in r), "5. rev lang='%s'" % lang)
    # As the app asks (DictionaryDB.fuzzyNorms): the words that share a trigram with the misspelling "abhengen"
    # and are one letter longer or shorter at most. The app ranks them itself, by the letters that differ; the
    # twenty best by bm25, which this check asked for before, are short words and never held "abhangen".
    r = q("SELECT norm FROM fuzzy WHERE fuzzy MATCH '\"abh\" OR \"bhe\" OR \"hen\" OR \"eng\" OR \"nge\" OR \"gen\"' "
          "AND length(norm) BETWEEN 7 AND 9 LIMIT 80000")
    print('6. fuzzy query (the candidates the app reads for "abhengen", one edit away): %d' % len(r))
    verdict(any(x[0] == 'abhangen' for x in r), '6. fuzzy query')
    print('7. counts')
    for t in ('entry', 'sense', 'form', 'forms_table', 'example', 'expression', 'government', 'rev', 'fuzzy', 'meta'):
        print('    %-12s %d' % (t, q('SELECT count(*) FROM %s' % t)[0][0]))
    print('    entries per pos:', ', '.join('%s %d' % x for x in q('SELECT pos, count(*) FROM entry GROUP BY pos ORDER BY 2 DESC')))
    for title, where in (('all entries', '1=1'), ('freq_rank <= 5000', 'freq_rank <= 5000')):
        n = q('SELECT count(*) FROM entry WHERE %s' % where)[0][0]
        vals = [q('SELECT count(*) FROM entry WHERE %s AND en IS NOT NULL' % where)[0][0],
                q('SELECT count(*) FROM entry WHERE %s AND ru IS NOT NULL' % where)[0][0]]
        for t in ('example', 'expression', 'government'):
            vals.append(q('SELECT count(*) FROM entry WHERE %s AND id IN (SELECT entry_id FROM %s)' % (where, t))[0][0])
        print('    %-18s n=%d  en %.1f%%  ru %.1f%%  example %.1f%%  expression %.1f%%  government %.1f%%'
              % ((title, n) + tuple(100.0 * v / max(n, 1) for v in vals)))
    print('    entries with freq_rank:', q('SELECT count(*) FROM entry WHERE freq_rank IS NOT NULL')[0][0])
    print('8. PRAGMA integrity_check:', q('PRAGMA integrity_check')[0][0])
    verdict(q('PRAGMA integrity_check')[0][0] == 'ok', '8. integrity_check')
    print('    file size: %.1f MB' % (os.path.getsize(OUT) / 1e6))
    print('9. contract self-test (0 = no violations)')
    # A build without the model's data has no column for it.
    ai = 'ai' if any(r[1] == 'ai' for r in q('PRAGMA table_info(example)')) else '0'
    tests = [
        ('entry.pos outside the allowed set', "SELECT count(*) FROM entry WHERE pos NOT IN (%s)" % ','.join("'%s'" % p for p in POS_ORDER)),
        ('gender/article on non-nouns', "SELECT count(*) FROM entry WHERE pos<>'noun' AND (gender IS NOT NULL OR article IS NOT NULL)"),
        ('article not der/die/das', "SELECT count(*) FROM entry WHERE article NOT IN ('der','die','das')"),
        ('gender with unknown parts', "SELECT count(*) FROM entry WHERE replace(replace(replace(replace(replace(gender,'pl',''),'m',''),'f',''),'n',''),'/','') <> ''"),
        ('key_forms on other parts of speech', "SELECT count(*) FROM entry WHERE key_forms IS NOT NULL AND pos NOT IN ('noun','verb','adj')"),
        ('entry.en / entry.ru with more than 6 items', "SELECT count(*) FROM entry WHERE length(en)-length(replace(en,'; ',''))>10 OR length(ru)-length(replace(ru,'; ',''))>10"),
        ('entries without a form row for the lemma', "SELECT count(*) FROM entry e WHERE NOT EXISTS (SELECT 1 FROM form f WHERE f.entry_id=e.id AND f.form=e.lemma)"),
        ('rows pointing at a missing entry', ' + '.join("(SELECT count(*) FROM %s WHERE entry_id NOT IN (SELECT id FROM entry))" % t for t in ('sense', 'form', 'forms_table', 'example', 'expression', 'government', 'rev')).join(('SELECT ', ''))),
        # A translation the model wrote is not cut (example.ai: 1 its Russian, 2 its English).
        ('examples or translations of Wiktionary over 200 characters',
         "SELECT count(*) FROM example WHERE length(de)>200 OR (length(en)>200 AND NOT %s & 2) "
         "OR (length(ru)>200 AND NOT %s & 1)" % ((ai,) * 2)),
        ('entries with more than 5 examples', "SELECT count(*) FROM (SELECT 1 FROM example GROUP BY entry_id HAVING count(*)>5)"),
        ('entries with more than 12 expressions', "SELECT count(*) FROM (SELECT 1 FROM expression GROUP BY entry_id HAVING count(*)>12)"),
        ('expression.kind outside idiom/collocation/derived', "SELECT count(*) FROM expression WHERE kind NOT IN ('idiom','collocation','derived')"),
        ('rev.lang outside ru/en or empty norm', "SELECT count(*) FROM rev WHERE lang NOT IN ('ru','en') OR norm=''"),
        ('fuzzy rows minus distinct form.norm (length >= 3)', "SELECT (SELECT count(*) FROM fuzzy) - (SELECT count(DISTINCT norm) FROM form WHERE length(norm)>=3)"),
        ('duplicate freq_rank values', "SELECT count(*) - count(DISTINCT freq_rank) FROM entry WHERE freq_rank IS NOT NULL"),
        ('forms_table rows of entries without freq_rank', "SELECT count(*) FROM forms_table WHERE entry_id IN (SELECT id FROM entry WHERE freq_rank IS NULL)"),
    ]
    for title, sql in tests:
        print('    %-58s %s' % (title, q(sql)[0][0]))
        if q(sql)[0][0]:
            failed.append('9. ' + title)
    bad = sum(1 for form, nrm in db.execute('SELECT form, norm FROM form') if norm_de(form) != nrm)
    print('    %-58s %s' % ('form.norm <> norm_de(form)', bad))
    if bad:
        failed.append('9. form.norm <> norm_de(form)')
    print('    %-58s %s' % ("translations of the model over 200 characters (not cut)", q(
        "SELECT count(*) FROM example WHERE (length(en)>200 AND %s & 2) OR (length(ru)>200 AND %s & 1)"
        % ((ai,) * 2))[0][0]))
    print('    meta keys:', ', '.join(r[0] for r in q('SELECT key FROM meta ORDER BY key')))
    db.close()
    print('%d checks fail%s' % (len(failed), ': ' + '; '.join(failed) if failed else ''))
    return len(failed)


# size budget: paradigm tables are written only for entries that have a frequency rank (all `form` rows are kept)
TRIM_TABLES_WITHOUT_RANK = True

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--release', type=release_name, metavar='YYYY-MM-DD[.N]')
    mode.add_argument('--check', action='store_true')
    mode.add_argument('--check-sources', action='store_true')
    mode.add_argument('--as-of', type=release_name, metavar='YYYY-MM-DD[.N]',
                      help='a development build with the removal lists as that release had them')
    parser.add_argument('--out', type=Path, metavar='DIR', help='the folder to build in and to check, default out/')
    args = parser.parse_args()
    if args.out:
        OUT, SOURCE_DIR = str(args.out / 'dict.sqlite'), str(args.out / 'sources')
    if args.check_sources:
        print('Sources PASS', check_sources(OUT, SOURCE_DIR))
    elif args.check:
        sys.exit(1 if check() else 0)
    else:
        build(args.release, args.as_of)
