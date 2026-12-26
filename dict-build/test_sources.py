"""Offline regression tests. Run with /usr/bin/python3 -I dict-build/test_sources.py."""
import collections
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
from unittest import mock
import zipfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import build_dict as build
import sources_index as index
import sources_release as release
import wikitext_references as wikitext
from sources_index import file_sha256, sentence_hash
from wikitext_templates import Expander, Unknown

RELEASE = '2026-12-26.2'
TEXT = 'Wir warten heute am Bahnhof auf den Bus.'
HEADER = 'sha256\tdate\treason\n'
# Invented templates that work as the reference templates of the German Wiktionary do.
TEMPLATES = {
    # A book. A value of "#if" loses the spaces around it, so the template writes a space as a character.
    'Vorlage:Buch': "{{#if:{{{Autor|}}}|{{{Autor}}}:&#32;}}''{{{Titel}}}''."
                    "{{#if:{{{Herausgeber|}}}|&#32;Herausgegeben von {{{Herausgeber}}}.}}"
                    "{{#if:{{{Übersetzer|}}}|&#32;Übersetzt von {{{Übersetzer}}}.}}"
                    "{{#if:{{{Ort|}}}|&#32;{{{Ort}}}}}{{#if:{{{Jahr|}}}|&#32;{{{Jahr}}}}}"
                    "{{#if:{{{ISBN|}}}|, {{#isbn:{{{ISBN}}}}}}}{{#if:{{{Seiten|}}}|, Seite {{{Seiten}}}}}"
                    "{{#if:{{{Online|}}}|&#32;({{{Online}}})}}.<noinclude>[[Kategorie:Vorlage]]</noinclude>",
    'Vorlage:Lit': '#WEITERLEITUNG [[Vorlage:Buch]]',
    # A periodical: the title of the article under a name of its own, the issue and the page.
    'Vorlage:Per-Blatt': "{{#if:{{{Autor|}}}|{{{Autor}}}:&#32;}}''{{{Titel-P|{{{Titel|}}}}}}.'' In: ''Das Blatt''."
                         "{{#if:{{{Nummer|}}}|&#32;Nummer {{{Nummer}}},}} {{{Tag|}}}. {{{Monat|}}} {{{Jahr|}}}"
                         "{{#if:{{{Seiten|}}}|, Seite {{{Seiten}}}}}.",
    # A reference work: the first value chooses the part of the work, the article comes after it.
    'Vorlage:Ref-Lexikon': "{{#switch: {{{1|}}}\n | Bild | Bildwörterbuch = Bildwörterbuch\n | Natur = Naturlexikon\n"
                           " | #default = Lexikon\n}} „[https://lexikon.example/"
                           "{{#switch:{{{1|}}}|Bild|Bildwörterbuch=bild|#default=artikel}}/"
                           "{{urlencode:{{{2|{{PAGENAME}}}}}|WIKI}} {{{3|{{{2|{{PAGENAME}}}}}}}}]“",
    'Vorlage:GBS': '[https://books.example/books?id={{{1}}}{{#if:{{{2|}}}|&pg={{{2}}}}} Buchsuche]',
    'Vorlage:Wikipedia': "[[w:{{{1|{{PAGENAME}}}}}|Wikipedia-Artikel „{{{1|{{PAGENAME}}}}}“]]"
                         "{{#if:{{{oldid|}}}|&#32;([[w:Spezial:Permanenter Link/{{{oldid}}}|Stabilversion]])}}",
    'Vorlage:Pflicht': '{{#if:{{{Titel|}}}|{{{Titel}}}|<span class="error">Fehlender Parameter</span>}}',
    'Vorlage:Modul': '{{#invoke:Fremd|zeige|{{{1|}}}}}',
    'Vorlage:Kreis': '{{Kreis}}',
    'Vorlage:Stellen': '[{{{1}}}][{{{x}}}][{{{y|leer}}}][{{{z}}}]',
    'Vorlage:L': '{{{2|{{{1}}}}}}',
}
# A page as the German Wiktionary writes one: the examples of the German section, to the next heading.
PAGE = '''== warten ({{Sprache|Deutsch}}) ==
=== {{Wortart|Verb|Deutsch}} ===

{{Bedeutungen}}
:[1] eine Zeit verbringen<ref>Ein Wörterbuch</ref>

{{Beispiele}}\t <!-- neu
geordnet -->
:[1] „Wir warten heute.“<ref name="Reise 1">{{Buch
|Autor=Anna Beispiel
|Titel=Die Reise
}}</ref>
:[1] „Wir warten morgen.“<ref name = 'Reise 1' />
{{Beispiele fehlen|spr=de}}
:[1] Das Wort<ref>Eine Anmerkung</ref> steht hier.<ref>Ein Buch</ref>
:[1] Das Wort<ref>Eine Anmerkung</ref> steht dort.
:[1] „Wir warten immer.“<ref>Ein Buch</ref> <ref>Ein Heft.</ref>
:[1] „Wir warten, {{L|dass|daß}} es regnet.“<ref name=Heft>Ein Heft</ref>
:[1] Wir warten ohne Quelle.

{{Wortbildungen}}
:[1] [[abwarten]]<ref>Ein Wörterbuch</ref>

== warten ({{Sprache|Englisch}}) ==
{{Beispiele}}
:[1] We wait.<ref>A Book</ref>
'''
# Verse: the reference stands after the last line of the quotation.
VERSE = '''== Lied ({{Sprache|Deutsch}}) ==
{{Beispiele}}
:[1] „Wir warten am Morgen,
::wir warten am Abend.“<ref>Anna Beispiel: Das Lied</ref>
:[1] Ein Satz ohne Quelle.
:[2] „Wer wartet, der singt.“<ref>Ein Buch</ref>
:[2] Ein Vers:
::„Wir warten im Garten
::und warten im Haus.“<ref>Ein Heft</ref>
::Ein Nachsatz.<ref>Eine Anmerkung</ref>
:[3] Ein Satz davor.
:[3] „Der nächste Satz.“<ref>Ein Blatt</ref>
'''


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

    def test_sense(self):
        short, joined = index.short_sense, index.joined_sense
        # A short sense stays whole, also one of exactly the length the index allows.
        exact = ('ab ' * 40)[:-1] + 'c'
        self.assertEqual(len(exact), index.SENSE_LENGTH)
        for text in ('eine Zeit an einem Ort bleiben; auch: etwas erwarten', exact):
            self.assertEqual(short(text), text)
        # A long one ends where its first clause ends, before a semicolon.
        tail = ', ohne zu wissen, wann er kommt oder ob es überhaupt eintritt, und dabei ruhig bleiben'
        clause = 'eine Zeit an einem Ort bleiben, bis jemand kommt oder etwas geschieht'
        self.assertEqual(short(clause + '; auch: jemanden oder etwas erwarten' + tail), clause + '…')
        # A clause that says too little is not the end: the next one is.
        self.assertEqual(short('bleiben; ' + clause + '; auch: etwas erwarten' + tail), 'bleiben; ' + clause + '…')
        # A semicolon inside brackets ends no clause. Then the last whole word that fits, never a piece of one, and
        # no comma, stop, opened bracket or dash before the "…".
        self.assertEqual(short('eine Zeit an einem Ort bleiben (zum Beispiel am Bahnhof; auch an einer Haltestelle), bis '
                               'jemand kommt oder etwas geschieht, worauf man gehofft oder womit man gerechnet hat'),
                         'eine Zeit an einem Ort bleiben (zum Beispiel am Bahnhof; auch an einer Haltestelle), bis '
                         'jemand kommt oder etwas…')
        for last, kept in (('geschieht,', 'geschieht'), ('geschieht.', 'geschieht'), ('geschieht –', 'geschieht'),
                           ('geschieht -', 'geschieht'), ('Bus-', 'Bus-'), ('usw. …,', 'usw'), ('(„', '')):
            head = 'ab ' * ((116 - len(last)) // 3)   # `last` is the last word that fits
            self.assertEqual(short(head + last + ' ' + 'x' * 30), (head + kept).rstrip() + '…', last)
        for text in (clause + tail + tail, 'ожидать кого-либо или чего-либо в течение некоторого времени, не зная, '
                     'когда он придёт или когда это наконец произойдёт, и оставаться при этом спокойным'):
            cut = short(text)
            self.assertTrue(len(cut) <= index.SENSE_LENGTH and cut.endswith('…') and text.startswith(cut[:-1]), cut)
            self.assertEqual(text[len(cut) - 1], ' ', cut)   # the next character of the sense: a word ended there
        self.assertIsNone(short('w' * 130))   # one word too long to keep any of it
        # A label and its gloss: the mark that ends the label does not stand before the colon that joins them.
        self.assertEqual(joined(['Als Hilfsverb:', 'eine Zeit verbringen']), 'Als Hilfsverb: eine Zeit verbringen')
        self.assertEqual(joined(['Used for emphasis.', 'To wait']), 'Used for emphasis: To wait')
        self.assertEqual(joined(['zusätzlich vorhanden ist;', 'noch einmal']), 'zusätzlich vorhanden ist: noch einmal')
        self.assertEqual(joined(['von Zügen usw.', 'halten']), 'von Zügen usw.: halten')   # an abbreviation's stop
        self.assertEqual(joined(['bildlich', 'von Zügen', 'halten']), 'bildlich: von Zügen: halten')
        self.assertEqual(joined(['eine Zeit verbringen']), 'eine Zeit verbringen')
        # The index takes the joined text; the sense of the dictionary stays as the build has always written it.
        entry = {'word': 'warten', 'senses': [{'glosses': ['Als Hilfsverb:', 'eine Zeit verbringen'],
                                               'examples': [{'text': TEXT}]}]}
        for extract, lang in ((build.extract_de, 'de'), (build.extract_en, 'en')):
            if lang == 'en':
                entry['senses'][0]['examples'][0]['translation'] = 'We wait.'
            sense = extract(entry, 'warten', 'verb', set())['senses'][0]
            self.assertEqual(sense[lang], 'Als Hilfsverb:: eine Zeit verbringen')
            self.assertEqual(sense['ex'][0].source.gloss, 'Als Hilfsverb: eine Zeit verbringen')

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

        def source(ref, lang='de', page='warten', text=None):
            return build.Source(lang, page, 'gloss', ref, text)

        def reference(sources, text=TEXT, wikitext=None, fixes=fixes):
            return index.index_reference(sources, text, fixes, recovered, wikitext)

        self.assertEqual(reference([source(own)]), fixed)
        self.assertEqual(reference([source(None), source('Abgerufen am 1. Mai 2020.')]), 'Anna Beispiel, Ein Roman')
        self.assertIsNone(reference([source(None)], 'Anders.'))
        self.assertIsNone(reference([source(own)], fixes={hashlib.sha256(own.encode()).hexdigest(): None}))
        # What the extract keeps of a template it could not fill is a piece, an author or a page, and is not shown:
        # another Wiktionary's whole reference, a recovered one or the page's wikitext gives the reference.
        damaged = 'Fehlender Parameter (Hilfe) Anna Beispiel: In: Zeitung. Abgerufen am 1. Mai 2020.'
        self.assertTrue(index.is_damaged(damaged))
        self.assertFalse(index.is_damaged('Anna Beispiel: Die Reise. In: Zeitung.'))
        self.assertIsNone(reference([source(damaged)], 'Anders.'))
        self.assertEqual(reference([source(damaged), source('Ein Buch', 'en')], 'Anders.'), 'Ein Buch')
        self.assertEqual(reference([source(damaged)]), 'Anna Beispiel, Ein Roman')
        # The page's wikitext comes last, and only for the page the sentence stands on, by the words of that page:
        # the dictionary may show the sentence as another Wiktionary writes it.
        whole = 'Anna Beispiel: Die Seite. In: Zeitung. Abgerufen am 1. Mai 2020. https://example.org/'
        wikitext = {('warten', sentence_hash('„Anders.“')): whole}
        there = source(damaged, text='„Anders.“')
        self.assertEqual(reference([source(None, 'en'), there], 'Anders.', wikitext), whole)
        self.assertIsNone(reference([source(damaged, page='Bahnhof', text='„Anders.“')], 'Anders.', wikitext))
        self.assertIsNone(reference([source(None, 'en', text='„Anders.“')], 'Anders.', wikitext))
        self.assertEqual(reference([source('Ein Buch', text='„Anders.“')], 'Anders.', wikitext), 'Ein Buch')
        self.assertIsNone(reference([there], 'Anders.', wikitext, {hashlib.sha256(whole.encode()).hexdigest(): None}))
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
        # An address keeps what finds the page: no search words, no trace of the reader, no session of a forum.
        self.assertEqual(clean('Ein Buch. https://www.google.de/books/edition/Ein_Buch/abcDEF123456?hl=de&gbpv=1&dq='
                               '%22Wir+warten%22&pg=PA103&printsec=frontcover, abgerufen am 1. Mai 2020.'),
                         'Ein Buch. https://www.google.de/books/edition/Ein_Buch/abcDEF123456?gbpv=1&pg=PA103, '
                         'abgerufen am 1. Mai 2020.')
        self.assertEqual(clean('Wer wartet? https://https://example.org/a?utm_source=x&id=5&fbclid=AbC-1_2.'),
                         'Wer wartet? https://example.org/a?id=5.')
        self.assertEqual(clean('Forum (http://example.org/t.php?p=7&sid=0123456789abcdef0123456789abcdef)'),
                         'Forum (http://example.org/t.php?p=7)')
        self.assertEqual(clean('Ein Text. https://example.org/a?sid=12#utm_source'),
                         'Ein Text. https://example.org/a?sid=12#utm_source')   # a number of the page, a fragment
        self.assertEqual(clean('Ein Text. https://example.org/a.html;jsessionid=0A1B2C3D4E5F.node01?id=5#top'),
                         'Ein Text. https://example.org/a.html?id=5#top')
        self.assertEqual(clean('Ein Text. https://example.org/b/;EXAMPLEJSESSIONID=aB3-x!-12 (abgerufen am 1. Mai '
                               '2020)'), 'Ein Text. https://example.org/b/ (abgerufen am 1. Mai 2020)')
        self.assertEqual(clean('Ein Text. https://example.org/index.php?PHPSESSID=abrq81cssp72umka&na=1,4'),
                         'Ein Text. https://example.org/index.php?na=1,4')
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

    def test_reference_lines_and_wikitext_lists(self):
        # A reference line the rule does not see, a title in quotation marks, is given whole once it is listed.
        line = '2015, Anna Beispiel, „Die Reise des Zuges“, Urteil vom 1. 2. 2015 - I ZR 1/15'
        self.assertIsNone(index.sentence_end(line))
        with mock.patch.object(index, 'read_reference_lines', return_value=frozenset({sentence_hash(line)})):
            self.assertEqual(index.sentence_end(line), ('Zuges“, Urteil vom 1. 2. 2015 - I ZR 1/15', True))
            self.assertIsNone(index.sentence_end(TEXT))
        self.assertTrue(index.read_reference_lines())   # the list of this repository reads
        a, b = sentence_hash('Eins.'), sentence_hash('Zwei.')
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'reference-lines.tsv'
            path.write_text('sha256\tnote\n%s\tread: a file number\n' % a)
            self.assertEqual(index.read_reference_lines(path), {a})
            for n, bad in enumerate(('%s\tread\n%s\tread\n' % (a, a), '%s\t\n' % a, '%s\tread\n' % a[:16],
                                     '%s\tread\tmore\n' % a)):
                path = Path(tmp) / ('bad%d.tsv' % n)   # the reading is remembered by its path
                path.write_text('sha256\tnote\n' + bad)
                self.assertRaises(ValueError, index.read_reference_lines, path)
            # The list of wikitext_references.py: a sentence of a page once, the same sentence on two pages with a
            # reference each, "-" where the page cites a source that could not be written.
            path = Path(tmp) / 'references.tsv'
            head = 'sha256\tpage\treference\n'
            path.write_text(head + '%s\tBahnhof\tEin Heft\n%s\twarten\tEin Buch\n%s\twarten\t-\n' % (a, a, b))
            self.assertEqual(index.read_wikitext_references(path), {('Bahnhof', a): 'Ein Heft', ('warten', a): 'Ein Buch'})
            self.assertEqual(index.read_wikitext_citations(path), {a, b})
            for bad in ('%s\twarten\tEin Buch\n%s\twarten\t-\n' % (a, a), '%s\twarten\n' % a,
                        '%s\twarten\tEin Buch\n' % a[:16], '%s\twarten\tAbgerufen am 1. Mai 2020.\n' % a,
                        '%s\twarten\tEin Buch. https://example.org/a?utm_source=x\n' % a):
                path.write_text(head + bad)
                self.assertRaises(ValueError, index.read_wikitext_references, path)
                self.assertRaises(ValueError, index.read_wikitext_citations, path)
            self.assertEqual(index.read_wikitext_references(Path(tmp) / 'absent.tsv'), {})
            self.assertEqual(index.read_wikitext_citations(Path(tmp) / 'absent.tsv'), set())

    def test_templates(self):
        expander, unknown = Expander(TEMPLATES), collections.Counter()

        def expand(text):
            return expander.expand(text, 'warten')

        def ref(text):
            return wikitext.reference(text, 'warten', expander, unknown)

        # A field is shown under the name the template gives it, in its case: "autor" and "seiten" are nothing to it.
        self.assertEqual(ref('{{Buch|Autor=Anna Beispiel|Titel=Die Reise|Ort=Berlin|Jahr=2001|Seiten=12}}'),
                         'Anna Beispiel: Die Reise. Berlin 2001, Seite 12.')
        self.assertEqual(ref('{{Buch|autor=Anna Beispiel|Titel=Die Reise|Ort=Berlin|Jahr=2001|seiten=12}}'),
                         'Die Reise. Berlin 2001.')
        # Through a redirect: the editor, the translator, the number of the book as the page shows it; a link that
        # another template makes inside a field shows its text, and its address follows the reference.
        self.assertEqual(ref('{{Lit|Autor=Anna Beispiel|Titel=Die Reise|Herausgeber=Bert Muster|Übersetzer=Carla Probe|'
                             'Ort=Berlin|Jahr=2001|ISBN=978-3-00-000000-0|Seiten=12|Online={{GBS|abcDEF|PA12}}}}'),
                         'Anna Beispiel: Die Reise. Herausgegeben von Bert Muster. Übersetzt von Carla Probe. Berlin '
                         '2001, ISBN 978-3-00-000000-0, Seite 12 (Buchsuche). '
                         'https://books.example/books?id=abcDEF&pg=PA12')
        # A periodical: the title under the template's own name for it, the issue, the page; a title that ends with
        # its own mark gets no stop after it.
        self.assertEqual(ref('{{Per-Blatt|Autor=Anna Beispiel|Titel-P=Die Reise|Nummer=7|Tag=1|Monat=Mai|Jahr=2020|'
                             'Seiten=3}}'), 'Anna Beispiel: Die Reise. In: Das Blatt. Nummer 7, 1. Mai 2020, Seite 3.')
        self.assertEqual(ref('{{Per-Blatt|Titel=Wer wartet?|Tag=1|Monat=Mai|Jahr=2020}}'),
                         'Wer wartet? In: Das Blatt. 1. Mai 2020.')
        # A reference work: the first value chooses the part of the work and is no title; the article is the next
        # value, or the page the reference stands on.
        self.assertEqual(ref('{{Ref-Lexikon|Bild|Die Reise}}'),
                         'Bildwörterbuch „Die Reise“ https://lexikon.example/bild/Die_Reise')
        self.assertEqual(ref('{{Ref-Lexikon|Natur|Reise|Die Reise}}'),
                         'Naturlexikon „Die Reise“ https://lexikon.example/artikel/Reise')
        self.assertEqual(ref('{{Ref-Lexikon}}'), 'Lexikon „warten“ https://lexikon.example/artikel/warten')
        # One version of a page of a sister project is its address; without it the link is only its text.
        self.assertEqual(ref('{{Wikipedia|Bahnhof|oldid=123}}'), 'Wikipedia-Artikel „Bahnhof“ (Stabilversion) '
                         'https://de.wikipedia.org/wiki/Spezial:Permanenter_Link/123')
        self.assertEqual(ref('{{Wikipedia}}'), 'Wikipedia-Artikel „warten“')
        # The words around a function stay; braces that open no template and what <nowiki> keeps are text.
        self.assertEqual(ref('Anna Beispiel: Ein Buch, Kapitel 1, {{#isbn:978-3-00-000000-0}}'),
                         'Anna Beispiel: Ein Buch, Kapitel 1, ISBN 978-3-00-000000-0')
        self.assertEqual(ref('Anna Beispiel: Ein Buch: {P wie Probe}, Berlin 2001'),
                         'Anna Beispiel: Ein Buch: {P wie Probe}, Berlin 2001')
        self.assertEqual(ref('Anna Beispiel: <nowiki>{{Ein Buch}}</nowiki>, Berlin 2001'),
                         'Anna Beispiel: {{Ein Buch}}, Berlin 2001')
        # The address of a link with a text follows the reference, cleaned as every address is.
        self.assertEqual(ref("Anna Beispiel: ''Ein Buch''. Berlin 2001, [http://example.org/buch?utm_source=x&id=5 "
                             "Seite 5]."), 'Anna Beispiel: Ein Buch. Berlin 2001, Seite 5. http://example.org/buch?id=5')
        # What this reading does not know, a module, a template, and what the page itself prints as an error give
        # no reference: the words left around it would read as the whole.
        for text in ('{{Modul|x}}', 'Anna Beispiel: {{Fremd|Ein Buch}}, Berlin 2001', '{{Pflicht}}'):
            self.assertIsNone(ref(text), text)
        self.assertEqual(unknown, {'#invoke:Fremd|zeige': 1, 'Fremd': 1, '(an error on the page)': 1})
        self.assertEqual(ref('{{Pflicht|Titel=Ein Buch}}'), 'Ein Buch')
        self.assertRaises(Unknown, expand, '{{Kreis}}')   # a template that calls itself
        # The language itself. A value by its place keeps its spaces, one by its name does not; a parameter nobody
        # gave stays as written; a "|" inside a link splits nothing.
        self.assertEqual(expand('{{Stellen| a |x= b |z=[[c|d]]}}'), '[ a ][b][leer][[[c|d]]]')
        self.assertEqual(expand('{{Stellen|1}}'), '[1][{{{x}}}][leer][{{{z}}}]')
        self.assertEqual(expand('{{#ifeq: 01 | 1 | gleich | anders }}{{#ifeq: a | A | gleich | anders }}'),
                         'gleichanders')
        self.assertEqual(expand('{{#switch: b | a | b = AB | c = C | #default = D }}{{#switch: x | a = A | D }}'
                                '{{#switch: x | a = A }}'), 'ABD')
        self.assertEqual(expand('{{#expr: 2 + 3 * 4 }} {{#iferror: {{#expr: abc }} | Fehler | gut }} '
                                '{{#ifexpr: 2 > 1 | ja | nein }}'), '14 Fehler ja')
        self.assertEqual(expand('{{ucfirst:reise}} {{padleft:7|3}} {{urlencode:Die Reise}} {{PAGENAME}}'),
                         'Reise 007 Die+Reise warten')

    def test_example_lines(self):
        expander = Expander(TEMPLATES)
        lines = list(wikitext.example_lines(PAGE))
        book = '{{Buch |Autor=Anna Beispiel |Titel=Die Reise }}'   # a reference over several lines is one piece
        # The examples begin after "{{Beispiele}}", whatever follows it on its line, run past a template with
        # values and end at the next heading; only the German section is read. A reference is given by its name
        # where it is repeated. After the sentence every reference counts; where none stands there, the last one
        # of the line, as the extract takes it.
        self.assertEqual([(wikitext.sentence(t, 'warten', expander), refs) for t, refs in lines],
                         [('„Wir warten heute.“', [book]), ('„Wir warten morgen.“', [book]),
                          ('Das Wort steht hier.', ['Ein Buch']), ('Das Wort steht dort.', ['Eine Anmerkung']),
                          ('„Wir warten immer.“', ['Ein Buch', 'Ein Heft.']),
                          ('„Wir warten, daß es regnet.“', ['Ein Heft'])])
        # A quotation of several lines, verse or a dialogue, has its reference after its last line: the first
        # line, which is the sentence of the extract, takes it from the first deeper line that ends with one. A
        # line with the number of a sense begins another example, and its reference is its own.
        self.assertEqual([(wikitext.sentence(t, 'Lied', expander), refs) for t, refs in wikitext.example_lines(VERSE)],
                         [('„Wir warten am Morgen,', ['Anna Beispiel: Das Lied']),
                          ('wir warten am Abend.“', ['Anna Beispiel: Das Lied']),
                          ('„Wer wartet, der singt.“', ['Ein Buch']), ('Ein Vers:', ['Ein Heft']),
                          ('und warten im Haus.“', ['Ein Heft']), ('Ein Nachsatz.', ['Eine Anmerkung']),
                          ('„Der nächste Satz.“', ['Ein Blatt'])])
        self.assertEqual(wikitext.sentence('Wir {{Fremd|warten}} hier.', 'warten', expander), 'Wir hier.')
        # A character reference counts with its semicolon only: a parameter of an address is none.
        self.assertEqual(wikitext.page_text('Ein Blatt&nbsp;3 &amp; 4. [https://example.org/a?id=5&amp;param=x&region=y'
                                            '&sect=2 URL] [//example.org/b?c=1&para=2 Ein Heft]'),
                         ('Ein Blatt 3 & 4. https://example.org/a?id=5&param=x&region=y&sect=2 Ein Heft',
                          ['https://example.org/b?c=1&para=2']))
        # The apostrophes of italic and bold go as MediaWiki reads them: one that belongs to the title stays.
        for marked, shown in (("''Die Reise'' und '''das Heft'''", 'Die Reise und das Heft'),
                              ("'''s Lied''", "'s Lied"), ("''Annas Reise'''", "Annas Reise'"), ("L'''Heft''", "L'Heft"),
                              ("''''Die Reise''''", "'Die Reise'"), ("'''''Die Reise'''''", 'Die Reise'),
                              ("Annas' Reise", "Annas' Reise")):
            self.assertEqual(wikitext.plain(marked), shown)
        self.assertEqual(wikitext.several(['Ein Buch', 'Ein Heft.', 'Ein Blatt']), 'Ein Buch; Ein Heft. Ein Blatt')

        def matched(lines, *sentences):
            return list(wikitext.matched(lines, sentences, 'warten', expander))

        # A line is a sentence of the extract when both have the same words, whatever the marks.
        self.assertEqual(matched(lines, '„Wir warten heute.“', 'Wir warten, daß es regnet!', 'Wir warten nie.'),
                         [('„Wir warten heute.“', [book]), ('Wir warten, daß es regnet!', ['Ein Heft'])])
        # Given twice with other marks, each line is its own sentence; a sentence that is neither takes both, and
        # the list then keeps the first.
        twice = [('„Wir warten heute.“', ['A']), ('Wir warten heute!', ['B'])]
        self.assertEqual(matched(twice, '„Wir warten heute.“', 'Wir warten heute!'),
                         [('„Wir warten heute.“', ['A']), ('Wir warten heute!', ['B'])])
        self.assertEqual(matched(twice, 'Wir warten heute?'), [('Wir warten heute?', ['A']), ('Wir warten heute?', ['B'])])
        # Nearly the same words: the extract writes a formula with other characters. Only where no second line
        # comes close.
        water = 'Das Wasser ist H₂O und bleibt es auch in dieser Stadt.'
        near = [('Das Wasser ist H<sub>2</sub>O und bleibt es auch in dieser Stadt.', ['A']),
                ('Ein ganz anderer Satz steht hier.', ['B'])]
        self.assertEqual(matched(near, water, 'Noch ein Satz, den die Seite nicht hat.'), [(water, ['A'])])
        self.assertEqual(matched(near + [('Das Wasser ist H<sub>2</sub>O und bleibt es auch in jener Stadt.', ['C'])],
                                 water), [])
        # The list: every source of a line or none. One that cannot be written leaves "-", and the sentence is
        # still known to be cited. A second line with the words of a sentence and another source changes nothing.
        lines += [('Wir warten lange.', ['Ein Buch', '{{Modul}}']), ('Wir warten kurz.', ['{{Fremd}}']),
                  ('Wir warten heute!', ['Ein Heft'])]
        wanted = {'„Wir warten heute.“', '„Wir warten immer.“', 'Wir warten lange.', 'Wir warten kurz.'}
        rows, unknown, counts = wikitext.render({'warten': lines}, {'warten': wanted}, expander)
        self.assertEqual(rows, {(sentence_hash('„Wir warten heute.“'), 'warten'): 'Anna Beispiel: Die Reise.',
                                (sentence_hash('„Wir warten immer.“'), 'warten'): 'Ein Buch; Ein Heft.',
                                (sentence_hash('Wir warten lange.'), 'warten'): '-',
                                (sentence_hash('Wir warten kurz.'), 'warten'): '-'})
        self.assertEqual(unknown, {'#invoke:Fremd|zeige': 1, 'Fremd': 1})
        self.assertEqual(counts, {'rendered': 2, 'left out': 2,
                                  'given twice on a page with another reference, the first taken': 1})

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
        (root / 'reference-lines.tsv').write_text('sha256\tnote\n')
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
        return proc.stderr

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
        # So does a sentence that the page gives a source the extract lost: the list of wikitext_references.py
        # names it, also where the reference could not be written.
        (root / 'raw/dewiktionary-dump/references.tsv').write_text(
            'sha256\tpage\treference\n%s\twarten\t-\n' % sentence_hash(plain))
        self.assertEqual(review(error='QUOTATION ALREADY'), {plain: 'QUOTATION ALREADY'})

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
            # The database names the sources index of its release: the archive published with it.
            meta = dict(conn.execute('SELECT key, value FROM meta'))
            self.assertEqual(meta['sources_url'], 'https://github.com/in4lio/dict.ki/releases/download/dictionary-%s/'
                             'dict-sources-%s.zip' % (RELEASE, RELEASE))
            self.assertIn('the archive at meta.sources_url', meta['attribution'])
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
        # The second example cites a work whose title is the first: removing the first reports it. The first is a
        # saying of the entry and a headword too, which a redaction leaves and names.
        with gzip.open(root / build.SOURCES[0]['path'], 'wt', encoding='utf-8') as f:
            examples = [{'text': TEXT, 'ref': 'test'}, {'text': 'Zwei.', 'ref': 'Anna Beispiel: ' + TEXT + ' Roman.'},
                        {'text': 'Drei.', 'ref': 'test'}, {'text': 'Vier.', 'ref': 'test'}]
            f.write(json.dumps({'word': 'warten', 'pos': 'verb', 'proverbs': [{'word': TEXT}],
                                'senses': [{'glosses': ['warten'], 'examples': examples}]}) + '\n')
            f.write(json.dumps({'word': TEXT.rstrip('.'), 'pos': 'phrase', 'senses': [{'glosses': ['ein Satz']}]}) + '\n')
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
        said = self.cli(*redact, out / 'a.zip', '--out', out / 'b.zip')
        for where in ('entry 1, an expression: ' + TEXT, 'entry 2, its headword: ' + TEXT.rstrip('.')):
            self.assertIn('the dictionary still shows a removed sentence: ' + where, said)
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
