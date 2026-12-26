#!/usr/bin/python3 -I
# -*- coding: utf-8 -*-
"""Builds the files the app's trainer reads, one per word set, from a folder of word sets.

    /usr/bin/python3 -I scripts/build-wortschatz.py            # builds the sets and writes their files for the app
    /usr/bin/python3 -I scripts/build-wortschatz.py --report   # the same, and prints coverage and differences
    /usr/bin/python3 -I scripts/build-wortschatz.py --tasks    # the same, and writes one task file per block
    /usr/bin/python3 -I scripts/build-wortschatz.py --gap-tasks  # the same, and lists the preposition exercises a model
                                                                 # still has to check (build/gap-tasks.tsv)
    /usr/bin/python3 -I scripts/build-wortschatz.py --verb-gap-tasks  # likewise for phrases (build/verb-gap-tasks.tsv)
    /usr/bin/python3 -I scripts/build-wortschatz.py --question-tasks  # likewise for questions (build/question-tasks.tsv)
    /usr/bin/python3 -I scripts/build-wortschatz.py --check <sets>/prepared/themen/01-01.tsv ...
                                                               # checks these prepared files only; writes nothing
    /usr/bin/python3 -I scripts/build-wortschatz.py --sets my-sets --out my-sets/build/app
                                                               # another folder of sets, another folder for its files
    /usr/bin/python3 -I scripts/build-wortschatz.py --self-test  # checks the build on sample lines

Which sets: private/wortschatz when that folder is there (the owner's own sets), otherwise private/demo-set (the demo
sets the app ships with). Both are in the private repository, not in the public one. --sets <folder> names another
folder; it takes the sets, the prepared files and build/ from there:

    /usr/bin/python3 -I scripts/build-wortschatz.py --sets private/demo-set --report

Which files for the app: one per set, "<set id>.wortschatz". The demo sets go into DictKI/Resources, and the app ships
with them; git ignores them there, as it ignores the dictionary. Any other folder, the owner's own sets among them, goes into <folder>/build/app unless --out <folder> names
another; such files are opened on the phone from Files or by AirDrop, and the app keeps them beside the demo sets. A file
holds one set: its tree of groups and blocks, and for every unit what the trainer shows and the options of its exercises.
Its references stay inside the set, so that a set can be added and taken away on its own: the wrong options of a unit
come from its own set.

A folder of sets names its namespace in namespace.txt, one line besides "#" comments. A set is then "<namespace>.<name>"
("demo.themen" for wortschatz_themen.md), and the id of a unit in the app is made from the namespace and its id in the
build, so that sets of different folders never share an id. "-" stands for no namespace: a set is named by its file
alone and its units keep the ids they had before namespaces, under which a phone keeps its learner's progress (the
owner's own sets). In the build, in the prepared files and in the task files a unit is always known by its id in the
build, made from its file and its line.

The script keeps revisions.txt in the folder of sets: the revision of each set, which grows by one whenever the file of
the set comes out different. Of two copies of a set, the one the app ships with and one opened on the phone, the app
keeps the one of the higher revision. Commit revisions.txt with the sets. A set that is no longer built loses its file
but keeps its line, so that its revisions go on growing if it comes back. A set with no line ready for the app, a new
one not prepared yet, gets no file; when its file from before is still there, the build stops and writes nothing.
Only private/demo-set is built into DictKI/, whose every file the app ships.

The preposition exercise of a word of the prepositions set leaves the first preposition out of its sentence. Its wrong
options come from prepared/gaps.tsv: one line per unit, "<unit id> <TAB> <word> <TAB> <right> <TAB> <wrong, wrong, wrong>",
or "-" in place of the wrong ones for a word that gets no such exercise. A large model chooses them from the candidates
that --gap-tasks lists, as clearly wrong in that sentence; the script takes only candidates, at least three.
The siblings column lists other prepositions of the same word. Include each that is clearly wrong here. List any
others in an optional fifth column of prepared/gaps.tsv (comma-separated) so the next run knows they were checked.
The case exercise uses the first marked preposition too, with the case from the set and options from declension tables.

For --question-tasks a model writes prepared/questions.tsv with eight tab-separated fields per line.
Give the unit id, word, question starting with ___, short answer starting with the preposition (or its contraction,
such as zum), right question word, three comma-separated wrong ones, a sentence referring back to the answer and a
note on Russian usage.
Use wo(r)- and da(r)- for things, the preposition with wen/wem and a personal pronoun for people. Check that
every alternative is wrong for this verb or adjective and answer. Write the note as "Russian | English" or "-"
when the construction is the same. To skip a question, put "-" in fields three to seven.

For a phrase, --verb-gap-tasks lists candidate infinitives. In prepared/verb-gaps.tsv use the same four columns
as above, with the phrase, its exact verb form and three clearly wrong verbs in that form (or "-" to skip).
For the irregular verbs the first form of each tense is the answer. Other er/sie/es forms in the set and the
dictionary rule out wrong options, including the other auxiliary when the verb takes both. In the folder of sets,
tense.txt can say "present" to alternate Präsens with Perfekt. "past" or no file keeps Präteritum and Perfekt.
level.txt can name the level of the folder's sets, A1 to C2. The app shows it as a heading above them.
licence.txt can give the licence of the folder's sets in three lines, "name: ...", "url: ..." and "text: ..." (the
attribution). Each file of a set then carries it, so that a set keeps its licence when it travels on its own.
For Präsens the build tries du, ich, ihr and wir in that order. Only unfilled places go to look-alikes.

For the tile exercise, prepared/phrases.tsv adds an English prompt to a short pair. Each line holds the exact short
German sentence, its English translation and optionally a wrong particle checked for that sentence, separated by tabs.
Without an English prompt (no line or "-" for the translation) the exercise is available in Russian only.

From the first repetition on, the second exercise of a unit is typed instead of chosen when the unit has "typed": the
dictionary form in parts ("article", "sich", "word", "prep") for the app's checker. "near" lists frequent words one
letter away, "nearByWord" one such list per word of a phrase. These are the ranked words of the dictionary and the
forms among the most frequent words of dict-build/raw/frequencywords-de ("waren" for "warten"), compared with "ae",
"oe", "ue", "ss" for umlauts and ß, as the checker compares them ("loesen" for "lesen"). A unit whose form is long or
awkward to type (a pair of words, "…", a placeholder such as "jdm", two prepositions, a noun without a sure article)
has none and keeps the choice.

Reads <sets>/wortschatz_*.md (the source; this script never changes it) and DictKI/Resources/dict.sqlite.
A line of a set is "- <German> — <Russian>"; "## " starts a group and "### " a block. A heading is
"<German> — <Russian>"; a set that has English titles too writes "<German> — <Russian> — <English>".
A set file named after a type of set reads its lines that way: wortschatz_praepositionen.md reads "warten · auf +
Akk." and word families "verb · noun · adjective · prepositions" and gets the preposition, case and question
exercises; wortschatz_unregelmaessige_verben.md gets the form exercise. A set of any other name reads ordinary lines,
as the topics do. A heading can end with the type of the lines under it, so one set can mix them:
"### Verben mit Präpositionen — Глаголы с предлогами {praepositionen}". The types are SET_TYPES. A "# " line at the
top, once and before the first group, gives the set a title of its own, and its "## " groups stand under it as the
groups of the topics do; it can name a type for the whole set. Without such a line a set other than the topics has
one "## " group, which is the set. Every line of a set stands in a block. A line that stands in two blocks of one set
is one unit, so two blocks of types that give it different exercises cannot share it.
A folder of sets can hold order.txt, one set per line ("themen" for wortschatz_themen.md): the order of the sets in
the app. Without that file the order is SET_ORDER.

For every word of a line the script finds the dictionary entry with the same spelling and part of speech and copies
its English meaning, key forms, frequency rank, a few examples and its prepositions. It does not check that the
dictionary entry and its examples carry the meaning the set gives: that needs a reader, human or model.

Sentences in the meaning of the set, their translations and the English meanings are prepared by a large language
model, block by block: a task file from <sets>/build/tasks/ and the instructions for prepared lines go in, a file
<sets>/prepared/<set>/<group>-<block>.tsv comes back. The script checks every such line and copies the lines that
pass into build/sets.json, a record of what was read, which nothing else reads.

Standard library only.
"""
import collections
import contextlib
import copy
import datetime
import difflib
import functools
import glob
import hashlib
import io
import json
import os
import re
import urllib.parse
import sqlite3
import stat
import sys
import tempfile
import unicodedata

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# The owner's own sets and the demo sets are not part of the public repository: they lie in private/wortschatz and
# private/demo-set when the private repository is there. Without the owner's sets the script builds the demo sets.
PRIVATE_SETS = os.path.join(REPO, 'private', 'wortschatz')
DEMO_SETS = os.path.join(REPO, 'private', 'demo-set')
SETS = PRIVATE_SETS if os.path.isdir(PRIVATE_SETS) else DEMO_SETS
OUT = os.path.join(SETS, 'build', 'sets.json')
DICT = os.path.join(REPO, 'DictKI', 'Resources', 'dict.sqlite')

ARTICLES = ('der', 'die', 'das')
PREPOSITIONS = ('als', 'an', 'auf', 'aus', 'bei', 'durch', 'für', 'gegen', 'gegenüber', 'hinter', 'in', 'mit', 'nach', 'neben',
                'ohne', 'über', 'um', 'unter', 'von', 'vor', 'wegen', 'zu', 'zwischen')
PREP = '|'.join(PREPOSITIONS)
GOVERNMENT = re.compile(r'\b(%s)\b\s*\+\s*(Akk|Dat|Gen)\.' % PREP)
EXAMPLES_PER_WORD = 3
RESOURCES = os.path.join(REPO, 'DictKI', 'Resources')


def app_folder_for(sets):
    """-> the folder the files of a folder of sets are written to: the app's resources for the demo sets, which the app
    ships with, and <sets>/build/app for any other folder, the owner's own sets among them. Those never go into the
    app: they follow a textbook, and the app takes them from a file opened on the phone."""
    if is_demo(sets):
        return RESOURCES
    return os.path.join(sets, 'build', 'app')


def is_demo(sets):
    """Whether a folder of sets is private/demo-set itself, the one folder built into the app: a real folder, not a
    link, and never the owner's sets."""
    return not os.path.islink(DEMO_SETS) and same_folder(sets, DEMO_SETS) and not same_folder(sets, PRIVATE_SETS)


def set_sources(folder):
    """-> the files of the sets of a folder, wortschatz_*.md: a README beside them is not a set. The folder is listed as
    the file system finds it, so its name is no pattern ("Kurs [B2]") and the case of its letters is the file
    system's affair. A folder that cannot be listed stops the build: read as empty, it would take its sets away."""
    try:
        names = os.listdir(folder)
    except OSError as error:
        sys.exit('%s: the folder of sets cannot be read: %s' % (folder, error))
    return sorted(os.path.join(folder, name) for name in names
                  if name.startswith('wortschatz_') and name.endswith('.md') and os.path.isfile(os.path.join(folder, name)))


def same_folder(a, b):
    """Whether two paths name one folder. The file system of a Mac does not tell "Resources" from "resources"."""
    return os.path.exists(a) and os.path.exists(b) and os.path.samefile(a, b)


def inside(path, folder):
    """Whether `path` is `folder` or stands inside it, compared folder by folder rather than by spelling, after the
    links on the way are followed."""
    path = os.path.realpath(path)
    while True:
        if same_folder(path, folder):
            return True
        parent = os.path.dirname(path)
        if parent == path:
            return False
        path = parent


APP = app_folder_for(SETS)
# The format of a file for the app; the app opens the formats it knows and asks for a newer version for the others.
FORMAT = 2
# the levels a folder of sets may name in level.txt
LEVELS = ('A1', 'A2', 'B1', 'B2', 'C1', 'C2')
EXTENSION = '.wortschatz'
NAMESPACE = re.compile(r'[a-z][a-z0-9_]*')
# what the app accepts as the id of a set: it names the set's file on the phone
SET_ID = re.compile(r'[A-Za-z0-9_][A-Za-z0-9_.-]*')
# a set whose file holds several groups needs a name of its own, here or in a "# " line of the file; the other sets
# are named by their one group
SET_TITLES = {'themen': {'de': 'Themen', 'ru': 'Тематическая лексика', 'en': 'Topics'}}
SET_ORDER = ('themen', 'unregelmaessige_verben', 'praepositionen', 'nomen_verb_verbindungen')
# What a set's lines can be: a set file named after a type reads its lines that way, any other set ordinary lines.
SET_TYPES = ('themen', 'unregelmaessige_verben', 'praepositionen', 'nomen_verb_verbindungen')
TYPE_MARK = re.compile(r'\s*\{([^{}]*)\}\s*$')
WRONG_OPTIONS = 6
NEAR_UNITS = 8
PREPARED = os.path.join(SETS, 'prepared')
# the prepositions the wrong options of the preposition exercise are taken from
GAP_POOL = ('an', 'auf', 'aus', 'bei', 'für', 'gegen', 'in', 'mit', 'nach', 'über', 'um', 'von', 'vor', 'zu')
# the typed exercise: at most this many words to type, the article, "sich" and the preposition counted
TYPED_WORDS = 4
# what makes a form awkward to type on a phone: alternatives, gaps, notes, placeholders. The placeholders, in any
# letter case, are those Spoken.swift reads out ("jd", "jdm", "jmdn", "etw.", "j-n", "e-m"), and their written-out forms.
NOT_TYPED = re.compile(r'[/…().,;+=\[\]{}0-9]|(?i:\b(jd[mnrs]?|jmd[mns]?|etw|jemand\w*|etwas|j-[dmnrse]|e-[mnrse])\b)')
# the frequency list the dictionary ranks its words by: a form among its first NEAR_FORMS words ("waren", "trafen") is
# a word a learner may mean, even though only its lemma has a rank
FREQUENCY_LIST = os.path.join(REPO, 'dict-build', 'raw', 'frequencywords-de', 'de_50k.txt')
NEAR_FORMS = 10000
# the words of a phrase that carry its grammar: the checker takes them only as they are, so they need no near words.
# The same list as `grammatical` in DictCore/Sources/DictCore/TypedAnswer.swift (--self-test compares them); the
# dictionary adds the rarer ones (FUNCTION_POS). "sein" is left out, since it is the verb of many phrases.
FUNCTION_WORDS = {
    'der', 'die', 'das', 'den', 'dem', 'des', 'ein', 'eine', 'einen', 'einem', 'einer', 'eines',
    'kein', 'keine', 'keinen', 'keinem', 'keiner', 'keines',
    'ab', 'an', 'auf', 'aus', 'außer', 'außerhalb', 'bei', 'bis', 'durch', 'entlang', 'für', 'gegen', 'gegenüber', 'hinter',
    'in', 'innerhalb', 'mit', 'nach', 'neben', 'ohne', 'seit', 'statt', 'trotz', 'über', 'um', 'unter', 'von', 'vor',
    'während', 'wegen', 'zu', 'zwischen',
    'am', 'ans', 'aufs', 'beim', 'durchs', 'fürs', 'hinterm', 'hinters', 'im', 'ins', 'übers', 'ums', 'unterm', 'unters',
    'vom', 'vorm', 'vors', 'zum', 'zur',
    'ich', 'du', 'er', 'sie', 'es', 'wir', 'ihr', 'mich', 'dich', 'ihn', 'uns', 'euch', 'mir', 'dir', 'ihm', 'ihnen',
    'sich', 'man',
    'meine', 'meinen', 'meinem', 'meiner', 'meines', 'mein', 'deine', 'deinen', 'deinem', 'deiner', 'deines', 'dein',
    'seine', 'seinen', 'seinem', 'seiner', 'seines', 'ihre', 'ihren', 'ihrem', 'ihrer', 'ihres',
    'unser', 'unsere', 'unseren', 'unserem', 'unserer', 'unseres', 'euer', 'eure', 'euren', 'eurem', 'eurer', 'eures',
    'dieser', 'diese', 'diesen', 'diesem', 'dieses',
    'und', 'oder', 'aber', 'dass', 'ob', 'wenn', 'weil', 'als', 'wie', 'denn', 'sondern',
}
FUNCTION_POS = {'pron', 'prep', 'det', 'conj'}
VERB_GAP_POOL = ('machen', 'geben', 'haben', 'sein', 'stellen', 'bringen', 'kommen', 'nehmen', 'treffen', 'führen',
                 'stehen', 'finden', 'ziehen', 'halten', 'setzen', 'legen', 'üben', 'leisten', 'erheben', 'spielen')
TASKS = os.path.join(SETS, 'build', 'tasks')
PREPARED_FIELDS = ('item', 'en', 'sentence_de', 'sentence_ru', 'sentence_en', 'source', 'short_ru', 'short_de')
REFLEXIVE = {'mich', 'dich', 'sich', 'uns', 'euch', 'mir', 'dir'}
# Leave out ambiguous beginnings such as ge- (gehören) and emp- (empfehlen).
VERB_PREFIXES = ('zurück', 'weiter', 'wieder', 'zusammen', 'durch', 'unter', 'über', 'nach', 'fort', 'fest',
                 'her', 'hin', 'mit', 'vor', 'weg', 'ein', 'auf', 'aus', 'bei', 'ab', 'an', 'um', 'zu',
                 'miss', 'ent', 'ver', 'zer', 'be', 'er')
# forms of haben, sein and werden: beside one of them, a form like "besucht" is the participle, not "er besucht"
AUXILIARIES = set('habe hast hat haben habt hatte hattest hatten hattet hätte hättest hätten hättet '
                  'bin bist ist sind seid war warst waren wart wäre wärst wären wärt sei seien gewesen '
                  'werde wirst wird werden werdet wurde wurdest wurden wurdet würde würden worden'.split())
# which cell of a verb's table a form stands for when it fits several: "übersetzt" is "er übersetzt" before "du übersetzt"
TENSES = ('Präsens', 'Präteritum', 'Konjunktiv II', 'Imperativ')
PERSONS = ('er/sie/es', 'sie', 'wir', 'ich', 'ihr', 'du')
# preposition + article written as one word
CONTRACTED = {'am': 'an', 'ans': 'an', 'aufs': 'auf', 'beim': 'bei', 'durchs': 'durch', 'fürs': 'für', 'im': 'in',
              'ins': 'in', 'übers': 'über', 'ums': 'um', 'unterm': 'unter', 'vom': 'von', 'vorm': 'vor', 'zum': 'zu', 'zur': 'zu'}


def strip_marks(word):
    return word.strip(' ,;()…')


def words_of(segment):
    """A head or one ' · ' part of a line -> [(lemma, part of speech or None, article or None, reflexive, as written)],
    or None for a phrase."""
    found = []
    for alternative in [a.strip() for a in segment.split(' / ')]:
        written = alternative
        reflexive = bool(re.match(r'^\(?sich\)? ', alternative))
        alternative = re.sub(r'\(.*?\)', ' ', alternative).strip()
        alternative = re.sub(r',\s*(Pl\..*|[-–]\w*)$', '', alternative).strip()
        words = alternative.split()
        if not words:
            continue
        if words[0] in ARTICLES and len(words) == 2:
            found.append((strip_marks(words[1]), 'noun', words[0], False, written))
        elif words[0] == 'sich' and len(words) == 2:
            found.append((strip_marks(words[1]), 'verb', None, True, written))
        elif len(words) == 1:
            word = strip_marks(words[0])
            found.append((word, 'noun' if word[:1].isupper() else None, None, reflexive, written))
        else:
            return None
    return found


def plural_of(lemma, head):
    """The plural the set gives for a noun, written out; None when the set gives none."""
    m = re.search(r',\s*Pl\.\s*(?:die\s+)?([^\s/]+)', head)
    if m:
        return strip_marks(m.group(1))
    m = re.search(r'%s,\s*([-–])(\w*)' % re.escape(lemma), head)
    if m:
        return lemma + m.group(2)
    return None


def parse(kind, german):
    german = nfc(german)
    item = {'words': [], 'phrase': None, 'forms': None, 'case': [],
            'government': [m.group(1) + ' + ' + m.group(2) + '.' for m in GOVERNMENT.finditer(german)]}
    parts = [p.strip() for p in german.split(' · ')]
    if kind == 'praepositionen':
        # verb · noun · adjective · prepositions: the last part is the prepositions
        item['family'] = True
        item['parts'] = len(parts) - 1
        after_noun = False
        for number, part in enumerate(parts[:-1]):
            alternatives = words_of(part) or []
            for position, (lemma, pos, article, reflexive, written) in enumerate(alternatives):
                if pos is None and after_noun and not reflexive:
                    pos = 'adj'
                item['words'].append({'lemma': lemma, 'pos': pos, 'article': article, 'reflexive': reflexive,
                                      # a part with one word keeps its text; "der Entschluss / die Entschlossenheit" gives two keys
                                      'written': part if len(alternatives) == 1 else written,
                                      'part': number, 'alternative': position, 'alternatives': len(alternatives)})
            after_noun = after_noun or any(a[1] == 'noun' for a in alternatives)
        return item
    head = parts[0]
    if len(parts) > 1:
        item['forms'] = ' · '.join(parts[1:]) if kind == 'unregelmaessige_verben' else parts[1]
    core = GOVERNMENT.sub('', head)
    # a case without a preposition: "bereuen + Akk."
    item['case'] = [c + '.' for c in re.findall(r'\+\s*(Akk|Dat|Gen)\.', core)]
    core = re.sub(r'\(?\+\s*(Akk|Dat|Gen)\.\)?', '', core)
    if item['government']:
        core = re.sub(r'\b(%s)\b(?=\s*(/|$))' % PREP, '', core)    # what "zu / mit + Dat." leaves behind
    core = re.sub(r'(\s*/\s*)+$', '', core).strip(' ,')
    single = words_of(core)
    if single is None:
        item['phrase'] = core
        words = [strip_marks(w).rstrip('!?') for w in re.sub(r'\(.*?\)', ' ', core).split()]
        words = [w for w in words if w and w not in ('zu', 'dass', '/')]
        # an infinitive phrase ends with its verb; nouns are written with a capital letter
        if words and words[-1][:1].islower() and (words[-1].endswith(('en', 'ln', 'rn')) or words[-1] in ('sein', 'tun')):
            item['words'].append({'lemma': words[-1], 'pos': 'verb', 'article': None, 'reflexive': core.startswith('sich ')})
        for word in words[:-1]:
            if word[:1].isupper():
                item['words'].append({'lemma': word, 'pos': 'noun', 'article': None, 'reflexive': False})
        return item
    for lemma, pos, article, reflexive, _ in single:
        if item['forms'] and pos is None:
            pos = 'verb'
        word = {'lemma': lemma, 'pos': pos, 'article': article, 'reflexive': reflexive}
        if pos == 'noun':
            plural = plural_of(lemma, head)
            if plural:
                word['plural'] = plural
        item['words'].append(word)
    return item


def nfc(text):
    return unicodedata.normalize('NFC', text)


def source_lines(lines, raw=False):
    """Only the Markdown reader needs the original spelling, for progress ids."""
    for number, line in enumerate(lines, 1):
        clean = nfc(line)
        if clean != line:
            print('warning: %s:%d: not NFC' % (os.path.relpath(lines.name, REPO), number), file=sys.stderr)
        yield line if raw else clean


def norm_de(token):
    # The key of form_norm in dict-build/build_dict.py. An exact match still distinguishes "für" from "fur".
    text = nfc(token).lower().replace('ä', 'a').replace('ö', 'o').replace('ü', 'u').replace('ß', 'ss')
    return ' '.join(re.sub('[^a-z0-9 ]', ' ', text).split())


class FrequentWords(dict):
    """{spelling folded as `fold` does: {lower case: word}}, and `letters`, every letter these spellings use: "é" for
    "Rosé" too."""
    letters = ''


class Dictionary:
    def __init__(self, path):
        self.db = sqlite3.connect('file:%s?mode=ro' % path, uri=True)
        self.db.row_factory = sqlite3.Row

    ENTRY = ('SELECT e.id, e.lemma, e.pos, e.article, e.key_forms, e.freq_rank, COALESCE(e.en, g.en) AS en, '
             'COALESCE(e.ru, g.ru) AS ru, (SELECT 1 FROM homonym_main h WHERE h.entry_id = e.id) AS main '
             'FROM entry e LEFT JOIN gloss_ai g ON g.entry_id = e.id ')

    @functools.lru_cache(maxsize=None)
    def entries(self, token):
        """A spelling can be both a lemma and a form of another word."""
        return self.db.execute(self.ENTRY + 'WHERE e.lemma = ? OR e.id IN '
                               '(SELECT entry_id FROM form WHERE norm = ? AND form = ?)',
                               (token, norm_de(token), token)).fetchall()

    def find(self, word):
        """-> (entry row or None, how it was found)."""
        lemma, pos, article = nfc(word['lemma']), word['pos'], word['article']
        entries = self.entries(lemma)
        rows = [r for r in entries if r['lemma'] == lemma]
        how = 'lemma'
        if not rows:
            rows = entries
            how = 'form'
        if not rows:
            return None, None

        def rank(row):
            return ((pos is None or row['pos'] == pos) * 8 + (article is not None and row['article'] == article) * 4
                    + bool(row['main']) * 2 + bool(row['ru']), -(row['freq_rank'] or 10 ** 9))
        best = max(rows, key=rank)
        if how == 'lemma' and pos and pos != 'adj' and best['pos'] != pos:
            return None, None
        return best, how

    def forms(self, entry_id):
        return {token.lower() for (form,) in self.db.execute('SELECT form FROM form WHERE entry_id = ?', (entry_id,)) for token in form.split()}

    @functools.lru_cache(maxsize=None)
    def singulars(self, entry_id):
        """Definite nominatives in dictionary order, including both articles of "Virus"."""
        rows = self.db.execute("SELECT value FROM forms_table WHERE entry_id = ? AND label = 'Nominativ Singular' ORDER BY ord",
                               (entry_id,))
        return [' '.join(parts) for (value,) in rows for variant in nfc(value).split(' / ')
                for parts in [variant.split()] if len(parts) == 2 and parts[0] in ARTICLES]

    def noun_reference(self, article, noun):
        """A known singular wins over a plural match. Plural-only lemmas such as "die Leute" keep their article."""
        known = False
        for row in self.entries(noun):
            if row['pos'] != 'noun':
                continue
            singulars = self.singulars(row['id'])
            if article + ' ' + noun in singulars:
                return True
            if not singulars and row['lemma'] == noun and row['article'] == article:
                return True
            if singulars or row['article'] or row['lemma'] != noun:
                known = True
        return not known

    def function_word(self, tokens, index, verb):
        """The final verb can also be a pronoun ("sein", "meinen"). Before a noun "laut" can be a preposition."""
        token = tokens[index]
        if index == len(tokens) - 1 and token == verb and any(
                r['lemma'] == token and r['pos'] == 'verb' for r in self.entries(token)):
            return False
        low = token.lower()
        if low in FUNCTION_WORDS:
            return True
        if index and token != low:
            return False
        entries = self.entries(low)
        kinds = {r['pos'] for r in entries if r['lemma'] == low} or {r['pos'] for r in entries}
        if index + 1 < len(tokens):
            following = tokens[index + 1]
            if 'prep' in kinds and (following[:1].isupper() or following.lower() in DECLINED_WORDS):
                return True
            if low == 'sein':
                return True
        return bool(kinds & FUNCTION_POS) and kinds <= FUNCTION_POS | {'adv', 'particle'}

    def verb_family(self, lemma):
        """Only strip a prefix if what remains is itself a verb: bekommen -> kommen, vergessen stays whole."""
        if len(lemma) < 5:
            return None
        for prefix in VERB_PREFIXES:
            if lemma.startswith(prefix) and len(lemma) - len(prefix) >= 5:
                base = lemma[len(prefix):]
                if self.db.execute("SELECT 1 FROM entry WHERE lemma = ? AND pos = 'verb'", (base,)).fetchone():
                    return self.verb_family(base)
        return lemma
    def verb_entries(self, lemma):
        # "hing" and "hängte" belong to different entries of the same verb.
        return [i for (i,) in self.db.execute("SELECT id FROM entry WHERE lemma = ? AND pos = 'verb'", (lemma,))]

    # Common verbs a learner should not meet as a wrong option: "schoss" would otherwise get "schiss".
    COARSE_VERBS = ('scheißen', 'ficken', 'kacken', 'pissen', 'furzen', 'kotzen')

    def tense_pool(self, present=False):
        """Familiar verbs for look-alike options. Keep the same particle or auxiliary where possible."""
        pool = collections.defaultdict(list)
        if present:
            rows = self.db.execute("SELECT lemma, value, freq_rank FROM forms_table JOIN entry ON entry.id = forms_table.entry_id "
                                   "WHERE label = 'Präsens · er/sie/es' AND freq_rank IS NOT NULL ORDER BY freq_rank, lemma, value")
            for lemma, value, rank in rows:
                if lemma.endswith(self.COARSE_VERBS):
                    continue
                first, _, particle = bare(nfc(value).split(' / ')[0]).partition(' ')
                # Beginners know fewer verbs. For rare particles like "vorbei" keep at least four where possible.
                limit = 5000 if particle else 1500
                if (rank <= limit or len(pool[particle]) < 4) and first not in pool[particle]:
                    pool[particle].append(first)
            return pool
        rows = self.db.execute("SELECT label, value FROM forms_table JOIN entry ON entry.id = forms_table.entry_id "
                               "WHERE label IN ('Präteritum · er/sie/es', 'Perfekt · er/sie/es') AND freq_rank <= 5000 "
                               "AND lemma NOT IN (%s) ORDER BY freq_rank, lemma, value" % ', '.join('?' * len(self.COARSE_VERBS)),
                               self.COARSE_VERBS)
        for label, value in rows:
            first, _, rest = value.split(' / ')[0].partition(' ')
            if label.startswith('Präteritum'):
                pool[rest].append(first)
            elif rest.isalpha():
                for aux in first.split('/'):
                    pool[aux].append(rest)
        return pool

    def paradigm(self, entry_id):
        """-> [(label, [the form and its variants])] in the order of the dictionary's table of forms."""
        rows = self.db.execute('SELECT label, value FROM forms_table WHERE entry_id = ? ORDER BY ord', (entry_id,))
        return [(label, [v.strip() for v in nfc(value).split(' / ')]) for label, value in rows]

    def examples(self, entry_id):
        rows = self.db.execute('SELECT de, ru, en FROM example WHERE entry_id = ? AND length(de) BETWEEN 15 AND 140', (entry_id,)).fetchall()
        rows.sort(key=lambda r: (not r['ru'], not r['en'], abs(len(r['de']) - 60)))
        return [{'de': r['de'], 'ru': r['ru'], 'en': r['en']} for r in rows[:EXAMPLES_PER_WORD]]

    def government(self, entry_id):
        rows = self.db.execute('SELECT pattern, example_de, example_ru, example_en FROM government WHERE entry_id = ? ORDER BY ord', (entry_id,))
        return [{'pattern': r['pattern'], 'de': r['example_de'], 'ru': r['example_ru'], 'en': r['example_en']} for r in rows]

    def frequent_words(self):
        """-> {spelling folded as `fold` does: {lower case: word}} for the words a learner may mean when a typed word is
        one letter off: the lemmas with a frequency rank, and the dictionary's forms among the first NEAR_FORMS words of
        the frequency list. Rare words are left out, or a slip of the finger would too often be "another word". The
        checker ignores letter case, so one spelling in each case is enough: the most frequent."""
        found = FrequentWords()
        for (lemma,) in self.db.execute('SELECT lemma FROM entry WHERE freq_rank IS NOT NULL ORDER BY freq_rank'):
            lemma = nfc(lemma)
            found.setdefault(fold(lemma), {}).setdefault(lemma.lower(), lemma)
        with open(FREQUENCY_LIST, encoding='utf-8') as f:
            for number, line in enumerate(f):
                if number >= NEAR_FORMS:
                    break
                word = unicodedata.normalize('NFC', line.split()[0]).lower()
                if not word.isalpha() or fold(word) in found:
                    continue
                # the list is in lower case: the dictionary has the spelling, and says it is a German word at all
                norm = norm_de(word)
                forms = sorted({form for (form,) in self.db.execute('SELECT form FROM form WHERE norm = ?', (norm,)) if form.lower() == word})
                if forms:
                    found[fold(word)] = {word: word if word in forms else forms[0]}
        found.letters = ''.join(sorted({c for key in found for c in key if c.isalpha()}))
        return found

    def own_forms(self, token, entry_id=None):
        """A noun like "Fliegen" can also be the plural of "Fliege". Keep "dringend" apart from "dringen". A word whose
        entry is known takes the forms of the entries spelled like it, not of every noun with that form: "Bande" is also
        a plural of "das Band", which stays another word."""
        rows = self.entries(token)
        lemmas = {r['id'] for r in rows if r['lemma'] == token}
        if entry_id:
            ids = {entry_id} | lemmas
        else:
            ids = lemmas | {r['id'] for r in rows if not lemmas or r['pos'] == 'noun'}
        return {fold(form) for i in ids for form in self.forms(i)} | {fold(token)}

    def expression(self, phrase):
        key = re.sub(r'\(.*?\)', ' ', nfc(phrase))
        key = re.sub(r'\b(jemandem|jemanden|jemand|etwas)\b', ' ', key)
        key = ' '.join(key.replace('…', ' ').replace(',', ' ').lower().split())
        row = self.db.execute('SELECT de, ru, en FROM expression WHERE lower(de) = ? LIMIT 1', (key,)).fetchone()
        return {'de': row['de'], 'ru': row['ru'], 'en': row['en']} if row else None


def word_entry(dictionary, word):
    """-> what the build keeps of the dictionary entry of a word of a set, or None when the dictionary has none."""
    entry, how = dictionary.find(word)
    if entry is None:
        return None
    found = {
        '_id': entry['id'], 'lemma': entry['lemma'], 'pos': entry['pos'], 'article': entry['article'], 'found_by': how,
        'key_forms': entry['key_forms'], 'freq_rank': entry['freq_rank'], 'en': entry['en'], 'ru': entry['ru'],
        'examples': dictionary.examples(entry['id']), 'government': dictionary.government(entry['id']),
    }
    if entry['pos'] == 'noun' and not word['article']:
        # Both "Beamten" and the lemma "Beamter" take the definite form "der Beamte".
        singulars = dictionary.singulars(entry['id'])
        if singulars:
            found['singular'] = singulars[0]
    return found


def title(text):
    """"German — Russian", or "German — Russian — English": the English title is there only when the set gives it."""
    german, _, rest = text.partition(' — ')
    russian, _, english = rest.partition(' — ')
    found = {'de': german.strip(), 'ru': russian.strip() or None}
    if english.strip():
        found['en'] = english.strip()
    return found


def set_item(kind, german, russian):
    item = dict(de=nfc(german), ru=nfc(russian), **parse(kind, german))
    if german != item['de']:
        # A family id includes both the chosen spelling and the whole line, as written before typing existed.
        item['raw'] = german
        if item.get('family'):
            parts = german.split(' · ')
            for word in item['words']:
                part = parts[word['part']].strip()
                word['raw'] = part if word['alternatives'] == 1 else part.split(' / ')[word['alternative']].strip()
    return item


def source_error(path, number, what):
    sys.exit('%s:%d: %s' % (os.path.relpath(path, REPO), number, what))


def heading_type(text, above, path, number):
    """"Verben mit Präpositionen — Глаголы с предлогами {praepositionen}" -> the heading without its mark, and the
    type of the lines under it: the type the heading names, or the one of the heading above it."""
    mark = TYPE_MARK.search(text)
    if not mark:
        return text, above
    named = mark.group(1).strip()
    if named not in SET_TYPES:
        source_error(path, number, '{%s} is not a type of set; the types are %s' % (named, ', '.join(SET_TYPES)))
    return text[:mark.start()], named


def read_sets(dictionary, folder=None):
    groups = []
    for path in set_sources(folder or SETS):
        kind = os.path.basename(path)[len('wortschatz_'):-len('.md')]
        lines_type = kind if kind in SET_TYPES else 'themen'
        heading = group = block = None
        for number, line in enumerate(source_lines(open(path, encoding='utf-8'), raw=True), 1):
            line = line.rstrip('\n')
            if line.startswith('# '):
                if heading or group:
                    source_error(path, number, 'the title of the set ("# ") comes once, before the first group ("## ")')
                text, lines_type = heading_type(line[2:], lines_type, path, number)
                heading = title(nfc(text))
            elif line.startswith('## '):
                text, group_type = heading_type(line[3:], lines_type, path, number)
                group = dict(title(nfc(text)), file=kind, type=group_type, set_title=heading, blocks=[])
                group['n'] = 1 + sum(g['file'] == kind for g in groups)
                groups.append(group)
                block = None
            elif line.startswith('### '):
                if group is None:
                    source_error(path, number, 'a block ("### ") stands before the first group ("## ")')
                text, block_type = heading_type(line[4:], group['type'], path, number)
                block = dict(title(nfc(text)), type=block_type, items=[])
                block['id'] = '%02d-%02d' % (group['n'], len(group['blocks']) + 1)
                group['blocks'].append(block)
            elif line.startswith('- ') and ' — ' in line:
                if block is None:
                    source_error(path, number, 'a line of the set stands outside a block ("### ")')
                german, russian = line[2:].split(' — ', 1)
                item = set_item(block['type'], german, russian)
                for word in item['words']:
                    word['dict'] = word_entry(dictionary, word)
                if item['phrase']:
                    item['expression'] = dictionary.expression(item['phrase'])
                block['items'].append(item)
    return groups


def units_of_item(item):
    """What a learner studies in one line: the line itself, or every word of a family line.
    -> [(key, word or None, Russian meaning)]"""
    if not item.get('family'):
        return [(item['de'], item['words'][0] if len(item['words']) == 1 and not item['phrase'] else None, item['ru'])]
    russian = [p.strip() for p in item['ru'].split(' · ')]
    result = []
    for word in item['words']:
        meaning = item['ru']
        if len(russian) == item['parts']:
            meaning = russian[word['part']]
            choices = [c.strip() for c in meaning.split(' / ')]
            if word['alternatives'] > 1 and len(choices) == word['alternatives']:
                meaning = choices[word['alternative']]
        result.append((word['written'] + ' | ' + item['de'], word, meaning))
    return result


def unit_kind(item, word):
    """What a unit is: a phrase, or the part of speech of its word."""
    if item['phrase']:
        return 'phrase'
    if (word or {}).get('pos') == 'adj':
        return 'adj'
    found = word['dict'] if word and word['dict'] else {}
    return found.get('pos') or (word or {}).get('pos') or 'word'


def write_tasks(groups):
    os.makedirs(TASKS, exist_ok=True)
    written = 0
    for group in groups:
        for block in group['blocks']:
            lines = []
            for item in block['items']:
                for key, word, meaning in units_of_item(item):
                    found = word['dict'] if word and word['dict'] else None
                    kind = unit_kind(item, word)
                    forms = item['forms'] or (found or {}).get('key_forms') or '-'
                    candidates = ' ## '.join('D%d: %s || %s' % (n + 1, e['de'], e['ru'] or '')
                                             for n, e in enumerate((found or {}).get('examples') or [])) or '-'
                    government = '; '.join(item['government']) or ' '.join('+ ' + c for c in item['case']) or '-'
                    lines.append('\t'.join([key, meaning, kind, forms, government, candidates]))
            # whole, and a link under the name replaced, not followed
            write_whole(os.path.join(TASKS, '%s-%s.txt' % (group['file'], block['id'])), '\n'.join(lines) + '\n')
            written += 1
    return written


def marked(text, left, right):
    return re.findall(re.escape(left) + r'(.*?)' + re.escape(right), text)


def plain(text):
    return re.sub(r'[\[\]{}]', '', text).replace(' (?)', '').strip()


def check_prepared(row, item, word, dictionary):
    """-> list of what is wrong with one prepared line; empty when it passes."""
    wrong = []
    if any(not row[f].strip() for f in PREPARED_FIELDS):
        wrong.append('an empty field')
    for field in ('sentence_de', 'sentence_ru', 'sentence_en'):
        if row[field].count('[') != row[field].count(']') or not marked(row[field], '[', ']'):
            wrong.append('%s: no marked word, or brackets do not match' % field)
    # every marked German word must be a form of a word of the item, a word of the phrase, or a reflexive pronoun
    allowed = set(REFLEXIVE)
    unknown = []
    for w in ([word] if word else item['words']):
        allowed.add(w['lemma'].lower())
        if w.get('plural'):
            allowed.add(w['plural'].lower())
        if w['dict']:
            allowed |= dictionary.forms(w['dict']['_id'])
        else:
            unknown.append(w['lemma'].lower())
    if item['phrase']:
        allowed |= {strip_marks(t).lower().strip('.!?') for t in item['phrase'].split()}
    allowed, unknown = {nfc(a) for a in allowed}, [nfc(u) for u in unknown]
    sentence = nfc(row['sentence_de'])
    for span in marked(sentence, '[', ']'):
        for token in span.split():
            token = strip_marks(token).lower().strip('.!?')
            if token and token not in allowed and not any(token == 'zu' + a or (a.endswith(token) and len(token) > 3) for a in allowed) \
                    and not any(token.startswith(u) and len(token) - len(u) <= 3 for u in unknown) \
                    and not any(len(a) > 4 and token.startswith(a) and token[len(a):] in ('e', 'en', 'er', 'es', 'em') for a in allowed):
                wrong.append('marked "%s" is not a known form of the item' % token)
    if item['government']:
        spans = marked(sentence, '{', '}')
        wanted = {g.split(' + ')[0] for g in item['government']}
        first = [CONTRACTED.get(s.split()[0].lower(), s.split()[0].lower()) for s in spans if s.split()]
        if not spans:
            wrong.append('no {preposition} although the item has one')
        elif not any(f in wanted for f in first):
            wrong.append('{%s} is not a preposition of the item (%s)' % (spans[0], ', '.join(sorted(wanted))))
    elif '{' in sentence:
        wrong.append('curly braces although the item has no preposition')
    source = row['source'].strip()
    if not re.fullmatch(r'D[1-3]|N', source):
        wrong.append('source "%s"' % source)
    elif source != 'N':
        candidates = (word or (item['words'][0] if item['words'] else {})).get('dict') or {}
        examples = candidates.get('examples') or []
        n = int(source[1]) - 1
        if n >= len(examples) or plain(sentence) != nfc(examples[n]['de'].strip()):
            wrong.append('source %s, but the sentence is not that candidate unchanged' % source)
    is_verb = bool(item['forms']) or bool(word and (word['pos'] == 'verb' or (word['pos'] is None and (word['dict'] or {}).get('pos') == 'verb')))
    if is_verb and (row['short_ru'].strip() == '-' or row['short_de'].strip() == '-'):
        wrong.append('a verb without the short pair')
    return wrong


def load_prepared(groups, dictionary):
    """Copies the prepared lines that pass the check into the items. -> (counts, problems)"""
    count, problems = collections.Counter(), []
    for group in groups:
        for block in group['blocks']:
            expected = {}
            for item in block['items']:
                for key, word, _ in units_of_item(item):
                    # the line of the set and the line of the prepared file may spell "ü" each its own way
                    expected[nfc(key)] = (item, word, key)
                    count['units'] += 1
            path = os.path.join(PREPARED, group['file'], block['id'] + '.tsv')
            if not os.path.exists(path):
                continue
            count['blocks prepared'] += 1
            where = os.path.relpath(path, REPO)
            seen = set()
            for number, line in enumerate(source_lines(open(path, encoding='utf-8')), 1):
                line = line.rstrip('\n')
                if not line:
                    continue
                fields = line.split('\t')
                if len(fields) != len(PREPARED_FIELDS):
                    problems.append('%s:%d: %d fields, not %d' % (where, number, len(fields), len(PREPARED_FIELDS)))
                    continue
                row = dict(zip(PREPARED_FIELDS, fields))
                if row['item'] not in expected:
                    problems.append('%s:%d: not an item of this block: %s' % (where, number, row['item']))
                    continue
                if row['item'] in seen:
                    problems.append('%s:%d: the item appears twice: %s' % (where, number, row['item']))
                    continue
                seen.add(row['item'])
                item, word, _ = expected[row['item']]
                wrong = check_prepared(row, item, word, dictionary)
                if wrong:
                    problems += ['%s:%d: %s: %s' % (where, number, row['item'], w) for w in wrong]
                    count['units that failed the check'] += 1
                    continue
                content = {f: row[f] for f in PREPARED_FIELDS[1:]}
                content['unsure'] = any('(?)' in v for v in content.values())
                count['units prepared'] += 1
                count['units marked unsure'] += content['unsure']
                count['units with a dictionary sentence'] += row['source'] != 'N'
                (word if word is not None and item.get('family') else item)['prepared'] = content
            for key, (_, _, written) in expected.items():
                if key not in seen:
                    problems.append('%s: no line for: %s' % (where, written))
    return count, problems


# ---- the file for the app ----

def unit_id(file, key):
    """-> the id of a unit in the build: the prepared files and the task files know a unit by it."""
    return hashlib.sha1((file + '\n' + key).encode('utf-8')).hexdigest()[:12]


def app_unit_id(namespace, unit):
    """-> the id of a unit in the file for the app: its id in the build, or one made from it and the namespace."""
    return hashlib.sha1((namespace + '\n' + unit).encode('utf-8')).hexdigest()[:12] if namespace else unit


def read_namespace(folder):
    """-> the namespace of a folder of sets, from its namespace.txt; '' for "-", no namespace."""
    path = os.path.join(folder, 'namespace.txt')
    where = os.path.relpath(path, REPO)
    try:
        with open(path, encoding='utf-8') as source:
            lines = [line.strip() for line in source if line.strip() and not line.lstrip().startswith('#')]
    except OSError:
        sys.exit('%s is missing: it names the namespace of these sets, or "-" for none' % where)
    if len(lines) != 1 or not (lines[0] == '-' or NAMESPACE.fullmatch(lines[0])):
        sys.exit('%s: one line, a namespace of small Latin letters, digits and "_" that starts with a letter, '
                 'or "-" for none' % where)
    return '' if lines[0] == '-' else lines[0]


def read_tense(folder):
    path = os.path.join(folder, 'tense.txt')
    try:
        with open(path, encoding='utf-8') as source:
            tense = source.read().strip()
    except FileNotFoundError:
        return 'past'
    except (OSError, UnicodeError) as error:
        sys.exit('%s: cannot read the tense: %s' % (os.path.relpath(path, REPO), error))
    if tense not in ('present', 'past'):
        sys.exit('%s: expected one word, "present" or "past"' % os.path.relpath(path, REPO))
    return tense


def read_level(folder):
    """The level of the sets of a folder from its level.txt, or None without that file."""
    path = os.path.join(folder, 'level.txt')
    try:
        with open(path, encoding='utf-8') as source:
            level = source.read().strip()
    except FileNotFoundError:
        return None
    except (OSError, UnicodeError) as error:
        sys.exit('%s: cannot read the level: %s' % (os.path.relpath(path, REPO), error))
    if level not in LEVELS:
        sys.exit('%s: expected one level of %s' % (os.path.relpath(path, REPO), ', '.join(LEVELS)))
    return level


def https_url(text):
    """An https address with a host name of real labels: no user, no port tricks, no spaces."""
    try:
        url = urllib.parse.urlsplit(text)
        host, port = url.hostname or '', url.port
    except ValueError:
        return False
    label = r'[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?'
    # The part after "//" must be the host alone: no user, no password, no port, not even an empty one.
    return (url.scheme == 'https' and port is None and not re.search(r'\s', text)
            and bool(re.fullmatch(r'%s(?:\.%s)+' % (label, label), url.netloc)) and url.netloc.lower() == host)


def read_licence(folder):
    """The licence of the sets of a folder from its licence.txt, {"name", "url", "text"}, or None without that file."""
    path = os.path.join(folder, 'licence.txt')
    try:
        with open(path, encoding='utf-8') as source:
            lines = [line.strip() for line in source if line.strip() and not line.lstrip().startswith('#')]
    except FileNotFoundError:
        return None
    except (OSError, UnicodeError) as error:
        sys.exit('%s: cannot read the licence: %s' % (os.path.relpath(path, REPO), error))
    licence = {}
    for line in lines:
        key, colon, value = line.partition(':')
        if not colon or key.strip() not in ('name', 'url', 'text') or key.strip() in licence or not value.strip():
            sys.exit('%s: expected the lines "name: ...", "url: ..." and "text: ...", each once' % os.path.relpath(path, REPO))
        licence[key.strip()] = value.strip()
    if len(licence) != 3 or not https_url(licence['url']):
        sys.exit('%s: expected the lines "name: ...", "url: https://..." and "text: ..."' % os.path.relpath(path, REPO))
    return licence


def set_id(namespace, name):
    return namespace + '.' + name if namespace else name


def joined(form):
    """"gab auf" -> "aufgab": a separable verb at the end of a subordinate clause."""
    parts = form.split()
    return ''.join(reversed(parts)) if len(parts) == 2 else form


def bare(form):
    """A verb form of the dictionary without the reflexive pronoun some cells carry: "kennen sich aus" -> "kennen aus"."""
    return ' '.join(t for t in form.split() if t.lower() not in REFLEXIVE)


def without_doubt(text):
    """A prepared field without the mark the model adds when it is not sure."""
    return text.replace(' (?)', '')


def none_if_dash(text):
    return None if text.strip() == '-' else text


def app_units(groups):
    """-> every unit as the app needs it, plus what is needed here to build the answer options."""
    units = []
    for group in groups:
        for block in group['blocks']:
            for item in block['items']:
                for key, word, meaning in units_of_item(item):
                    if 'raw' in item:
                        key = word['raw'] + ' | ' + item['raw'] if item.get('family') else item['raw']
                    prepared = (word if word is not None and item.get('family') else item).get('prepared')
                    if prepared is None:
                        continue
                    found = word['dict'] if word and word['dict'] else None
                    kind = unit_kind(item, word)
                    head = item['de'].split(' · ')[0]
                    if item.get('family'):
                        shown, government, line = word['written'], item['de'].split(' · ')[-1], item['de']
                    else:
                        shown, government, line = head, None, None
                    forms = item['forms'] or ((found or {}).get('key_forms') if kind == 'verb' else None)
                    # how the word is named in an answer option: "aufgeben", "sich einleben", "die Beziehung", the phrase
                    if word is None:
                        # a phrase as `parse` cleaned it; a line with two nouns is not a phrase and is cleaned here
                        base = item['phrase'] or re.sub(r'\s*\(?\+\s*(Akk|Dat|Gen)\.\)?', '', GOVERNMENT.sub('', head)).strip(' ,')
                    elif kind == 'noun':
                        article = word['article'] or (found or {}).get('article')
                        # "Fahrpläne" in a set is named by the entry it was found under, "der Fahrplan", and not
                        # "der Fahrpläne"; with an article of its own ("die Fahrpläne") the set means that form
                        by_form = found and found['found_by'] == 'form' and found['pos'] == 'noun' and not word['article']
                        base = (found or {}).get('singular') or (article + ' ' if article else '') + (found['lemma'] if by_form else word['lemma'])
                    else:
                        base = ('sich ' if word['reflexive'] and not word['written' if item.get('family') else 'lemma'].startswith('(') else '') + word['lemma']
                    unit = {
                        'id': unit_id(group['file'], key), 'de': shown, 'forms': forms, 'gov': government, 'line': line,
                        'ru': meaning, 'en': without_doubt(prepared['en']), 'kind': kind,
                        'sDe': without_doubt(prepared['sentence_de']), 'sRu': without_doubt(prepared['sentence_ru']),
                        'sEn': without_doubt(prepared['sentence_en']),
                        'shortRu': none_if_dash(prepared['short_ru']), 'shortDe': none_if_dash(prepared['short_de']),
                    }
                    phrase_verb = next((w['lemma'] for w in item['words'] if w['pos'] == 'verb'), None) if item['phrase'] else None
                    units.append({'unit': unit, 'file': group['file'], 'group': group['n'], 'block': block['id'], 'base': base,
                                  'type': block['type'],
                                  'lemma': (word or {}).get('lemma') or base, 'entry': (found or {}).get('_id'),
                                  'set_article': (word or {}).get('article'),
                                  'phrase_verb': phrase_verb,
                                  'reflexive': bool(word and word['reflexive'])})
    return units


def with_ending(lemma, ending):
    """An adjective with an ending: "flexibel" + "e" -> "flexible", "teuer" -> "teure", "leise" -> "leise"."""
    if lemma == 'hoch':
        return 'hoh' + ending
    if lemma.endswith('e'):
        return lemma[:-1] + ending
    if lemma.endswith(('auer', 'euer')) or (lemma.endswith('el') and lemma not in ('parallel', 'fidel')):
        return lemma[:-2] + lemma[-1] + ending
    return lemma + ending


def auxiliary_beside(sentence):
    """Whether a form of haben, sein or werden stands in the clause of the marked word, outside the marks."""
    for clause in re.split(r'[,;:–—]', sentence):
        if '[' in clause:
            outside = re.sub(r'\[.*?\]', ' ', clause).replace('{', '').replace('}', '')
            if any(strip_marks(t).strip('.!?"„“').lower() in AUXILIARIES for t in outside.split()):
                return True
    return False


def verb_cell_rank(label, participle_first):
    tense, _, person = label.partition(' · ')
    if tense == 'Partizip II':
        return (-1 if participle_first else len(TENSES), 0)
    return (TENSES.index(tense) if tense in TENSES else len(TENSES), PERSONS.index(person) if person in PERSONS else len(PERSONS))


# The reflexive pronoun of a finite form follows its person.
PERSON_PRONOUN = {'ich': 'mich', 'du': 'dich', 'wir': 'uns', 'ihr': 'euch'}


def place_reflexive(form, label, together, pronoun=None):
    """The form with its reflexive pronoun where German puts it: after a finite verb ("ziehe mich an", "befindet
    sich"), before a form written together ("mich anziehe", as after "dass") and before the participle ("sich
    angezogen"). `pronoun` is the one the sentence uses ("mir" in "merke mir"); without it the person decides."""
    person = label.split(' · ')[1] if ' · ' in label else None
    if person is None:
        return 'sich ' + form
    pronoun = pronoun or PERSON_PRONOUN.get(person, 'sich')
    if together:
        return pronoun + ' ' + form
    verb, _, rest = form.partition(' ')
    return ' '.join(part for part in (verb, pronoun, rest) if part)


def form_in_sentence(info, dictionary):
    """In which form the sentence uses the unit. -> (text shown as the form, how to give another unit the same form)
    The second value is None when other units cannot be put into that form; then every option shows the base alone."""
    spans = [strip_marks(t).strip('.!?') for span in marked(info['unit']['sDe'], '[', ']') for t in span.split()]
    tokens = [t for t in spans if t.lower() not in REFLEXIVE]
    reflexive = len(tokens) != len(spans)
    kind, lemma = info['unit']['kind'], info['lemma']
    if not tokens or info['entry'] is None or kind not in ('verb', 'noun', 'adj'):
        return None, None
    text = ' '.join(tokens)
    if kind == 'adj':
        low = text.lower()
        if len(tokens) == 1 and low != lemma.lower():
            for ending in ('e', 'en', 'er', 'es', 'em'):
                if with_ending(lemma, ending).lower() == low:
                    return text, ('ending', ending)
        return None, None
    table = dictionary.paradigm(info['entry'])
    if kind == 'noun':
        if len(tokens) != 1 or text == lemma:
            return None, None
        hits = [(label, [v.split()[-1:] == [text] for v in variants]) for label, variants in table]
        labels = [label for label, hit in hits if any(hit)]
        if len({label.split()[-1] for label in labels}) > 1:
            # the old dative "dem Berichte" must not hide the plural: here a singular cell counts with its first form only
            labels = [label for label, hit in hits if (hit[:1] == [True] if 'Singular' in label else any(hit))]
        # "den Artgenossen" can be one or many: then the options show the base form alone
        return (text, ('noun', labels[0])) if len({label.split()[-1] for label in labels}) == 1 else (None, None)
    if text.lower() == lemma.lower():
        return None, None
    cells = []
    for label, variants in table:
        if label in ('Hilfsverb', 'Partizip I') or label.startswith('Perfekt'):
            continue
        for v in map(bare, variants):
            if v.lower() == text.lower():
                cells.append((label, v, False))
            elif len(tokens) == 1 and joined(v).lower() == text.lower():
                cells.append((label, v, True))
    if not cells:
        return None, None
    participle_first = auxiliary_beside(info['unit']['sDe'])
    label, v, together = min(cells, key=lambda cell: verb_cell_rank(cell[0], participle_first))
    form = joined(v) if together else v
    pronoun = next((t.lower() for t in spans if t.lower() in REFLEXIVE), None)
    return (place_reflexive(form, label, together, pronoun) if reflexive else form), ('verb', label, together, reflexive)


def same_form(info, how, dictionary):
    """Another unit in the form described by `how`; None when it has no such form."""
    if info['entry'] is None:
        return None
    if how[0] == 'ending':
        return with_ending(info['lemma'], how[1])
    for label, variants in dictionary.paradigm(info['entry']):
        if label == how[1] and variants and variants[0] not in ('', '-', '—'):
            if how[0] == 'noun':
                return variants[0].split()[-1]
            form = joined(bare(variants[0])) if how[2] else bare(variants[0])
            return place_reflexive(form, how[1], how[2]) if info['reflexive'] else form
    return None


def common_prefix(a, b):
    return len(os.path.commonprefix([a, b]))


def common_suffix(a, b):
    return common_prefix(a[::-1], b[::-1])


def node(identifier, titled, **rest):
    """A group or a block as the app reads it; "en" only when the set gives an English title."""
    return dict({'id': identifier, 'de': titled['de'], 'ru': titled['ru']}, **({'en': titled['en']} if 'en' in titled else {}), **rest)


def block_nodes(name, group, ids):
    # a line twice in one block is one word, listed once: the app refuses a block that lists a unit twice
    return [node('%s/%s' % (name, b['id']), b, children=[], units=list(dict.fromkeys(ids.get((name, group['n'], b['id']), []))))
            for b in group['blocks']]


def preposition_shown(unit):
    """-> the preposition a word of the prepositions set takes in its sentence, as an answer option names it: "zu";
    "mit … über" when the sentence has two; the line's own ("als") when the sentence marks none."""
    found = [CONTRACTED.get(s.split()[0].lower(), s.split()[0].lower()) for s in marked(unit['sDe'], '{', '}') if s.split()]
    return ' … '.join(found) if found else unit['gov'].split(' / ')[0].split(' + ')[0]


def with_preposition(text, info):
    """An answer option with the word's preposition: "führte (führen)" -> "führte zu (führen)", "stolz" -> "stolz auf"."""
    base, preposition = info['base'], preposition_shown(info['unit'])
    if text == base:
        return '%s %s' % (base, preposition)
    assert text.endswith(' (%s)' % base), text
    return '%s %s (%s)' % (text[:-len(base) - 3], preposition, base)


def sibling_prepositions(infos):
    """Keep distinct words such as 'stellen' and 'sich stellen' apart."""
    by_word = collections.defaultdict(set)
    for info in infos:
        unit = info['unit']
        if unit['gov'] and marked(unit['sDe'], '{', '}'):
            by_word[unit['kind'], info['base']].add(preposition_shown(unit).split()[0])
    return by_word


def gap_candidates(unit, info, dictionary, by_word):
    """Another meaning of this word can override a dictionary exclusion, subject to review for this sentence."""
    spans = [s.split()[0].lower() for s in marked(unit['sDe'], '{', '}') if s.split()]
    if not spans:
        return None
    right = CONTRACTED.get(spans[0], spans[0])
    shown = {CONTRACTED.get(s, s) for s in spans}
    siblings = sorted(by_word[unit['kind'], info['base']] - shown)
    taken = {g.split(' + ')[0].strip() for g in unit['gov'].split(' / ')} | shown | set(siblings)
    if info['entry']:
        taken |= {g['pattern'].split()[0].lower() for g in dictionary.government(info['entry']) if g['pattern'].split()}
    return right, siblings + [p for p in GAP_POOL if p not in taken], siblings


def plain_gapped(sentence):
    """The sentence of the preposition exercise as plain text, as the app shows it (TrainerUnit.gapped)."""
    match = re.search(r'\{([^}]*)\}', sentence)
    if match:
        rest = ' '.join(match.group(1).split()[1:])
        sentence = sentence[:match.start()] + '___' + (' ' + rest if rest else '') + sentence[match.end():]
    return plain(sentence)


def read_gaps():
    """-> wrong prepositions (None to skip the exercise), and siblings reviewed but left out."""
    path = os.path.join(PREPARED, 'gaps.tsv')
    gaps, excluded = {}, {}
    if os.path.exists(path):
        with open(path, encoding='utf-8') as lines:
            for line in source_lines(lines):
                if line.strip() and not line.startswith('#'):
                    fields = line.rstrip('\n').split('\t')
                    gaps[fields[0]] = None if fields[3].strip() == '-' else [w.strip() for w in fields[3].split(',') if w.strip()]
                    if len(fields) > 4:
                        excluded[fields[0]] = {w.strip() for w in fields[4].split(',') if w.strip()}
    return gaps, excluded


# Nominative, accusative, dative, genitive. Each row belongs to one gender or person.
DEFINITE = [('der', 'den', 'dem', 'des'), ('die', 'die', 'der', 'der'),
            ('das', 'das', 'dem', 'des'), ('die', 'die', 'den', 'der')]
PERSONAL = [('er', 'ihn', 'ihm', 'seiner'), ('sie', 'sie', 'ihr', 'ihrer'), ('es', 'es', 'ihm', 'seiner'),
            ('ich', 'mich', 'mir', 'meiner'), ('du', 'dich', 'dir', 'deiner'), ('wir', 'uns', 'uns', 'unser'),
            ('ihr', 'euch', 'euch', 'euer'), ('sie', 'sie', 'ihnen', 'ihrer'), ('Sie', 'Sie', 'Ihnen', 'Ihrer')]


def determiner_forms(base):
    strong = base in ('dies', 'jed', 'welch')
    stem = 'eur' if base == 'euer' else base
    feminine = (stem + 'e', stem + 'e', stem + 'er', stem + 'er')
    neuter = stem + 'es' if strong else base
    rows = [(stem + 'er' if strong else base, stem + 'en', stem + 'em', stem + 'es'), feminine,
            (neuter, neuter, stem + 'em', stem + 'es')]
    if base not in ('ein', 'jed'):
        rows.append((stem + 'e', stem + 'e', stem + 'en', stem + 'er'))
    return rows


DETERMINERS = ('ein', 'kein', 'mein', 'dein', 'sein', 'ihr', 'Ihr', 'unser', 'euer', 'dies', 'jed', 'welch')
DECLENSIONS = [DEFINITE] + [determiner_forms(base) for base in DETERMINERS] + [PERSONAL]
DECLINED_WORDS = {form.lower() for table in DECLENSIONS for row in table for form in row}


def case_options(right, case, standalone=False):
    column = {'Akk': 1, 'Dat': 2, 'Gen': 3}[case]
    # A genitive pronoun can look like a possessive determiner: 'wegen meiner', 'wegen meiner Arbeit'.
    tables = [PERSONAL] if case == 'Gen' and standalone else DECLENSIONS
    for table in tables:
        matches = [row for row in table if row[column] == right]
        if not matches:
            continue
        # A spelling can stand for several cases. Prefer forms outside the whole column, including the plural
        # ('mit dem Wagen', 'mit den Wagen'). Strong determiners sometimes need a third form from another gender.
        same_case = {row[column].lower() for row in table}
        others = {}
        for row in matches + table:
            for index, form in enumerate(row):
                if index != column and form.lower() != right.lower():
                    others.setdefault(form.lower(), form)
        plural = table[3][column].lower() if len(table) == 4 else None
        ranked = sorted(others, key=lambda form: (form in same_case, form == plural))
        if table[0][0] == 'ein':
            # No plural to confuse with the singular. Test the ending with forms of the same length.
            ranked.sort(key=lambda form: len(form) != len(right))
        if len(ranked) >= 3:
            return [others[form] for form in ranked[:3]]


def case_gap(unit):
    sentence = unit['sDe']
    # Some sentences mark just the preposition. Never search ahead for a more convenient second one.
    match = re.match(r'[^{]*\{(\w+)\}?\s+(\w+)(?=[\s}.,!?;:]|$)', sentence)
    if not match:
        return None
    prep, right = match.groups()
    cases = {case for p, case in GOVERNMENT.findall(unit['gov']) if p == prep.lower()}
    if len(cases) != 1:
        return None
    start, end = match.span(2)
    rest = sentence[end:].lstrip('} ')
    wrong = case_options(right, cases.pop(), standalone=not rest or rest[0] in '.,!?;:[')
    if not wrong:
        return None
    return {'right': right, 'wrong': wrong, 'sentence': sentence[:start] + '___' + sentence[end:]}


WO_FORMS = {('Wor' if p[0] in 'aeiouü' else 'Wo') + p: p for p in PREPOSITIONS
            if p not in ('als', 'gegenüber', 'ohne', 'wegen')}


def question_problem(unit, question, taken):
    """Keep the other form of the same preposition as a contrast between a person and a thing."""
    text, answer, right = question['text'], question['answer'], question['right']
    if not re.fullmatch(r'___ [^_?]+\?', text) or '_' in answer + question['followUp']:
        return 'expected one gap at the start of the question'
    if re.search(r'[\[\]{}]', text + answer + question['followUp']):
        return 'use plain text without marks'
    first, _, rest = answer.partition(' ')
    # "Zum Arzt." answers as naturally as "Zu dem Arzt."
    prep = CONTRACTED.get(first.lower(), first.lower())
    # A shared case can follow two alternatives, as in "zu / mit + Dat.".
    pairs = [(p, case) for words, case in re.findall(r'(\w+(?:\s*/\s*\w+)*)\s*\+\s*(Akk|Dat)\.', unit['gov'])
             for p in re.split(r'\s*/\s*', words) if p in PREPOSITIONS]
    people = {p.capitalize() + (' wen' if case == 'Akk' else ' wem') for p, case in pairs if p == prep}
    if not people or not any(c.isalpha() for c in rest) or (right not in people and WO_FORMS.get(right) != prep):
        return 'the answer and question word must match the government'
    follow = question['followUp'].lower()
    if right in people:
        pronouns = 'mich|dich|ihn|sie|es|uns|euch' if right.endswith(' wen') else 'mir|dir|ihm|ihr|uns|euch|ihnen'
        if not re.search(r'\b%s (?:%s)\b' % (prep, pronouns), follow):
            return 'refer to the person with the preposition and a pronoun'
    elif not re.search(r'\bda%s\b' % right[2:], follow):
        return 'refer to the thing with da' + right[2:]
    blocked = taken | {p for p, _ in pairs}
    allowed = {word for word, p in WO_FORMS.items() if p not in blocked or p == prep} | people
    wrong = question['wrong']
    if len(wrong) != 3 or len(set(wrong + [right])) != 4 or not set(wrong) <= allowed:
        return 'expected three distinct wrong options, excluding other prepositions the word takes'


def gets_forms(info):
    """Whether a unit gets the form exercise: a verb among irregular verbs."""
    return info['type'] == 'unregelmaessige_verben' and info['unit']['kind'] == 'verb'


def gets_question(info):
    """Whether a unit gets a question and a note on Russian usage: a verb or an adjective of a word family, with its
    preposition."""
    return info['type'] == 'praepositionen' and info['unit']['kind'] in ('verb', 'adj') and bool(info['unit']['gov'])


def add_questions(infos, dictionary, count):
    problems, tasks, answers = [], [], {}
    path = os.path.join(PREPARED, 'questions.tsv')
    if os.path.exists(path):
        with open(path, encoding='utf-8') as lines:
            for number, line in enumerate(source_lines(lines), 1):
                if not line.strip() or line.startswith('#'):
                    continue
                fields = [f.strip() for f in line.split('\t')]
                if len(fields) != 8 or not all(fields) or fields[0] in answers:
                    problems.append('questions.tsv:%d: expected eight fields and a unique unit id' % number)
                    continue
                answers[fields[0]] = fields[1:]
    for info in infos:
        unit = info['unit']
        if not gets_question(info):
            continue
        row = answers.pop(unit['id'], None)
        task = [unit['id'], unit['de'], unit['gov'], plain(unit['sDe']), plain(unit['sRu']), unit['ru']]
        if not row:
            tasks.append(task)
            continue
        word, text, answer, right, choices, follow, note = row
        notes = [part.strip() for part in note.split('|')]
        skip = row[1:6] == ['-'] * 5
        problem = None
        if word != unit['de']:
            problem = 'word does not match the unit'
        elif note != '-' and (len(notes) != 2 or any(n in ('', '-') for n in notes)):
            problem = 'expected a Russian and an English note or a dash'
        elif not skip:
            patterns = dictionary.government(info['entry']) if info['entry'] else []
            taken = {g['pattern'].split()[0].lower() for g in patterns if g['pattern'].split()}
            question = {'text': text, 'answer': answer, 'right': right, 'wrong': [w.strip() for w in choices.split(',')],
                        'followUp': follow}
            problem = question_problem(unit, question, taken)
        if problem:
            problems.append('questions.tsv: %s (%s): %s' % (unit['id'], unit['de'], problem))
            tasks.append(task)
            continue
        if note != '-':
            unit['ruNote'] = {'ru': notes[0], 'en': notes[1]}
        if skip:
            count['words left without a question'] += 1
        else:
            unit['question'] = question
            count['question exercises'] += 1
    problems.extend('questions.tsv: no matching word for %s' % key for key in answers)
    count['question problems'] = problems
    count['question tasks'] = tasks


def verb_gap_forms(lemma, dictionary):
    """Only single words can fill a gap. Leave the auxiliary of a compound tense in the sentence."""
    entry, how = dictionary.find({'lemma': lemma, 'pos': 'verb', 'article': None})
    if how != 'lemma':
        return {}
    forms = {'Infinitiv': [lemma]}
    for label, variants in dictionary.paradigm(entry['id']):
        if label.partition(' · ')[0] in TENSES or label == 'Partizip II':
            forms[label] = [v for v in map(bare, variants) if v.isalpha()]
    return forms


def verb_gap_target(sentence, forms, modals):
    """Find one whole marked verb, even when it shares its brackets with the noun."""
    hits = []
    for span in re.finditer(r'\[([^]]+)\]', sentence):
        for token in re.finditer(r'\S+', span[1]):
            labels = [label for label, variants in forms.items() if token[0].lower() in variants]
            if labels:
                hits.append((span.start(1) + token.start(), token[0], labels))
    if len(hits) != 1:
        return None
    start, right, labels = hits[0]
    gapped = plain(sentence[:start] + '___' + sentence[start + len(right):])
    participle = auxiliary_beside(sentence)
    label = min(labels, key=lambda cell: verb_cell_rank(cell, participle))
    # "stehen" can be plural or an infinitive. For a wrong option such as "sein" the difference matters.
    if 'Infinitiv' in labels:
        clause = next(c for c in re.split(r'[,;:–—]', gapped.lower()) if '___' in c)
        if re.search(r'\bzu\s+___', clause) or modals.intersection(re.findall(r'\w+', clause)):
            label = 'Infinitiv'
    return right, label, gapped


def add_verb_gaps(infos, dictionary, count):
    problems, tasks, answers = [], [], {}
    path = os.path.join(PREPARED, 'verb-gaps.tsv')
    if os.path.exists(path):
        with open(path, encoding='utf-8') as lines:
            for number, line in enumerate(source_lines(lines), 1):
                if not line.strip() or line.startswith('#'):
                    continue
                fields = line.rstrip('\n').split('\t')
                if len(fields) != 4 or fields[0] in answers:
                    problems.append('verb-gaps.tsv:%d: expected four fields and a unique unit id' % number)
                    continue
                answers[fields[0]] = fields[1:]

    tables = {v: verb_gap_forms(v, dictionary) for v in VERB_GAP_POOL}
    modals = {form for verb in ('dürfen', 'können', 'mögen', 'müssen', 'sollen', 'wollen', 'werden')
              for variants in verb_gap_forms(verb, dictionary).values() for form in variants}
    for info in infos:
        unit, lemma = info['unit'], info['phrase_verb']
        if not lemma:
            continue
        target = verb_gap_target(unit['sDe'], tables.get(lemma) or verb_gap_forms(lemma, dictionary), modals)
        answer = answers.pop(unit['id'], None)
        if not target:
            count['phrases left without a verb exercise'] += 1
            problems.append('%s (%s): no unique marked form of %s' % (unit['id'], unit['de'], lemma))
            continue
        right, label, sentence = target
        candidates = [v for v in VERB_GAP_POOL if v != lemma]
        if answer:
            phrase, form, choices = answer
            if phrase != unit['de'] or form != right:
                problems.append('%s: expected %s and %s' % (unit['id'], unit['de'], right))
            elif choices.strip() == '-':
                count['phrases left without a verb exercise'] += 1
                continue
            else:
                wrong = [w.strip() for w in choices.split(',')]
                allowed = {(f.capitalize() if right[0].isupper() else f): v
                           for v in candidates for f in tables[v].get(label, [])}
                if len(wrong) == 3 and right not in wrong and len({allowed[w] for w in wrong if w in allowed}) == 3:
                    unit['verbGap'] = {'right': right, 'wrong': wrong}
                    count['verb exercises'] += 1
                    continue
                problems.append('%s (%s): expected three different candidate verbs in the form of %s, got %s'
                                % (unit['id'], unit['de'], right, choices))
        tasks.append([unit['id'], unit['de'], sentence, plain(unit['sRu']), right, ', '.join(candidates)])
    problems.extend('verb-gaps.tsv: no matching phrase for %s' % key for key in answers)
    count['verb gap problems'] = problems
    count['verb gap tasks'] = tasks


def perfect_forms(text):
    """Expand both "hat/ist gezogen" and "hat gesendet / gesandt" in the order given."""
    text = re.sub(r'\b(hat|ist)\s*/\s*(hat|ist) ([^/]+)', r'\1 \3 / \2 \3', ' '.join(text.split()))
    forms = []
    for form in text.split('/'):
        form = form.strip()
        if not form:
            return []
        if forms and not form.startswith(('hat ', 'ist ')):
            form = forms[0].split()[0] + ' ' + form
        forms.append(form)
    return forms


def similar_forms(right, pool):
    """Prefer the same ending type and length, then similar spelling. Ties keep frequency order."""
    def rank(word):
        return (word.endswith('te') != right.endswith('te'), abs(len(word) - len(right)) > 1,
                -difflib.SequenceMatcher(None, right, word).ratio())
    return sorted(dict.fromkeys(pool), key=rank)


# The order matters when all four persons give distinct mistakes.
PRESENT_PERSONS = {'Präsens · du': 'dich', 'Präsens · ich': 'mich', 'Präsens · ihr': 'euch', 'Präsens · wir': 'uns'}


def present_options(right, persons, known, pool):
    """-> the wrong forms and whether we needed look-alikes from other verbs."""
    finite, _, tail = right.partition(' ')
    prefix = bare(tail)
    # "zieht an" and "zieht sich an" share the same verb, and "anzieht" is right after "dass".
    blocked = {bare(v) for v in known}
    blocked |= {joined(v) for v in blocked}
    wrong = []

    def add(verb, rest):
        if not verb.isalpha() or verb in blocked or prefix + verb in blocked:
            return
        option = (verb + ' ' + rest).strip()
        if option not in wrong:
            wrong.append(option)

    for label, pronoun in PRESENT_PERSONS.items():
        rest = ' '.join(pronoun if word == 'sich' else word for word in tail.split())
        for form in persons[label]:
            verb, _, particle = form.partition(' ')
            if particle == prefix:
                add(verb, rest)
            if len(wrong) == 3:
                return wrong, False

    # "heißt" fits du, er and ihr. Only two other forms remain.
    candidates = similar_forms(finite, pool.get(prefix, []))
    if prefix:
        candidates += similar_forms(finite, pool.get('', []))
    for verb in candidates:
        add(verb, tail)
        if len(wrong) == 3:
            break
    return wrong, True


def verb_tenses(info, dictionary, pool, present_pool=None, count=None):
    """The first forms in the set, other possible answers to keep out, and three mistakes per tense."""
    cells = re.split(r'[,·]', info['unit']['forms'] or '')
    if len(cells) != 3:
        return None
    present, past = [[' '.join(v.split()) for v in cell.split('/')] for cell in cells[:2]]
    perfect = perfect_forms(cells[2])
    if not perfect or not all(re.fullmatch(r'[a-zäöüß]+(?: [a-zäöüß]+)*', v) for v in present + past):
        return None
    # A modal's substitute infinitive ("hat … können") is a variant, never a standalone answer.
    perfect[1:] = [v.replace('… ', '') for v in perfect[1:]]
    if not all(re.fullmatch(r'(hat|ist) (?:sich )?[a-zäöüß]+', v) for v in perfect):
        return None

    lemma = info['lemma']
    known = set(present + past + perfect)
    persons, other_er = collections.defaultdict(list), set()
    auxiliaries, tokens = set(), set()
    for entry in sorted(dictionary.verb_entries(lemma)):
        tokens.update(dictionary.forms(entry))
        helpers, participles = set(), set()
        for label, variants in dictionary.paradigm(entry):
            if label == 'Hilfsverb':
                helpers.update('hat' if v == 'haben' else 'ist' for v in variants)
            elif label == 'Partizip II':
                participles.update(variants)
            elif label in ('Präsens · er/sie/es', 'Präteritum · er/sie/es'):
                known.update(variants)
            elif label == 'Perfekt · er/sie/es':
                for variant in variants:
                    known.update(perfect_forms(variant))
            elif present_pool is not None and label in PRESENT_PERSONS:
                persons[label].append(bare(variants[0]))
            elif label.endswith(' · er/sie/es'):
                other_er.update(variants)
        auxiliaries.update(helpers)
        known.update(a + ' ' + p for a in helpers for p in participles)
        tokens.update(participles)

    # A weak ending on the infinitive stem: "gehte", "ist gegeht", "stehte auf", "ist aufgesteht".
    finite, _, tail = past[0].partition(' ')
    prefix = bare(tail)
    if not lemma.startswith(prefix) or not lemma.endswith('n'):
        return None
    stem = lemma[len(prefix):]
    stem = stem[:-2] if stem.endswith('en') else stem[:-1]
    weak = stem + ('et' if stem.endswith(('d', 't')) else 't')
    candidates = ([weak + 'e'] if tokens else []) + similar_forms(finite, pool[prefix])
    if prefix:
        candidates += similar_forms(finite, pool[''])
    wrong_past = []
    for v in dict.fromkeys(candidates):
        option = (v + ' ' + tail).strip()
        if v in tokens or prefix + v in tokens or option in known:
            continue
        wrong_past.append(option)
        if len(wrong_past) == 3:
            break

    aux, part = perfect[0].rsplit(' ', 1)
    other = 'ist' if aux == 'hat' else 'hat'
    ge = 'ge' if part.startswith(prefix + 'ge') else ''
    candidates = ([prefix + ge + weak] if tokens else []) + similar_forms(part, pool[aux.split()[0]])
    wrong_perfect = []
    # Only swap auxiliaries when the dictionary confirms the verb takes just one.
    swap = auxiliaries == {aux} and not any(v.startswith(other + ' ') for v in known)
    if swap:
        wrong_perfect.append(other + ' ' + part)
    for v in dict.fromkeys(candidates):
        if v in tokens or aux + ' ' + v in known:
            continue
        wrong_perfect.append(aux + ' ' + v)
        if swap:
            wrong_perfect.append(other + ' ' + v)
        if len(wrong_perfect) == 3:
            break
    if len(wrong_past) != 3 or len(wrong_perfect) != 3:
        return None
    tenses = {'present': present[0], 'past': past[0], 'perfect': perfect[0],
              'variants': sorted(known - {present[0], past[0], perfect[0]}),
              'wrongPast': wrong_past, 'wrongPerfect': wrong_perfect}
    if present_pool is not None:
        wrong, used_others = present_options(present[0], persons, known | other_er, present_pool)
        if len(wrong) == 3:
            tenses['wrongPresent'] = wrong
            if used_others and count is not None:
                count['verbs with present look-alikes'] += 1
    return tenses


def read_phrases():
    # Key by sentence so that a new example cannot inherit the old prompt or particle.
    path = os.path.join(PREPARED, 'phrases.tsv')
    phrases = {}
    if os.path.exists(path):
        with open(path, encoding='utf-8') as lines:
            for number, line in enumerate(source_lines(lines), 1):
                if not line.strip() or line.startswith('#'):
                    continue
                fields = [f.strip() for f in line.split('\t')]
                if len(fields) not in (2, 3) or not all(fields) or fields[0] in phrases:
                    sys.exit('%s:%d: invalid or repeated phrase' % (path, number))
                phrases[fields[0]] = (none_if_dash(fields[1]), fields[2] if len(fields) == 3 else None)
    return phrases


def add_phrase(unit, phrases):
    """Choose one or two extra tiles. Return the reason when a unit has no exercise."""
    de, ru = unit['shortDe'], unit['shortRu']
    if not de or not ru:
        return 'no short pair'
    words = de.split()
    if not 2 <= len(words) <= 8:
        return 'outside 2 to 8 words'
    words[-1] = words[-1].rstrip('.!?…')
    if any(not any(c.isalpha() for c in w) for w in words) or re.search(r'[\[\]{}/()]', de + ru):
        return 'marks or incomplete words'
    en, particle = phrases.get(de, (None, None))
    if en:
        unit['shortEn'] = en
    # A different particle can give a second valid translation. Only use one checked in this sentence.
    used = {w.strip('.,!?…;:').lower() for w in words}
    extra = []
    if particle:
        if particle not in PREPOSITIONS + ('ab', 'ein') or particle in used:
            sys.exit('invalid extra tile "%s" for "%s"' % (particle, de))
        extra.append(particle)
    # Prefer an object or article over a subject, whose capital letter can give the first tile away.
    forms = {'mich': 'mir', 'mir': 'mich', 'dich': 'dir', 'dir': 'dich', 'ihm': 'ihn', 'ihn': 'ihm',
             'uns': 'sich', 'euch': 'sich', 'der': 'die', 'die': 'den', 'das': 'den', 'den': 'dem',
             'dem': 'den', 'ein': 'einen', 'eine': 'einen', 'einen': 'einem', 'einem': 'einen'}
    subjects = {'Ich': 'Mich', 'Du': 'Dich', 'Er': 'Ihn', 'Sie': 'Ihr', 'Wir': 'Uns', 'Ihr': 'Euch',
                'Der': 'Den', 'Die': 'Den', 'Das': 'Den'}
    for index, word in enumerate(words[1:], 1):
        if word == 'ein' and index == len(words) - 1:
            continue  # the prefix of a separable verb
        other = forms.get(word.rstrip(',;:'))
        if other and other.lower() not in used:
            extra.append(other)
            break
    if not extra:
        other = subjects.get(words[0])
        if not other or other.lower() in used:
            return 'no suitable extra tile'
        extra.append(other)
    unit['phraseExtras'] = extra
    return 'bilingual' if en else 'Russian only'


def typed_reference(unit, info, dictionary):
    """-> the dictionary form of a unit in the parts the typed exercise checks, or None when the unit keeps the choice:
    {"article": "der", "word": "Eindruck"}, {"sich": "required", "word": "freuen", "prep": "auf"},
    {"sich": "optional", "word": "entfernen"} for "(sich) entfernen"."""
    word, reference = info['base'], {}
    # "(sich) entfernen", also as a part of a line of the prepositions set: "sich" may be there or not
    optional = bool(re.match(r'\(sich\)\s', unit['de']))
    if word.startswith('sich '):
        word = word[len('sich '):]
        reference['sich'] = 'optional' if optional else 'required'
    elif optional and info['reflexive']:
        reference['sich'] = 'optional'
    if unit['kind'] == 'noun':
        if info['set_article'] and not dictionary.noun_reference(info['set_article'], info['lemma']):
            return None
        article, _, rest = word.partition(' ')
        # without an article the learner could not know what to type, and "der Flugplan" would count as wrong
        if article not in ARTICLES or not rest:
            return None
        reference['article'], word = article, rest
    prep = unit.get('prep')
    if not word or NOT_TYPED.search(word) or (prep and ' … ' in prep):
        return None
    if len(word.split()) + len(reference) + bool(prep) > TYPED_WORDS:
        return None
    reference['word'] = word
    if prep:
        reference['prep'] = prep
    return reference


def fold(word):
    """A word as the checker of typed answers compares it: "ae", "oe", "ue" and "ss" for "ä", "ö", "ü" and "ß",
    letter case aside. "Lösen" and "loesen" are one word to it."""
    word = unicodedata.normalize('NFC', word).lower()
    return word.replace('ä', 'ae').replace('ö', 'oe').replace('ü', 'ue').replace('ß', 'ss')


def near_words(token, frequent, own):
    """Frequent words one letter away, including "lösen" ("loesen") for "lesen"."""
    letters = frequent.letters
    low = fold(token)
    edits = {low[:i] + low[i + 1:] for i in range(len(low))}
    edits |= {low[:i] + low[i + 1] + low[i] + low[i + 2:] for i in range(len(low) - 1)}
    edits |= {low[:i] + c + low[i + 1:] for i in range(len(low)) for c in letters}
    edits |= {low[:i] + c + low[i:] for i in range(len(low) + 1) for c in letters}
    return sorted({w for e in edits - own if e in frequent for w in frequent[e].values()})


def typed_for(unit, info, dictionary, frequent):
    """Keep the neighbours of each word separate: "war" belongs to "sein", but not to "wahr" in "wahr sein"."""
    typed = typed_reference(unit, info, dictionary)
    if not typed:
        return None
    word = typed['word'] if 'prep' in typed else re.sub(r'[!?\s]+$', '', typed['word'])
    tokens = word.split()
    if not tokens:
        return None
    exact, near = [], []
    for index, token in enumerate(tokens):
        if len(tokens) > 1 and dictionary.function_word(tokens, index, info['phrase_verb']):
            exact.append(token)
            near.append([])
        elif len(token) < 4:
            near.append([])
        else:
            own = dictionary.own_forms(token, info['entry'] if len(tokens) == 1 else None)
            near.append(near_words(token, frequent, own))
    # An empty list overrides the checker's fallback for a verb like "meinen".
    if exact or (len(tokens) > 1 and info['phrase_verb'] in FUNCTION_WORDS):
        typed['exact'] = exact
    if len(tokens) == 1 and near[0]:
        typed['near'] = near[0]
    elif any(near):
        typed['nearByWord'] = near
    return typed


def closeness(a, b):
    """How near two units stand, for the wrong options: the same set, group or block, a shared start or end."""
    la, lb = nfc(a['lemma']).lower(), nfc(b['lemma']).lower()
    return ((a['file'] == b['file']) + 2 * (a['file'] == b['file'] and a['group'] == b['group'])
            + 3 * (a['file'] == b['file'] and a['group'] == b['group'] and a['block'] == b['block'])
            + 4 * (common_suffix(la, lb) >= 4) + 2 * (common_prefix(la, lb) >= 4))


def near_units(info, pool):
    """-> the units of the pool a wrong option of this one may come from, nearest first: one unit per word, the same
    word can stand in several sets, and none named as this one is ("Fahrpläne" is named "der Fahrplan" too)."""
    unit = info['unit']

    def keys(o):
        return {nfc(o['lemma']).lower(), nfc(o['base']).lower()}

    seen = keys(info)
    others = [o for o in pool if o is not info and o['unit']['ru'] != unit['ru']]
    others.sort(key=lambda o: (-closeness(info, o), o['unit']['id']))
    near = []
    for o in others:
        other = keys(o)
        if not other & seen:
            seen |= other
            near.append(o)
    return near


def one_unit_per_line(everywhere):
    """The same line can stand in two blocks of one set ("aussterben"): it is one unit, learned once, listed in both.
    Both blocks must give it the same exercises. -> the units once each, and the first place of each."""
    infos, first = [], {}
    for info in everywhere:
        earlier = first.get(info['unit']['id'])
        if earlier is None:
            first[info['unit']['id']] = info
            infos.append(info)
            continue
        if (gets_forms(info), gets_question(info)) != (gets_forms(earlier), gets_question(earlier)):
            sys.exit('wortschatz_%s.md: "%s" stands in block %s of type %s and in block %s of type %s, which give it '
                     'different exercises; keep it in one of them'
                     % (info['file'], info['unit']['de'], earlier['block'], earlier['type'], info['block'], info['type']))
        info['unit'] = earlier['unit']
    return infos, first


def write_app_file(groups, dictionary, namespace, tense, level=None):
    """-> (counts for the report, the file of each set for the app, without its revision). A set with no line ready
    for the app gets no file; main() decides what that means."""
    everywhere = app_units(groups)
    # a set not prepared yet may wait outside the order; a line ready for the app would be in no block
    unordered = sorted({i['file'] for i in everywhere} - set(SET_ORDER))
    if unordered:
        sys.exit('%s: lines are ready for the app, but the set is named neither in order.txt nor in SET_ORDER'
                 % ', '.join('wortschatz_%s.md' % name for name in unordered))
    infos, first = one_unit_per_line(everywhere)
    # wrong options come from units of the same kind; the few adverbs, prepositions and unclassified words share one
    # pool. Each set has pools of its own: its file stands on its own in the app.
    def pool(info):
        kind = info['unit']['kind']
        return info['file'], kind if kind in ('verb', 'noun', 'adj', 'phrase') else 'other'
    by_kind, governing = collections.defaultdict(list), collections.defaultdict(list)
    for info in infos:
        by_kind[pool(info)].append(info)
        if info['unit']['gov']:
            governing[pool(info)].append(info)

    count = collections.Counter()
    gaps, excluded = read_gaps()
    by_word = sibling_prepositions(infos)
    gap_tasks, gap_problems = [], []
    tense_pool = dictionary.tense_pool()
    present_pool = dictionary.tense_pool(present=True) if tense == 'present' else None
    phrases, phrase_counts = read_phrases(), collections.Counter()
    frequent = dictionary.frequent_words()
    for info in infos:
        unit = info['unit']
        phrase_counts[add_phrase(unit, phrases)] += 1
        if unit['kind'] == 'verb':
            unit['family'] = dictionary.verb_family(info['lemma'])
        near = near_units(info, by_kind[pool(info)])
        unit['near'] = [o['unit']['id'] for o in near[:NEAR_UNITS]]
        form, how = form_in_sentence(info, dictionary)
        # a word of a word family is learned with its preposition, and every option names one: its wrong options are
        # such words too, or an option without a preposition would be ruled out at a glance. They are chosen among those
        # words alone, so that a nearer word of the same spelling without one ("denken" in a mixed set) takes no place.
        candidates = near_units(info, governing[pool(info)]) if unit['gov'] else near
        wrong, taken = [], set()
        if how is not None:
            # prefer verbs that are reflexive like the unit, so that "sich" does not give the answer away
            for o in sorted(candidates, key=lambda o: o['reflexive'] != info['reflexive']):
                other = same_form(o, how, dictionary)
                if other and nfc(other).lower() != nfc(form).lower() and nfc(other).lower() not in taken:
                    taken.add(nfc(other).lower())
                    wrong.append({'unit': o['unit']['id'], 'text': other if other == o['base'] else '%s (%s)' % (other, o['base'])})
                if len(wrong) == WRONG_OPTIONS:
                    break
        if len(wrong) >= 3:
            unit['answer'] = form if form == info['base'] else '%s (%s)' % (form, info['base'])
            count['options show the form'] += 1
        else:
            unit['answer'] = info['base']
            wrong = [{'unit': o['unit']['id'], 'text': o['base']} for o in candidates[:WRONG_OPTIONS]]
            count['options show the base form only'] += 1
        if unit['gov']:
            unit['prep'] = preposition_shown(unit)
            unit['answer'] = with_preposition(unit['answer'], info)
            for w in wrong:
                w['text'] = with_preposition(w['text'], first[w['unit']])
            count['options name the preposition'] += 1
        unit['wrong'] = wrong
        if gets_forms(info):
            tenses = verb_tenses(info, dictionary, tense_pool, present_pool, count)
            if tenses:
                unit['tenses'] = tenses
                count['form exercises'] += 1
                if present_pool is not None and 'wrongPresent' not in tenses:
                    count['verbs without present options'] += 1
            else:
                count['unparsed verbs'] += 1
        found = gap_candidates(unit, info, dictionary, by_word) if unit['gov'] else None
        if found:
            right, allowed, siblings = found
            chosen = gaps.get(unit['id'], [])
            skipped = excluded.get(unit['id'], set())
            # Keep a prepared exercise available while the new candidates wait for review.
            if chosen is not None and (unit['id'] not in gaps or set(siblings) - skipped - set(chosen)):
                gap_tasks.append([unit['id'], unit['de'], plain_gapped(unit['sDe']), plain(unit['sRu']), right,
                                  ', '.join(allowed), ', '.join(siblings) or '-'])
            if chosen is None:
                count['words left without a preposition exercise'] += 1
            elif len(chosen) >= 3 and len(set(chosen)) == len(chosen) and all(w in allowed and w not in skipped for w in chosen):
                unit['gap'] = {'right': right, 'wrong': chosen}
                approved = [p for p in chosen if p in siblings]
                if approved:
                    unit['gap']['siblings'] = approved[:3]
                count['preposition exercises'] += 1
                case = case_gap(unit)
                if case:
                    unit['caseGap'] = case
                    count['case exercises'] += 1
                else:
                    count['case exercises skipped'] += 1
            elif unit['id'] in gaps:
                gap_problems.append('%s (%s): %s is not three or more of %s' % (unit['id'], unit['de'], ', '.join(chosen), ', '.join(allowed)))
        typed = typed_for(unit, info, dictionary, frequent)
        if typed:
            unit['typed'] = typed
        count['typed' if typed else 'chosen'] += 1
        count['units'] += 1

    count['gap problems'] = gap_problems
    count['few options'] = []
    count['gap tasks'] = gap_tasks
    count['phrases'] = phrase_counts
    add_verb_gaps(infos, dictionary, count)
    add_questions(infos, dictionary, count)
    ids = {(i['file'], i['group'], i['block']): [] for i in everywhere}
    for info in everywhere:
        ids[(info['file'], info['group'], info['block'])].append(info['unit']['id'])
    sets = []
    for position, name in enumerate(SET_ORDER, 1):
        mine = [g for g in groups if g['file'] == name]
        units = [i['unit'] for i in infos if i['file'] == name]
        if not units:
            continue
        # a set with a "# " title, and the topics, hold their groups; any other set is its one group
        titled = next((g['set_title'] for g in mine if g['set_title']), None) or SET_TITLES.get(name)
        if titled:
            top = dict(titled, id=name, units=[], children=[
                node('%s/%02d' % (name, g['n']), g, units=[], children=block_nodes(name, g, ids)) for g in mine])
        else:
            assert len(mine) == 1, 'wortschatz_%s.md has several "## " groups and no "# " title' % name
            top = node(name, mine[0], units=[], children=block_nodes(name, mine[0], ids))
        document = set_document(namespace, name, position, top, units, level)
        # a warning, not a stop: a small set of one's own may have to live with fewer buttons
        count['few options'] += ['wortschatz_%s.md: %s' % (name, word) for word in few_options(document['units'])]
        sets.append(document)
    return count, sets


def few_options(units):
    """-> the words of a set whose exercise would show fewer than three wrong options, counted as the app counts them:
    the meanings of its near units that differ from its own meaning, in each language, and its German options that
    differ from its answer. A small set, or one with few words of a kind, can leave a word with too few."""
    by_id = {u['id']: u for u in units}
    few = []
    for unit in units:
        for lang in ('ru', 'en'):
            if len({by_id[i][lang] for i in unit['near']} - {unit[lang]}) < 3:
                few.append('"%s" (meanings, %s)' % (unit['de'], lang))
        if len({w['text'] for w in unit['wrong']} - {unit['answer']}) < 3:
            few.append('"%s" (German words)' % unit['de'])
    return few


def set_document(namespace, name, position, top, units, level=None):
    """-> the file of one set for the app, without its revision. The ids of its units carry the namespace, the ids of its
    groups and blocks stand under the id of the set, and a reference to a unit outside the set stops the build. The
    units and nodes given stay as they are. A level, when the folder names one, follows the order."""
    top, units = copy.deepcopy(top), copy.deepcopy(units)
    ident = set_id(namespace, name)
    if not SET_ID.fullmatch(ident) or len(ident) > 100:
        sys.exit('the set id %r is not one the app accepts: up to 100 Latin letters, digits, "_", "." and "-"' % ident)
    own = {u['id'] for u in units}
    assert len(own) == len(units), 'two units of %s have the same id' % ident

    def renamed(unit):
        assert unit in own, 'a unit of %s refers to a unit of another set: %s' % (ident, unit)
        return app_unit_id(namespace, unit)

    for unit in units:
        unit['id'] = renamed(unit['id'])
        unit['near'] = [renamed(u) for u in unit['near']]
        for wrong in unit['wrong']:
            wrong['unit'] = renamed(wrong['unit'])

    def walk(n):
        assert n['id'] == name or n['id'].startswith(name + '/'), n['id']
        n['id'] = ident + n['id'][len(name):]
        n['units'] = [renamed(u) for u in n['units']]
        for child in n['children']:
            walk(child)

    walk(top)
    document = {'format': FORMAT, 'id': ident, 'order': position}
    if level:
        document['level'] = level
    document.update(node=top, units=units)
    return document


def compact(document):
    return json.dumps(document, ensure_ascii=False, separators=(',', ':'))


def app_refusal(document, text):
    """-> why the app would refuse this file of a set, or '': the limits of TrainerSetFile in DictCore. Odd sources can
    break them: a title of thousands of letters, or one word in many blocks of a small set."""
    if len(text.encode('utf-8')) > 32 << 20:
        return 'the file has more than 32 MB'
    if not isinstance(document.get('revision'), int) or not 1 <= document['revision'] <= 2 ** 63 - 1:
        return 'revision %r, where the app reads 1 to 2^63 - 1' % document.get('revision')

    def within(value, longest, depth=0):
        if depth > 32:
            return False
        if isinstance(value, str):
            return len(value.encode('utf-16-le')) // 2 <= 2000
        if isinstance(value, list):
            return len(value) <= longest and all(within(v, longest, depth + 1) for v in value)
        if isinstance(value, dict):
            return len(value) <= longest and all(within(k, longest) and within(v, longest, depth + 1) for k, v in value.items())
        return True

    if not within(document, 50000) or not all(within(u, 256) for u in document['units']):
        return 'a text has more than 2,000 letters, a list more than 50,000 entries (256 inside a unit), or the nesting more than 32 levels'
    listed, deepest = [], 0

    def walk(n, level):
        nonlocal deepest
        deepest = max(deepest, level)
        listed.append(n['units'])
        for child in n['children']:
            walk(child, level + 1)

    walk(document['node'], 1)
    if deepest > 8:
        return 'groups and blocks stand %d levels deep, more than 8' % deepest
    if any(len(set(units)) != len(units) for units in listed):
        return 'a block lists a word twice'
    if sum(map(len, listed)) > 4 * len(document['units']):
        return 'the blocks list %d words for %d units: more than four places a word on average' % (sum(map(len, listed)), len(document['units']))
    return ''


def write_whole(path, text):
    """Writes a file whole or not at all, with the permissions the file had, or those a new file gets. A link that
    stands under the name is replaced, not the file it points to."""
    try:
        before = os.lstat(path)
        mode = stat.S_IMODE(before.st_mode) if stat.S_ISREG(before.st_mode) else None
    except FileNotFoundError:
        mode = None
    if mode is None:
        mask = os.umask(0)
        os.umask(mask)
        mode = 0o666 & ~mask
    handle, temporary = tempfile.mkstemp(dir=os.path.dirname(path) or '.', prefix='.' + os.path.basename(path) + '.')
    try:
        with os.fdopen(handle, 'w', encoding='utf-8') as file:
            file.write(text)
        os.chmod(temporary, mode)
        os.replace(temporary, path)
    except BaseException:
        with contextlib.suppress(OSError):
            os.remove(temporary)
        raise


def written_digest(path):
    """-> the sha256 of a file of a set without its revision, as revisions.txt records it, or None."""
    try:
        with open(path, encoding='utf-8') as source:
            document = json.load(source)
    except (OSError, ValueError):
        return None
    if not isinstance(document, dict):
        return None
    document.pop('revision', None)
    return hashlib.sha256(compact(document).encode('utf-8')).hexdigest()


def write_set_files(sets, folder, out):
    """Writes the file of each set into `out`, with its revision from <folder>/revisions.txt, which it keeps up to date,
    and takes away the files of sets of this folder that are no longer built. Nothing is written when the app would
    refuse one of the files.
    -> (the units of the previous files that are gone or have a new id, the sets whose revision grew, the files taken
    away)"""
    path = os.path.join(folder, 'revisions.txt')
    known = {}
    if os.path.exists(path):
        with open(path, encoding='utf-8') as source:
            for number, line in enumerate(source, 1):
                if line.strip() and not line.startswith('#'):
                    fields = line.split()
                    if (len(fields) != 3 or not (fields[1].isascii() and fields[1].isdigit()) or int(fields[1]) < 1
                            or not SET_ID.fullmatch(fields[0])):
                        source_error(path, number, 'not "<set id> <revision from 1> <sha256>"')
                    known[fields[0]] = (int(fields[1]), fields[2])
    assert len({d['id'] for d in sets}) == len(sets), 'two sets have the same id'
    gone, grown, files = [], [], []
    for document in sets:
        ident = document['id']
        digest = hashlib.sha256(compact(document).encode('utf-8')).hexdigest()
        revision, before = known.get(ident, (0, None))
        if digest != before:
            revision += 1
            known[ident] = (revision, digest)
            grown.append('%s %d' % (ident, revision))
        final = dict(format=document['format'], id=ident, revision=revision,
                     **{k: v for k, v in document.items() if k not in ('format', 'id')})
        text = compact(final) + '\n'
        refusal = app_refusal(final, text)
        if refusal:
            sys.exit('%s: the app would refuse this file of a set, so no file was written: %s' % (ident, refusal))
        files.append((os.path.join(out, ident + EXTENSION), text, {u['id'] for u in document['units']}))
    os.makedirs(out, exist_ok=True)
    for target, text, built in files:
        # a unit's id comes from its German line: a line edited in a set is a new unit for the app, and the progress
        # the learner saved for the old one no longer applies
        try:
            with open(target, encoding='utf-8') as old:
                previous = {u['id']: u['de'] for u in json.load(old)['units']}
        except (OSError, ValueError, KeyError, TypeError):
            previous = {}
        gone += sorted(de for i, de in previous.items() if i not in built)
        write_whole(target, text)
    removed = []
    for ident in sorted(set(known) - {d['id'] for d in sets}):
        stale = os.path.join(out, ident + EXTENSION)
        if not os.path.lexists(stale):
            continue
        # only the very file this script wrote last for that set is taken away; anything else under the name stays
        if os.path.isfile(stale) and not os.path.islink(stale) and written_digest(stale) == known[ident][1]:
            os.remove(stale)
            removed.append(os.path.relpath(stale, REPO))
        else:
            print('left in place: %s, a set no longer built, but not the file this script wrote for it'
                  % os.path.relpath(stale, REPO))
    if grown or not os.path.exists(path):
        write_whole(path, '# The revision of each set of this folder and the sha256 of its file without the revision.\n'
                          '# scripts/build-wortschatz.py raises a revision by one whenever the file of its set comes out\n'
                          '# different; of two copies of a set the app keeps the one of the higher revision. Keep this\n'
                          '# file with the sets.\n'
                          + ''.join('%s %d %s\n' % (ident, known[ident][0], known[ident][1]) for ident in sorted(known)))
    return gone, grown, removed


def forms_set(text):
    """"gibt auf, gab auf, hat / ist gezogen" -> the set of forms, auxiliaries dropped, variants split."""
    text = re.sub(r'\bhat\b|\bist\b|\bsich\b|…', ' ', text)
    return {' '.join(p.split()) for p in re.split(r'[,·/]', text) if p.strip()}


def report(groups):
    count = collections.Counter()
    missing, articles, forms, plurals = [], [], [], []
    for group in groups:
        for block in group['blocks']:
            for item in block['items']:
                count['items'] += 1
                found = [w for w in item['words'] if w['dict']]
                count['words'] += len(item['words'])
                count['words found'] += len(found)
                count['words found through another form'] += sum(w['dict']['found_by'] == 'form' for w in found)
                count['words with an English meaning'] += sum(bool(w['dict']['en']) for w in found)
                count['items with an example'] += any(w['dict']['examples'] for w in found)
                count['items with an example translated to Russian'] += any(e['ru'] for w in found for e in w['dict']['examples'])
                count['items with nothing found'] += not found
                if item['phrase']:
                    count['phrases'] += 1
                    count['phrases found as a dictionary expression'] += bool(item.get('expression'))
                if item['government']:
                    count['items with a preposition and case'] += 1
                    wanted = {g.split(' + ')[0] for g in item['government']}
                    count['… where the dictionary lists the same preposition'] += any(
                        re.search(r'\b%s\b' % p, g['pattern']) for w in found for g in w['dict']['government'] for p in wanted)
                for word in item['words']:
                    d = word['dict']
                    if d is None:
                        missing.append('%s  (%s)' % (word['lemma'], item['de']))
                        continue
                    if word['article'] and d['pos'] == 'noun' and d['article'] and d['article'] != word['article']:
                        articles.append('%s %s: the dictionary has "%s"' % (word['article'], word['lemma'], d['article']))
                    if item['forms'] and d['pos'] == 'verb' and d['key_forms'] and d['found_by'] == 'lemma' and len(item['words']) == 1:
                        mine, theirs = forms_set(item['forms']), forms_set(d['key_forms'])
                        if not (mine <= theirs or theirs <= mine):
                            forms.append('%s: set "%s", dictionary "%s"' % (word['lemma'], item['forms'], d['key_forms']))
                    if word.get('plural') and d['pos'] == 'noun' and d['key_forms'] and d['found_by'] == 'lemma':
                        if not re.search(r'\b%s\b' % re.escape(word['plural']), d['key_forms']):
                            plurals.append('%s: set "%s", dictionary "%s"' % (word['lemma'], word['plural'], d['key_forms']))
    for name in ('items', 'items with nothing found', 'items with an example', 'items with an example translated to Russian',
                 'words', 'words found', 'words found through another form', 'words with an English meaning',
                 'items with a preposition and case', '… where the dictionary lists the same preposition',
                 'phrases', 'phrases found as a dictionary expression'):
        print('%5d  %s' % (count[name], name))
    for name, lines in (('words not in the dictionary', missing), ('articles that differ', articles),
                        ('verb forms that differ', forms), ('plurals that differ', plurals)):
        print('\n%s: %d' % (name, len(lines)))
        for line in lines:
            print('   ', line)


# Sample lines and what the typed exercise gets from them: a reference without its near words, or None for a unit that
# keeps the choice.
TYPED_SAMPLES = (
    ('praepositionen', '(sich) entfernen · von + Dat.', {'sich': 'optional', 'word': 'entfernen', 'prep': 'von'}),
    ('praepositionen', 'sich freuen · auf + Akk.', {'sich': 'required', 'word': 'freuen', 'prep': 'auf'}),
    ('themen', '(sich) entfernen', {'sich': 'optional', 'word': 'entfernen'}),
    ('themen', 'der Fahrplan, Pl. Fahrpläne', {'article': 'der', 'word': 'Fahrplan'}),
    ('themen', 'Fahrpläne', {'article': 'der', 'word': 'Fahrplan'}),
    ('themen', 'Beamter', {'article': 'der', 'word': 'Beamte'}),
    ('themen', 'Angestellter', {'article': 'der', 'word': 'Angestellte'}),
    ('themen', 'Deutscher', {'article': 'der', 'word': 'Deutsche'}),
    ('themen', 'der Beamte', {'article': 'der', 'word': 'Beamte'}),
    ('themen', 'der Virus', {'article': 'der', 'word': 'Virus'}),
    ('themen', 'das E-Mail', {'article': 'das', 'word': 'E-Mail'}),
    ('themen', 'die Träume', None),
    ('themen', 'der Beamter', None),
    ('themen', 'Beamten', {'article': 'der', 'word': 'Beamte'}),
    ('themen', 'Angestellten', {'article': 'der', 'word': 'Angestellte'}),
    ('themen', 'die Leute', {'article': 'die', 'word': 'Leute'}),
    ('themen', 'Kosten', {'article': 'die', 'word': 'Kosten'}),
    ('themen', 'der Lehrer', {'article': 'der', 'word': 'Lehrer'}),
    ('themen', 'E-Mail schreiben', {'word': 'E-Mail schreiben'}),
    ('themen', 'nach dem Weg fragen', {'word': 'nach dem Weg fragen', 'exact': ['nach', 'dem']}),
    ('themen', 'seit Jahren arbeiten', {'word': 'seit Jahren arbeiten', 'exact': ['seit']}),
    ('themen', 'ihnen helfen', {'word': 'ihnen helfen', 'exact': ['ihnen']}),
    ('themen', 'seine Meinung sagen', {'word': 'seine Meinung sagen', 'exact': ['seine']}),
    ('themen', 'jenseits der Grenze wohnen', {'word': 'jenseits der Grenze wohnen', 'exact': ['jenseits', 'der']}),
    ('themen', 'in der Lage sein', {'word': 'in der Lage sein', 'exact': ['in', 'der']}),
    ('themen', 'laut Vertrag zahlen', {'word': 'laut Vertrag zahlen', 'exact': ['laut']}),
    ('themen', 'laut einem Vertrag zahlen', {'word': 'laut einem Vertrag zahlen', 'exact': ['laut', 'einem']}),
    ('themen', 'laut sprechen', {'word': 'laut sprechen'}),
    ('themen', 'laut und deutlich', {'word': 'laut und deutlich', 'exact': ['und']}),
    ('themen', 'mit ihnen', {'word': 'mit ihnen', 'exact': ['mit', 'ihnen']}),
    ('themen', 'gut meinen!', {'word': 'gut meinen!', 'exact': []}),
    ('themen', 'sein Wort halten', {'word': 'sein Wort halten', 'exact': ['sein']}),
    ('themen', 'Jenseits der Grenze wohnen', {'word': 'Jenseits der Grenze wohnen', 'exact': ['Jenseits', 'der']}),
    ('themen', 'es ernst meinen', {'word': 'es ernst meinen', 'exact': ['es']}),
    ('themen', 'gut meinen', {'word': 'gut meinen', 'exact': []}),
    ('themen', 'meinen Hund sehen', {'word': 'meinen Hund sehen', 'exact': ['meinen']}),
    ('themen', 'Guten Tag!', {'word': 'Guten Tag!'}),
    ('themen', 'Wie geht es dir?', {'word': 'Wie geht es dir?', 'exact': ['Wie', 'es', 'dir']}),
    ('themen', 'einen\u00a0Antrag stellen', {'word': 'einen\u00a0Antrag stellen', 'exact': ['einen']}),
    ('themen', 'die Fahrpläne', None),
    ('themen', 'die Sorgen', None),
    ('themen', 'die Lehrer', None),
    ('themen', 'die Mädchen', None),
    ('themen', 'Papiere', None),
    ('themen', 'jmdn anrufen', None),
    ('themen', 'Jmdn anrufen', None),
    ('themen', 'jd helfen', None),
    ('themen', 'JMDM helfen', None),
    ('themen', 'j-n anrufen', None),
    ('themen', 'j-d kommen', None),
    ('themen', 'J-R helfen', None),
    ('themen', 'etw. bezahlen', None),
    ('themen', 'jemandem helfen', None),
    ('themen', 'der Täter, – / die Täterin, -nen', None),
    ('themen', 'in der Lage sein, … zu', None),
)
# a word, words its near list must have, and words it must not have
NEAR_SAMPLES = (
    ('lesen', ['lösen'], []), ('reisen', ['reißen'], []), ('vergessen', ['vergießen'], []), ('warten', ['waren'], ['warte']),
    ('tragen', ['trafen'], ['trug']), (unicodedata.normalize('NFD', 'ausfüllen'), ['auffüllen'], []),
    ('stehen', [], ['stehn']), ('Schlange stehen', [], ['stehn']), ('nach dem Weg fragen', ['tragen'], ['Dach']),
    ('Überstunden machen', [], ['Überstunde']), ('Rose', ['rosé'], []), ('dringend', ['dringen'], []),
)


def placeheld(items):
    """Gives lines of a set the fields a model prepares, as placeholders, so that they become units."""
    prepared = {'en': '-', 'sentence_de': '-', 'sentence_ru': '-', 'sentence_en': '-', 'short_ru': '-', 'short_de': '-'}
    for item in items:
        item['prepared'] = prepared
        for word in item['words']:
            word['prepared'] = prepared


def sample_infos(dictionary, kind, lines):
    """-> the units of these lines of a set, as the build makes them, prepared with placeholders."""
    items = []
    for german in lines:
        item = set_item(kind, german, german)
        for word in item['words']:
            word['dict'] = word_entry(dictionary, word)
        items.append(item)
    placeheld(items)
    infos = app_units([{'file': kind, 'n': 1, 'blocks': [{'id': '01-01', 'type': kind, 'items': items}]}])
    for info in infos:
        if info['unit']['gov']:
            info['unit']['prep'] = preposition_shown(info['unit'])
    return infos


def self_test(dictionary):
    """Runs the samples through the steps of the build. -> the number of samples that came out otherwise."""
    failed, total = 0, 0

    def expect(ok, what):
        nonlocal failed, total
        total += 1
        if not ok:
            failed += 1
            print(what)

    frequent = dictionary.frequent_words()
    for kind, german, expected in TYPED_SAMPLES:
        info = sample_infos(dictionary, kind, [german])[0]
        typed = typed_for(info['unit'], info, dictionary, frequent)
        typed = typed and {k: v for k, v in typed.items() if k not in ('near', 'nearByWord')}
        expect(typed == expected, 'typed: %s -> %s, not %s' % (german, typed, expected))

    def neighbours(word):
        info = sample_infos(dictionary, 'themen', [word])[0]
        typed = typed_for(info['unit'], info, dictionary, frequent)
        return typed.get('nearByWord', [typed.get('near', [])])

    for word, present, absent in NEAR_SAMPLES:
        near = [w for words in neighbours(word) for w in words]
        expect(all(w in near for w in present) and not any(w in near for w in absent),
               'near: %s -> %s; should have %s and not %s' % (word, near, present, absent))
    wahr, gehen = neighbours('wahr sein'), neighbours('ihn gehen sehen')
    expect('war' in wahr[0] and 'war' not in wahr[1] and 'sehen' in gehen[1] and 'sehen' not in gehen[2],
           'a form of another word in the phrase is still a different word here')
    werten = neighbours('die Worte werten')
    expect('Worten' not in werten[1] and 'Worten' in werten[2],
           'Worten is a form of Worte but a different word for werten')
    expect(len(neighbours('Guten Tag !')) == 2, 'separate final punctuation has no position of its own')
    expect('Fliege' not in neighbours('zwei Fliegen schlagen')[1],
           'a noun keeps its own forms even when the plural is also a lemma')
    expect('Band' in neighbours('die Bande')[0] and 'lieber' in neighbours('die Liebe')[0],
           'a word with a known entry keeps other nouns with the same form as other words: Band for Bande')
    for token in 'jd jdm jdn jds jdr jmd jmdm jmdn jmds j-d j-m j-n j-s j-r j-e e-e e-m e-n e-s e-r etw'.split():
        expect(all(NOT_TYPED.search(t) for t in (token, token.upper(), token.title() + '.')),
               'placeholder left in a typed reference: ' + token)
    dictionary.entries.cache_clear()
    traced = []
    dictionary.db.set_trace_callback(traced.append)
    entries = dictionary.entries('Überstunden')
    again = dictionary.entries('Überstunden')
    dictionary.db.set_trace_callback(None)
    plan = dictionary.db.execute('EXPLAIN QUERY PLAN ' + traced[0]).fetchall()
    expect(len(traced) == 1 and any('form_norm' in r[3] for r in plan)
           and entries == again and {r['lemma'] for r in entries} == {'Überstunde'}
           and not dictionary.entries('Uberstunden') and norm_de('E-Mail') == 'e mail',
           'form matches are cached per spelling and still require an exact match within the norm index')
    # the checker in the app knows the same words of grammar
    swift = open(os.path.join(REPO, 'DictCore', 'Sources', 'DictCore', 'TypedAnswer.swift'), encoding='utf-8').read()
    listed = set(re.findall(r'"([^"]+)"', swift.split('// function words: begin')[1].split('// function words: end')[0]))
    expect(listed == FUNCTION_WORDS, 'FUNCTION_WORDS and the list in TypedAnswer.swift differ: %s'
           % sorted(listed ^ FUNCTION_WORDS))
    # a line written with "u" and a combining mark keeps the id of its text as written, and is found in the dictionary
    decomposed = unicodedata.normalize('NFD', 'pünktlich')
    info = sample_infos(dictionary, 'themen', [decomposed])[0]
    expect(info['unit']['id'] == unit_id('themen', decomposed) != unit_id('themen', 'pünktlich') and info['entry'],
           'a decomposed line: id %s, entry %s' % (info['unit']['id'], info['entry']))
    item = dict({'de': 'pünktlich', 'ru': '-'}, **parse('themen', 'pünktlich'))
    item['words'][0]['dict'] = word_entry(dictionary, item['words'][0])
    row = {'item': decomposed, 'en': 'punctual', 'sentence_de': unicodedata.normalize('NFD', 'Der Zug ist [pünktlich].'),
           'sentence_ru': 'Поезд [пришёл вовремя].', 'sentence_en': 'The train is [on time].', 'source': 'N', 'short_ru': '-',
           'short_de': '-'}
    expect(check_prepared(row, item, item['words'][0], dictionary) == [],
           'a prepared line written otherwise than its set: %s' % check_prepared(row, item, item['words'][0], dictionary))
    for suffix in ('md', 'tsv'):
        source = io.StringIO('first\n' + decomposed + '\n')
        source.name = 'sample.' + suffix
        with contextlib.redirect_stderr(io.StringIO()) as warnings:
            lines = list(source_lines(source, raw=suffix == 'md'))
        expect('sample.%s:2: not NFC' % suffix in warnings.getvalue() and len(warnings.getvalue().splitlines()) == 1
               and lines[1].strip() == (decomposed if suffix == 'md' else 'pünktlich'),
               'the NFC warning names the source and line in ' + suffix)
    for verb, prep in [('sich interessieren', 'für'), ('sich ärgern', 'über')]:
        german = verb + ' · ' + prep + ' + Akk.'
        raw = unicodedata.normalize('NFD', german)
        family = sample_infos(dictionary, 'praepositionen', [raw])[0]
        expect(family['unit']['id'] == unit_id('praepositionen', raw.split(' · ')[0] + ' | ' + raw)
               and family['unit']['prep'] == prep and family['unit']['de'] == verb,
               'a decomposed family keeps its raw id and parses its government: ' + verb)
        item = set_item('praepositionen', german, '-')
        word = item['words'][0]
        word['dict'] = word_entry(dictionary, word)
        sentence = 'Ich [interessiere mich] {für} Kunst.' if prep == 'für' else 'Ich [ärgere mich] {über} Lärm.'
        prepared = dict(row, sentence_de=unicodedata.normalize('NFD', sentence), short_de='x', short_ru='x')
        expect(not check_prepared(prepared, item, word, dictionary), 'a decomposed preposition in the TSV: ' + prep)
    forms = 'tragen · trägt, trug, hat getragen'
    info = sample_infos(dictionary, 'unregelmaessige_verben', [unicodedata.normalize('NFD', forms)])[0]
    expect(bool(verb_tenses(info, dictionary, dictionary.tense_pool())), 'a decomposed present tense keeps its exercise')
    with tempfile.TemporaryDirectory() as folder:
        path = os.path.join(folder, 'tense.txt')
        expect(read_tense(folder) == 'past', 'no tense.txt keeps Präteritum')
        for word in ('past', 'present'):
            write_whole(path, word + '\n')
            expect(read_tense(folder) == word, 'tense.txt selects ' + word)
        for text in ('', 'future', 'Present', 'present\npast'):
            write_whole(path, text)
            try:
                read_tense(folder)
                expect(False, 'accepted tense.txt with %r' % text)
            except SystemExit as error:
                expect(all(word in str(error) for word in ('tense.txt', 'present', 'past')), 'unclear error: %s' % error)
    with tempfile.TemporaryDirectory() as folder:
        path = os.path.join(folder, 'level.txt')
        expect(read_level(folder) is None, 'no level.txt gives no level')
        for level in ('A1', 'B2'):
            write_whole(path, level + '\n')
            expect(read_level(folder) == level, 'level.txt names ' + level)
        for text in ('', 'a1', 'B3', 'A1 B2', 'A1\nA2'):
            write_whole(path, text)
            try:
                read_level(folder)
                expect(False, 'accepted level.txt with %r' % text)
            except SystemExit as error:
                expect('level.txt' in str(error) and 'C2' in str(error), 'unclear error: %s' % error)

    pool, present_pool = dictionary.tense_pool(), dictionary.tense_pool(present=True)
    form_counts = collections.Counter()

    def tenses(line, options=present_pool):
        sample = sample_infos(dictionary, 'unregelmaessige_verben', [line])[0]
        return verb_tenses(sample, dictionary, pool, options, form_counts)

    for verb, right, expected in (
            ('fahren', 'fährt', ['fährst', 'fahre', 'fahrt']),
            ('lesen', 'liest', ['lese', 'lest', 'lesen']),
            ('können', 'kann', ['kannst', 'könnt', 'können']),
            ('sein', 'ist', ['bist', 'bin', 'seid']),
            ('wissen', 'weiß', ['weißt', 'wisst', 'wissen']),
            ('kommen', 'kommt', ['kommst', 'komme', 'kommen']),
            ('backen', 'bäckt', ['bäckst', 'backst', 'backe']),
            ('einkaufen', 'kauft ein', ['kaufst ein', 'kaufe ein', 'kaufen ein']),
            ('aufstehen', 'steht auf', ['stehst auf', 'stehe auf', 'stehen auf']),
            ('kennenlernen', 'lernt kennen', ['lernst kennen', 'lerne kennen', 'lernen kennen']),
            ('sich ausziehen · zieht sich aus, zog sich aus, hat sich ausgezogen', 'zieht sich aus',
             ['ziehst dich aus', 'ziehe mich aus', 'ziehen uns aus']),
            ('sich waschen · wäscht sich, wusch sich, hat sich gewaschen', 'wäscht sich',
             ['wäschst dich', 'wasche mich', 'wascht euch'])):
        built = tenses(verb)
        expect(built['present'] == right and built.get('wrongPresent') == expected,
               'other persons for %s in order du, ich, ihr, wir: %s' % (right, built.get('wrongPresent')))
    expect(form_counts['verbs with present look-alikes'] == 0, 'three other forms need no look-alikes')
    options = tenses('wachsen', {'': ['wachst', 'wächst', 'wachse', 'wachsen', 'wäscht']})
    expect(options.get('wrongPresent') == ['wachse', 'wachsen', 'wäscht'],
           'skip duplicates and wachst, which is right for another reading of wachsen')
    options = tenses('aufpassen', {'auf': ['aufpasst', 'passt', 'steht'], '': ['fasst']})
    expect(options.get('wrongPresent') == ['passe auf', 'passen auf', 'steht auf'],
           'fill only the missing place with a verb of the same particle, excluding the form after "dass"')
    old = tenses('aufpassen', None)
    expect('wrongPresent' not in old and tenses('aufpassen', {'auf': ['aufpasst', 'passt']}) == old
           and {k: v for k, v in options.items() if k != 'wrongPresent'} == old,
           'too few distinct mistakes keep the old exercise, and adding Präsens leaves the other tenses alone')
    expect(form_counts['verbs with present look-alikes'] == 2, 'count only verbs whose exercise uses a look-alike')
    # "Fahrpläne" is named "der Fahrplan": the unit of that name is no wrong option for it
    infos = sample_infos(dictionary, 'themen', ['Fahrpläne', 'der Fahrplan, Pl. Fahrpläne', 'die Haltestelle, -n', 'das Gleis, -e'])
    bases = [o['base'] for o in near_units(infos[0], infos)]
    expect(bases == ['die Haltestelle', 'das Gleis'] or bases == ['das Gleis', 'die Haltestelle'],
           'the wrong options of Fahrpläne: %s' % bases)
    nouns = ['das Mädchen, –', unicodedata.normalize('NFD', 'das Mädchen'), 'der Tisch', 'der Hund', 'das Haus']
    infos = sample_infos(dictionary, 'themen', nouns)
    infos[1]['lemma'] = unicodedata.normalize('NFD', infos[1]['lemma'])
    infos[1]['base'] = nouns[1]
    expect(len(near_units(infos[0], infos)) == 3 and len(near_units(infos[-1], infos)) == 3,
           'different Unicode spellings neither repeat the right answer nor give two wrong options')
    # one set can mix the types of lines: a heading names the type of the lines under it, and a heading without a
    # mark takes the type of the heading above it
    def read_files(files):
        with tempfile.TemporaryDirectory() as folder:
            for name, text in files.items():
                with open(os.path.join(folder, name), 'w', encoding='utf-8') as out:
                    out.write(text)
            groups = read_sets(dictionary, folder)
        for group in groups:
            for block in group['blocks']:
                placeheld(block['items'])
        return groups

    mixed = read_files({
        'wortschatz_gemischt.md': '# Gemischt — Смешанный — Mixed\n## Kapitel — Глава {praepositionen}\n'
                                  '### Verben — Глаголы\n- warten · auf + Akk. — ждать\n'
                                  '### Wörter — Слова {themen}\n- die Reise, -n — поездка\n## Formen — Формы\n'
                                  '### Stark — Сильные {unregelmaessige_verben}\n- lesen · liest, las, hat gelesen — читать\n'
                                  '### Andere — Другие\n- lesen — читать\n',
        'wortschatz_zweite.md': '# Zweite — Второй {unregelmaessige_verben}\n## A — А\n### B — Б\n- gehen · geht, ging, ist gegangen — идти\n'})
    blocks = [b for g in mixed for b in g['blocks']]
    infos = app_units(mixed)
    got = ([(b['de'], b['ru'], b['type']) for b in blocks], [(g['de'], g['ru'], g['type'], g['set_title']) for g in mixed],
           [(i['unit']['de'], i['type'], gets_forms(i), gets_question(i)) for i in infos])
    mixed_title, second_title = {'de': 'Gemischt', 'ru': 'Смешанный', 'en': 'Mixed'}, {'de': 'Zweite', 'ru': 'Второй'}
    expect(got == ([('Verben', 'Глаголы', 'praepositionen'), ('Wörter', 'Слова', 'themen'),
                    ('Stark', 'Сильные', 'unregelmaessige_verben'), ('Andere', 'Другие', 'themen'), ('B', 'Б', 'unregelmaessige_verben')],
                   [('Kapitel', 'Глава', 'praepositionen', mixed_title), ('Formen', 'Формы', 'themen', mixed_title),
                    ('A', 'А', 'unregelmaessige_verben', second_title)],
                   [('warten', 'praepositionen', False, True), ('die Reise, -n', 'themen', False, False),
                    ('lesen', 'unregelmaessige_verben', True, False), ('lesen', 'themen', False, False),
                    ('gehen', 'unregelmaessige_verben', True, False)]),
           'a set that mixes types: blocks, titles and units %s' % (got,))
    expect(blocks[2]['items'][0]['forms'] == 'liest, las, hat gelesen' and blocks[2]['items'][0]['words'][0]['dict']
           and bool(verb_tenses(infos[2], dictionary, dictionary.tense_pool())),
           'a block of irregular verbs in a mixed set keeps the forms of its lines and their exercise')

    def refusal(text):
        try:
            one_unit_per_line(app_units(read_files({'wortschatz_x.md': text})))
        except SystemExit as stop:
            return str(stop.code)
        return ''

    for what, text, said in (
            ('an unknown type', '## A — А\n### B — Б {präpositionen}\n- gehen — идти\n', 'wortschatz_x.md:2: {präpositionen}'),
            ('a line outside a block', '## A — А\n### B — Б\n- gehen — идти\n## C — В\n- lesen — читать\n',
             'wortschatz_x.md:5: a line'),
            ('a block before the first group', '### B — Б\n- gehen — идти\n', 'wortschatz_x.md:1: a block'),
            ('a second title', '# A\n## B — Б\n### C — В\n- gehen — идти\n# D\n', 'wortschatz_x.md:5: the title'),
            ('one line in blocks of two types', '## A — А\n### B — Б\n- lesen · liest, las, hat gelesen — читать\n'
             '### C — В {unregelmaessige_verben}\n- lesen · liest, las, hat gelesen — читать\n', 'wortschatz_x.md: "lesen"')):
        refused = refusal(text)
        expect(said in refused, 'a set with %s: %r' % (what, refused))
    # the file of a set: ids with the namespace and every reference inside the set; without a namespace nothing changes
    units = [{'id': 'a1', 'de': 'der Tisch', 'near': ['b2'], 'wrong': [{'unit': 'b2', 'text': 'der Hund'}]},
             {'id': 'b2', 'de': 'der Hund', 'near': ['a1'], 'wrong': []}]
    top = {'id': 'themen', 'de': 'Themen', 'ru': 'Темы', 'units': [],
           'children': [{'id': 'themen/01-01', 'de': 'A', 'ru': 'А', 'units': ['a1', 'b2'], 'children': []}]}
    demo, plain_ids = set_document('demo', 'themen', 2, top, units), set_document('', 'themen', 2, top, units)
    leveled = set_document('demo', 'themen', 2, top, units, 'A1')
    expect(list(leveled)[:4] == ['format', 'id', 'order', 'level'] and leveled['level'] == 'A1' and 'level' not in demo
           and dict(leveled, level=None) != demo and {k: v for k, v in leveled.items() if k != 'level'} == demo,
           'a level stands after the order, and a set without one has no level')
    table, tisch, hund = demo['units'], app_unit_id('demo', 'a1'), app_unit_id('demo', 'b2')
    expect(demo['id'] == 'demo.themen' and demo['order'] == 2 and demo['node']['id'] == 'demo.themen'
           and demo['node']['children'][0]['id'] == 'demo.themen/01-01' and demo['node']['children'][0]['units'] == [tisch, hund]
           and [u['id'] for u in table] == [tisch, hund] and table[0]['near'] == [hund] and table[0]['wrong'][0]['unit'] == hund
           and len({tisch, hund, 'a1', 'b2'}) == 4 and units[0]['id'] == 'a1' and top['id'] == 'themen',
           'a set with a namespace: %s' % compact(demo))
    expect(plain_ids['id'] == 'themen' and plain_ids['node'] == top and plain_ids['units'] == units,
           'a set without a namespace keeps its ids: %s' % compact(plain_ids))
    try:
        set_document('demo', 'themen', 1, top, units[:1])
        expect(False, 'a reference to a unit of another set is refused')
    except AssertionError:
        pass
    # revisions: the same file keeps its revision, a changed one gets the next, a set no longer built loses its file
    with tempfile.TemporaryDirectory() as folder:
        out = os.path.join(folder, 'app')
        other = set_document('demo', 'verben', 1, dict(top, id='verben', children=[]), [])
        runs = [write_set_files([demo, other], folder, out), write_set_files([demo, other], folder, out)]
        changed = copy.deepcopy(demo)
        changed['units'][1]['de'] = 'der Hund, -e'
        runs.append(write_set_files([changed], folder, out))
        with open(os.path.join(out, 'demo.themen' + EXTENSION), encoding='utf-8') as file:
            written = json.load(file)
        with open(os.path.join(folder, 'revisions.txt'), encoding='utf-8') as file:
            recorded = [line.split()[:2] for line in file if not line.startswith('#')]
        expect(runs[0][1] == ['demo.themen 1', 'demo.verben 1'] and runs[1] == ([], [], []) and runs[2][1] == ['demo.themen 2']
               and runs[2][2] == [os.path.relpath(os.path.join(out, 'demo.verben' + EXTENSION), REPO)]
               and list(written)[:4] == ['format', 'id', 'revision', 'order'] and written['revision'] == 2
               and recorded == [['demo.themen', '2'], ['demo.verben', '1']] and os.listdir(out) == ['demo.themen' + EXTENSION],
               'revisions of the files of sets: %s, %s, %s' % (runs, recorded, os.listdir(out)))
        # a file under the name of a set no longer built stays when it is not the file the script wrote for that set
        foreign = os.path.join(out, 'demo.verben' + EXTENSION)
        with open(foreign, 'w', encoding='utf-8') as file:
            file.write('{"format":2,"id":"demo.verben","note":"written by hand"}\n')
        kept = write_set_files([changed], folder, out)
        expect(kept[2] == [] and os.path.exists(foreign), 'a file the script did not write stays: %s' % (kept,))
    with tempfile.TemporaryDirectory() as folder:
        out = os.path.join(folder, 'app')
        target = os.path.join(out, 'demo.themen' + EXTENSION)
        write_set_files([demo], folder, out)
        os.chmod(target, 0o600)
        write_set_files([changed], folder, out)
        kept_mode = stat.S_IMODE(os.stat(target).st_mode) == 0o600
        victim = os.path.join(folder, 'victim')
        with open(victim, 'w', encoding='utf-8') as file:
            file.write('not a set\n')
        os.remove(target)
        os.symlink(victim, target)
        write_set_files([demo], folder, out)
        with open(victim, encoding='utf-8') as file:
            untouched = file.read() == 'not a set\n'
        inner = os.path.join(folder, 'app', 'deeper', 'not-yet')
        course = os.path.join(folder, 'Kurs [B2]')
        os.makedirs(course)
        open(os.path.join(course, 'wortschatz_x.md'), 'w').close()
        expect(kept_mode and untouched and not os.path.islink(target) and inside(inner, out) and not inside(folder, out)
               and [os.path.basename(f) for f in set_sources(course)] == ['wortschatz_x.md'] and not is_demo(course)
               and (sys.platform != 'darwin' or [os.path.basename(f) for f in set_sources(os.path.join(folder, 'kurs [b2]'))] == ['wortschatz_x.md']),
               'a file written again keeps its permissions, a link under its name is replaced, not followed, a folder '
               'inside another is told by the folders themselves, and a folder named with brackets is read literally')
    # the limits of the app: the build stops before it writes a file the app would refuse
    one = [{'id': 'a1', 'de': 'der Tisch', 'near': [], 'wrong': []}]
    many = dict(top, children=[dict(top['children'][0], id='themen/01-%02d' % n, units=['a1']) for n in range(1, 6)])
    long_title = dict(top, de='T' * 2001, children=[dict(top['children'][0], units=['a1'])])
    fine = set_document('demo', 'themen', 1, dict(top, children=[dict(top['children'][0], units=['a1'])]), one)
    refusals = [app_refusal(d, compact(d)) for d in (dict(set_document('demo', 'themen', 1, many, one), revision=1),
                                                     dict(set_document('demo', 'themen', 1, long_title, one), revision=1),
                                                     dict(fine, revision=0), dict(fine, revision=2 ** 63), dict(fine, revision=1))]
    expect(refusals[0].startswith('the blocks list 5 words') and refusals[1].startswith('a text')
           and refusals[2].startswith('revision 0') and refusals[3].startswith('revision') and refusals[4] == ''
           and block_nodes('themen', {'n': 1, 'blocks': [{'id': '01-01', 'de': 'B', 'ru': 'Б'}]},
                           {('themen', 1, '01-01'): ['a1', 'a1']})[0]['units'] == ['a1'],
           'the app\'s limits are checked before writing, and a line twice in a block is listed once: %s' % refusals)
    pair = [{'id': 'a', 'de': 'A', 'ru': 'а', 'en': 'a', 'answer': 'A', 'near': ['b'], 'wrong': [{'unit': 'b', 'text': 'B'}]},
            {'id': 'b', 'de': 'B', 'ru': 'б', 'en': 'b', 'answer': 'B', 'near': ['a'], 'wrong': [{'unit': 'a', 'text': 'A'}]}]
    expect(few_options(pair) == ['"A" (meanings, ru)', '"A" (meanings, en)', '"A" (German words)',
                                 '"B" (meanings, ru)', '"B" (meanings, en)', '"B" (German words)'],
           'a word with fewer than three wrong options is named: %s' % few_options(pair))
    # The reflexive pronoun stands where German puts it, in the form the second exercise shows.
    for line, sentence, expected in (
            ('sich anziehen', 'Im Winter [ziehe] ich [mich] warm [an].', 'ziehe mich an'),
            ('sich freuen', 'Tom [freut] [sich] über sein neues Fahrrad.', 'freut sich'),
            ('sich anziehen', 'Ich bleibe hier, bis ich [mich] [anziehe].', 'mich anziehe'),
            ('sich anziehen', 'Ich habe [mich] warm [angezogen].', 'sich angezogen'),
            ('sich merken', 'Ich [merke] [mir] die Nummer.', 'merke mir')):
        info = sample_infos(dictionary, 'themen', [line])[0]
        info['unit']['sDe'] = sentence
        shown, how = form_in_sentence(info, dictionary)
        expect(shown == expected, 'the reflexive form of %r: %r, expected %r' % (sentence, shown, expected))
    source, target = sample_infos(dictionary, 'themen', ['sich freuen', 'sich interessieren'])
    for sentence, expected in (('Tom [freut] [sich] sehr.', 'interessiert sich'), ('Ich [freue] [mich] sehr.', 'interessiere mich')):
        source['unit']['sDe'] = sentence
        _, how = form_in_sentence(source, dictionary)
        other = same_form(target, how, dictionary) if how else None
        expect(other == expected, 'another reflexive unit in the form of %r: %r, expected %r' % (sentence, other, expected))
    print('the trainer build: %d of %d samples as expected' % (total - failed, total))
    return failed


def option(name):
    """Takes "<name> <path>" out of the command line. -> the path, or None when the option is not given."""
    if name not in sys.argv[1:]:
        return None
    at = sys.argv.index(name)
    if at + 1 == len(sys.argv):
        sys.exit('%s needs a path' % name)
    path = os.path.abspath(sys.argv[at + 1])
    del sys.argv[at:at + 2]
    return path


def odd_entries(folder):
    """-> how many links, and entries that are neither a folder nor a plain file, lie under folder. A folder that cannot
    be listed raises OSError: os.walk would pass over it."""
    def stop(error):
        raise error
    count = 0
    for root, folders, files in os.walk(folder, onerror=stop):
        for name in folders + files:
            path = os.path.join(root, name)
            if os.path.islink(path) or not (os.path.isdir(path) or os.path.isfile(path)):
                count += 1
    return count


def main():
    global SETS, OUT, PREPARED, TASKS, APP, SET_ORDER
    if '--app' in sys.argv[1:]:
        sys.exit('--app is gone: each set has a file of its own, and --out <folder> names the folder for them')
    sets, out = option('--sets'), option('--out')
    if sets:
        SETS = sets
        OUT, PREPARED, TASKS = os.path.join(SETS, 'build', 'sets.json'), os.path.join(SETS, 'prepared'), os.path.join(SETS, 'build', 'tasks')
        APP = app_folder_for(SETS)
    if out:
        APP = out
    # Xcode puts every file under DictKI/ into the app; the build of any other folder, its file of words and its
    # task files among it, stays out of there, wherever a link would lead them
    outputs = [APP, OUT, TASKS] + [os.path.join(SETS, 'build', name) for name in ('', 'gap-tasks.tsv', 'verb-gap-tasks.tsv', 'question-tasks.tsv')]
    if not is_demo(SETS) and any(inside(place, os.path.join(REPO, 'DictKI')) for place in outputs):
        sys.exit('only the demo sets are built into the app\'s folder, DictKI/: the app ships whatever stands there')
    self_testing = '--self-test' in sys.argv[1:]
    if not self_testing and not os.path.isdir(SETS):
        sys.exit('%s: no such folder of sets. The demo sets and the owner\'s own are in the private repository; '
                 'name a folder of your own with --sets <folder>' % (os.path.relpath(SETS, REPO) if inside(SETS, REPO) else SETS))
    if not self_testing and is_demo(SETS):
        # The one folder built into the app: every file it reads lies inside it and is a plain file, so that a link can
        # never bring other material into the app. Checked before anything in it is read. Only a number is said: a
        # path could hold the name of a link of the server.
        try:
            odd = odd_entries(SETS)
        except OSError as error:
            sys.exit('the folder of the demo sets cannot be read whole (%s), and the app ships them' % error.strerror)
        if odd:
            sys.exit('%d links or other entries that are no plain file or folder among the demo sets, which the app ships with' % odd)
    if not os.path.isfile(DICT):
        sys.exit('%s is missing: the build reads the dictionary; build it with dict-build/build_dict.py and put '
                 'out/dict.sqlite there' % os.path.relpath(DICT, REPO))
    dictionary = Dictionary(DICT)
    if self_testing:
        # on samples of its own: nothing of the folder of sets is read
        sys.exit(1 if self_test(dictionary) else 0)
    # a folder of sets can give its own order of the sets
    if os.path.exists(os.path.join(SETS, 'order.txt')):
        with open(os.path.join(SETS, 'order.txt'), encoding='utf-8') as order:
            SET_ORDER = tuple(line.strip() for line in order if line.strip())
        twice = sorted({name for name in SET_ORDER if SET_ORDER.count(name) > 1})
        if twice:
            sys.exit('%s: a set stands twice: %s' % (os.path.relpath(os.path.join(SETS, 'order.txt'), REPO), ', '.join(twice)))
    namespace = read_namespace(SETS)
    if is_demo(SETS) and namespace != 'demo':
        # the sets built into the app are "demo.<name>"
        sys.exit('%s: the demo sets have the namespace "demo"' % os.path.relpath(os.path.join(SETS, 'namespace.txt'), REPO))
    tense = read_tense(SETS)
    level = read_level(SETS)
    groups = read_sets(dictionary)
    prepared, problems = load_prepared(groups, dictionary)
    if '--check' in sys.argv[1:]:
        files = [os.path.relpath(os.path.abspath(f), REPO) for f in sys.argv[sys.argv.index('--check') + 1:]]
        mine = [p for p in problems if any(p.startswith(f + ':') for f in files)]
        if os.path.relpath(os.path.join(PREPARED, 'questions.tsv'), REPO) in files:
            questions = collections.Counter()
            units = {i['unit']['id']: i for i in app_units(groups)}
            add_questions(units.values(), dictionary, questions)
            mine.extend(questions['question problems'])
        absent = [f for f in files if not os.path.exists(os.path.join(REPO, f))]
        for line in mine + ['%s: no such file' % f for f in absent]:
            print(line)
        print('%d files checked: %s' % (len(files), 'no problems' if not mine and not absent else '%d problems' % (len(mine) + len(absent))))
        sys.exit(1 if mine or absent else 0)
    app, documents = write_app_file(groups, dictionary, namespace, tense, level)
    licence = read_licence(SETS)
    if licence:
        for document in documents:
            document['licence'] = licence
    built = {d['id'] for d in documents}
    waiting = sorted(name for name in (os.path.basename(p)[len('wortschatz_'):-len('.md')] for p in set_sources(SETS))
                     if set_id(namespace, name) not in built)
    # A set with no line ready whose file is still there was emptied by mistake, or lost its prepared lines. Built
    # without it, the sets beside it would change (their sibling prepositions) while its old file stayed; and taking
    # that file away would take the set off the phones. So the build stops before it writes anything.
    stuck = [name for name in waiting if os.path.lexists(os.path.join(APP, set_id(namespace, name) + EXTENSION))]
    if stuck:
        if '--tasks' in sys.argv[1:]:
            print('wrote %d task files to %s' % (write_tasks(groups), os.path.relpath(TASKS, REPO)))
        sys.exit('%s: no line is ready for the app, but the file built before is still in %s. Fill the set again, or '
                 'delete that file to take the set away. No file of a set was written.'
                 % (', '.join('wortschatz_%s.md' % name for name in stuck), os.path.relpath(APP, REPO)))
    gone, grown, removed = write_set_files(documents, SETS, APP)
    for group in groups:
        for block in group['blocks']:
            for item in block['items']:
                for word in item['words']:
                    if word['dict']:
                        del word['dict']['_id']
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    document = {
        'made': datetime.date.today().isoformat(),
        'note': 'Made by scripts/build-wortschatz.py from %s/*.md and the dictionary. Do not edit; edit the sets and run the script.'
                % os.path.relpath(SETS, REPO),
        'groups': groups,
    }
    write_whole(OUT, json.dumps(document, ensure_ascii=False, indent=1) + '\n')
    if '--report' in sys.argv[1:]:
        report(groups)
    if '--tasks' in sys.argv[1:]:
        print('\nwrote %d task files to %s' % (write_tasks(groups), os.path.relpath(TASKS, REPO)))
    print('\nprepared by the large model: %d of %d units in %d blocks; %d from the dictionary, %d marked unsure, %d failed the check'
          % (prepared['units prepared'], prepared['units'], prepared['blocks prepared'], prepared['units with a dictionary sentence'],
             prepared['units marked unsure'], prepared['units that failed the check']))
    for problem in problems:
        print('   ', problem)
    if waiting:
        print('\nno line of these sets is ready for the app yet, so they got no file: %s'
              % ', '.join('wortschatz_%s.md' % name for name in waiting))
    if app['few options']:
        print('\nthe exercise of these words shows fewer than three wrong options, so fewer than four buttons:')
        for word in app['few options']:
            print('   ', word)
    print('\nfor the app: %d units; the options of the second exercise show the form for %d and the base form alone for %d'
          % (app['units'], app['options show the form'], app['options show the base form only']))
    print('the preposition exercise: %d ready, %d model reviews pending (including new siblings), %d words left without it'
          % (app['preposition exercises'], len(app['gap tasks']), app['words left without a preposition exercise']))
    print('the case exercise: %d ready, %d preposition exercises skipped (no clear case or separate form)'
          % (app['case exercises'], app['case exercises skipped']))
    print('the form exercise: %d ready, %d verbs skipped (could not parse forms or find three wrong options)'
          % (app['form exercises'], app['unparsed verbs']))
    if tense == 'present':
        print('  %d verbs needed Präsens options from other verbs' % app['verbs with present look-alikes'])
        print('  %d verbs kept Präteritum (fewer than three wrong Präsens options)' % app['verbs without present options'])
    for problem in app['gap problems']:
        print('   ', problem)
    print('the second exercise from the first repetition on: typed for %d units, a choice for %d' % (app['typed'], app['chosen']))
    print('the phrase exercise: ' + ', '.join('%d %s' % (n, reason) for reason, n in app['phrases'].items()))
    if '--gap-tasks' in sys.argv[1:]:
        tasks = os.path.join(SETS, 'build', 'gap-tasks.tsv')
        with open(tasks, 'w', encoding='utf-8') as out:
            out.write('# unit\tword\tsentence\tRussian\tright\tcandidates\tsiblings (include only if clearly wrong here)\n')
            for row in app['gap tasks']:
                out.write('\t'.join(row) + '\n')
        print('wrote %d preposition exercises to check to %s' % (len(app['gap tasks']), os.path.relpath(tasks, REPO)))
    print('the verb exercise: %d ready, %d still to be checked by a model, %d phrases left without it'
          % (app['verb exercises'], len(app['verb gap tasks']), app['phrases left without a verb exercise']))
    for problem in app['verb gap problems']:
        print('   ', problem)
    if '--verb-gap-tasks' in sys.argv[1:]:
        tasks = os.path.join(SETS, 'build', 'verb-gap-tasks.tsv')
        with open(tasks, 'w', encoding='utf-8') as out:
            out.write('# unit\tphrase\tsentence\tRussian\tright\tcandidates\n')
            for row in app['verb gap tasks']:
                out.write('\t'.join(row) + '\n')
        print('wrote %d verb exercises to check to %s' % (len(app['verb gap tasks']), os.path.relpath(tasks, REPO)))
    print('the question exercise: %d ready, %d still to be checked by a model, %d words left without it'
          % (app['question exercises'], len(app['question tasks']), app['words left without a question']))
    for problem in app['question problems']:
        print('   ', problem)
    if '--question-tasks' in sys.argv[1:]:
        tasks = os.path.join(SETS, 'build', 'question-tasks.tsv')
        with open(tasks, 'w', encoding='utf-8') as out:
            out.write('# unit\tword\tgovernment\tsentence\tRussian\tRussian meaning\n')
            for row in app['question tasks']:
                out.write('\t'.join(row) + '\n')
        print('wrote %d questions to check to %s' % (len(app['question tasks']), os.path.relpath(tasks, REPO)))
    if gone:
        print('\n%d units of the previous files for the app are gone or have a new id; progress saved for them on a phone no longer applies:' % len(gone))
        for de in gone:
            print('   ', de)
    if grown:
        print('\nnew revisions: ' + ', '.join(grown))
    for path in removed:
        print('taken away, its set is no longer built: ' + path)
    print('\nwrote %s and %d files of sets to %s' % (os.path.relpath(OUT, REPO), len(documents), os.path.relpath(APP, REPO)))


# Four or more words joined by hyphens, or by %2D as in a URL: the form of the name of a link of the word-set server.
NAME_LIKE = re.compile(r'[a-z]+(?:(?:-|%2d)[a-z]+){3,}', re.I)

if __name__ == '__main__':
    # A message the build stops with may quote a path or a line given to it: it never shows what looks like the name of
    # a link of the server.
    try:
        main()
    except SystemExit as stop:
        if isinstance(stop.code, str):
            sys.exit(NAME_LIKE.sub('<link>', stop.code))
        raise
