"""Offline regression tests. Run with /usr/bin/python3 -I dict-build/test_sources.py."""
from contextlib import closing
import gzip
import hashlib
import json
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
import zipfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import build_dict as build
import sources_index as index
from sources_index import file_sha256, sentence_hash

RELEASE = '2026-12-26.2'
TEXT = 'Wir warten heute am Bahnhof auf den Bus.'
HEADER = 'sha256\tdate\treason\n'


class SourcesTest(unittest.TestCase):
    def test_merge_and_government_selection(self):
        e = build.Entry('warten', 'verb')
        de = build.Candidate(TEXT, build.Source('de', 'warten', 'A', 'de-ref'))
        en = build.Candidate(TEXT.upper(), build.Source('en', 'warten', 'B', None), 'translation', True)
        ru = build.Candidate(TEXT, build.Source('ru', 'warten', 'C', 'ru-ref'), 'translation')
        other = en._replace(source=build.Source('en', 'Warten', 'D', 'other-ref'))
        e.de = {'senses': [{'gov': [], 'ex': [de]}]}
        e.en = [{'senses': [{'gov': ['auf'], 'ex': [en]}]}, {'senses': [{'gov': [], 'ex': [other]}]}]
        e.ru = [{'senses': [{'gov': [], 'ex': [ru]}]}]
        row, = build.build_examples(e)
        self.assertEqual(row, [en.text, en.translation, ru.translation, [c.source for c in (en, other, ru, de)]])
        self.assertEqual(build.build_government(e), [('auf', en)])
        e.en[0]['senses'][0]['ex'] = []
        self.assertEqual(build.build_government(e), [('auf', de)])

    def test_sentence_end(self):
        end = index.sentence_end   # invented sentences in the forms Wiktionary has
        # The end as written, from where it begins, and whether anything is left out before it.
        self.assertEqual(end('„Mitunter muss man warten, und mitunter wartet man gern!“ (Anna Beispiel, Sprüche)'),
                         ('(Anna Beispiel, Sprüche)', False))
        self.assertEqual(end('Der Bahnhof unserer Stadt hat heute zwei neue Gleise bekommen. '
                             '[Quelle: example.org, 4.12.2015]'), ('[Quelle: example.org, 4.12.2015]', False))
        self.assertEqual(end('„Warum wartet ihr nicht ? Habt ihr es nicht gehört?“ zugeschrieben: Anna Beispiel'),
                         ('zugeschrieben: Anna Beispiel', False))
        self.assertEqual(end('Anna Beispiel (Hrsg.): Die Reise des Zuges in die neue Stadt. Berlin 1934'),
                         ('Zuges in die neue Stadt. Berlin 1934', True))
        self.assertEqual(end('„Anna Beispiel (Hrsg.): Die Reise des Zuges in die neue Stadt. Berlin“ 1934'),
                         ('1934', False))   # with quotation marks it is no reference line
        # Nothing repeated: an end that begins inside the opening gives only the rest.
        self.assertEqual(end('„Wartet hier auf mich!“ (Anna Beispiel vor ihrer Abreise)'),
                         ('vor ihrer Abreise)', True))
        # A Bible verse in the middle of a reference line comes with the end.
        self.assertEqual(end('1912, Martin Luther, Lutherbibel von 1912, Jeremiah 9:11 (with KJV translation)'),
                         ('Jeremiah 9:11 (with KJV translation)', True))
        self.assertEqual(end('„Er sagte: „Komm her!“ und ging.“ Anna Beispiel, Ein Roman'),
                         ('Anna Beispiel, Ein Roman', True))
        # A verse that the opening begins; a reference line with nothing quoted, shown whole.
        self.assertEqual(end('1545, Martin Luther, Luther Bible, Genesis 2:23 (with KJV translation)'),
                         ('2:23 (with KJV translation)', True))
        self.assertEqual(end('1932, Anna Beispiel, Die Reise des Zuges, in: Gesammelte Schriften, Berlin (1978), page 255'),
                         ('Zuges, in: Gesammelte Schriften, Berlin (1978), page 255', True))
        # A credit inside the quotation the sentence opens with; a closing mark whose quotation began in the middle.
        self.assertEqual(end('„»Wenn die Kinder bei uns Bücher in die Hand nehmen, lesen sie.«“ (Anna Beispiel, Erzieherin)“'),
                         ('(Anna Beispiel, Erzieherin)“', False))
        self.assertIsNone(end('In dem Wort „Laubwerk“ ist „-werk“ ein Affixoid; es bedeutet hier „Menge von (Laub)“.'))
        self.assertIsNone(end('In dem Wort "Laubwerk" ist "-werk" ein Affixoid; es bedeutet hier "Menge von (Laub)".'))
        # Locators a reference line ends with: a verse, a page range; a long end with an act or a chapter.
        self.assertEqual(end('1534, Bible, tr. Anna Beispiel, Moses 5 1:12'), ('5 1:12', True))   # shown whole
        self.assertEqual(end('1922, Anna Beispiel, Die Reise des Zuges, Beispiel Verlag, pages 114–115'),
                         ('Zuges, Beispiel Verlag, pages 114–115', True))
        self.assertEqual(end('Wir warten hier am Bahnhof, folgt mir, Brüder! (Anna Beispiel, Die Reise des Zuges, Zweiter Akt, '
                             'z.n. Projekt Gutenberg)'),
                         ('(Anna Beispiel, Die Reise des Zuges, Zweiter Akt, z.n. Projekt Gutenberg)', False))
        # A reply in a dialogue; a long explanation, also with prices; an audio link; an unfinished clause; an
        # ordinary sentence.
        for text in ('„Kommst du heute Abend mit ins Kino?“ – „Nein, ich habe keine Zeit.“',
                     'Wir warten am Bahnhof. (Gemeint ist: Wir warten dort schon seit dem frühen Morgen, und der Zug '
                     'kommt erst am späten Abend, wenn überhaupt noch einer fährt.)',
                     'Mittwochs ist Saunatag für Frauen und Männer, der Eintritt beträgt 3,00 Euro bzw. 4,50 Euro. '
                     '(hier bezieht sich 3,00 Euro auf die Frauen und 4,50 Euro auf das zweite Wort Männer)',
                     'Wir warten heute noch lange auf den Bus … ( Audio⁽ᴵⁿᶠᵒ⁾)',
                     '„Das Warten auf den Bus wird dann als “Geduld“ bezeichnet, wenn bei:',
                     TEXT):
            self.assertIsNone(end(text), text)

    def test_names_a_source_and_reviewed_list(self):
        self.assertTrue(index.names_a_source('„Wir warten gern!“ (Anna Beispiel)'))
        self.assertTrue(index.names_a_source('Denn also hat Gott die Welt geliebt (Joh 3,16)'))
        self.assertTrue(index.names_a_source('„Ein Pfund Zucker und zwei Eier in die Schüssel“ [Quelle: Wikisource]'))
        self.assertFalse(index.names_a_source(TEXT))
        self.assertFalse(index.names_a_source('Wir warten heute noch lange auf den Bus … ( Audio)'))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'quotations.tsv'
            q, o = sentence_hash('Eins.'), sentence_hash('Zwei.')
            head = 'sha256\tverdict\tsigns\tnote\n'
            path.write_text(head + '%s\tquotation\tend,lines\tpoem\n%s\tordinary\t-\tread\n' % (q, o))
            self.assertEqual(index.read_quotations(path), {q})
            self.assertEqual(index.read_verdicts(path), {q: ('quotation', {'end', 'lines'}), o: ('ordinary', set())})
            for bad in ('%s\tquotation\t-\t\n' % q, '%s\tmaybe\t-\tx\n' % q, '%s\tquotation\t-\tx\n' % q[:16],
                        '%s\tquotation\tEnd\tx\n' % q, '%s\tquotation\tx\n' % q,
                        '%s\tquotation\t-\tx\n%s\tordinary\t-\ty\n' % (q, q),
                        '%s\tordinary\t-\tx\n%s\tquotation\t-\ty\n' % (q, q),
                        '%s\tordinary\t-\tx\n%s\tordinary\t-\ty\n' % (q, q)):
                path.write_text(head + bad)
                self.assertRaises(ValueError, index.read_quotations, path)

    def test_references(self):
        clean = index.clean_reference
        self.assertEqual(clean('Fehlender Parameter (Hilfe) Anna Beispiel: Die Reise. Abgerufen am 15. Februar 2022.'),
                         'Anna Beispiel: Die Reise. Abgerufen am 15. Februar 2022.')
        for placeholder in ('Fehlender Parameter (Hilfe) Abgerufen am 9. Juni 2015.', '', None,
                            'Fehlender Parameter (Hilfe) (URL, abgerufen am 9. Juni 2015)'):
            self.assertIsNone(clean(placeholder), placeholder)
        # Wiktionary's own first, else a recovered one; a correction by hand by the hash of the cleaned reference.
        own, fixed = 'Anna Beispiel: Die Reise. Wir warten heute. In: Zeitung.', 'Anna Beispiel: Die Reise. In: Zeitung.'
        fixes = {hashlib.sha256(own.encode()).hexdigest(): fixed}
        recovered = {sentence_hash(TEXT): 'Anna Beispiel, Ein Roman'}
        self.assertEqual(index.index_reference(['Fehlender Parameter (Hilfe) ' + own], TEXT, fixes, recovered), fixed)
        self.assertEqual(index.index_reference([None, 'Abgerufen am 1. Mai 2020.'], TEXT, fixes, recovered),
                         'Anna Beispiel, Ein Roman')
        self.assertIsNone(index.index_reference([None], 'Anders.', fixes, recovered))
        # The page's wikitext comes last; a correction can also say that a reference names nothing.
        wikitext = {sentence_hash('Anders.'): 'Anna Beispiel: Die Seite. https://example.org/, abgerufen am 1. Mai 2020.'}
        self.assertEqual(index.index_reference([None], 'Anders.', fixes, recovered, wikitext),
                         wikitext[sentence_hash('Anders.')])
        self.assertEqual(index.index_reference(['Ein Buch'], TEXT, fixes, recovered, wikitext), 'Ein Buch')
        self.assertIsNone(index.index_reference([own], TEXT, {hashlib.sha256(own.encode()).hexdigest(): None},
                                                recovered))
        # Editors' prompts, template diagnostics and search text go; a Bible locator stays.
        self.assertEqual(clean('(Can we date this quote?), Anna Beispiel, (Please provide the book title or journal '
                               'name):'), 'Anna Beispiel:')
        self.assertEqual(clean('Wort. DWDS, 7. Januar 2011 (HTML).Parameter „archiv-url“ darf ausschließlich mit '
                               'dem Parameter „archiv-datum“ zusammen verwendet werden. (Hilfe)'),
                         'Wort. DWDS, 7. Januar 2011 (HTML).')
        self.assertEqual(clean('Anna Beispiel: Ein Buch, S. 3 (https://books.google.de/books?id=X1&pg=PA3&dq=%22Wir'
                               '+warten%22&hl=de#v=onepage&q=Wir&f=false)'),
                         'Anna Beispiel: Ein Buch, S. 3 (https://books.google.de/books?id=X1&pg=PA3)')
        self.assertIsNone(clean('http://www.google.de/search?q=%22Wir+warten+heute%22&ie=utf-8'))
        self.assertEqual(clean('Ex 20,15'), 'Ex 20,15')
        # A removed sentence still in a reference, as a title or a quotation, is found word by word.
        finder = index.SentenceFinder([TEXT, 'Kurz.'])
        self.assertTrue(finder.spans('Anna Beispiel: „Wir warten heute am Bahnhof auf den Bus“. Roman.'))
        self.assertFalse(finder.spans('Anna Beispiel: Wir warten heute am Bahnhof. Roman. Kurz.'))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'reference-fixes.tsv'
            row = '%s\t%s\tread\n' % ('a' * 64, fixed)
            path.write_text('sha256\treference\tnote\n' + row)
            self.assertEqual(index.read_reference_fixes(path), {'a' * 64: fixed})
            self.assertEqual(index.read_reference_fixes(Path(tmp) / 'absent.tsv'), {})   # a build without private/
            for bad in (row + row, '%s\t%s\tread\n' % ('a' * 63, fixed),
                        '%s\tFehlender Parameter (Hilfe) Abgerufen am 1. Mai 2020.\tr\n' % ('a' * 64)):
                path.write_text('sha256\treference\tnote\n' + bad)
                self.assertRaises(ValueError, index.read_reference_fixes, path)

    def test_published(self):
        with tempfile.TemporaryDirectory() as tmp:
            releases, redactions = Path(tmp) / 'releases.tsv', Path(tmp) / 'redactions.tsv'
            db, first, second = 'a' * 64, 'b' * 64, 'c' * 64
            releases.write_text('release\tdb_sha256\tmanifest_sha256\n2026-12-11\t%s\t%s\n' % (db, first))
            redactions.write_text('release\tmanifest_sha256\tdate\n')
            self.assertEqual(index.published('2026-12-11', releases, redactions), {'db': db, 'now': first, 'all': {first}})
            self.assertIsNone(index.published('2026-12-12', releases, redactions))
            redactions.write_text('release\tmanifest_sha256\tdate\n2026-12-11\t%s\t2026-12-27\n' % second)
            self.assertEqual(index.published('2026-12-11', releases, redactions),
                             {'db': db, 'now': second, 'all': {first, second}})
            for bad in ('2026-12-12\t%s\t2026-12-27\n' % second, '2026-12-11\t%s\t2026-12-27\n' % first,
                        '2026-12-11\t%s\tsoon\n' % second):
                redactions.write_text('release\tmanifest_sha256\tdate\n' + bad)
                self.assertRaises(ValueError, index.published, '2026-12-11', releases, redactions)

    def test_shape_and_removal_tails(self):
        good = {'w': 'warten', 'p': 'verb', 'pg': {'de': ['warten']},
                'x': [{'s': 'Wir warten.', 'h': '0' * 16, 'f': ['de']}], 'gv': [{'pt': 'auf + A'}]}
        self.assertEqual(index.check_record_shape(good, 'entry 1'), (1, 1))
        self.assertEqual(index.check_record_shape({**good, 'xp': [['auf etwas warten', 7]]}, 'entry 1'), (1, 1))
        index.check_record({**good, 'xp': [['auf etwas warten', 7]]}, 'entry 1', ['auf etwas warten'],
                           {'auf etwas warten': 7})
        # Another homonym of the same words, or a link left out, is caught.
        for xp in ([['auf etwas warten', 8]], []):
            self.assertRaises(ValueError, index.check_record, {**good, 'xp': xp}, 'entry 1', ['auf etwas warten'],
                              {'auf etwas warten': 7})
        with closing(sqlite3.connect(':memory:')) as db:
            db.execute('CREATE TABLE entry (id INTEGER PRIMARY KEY, lemma TEXT, en TEXT, ru TEXT, freq_rank INTEGER)')
            db.executemany('INSERT INTO entry VALUES (?, ?, ?, ?, ?)',
                           [(1, 'was', None, None, 5), (2, 'was', 'what', None, None), (3, 'was', None, 'что', 9),
                            (4, 'wer', None, None, 1)])
            self.assertEqual(index.linked_entries(db), {'was': 3})
        for change in ({'x': [{'s': 'Wir warten.', 'h': '0' * 16, 'f': 'de'}]},     # f must be a list
                       {'pg': {'de': ['\ud800']}},                                  # a lone surrogate
                       {'x': [{'s': 'Wir warten.', 'h': '0' * 16, 'f': ['en']}]},    # a site without its pages
                       {'x': [{'s': 'Wir.', 'h': '0' * 16, 'f': ['de'], 'ej': True}]},
                       {'gv': [{'pt': 'auf + A', 's': 'Wir.'}]},
                       {'xp': [['gut', 2], ['\ud800', 3]]},                          # a link the page cannot make
                       {'xp': ['gut']}, {'xp': [['gut', 0]]}, {'xp': [['gut', True]]},
                       {'x': [{'s': 'Wir.', 'h': '0' * 16, 'f': ['de'], 'r': 'Abgerufen am 1. Mai 2020.'}]}):
            self.assertRaises(ValueError, index.check_record_shape, {**good, **change}, 'entry 1')
        removed = {**good, 'x': [{'removed': 1, 'h': '0' * 16}], 'gv': [{'removed': 1, 'h': '1' * 16}]}
        self.assertEqual(index.check_record_shape(removed, 'entry 1'), (1, 1))
        for item in ({'removed': True, 'h': '0' * 16}, {'removed': 1, 'h': '0' * 16, 's': 'Wir.'}):
            self.assertRaises(ValueError, index.check_record_shape, {**good, 'x': [item]}, 'entry 1')
        raw = json.dumps({'v': 1, 'e': {'1': good}}).encode()
        self.assertEqual(index.read_chunk(raw, 0)[1], (1, 1, 1))
        self.assertRaises(ValueError, index.read_chunk, raw, 1)                         # not its chunk
        nine = json.dumps({'v': 1, 'e': {str(1 + 226 * 500000): good}}).encode()      # more digits than the page reads
        self.assertRaises(ValueError, index.read_chunk, nine, 0)
        self.assertRaises(ValueError, index.read_chunk, raw.replace(b'"v": 1', b'"v": true'), 0)
        self.assertRaises(ValueError, index.read_chunk, raw.decode().encode('utf-16'), 0)
        h = sentence_hash(TEXT)
        index.check_removal_tails([TEXT], {sentence_hash('Anders.')})
        for removed in ({h}, {h[:16] + 'f' * 48}):       # still in the build; a mistyped tail
            with self.assertRaises(ValueError):
                index.check_removal_tails([TEXT], removed)

    def fixture(self):
        tmp = tempfile.TemporaryDirectory(dir=HERE)
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name) / 'dict-build'
        root.mkdir()
        for name in ('build_dict.py', 'sources_release.py', 'sources_index.py', 'apply_ai_data.py',
                     'apply_homonym_order.py', 'apply_frequent_norms.py'):
            shutil.copyfile(HERE / name, root / name)
        (root / 'homonym-order.tsv').write_text('lemma\tpos\n')
        (root / 'removed.tsv').write_text(HEADER)
        (root / 'quotations.tsv').write_text('sha256\tverdict\tsigns\tnote\n')
        (root / 'releases.tsv').write_text('release\tdb_sha256\tmanifest_sha256\n')
        (root / 'redactions.tsv').write_text('release\tmanifest_sha256\tdate\n')
        (root / 'ai').mkdir()
        (root / 'ai/government.tsv').write_text(
            'lemma\tpos\tarticle\tkey_forms\twikt_ru\twikt_en\tpattern\texample_de\texample_ru\texample_en\n'
            'warten\tverb\t\t\t\t\tauf + Akkusativ\t' + TEXT + '\tRU\tEN\n')
        private = root.parent / 'private/dict-build/ai'
        private.mkdir(parents=True)
        (private / 'examples-quotes.tsv').write_text('de\tru\ten\n')
        (private.parent / 'reference-fixes.tsv').write_text('sha256\treference\tnote\n')
        (private.parent / 'recovered-references.tsv').write_text('sha256\treference\tfrom\tnote\n')
        wikitext = root / 'raw/dewiktionary-dump/references.tsv'   # a release input: see wikitext_references.py
        wikitext.parent.mkdir(parents=True)
        wikitext.write_text('sha256\tpage\treference\n')
        for s in build.SOURCES:
            path = root / s['path']
            path.parent.mkdir(parents=True)
            if s['key'] == 'freq':
                path.write_text('warten 10\n')
                continue
            with gzip.open(path, 'wt', encoding='utf-8') as f:
                if s['key'] == 'dewikt':
                    examples = [{'text': t, 'ref': 'test'} for t in (TEXT, 'Zwei.', 'Drei.', 'Vier.')]
                    sense = {'glosses': ['warten'], 'examples': examples}
                    f.write(json.dumps({'word': 'warten', 'pos': 'verb', 'senses': [sense]}) + '\n')
        return root

    def cli(self, script, *args, error=None):
        proc = subprocess.run([sys.executable, '-I', script, *args], capture_output=True, text=True)
        if error is None:
            self.assertEqual(proc.returncode, 0, proc.stderr)
        else:
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn(error, proc.stderr)

    def test_quotation_review(self):
        root = self.fixture()
        for name in ('quotation_review.py', 'assemble.py'):
            shutil.copyfile(HERE / 'ai' / name, root / 'ai' / name)
        verse, lines, plain = '„Wir warten, bis die Nacht vergeht', 'Wir warten hier und schweigen still.', TEXT
        dumps = {'dewikt': {'word': 'warten', 'pos': 'verb', 'senses': [{'glosses': ['warten'], 'examples': [
                     {'text': plain}, {'text': verse, 'translation': 'und dann ziehen wir weiter.“'}]}]},
                 'enwikt': {'word': 'warten', 'pos': 'verb', 'senses': [{'glosses': ['to wait'], 'examples': [
                     {'text': 'Wir warten hier\nund schweigen still.', 'english': 'We wait here'}]}]}}
        for source in build.SOURCES:
            if source['key'] in dumps:
                with gzip.open(root / source['path'], 'wt', encoding='utf-8') as f:
                    f.write(json.dumps(dumps[source['key']]) + '\n')
        (root / 'ai/examples.tsv').write_text('de\tru\ten\n' + ''.join('%s\tRU\tEN\n' % t for t in (plain, verse, lines)))
        (root / 'ai/expressions.tsv').write_text('de\tru\ten\neiner warte auf den andern\tRU\t'
                                                 'wait for one another (Gal. 6:2)\n')
        (root / 'ai/government.tsv').write_text(
            'lemma\tpos\tarticle\tkey_forms\twikt_ru\twikt_en\tpattern\texample_de\texample_ru\texample_en\n')
        verdicts = root / 'quotations.tsv'

        def review(*rows, error=None):
            verdicts.write_text('sha256\tverdict\tsigns\tnote\n' + ''.join(
                '%s\t%s\t%s\tread\n' % (sentence_hash(t), v, signs) for t, v, signs in rows))
            proc = subprocess.run([sys.executable, '-I', root / 'ai/quotation_review.py'], capture_output=True, text=True)
            if error:
                self.assertNotEqual(proc.returncode, 0)
                self.assertIn(error, proc.stdout + proc.stderr)
            else:
                self.assertEqual(proc.returncode, 0, proc.stderr)
            return {line.split('\t')[3]: line.split('\t')[2] for line in proc.stdout.splitlines()}

        # A second line the extract keeps apart, an unclosed quotation, verse on several lines, a chapter and verse.
        self.assertEqual(review(), {verse: 'continued,open', lines: 'lines',
                                    'einer warte auf den andern': 'verse'})
        # A decided row comes back with a sign it did not show then, not with the ones it showed.
        found = review((lines, 'ordinary', '-'))
        self.assertEqual(found[lines], 'lines (decided ordinary with no sign)')
        self.assertNotIn(lines, review((lines, 'ordinary', 'lines')))
        # A public row that the list calls a quotation stops the run: the split is out of date.
        review(('einer warte auf den andern', 'quotation', 'verse'), error='QUOTATION ALREADY')

    def test_strict_build_and_removal(self):
        root = self.fixture()
        # The first example is a proverb of the entry too: a takedown removes it from both.
        with gzip.open(root / build.SOURCES[0]['path'], 'wt', encoding='utf-8') as f:
            examples = [{'text': t, 'ref': 'test'} for t in (TEXT, 'Zwei.', 'Drei.', 'Vier.')]
            f.write(json.dumps({'word': 'warten', 'pos': 'verb', 'proverbs': [{'word': TEXT}],
                                'senses': [{'glosses': ['warten'], 'examples': examples}]}) + '\n')
        command = (root / 'build_dict.py', '--release', RELEASE)
        self.cli(*command)
        with closing(sqlite3.connect(root / 'out' / 'dict.sqlite')) as conn:
            self.assertEqual(list(conn.execute('SELECT de FROM expression')), [(TEXT,)])
        out = root / 'out'
        db = out / 'dict.sqlite'
        before = file_sha256(db)
        inputs = json.loads((out / 'inputs.json').read_bytes())
        self.assertIn('private/dict-build/ai/examples-quotes.tsv', inputs['files'])
        record = json.loads((out / 'sources/000.json').read_bytes())['e']['1']
        self.assertEqual(record['gv'], [{'ai': 1, 'h': sentence_hash(TEXT)[:16], 'pt': 'auf + Akkusativ',
                                         's': build.opening(TEXT)}])
        self.assertEqual(record['x'][0]['r'], 'test')
        step = root / 'apply_frequent_norms.py'
        step.write_text('raise SystemExit(7)\n')
        self.cli(*command, error='non-zero exit status 7')
        self.assertEqual(file_sha256(db), before)
        shutil.copyfile(HERE / step.name, step)
        (root / 'removed.tsv').write_text(HEADER + sentence_hash(TEXT) + '\t2026-12-26\ttest\n')
        self.cli(*command)
        with closing(sqlite3.connect(db)) as conn:
            self.assertEqual(list(conn.execute('SELECT de FROM example ORDER BY ord')), [('Zwei.',), ('Drei.',), ('Vier.',)])
            self.assertEqual(list(conn.execute('SELECT * FROM government')), [])
            self.assertEqual(list(conn.execute('SELECT * FROM expression')), [])
        (root / build.SOURCES[0]['path']).unlink()
        self.cli(*command, error='missing release inputs')

    def test_packaging_and_redaction(self):
        root = self.fixture()
        # The second example cites a work whose title is the first: removing the first reports it.
        with gzip.open(root / build.SOURCES[0]['path'], 'wt', encoding='utf-8') as f:
            examples = [{'text': TEXT, 'ref': 'test'}, {'text': 'Zwei.', 'ref': 'Anna Beispiel: ' + TEXT + ' Roman.'},
                        {'text': 'Drei.', 'ref': 'test'}, {'text': 'Vier.', 'ref': 'test'}]
            f.write(json.dumps({'word': 'warten', 'pos': 'verb',
                                'senses': [{'glosses': ['warten'], 'examples': examples}]}) + '\n')
        out = root / 'out'
        db = out / 'dict.sqlite'
        tool = root / 'sources_release.py'
        command = (tool, '--db', db, '--sources', out / 'sources', '--out', out / 'a.zip')
        self.cli(root / 'build_dict.py')
        self.cli(*command, '--release', '2026-12-11', error='a development build')
        self.cli(root / 'build_dict.py', '--release', RELEASE)
        self.cli(*command, '--release', '2026-12-26', error='does not match')
        self.cli(*command, '--release', RELEASE)
        original = (out / 'a.zip').read_bytes()
        with zipfile.ZipFile(out / 'a.zip') as archive:
            first = hashlib.sha256(archive.read(RELEASE + '/manifest.json')).hexdigest()
        (root / 'releases.tsv').write_text('release\tdb_sha256\tmanifest_sha256\n%s\t%s\t%s\n'
                                           % (RELEASE, file_sha256(db), first))
        self.cli(*command, '--release', RELEASE)
        self.assertEqual(original, (out / 'a.zip').read_bytes())
        released = out / 'released.sqlite'
        shutil.copyfile(db, released)
        with closing(sqlite3.connect(db)) as conn:
            conn.execute("UPDATE example SET de = ? WHERE ord = 1", (TEXT + '!',))
            conn.commit()
        self.cli(*command, '--release', RELEASE, error='sentence hash differs')
        self.assertEqual(original, (out / 'a.zip').read_bytes())
        # The removal list is cumulative: a hash removed from an earlier release, absent here, is passed over.
        removed = root / 'removed.tsv'
        h = sentence_hash(TEXT)
        removed.write_text(HEADER + sentence_hash('Eine frühere Entfernung.') + '\t2026-12-20\ttest\n'
                           + h + '\t2026-12-26\ttest\n')
        self.cli(tool, '--redact', removed, '--db', db, '--from', out / 'a.zip', '--out', out / 'x.zip',
                 error='not the database of this release')
        db = released
        # A full hash whose first 16 digits match but whose tail is mistyped is refused against the database.
        typo = root / 'typo.tsv'
        typo.write_text(HEADER + h[:16] + '0' * 48 + '\t2026-12-26\ttest\n')
        self.cli(tool, '--redact', typo, '--db', db, '--from', out / 'a.zip', '--out', out / 'x.zip',
                 error='not the SHA-256')
        self.cli(tool, '--redact', removed, '--from', out / 'a.zip', '--out', out / 'x.zip', error='requires')
        redact = (tool, '--redact', removed, '--db', db, '--titles-checked', '--from')
        self.cli(tool, '--redact', removed, '--db', db, '--from', out / 'a.zip', '--out', out / 'b.zip',
                 error='still hold a removed sentence')
        self.cli(*redact, out / 'a.zip', '--out', out / 'b.zip')
        self.cli(tool, '--redact', removed, '--replay', '--from', out / 'a.zip', '--out', out / 'r.zip')
        self.assertEqual((out / 'b.zip').read_bytes(), (out / 'r.zip').read_bytes())
        # Only the archive approved now leads to a redaction to approve: not one never approved, as an unchecked
        # replay with a mistyped tail would be.
        self.cli(tool, '--redact', typo, '--replay', '--from', out / 'a.zip', '--out', out / 't.zip')
        self.cli(*redact, out / 't.zip', '--out', out / 'c.zip', error='approved now')
        self.cli(*redact, out / 'b.zip', '--out', out / 'c.zip', error='approved now')
        with zipfile.ZipFile(out / 'b.zip') as archive:
            second = hashlib.sha256(archive.read(RELEASE + '/manifest.json')).hexdigest()
        (root / 'redactions.tsv').write_text('release\tmanifest_sha256\tdate\n%s\t%s\t2026-12-27\n' % (RELEASE, second))
        self.cli(*redact, out / 'a.zip', '--out', out / 'c.zip', error='approved now')
        self.cli(*redact, out / 'b.zip', '--out', out / 'c.zip', error='nothing new')
        self.assertFalse((out / 'c.zip').exists())
        with zipfile.ZipFile(out / 'b.zip') as archive:
            manifest = json.loads(archive.read(RELEASE + '/manifest.json'))
            self.assertEqual(manifest['redactions'], [h])
            record = json.loads(archive.read(RELEASE + '/000.json'))['e']['1']
            for key in ('x', 'gv'):
                self.assertEqual(record[key][0], {'removed': 1, 'h': h[:16]})


if __name__ == '__main__':
    unittest.main()
