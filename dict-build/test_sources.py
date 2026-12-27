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
import apply_ai_data
import build_dict as build
import release_ledger as ledger
import sources_index as index
import sources_release as release
import wikitext_references as wikitext
from sources_index import file_sha256, sentence_hash
from wikitext_templates import Expander, Unknown

RELEASE = '2026-12-26.2'
TEXT = 'Wir warten heute am Bahnhof auf den Bus.'
HEADER = 'sha256\tdate\treason\n'
NOT_EXAMPLES = 'lemma\tpos\tsha256\tdate\tnote\n'
RETRIEVED = 'sha256\tdate\tfile\n'
WORK = '2001, Anna Beispiel, Ein Buch, page 3:'    # as the English extract gives the work of a quotation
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
:[2] Wir warten im Wald
::und warten am See.<ref>Ein Band</ref>
:[2] „Er fragte ''leise:''<br />
::– Wartest du?“<ref>Ein Stück</ref>
:[2] Zwei Fassungen des Satzes
::„Wir warten hier.“<ref>Ein Buch</ref>
::„Wir warten da.“<ref>Ein Heft</ref>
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
        # The semicolon may stand at the last place that leaves room for "…".
        last = ('ab ' * 40)[:-2] + 'c'
        self.assertEqual(len(last), index.SENSE_LENGTH - 1)
        self.assertEqual(short(last + '; auch: jemanden oder etwas erwarten'), last + '…')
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
                            'Fehlender Parameter (Hilfe) (URL, abgerufen am 9. Juni 2015)', 'eingesehen am 09.06.2015',
                            # The words of a link without its address say that a source exists, not which.
                            'Internet-Beleg', 'Internetbeleg.', '(Internet-Beleg)', 'Google Books'):
            self.assertIsNone(clean(placeholder), placeholder)
        for named in ('Internet-Beleg https://example.org/a', 'Ein Buch, Internet-Beleg', 'Google Books: Ein Buch'):
            self.assertEqual(clean(named), named)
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
        self.assertTrue(index.is_damaged(':Vorlage:Per-Ein Blatt'))   # a template Wiktionary does not have
        self.assertTrue(index.is_damaged('Ein Amt: Register, abgefragt am :Vorlage:TAG_2. Oktober 2011'))
        self.assertFalse(index.is_damaged('Anna Beispiel: Die Reise. In: Zeitung.'))
        self.assertFalse(index.is_damaged('Ein Blatt. https://example.org/wiki/Vorlage:Buch'))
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
        self.assertIsNone(reference([there], 'Anders.', wikitext, {hashlib.sha256(whole.encode()).hexdigest(): None}))
        # Where the list has a row for a sentence the extract gives a reference, the extract kept a part of what
        # the page gives: the page's reading stands in its place, on that page only and before a recovered one.
        self.assertEqual(reference([source('Ein Heft', text='„Anders.“')], 'Anders.', wikitext), whole)
        self.assertEqual(reference([source('Ein Heft', text='„Anders.“')], 'Anders.'), 'Ein Heft')
        self.assertEqual(reference([source('Ein Heft', page='Bahnhof', text='„Anders.“')], 'Anders.', wikitext),
                         'Ein Heft')
        self.assertEqual(reference([source('Ein Buch', 'en'), source('Ein Heft', text='„Anders.“')], 'Anders.',
                                   wikitext), 'Ein Buch')
        self.assertEqual(reference([source('Ein Heft', text=TEXT)], TEXT, {('warten', sentence_hash(TEXT)): whole}),
                         whole)
        # A reference that says nothing hides none: the recovered one is found, then the page's.
        self.assertEqual(reference([source('Internet-Beleg')]), 'Anna Beispiel, Ein Roman')
        self.assertEqual(reference([source('Internet-Beleg', text='„Anders.“')], 'Anders.', wikitext), whole)
        self.assertIsNone(reference([source('Internet-Beleg')], 'Anders.'))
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
        # The ticket of a login, a session and the click it came from, a campaign, a token of a search.
        self.assertEqual(clean('Ein Blatt. https://example.org/story/3000/ein-text?dc_data=456_abc&origin_referral_'
                               'type=Brief&response.session=v2_0a1b2c3d&ui=01234567-89ab-4cde-8f01-0123456789ab&'
                               'response.id=__2b0c'), 'Ein Blatt. https://example.org/story/3000/ein-text')
        for carried in ('srsltid=AbcDEfgHi-jK_12', 'ticket=ST-12345-AbcDe12fgHi-ab1', '_ga=1.1234567.1000', 'ref=rss',
                        'at_medium=Social%20Media&at_campaign=Ein&at_specific=Zwei', 'searchtoken=ABC1de2F%2fG',
                        'mktcid=smch&mktcval=post_1', 'session=O', 'UID=0123456789abcdef0123456789abcdef'):
            self.assertEqual(clean('Ein Text. https://example.org/a.html?id=5&%s (abgerufen am 1. Mai 2020)' % carried),
                             'Ein Text. https://example.org/a.html?id=5 (abgerufen am 1. Mai 2020)', carried)
            self.assertEqual(clean('Ein Text. https://example.org/a.html?%s.' % carried),
                             'Ein Text. https://example.org/a.html.', carried)
        # The page the reader came from: a list of articles, a search of the site, a feed, a list of hits.
        for carried in ('direct=1234567&_vl_backlink=/home/thema/1234567/index.do&selChannel=', 'from=simarchiv',
                        '_vl_backlink=%2Fhome%2Findex.do', 'from=suche.intern.portal', 'from=gl.home_thema',
                        'rssPage=ZXhhbXBsZS5vcmc%3D', 'origin=rl&rlclick=title&originview=Full',
                        'vogelsid=0a1b2c3', 'source=0123456789abcdef0123456789abcdef0123456789abcdef',
                        'origin=publication_detail'):
            self.assertEqual(clean('Ein Text. https://example.org/a.html?id=5&%s (abgerufen am 1. Mai 2020)' % carried),
                             'Ein Text. https://example.org/a.html?id=5 (abgerufen am 1. Mai 2020)', carried)
            self.assertEqual(clean('Ein Text. https://example.org/a.html?%s.' % carried),
                             'Ein Text. https://example.org/a.html.', carried)
        # What finds the page stays, also under a name that elsewhere carries the reader.
        for own in ('ui=de', 'uid=frei', 'ref=42', 'source=archiv', 'ticket=12', 'key=4', 'pid=10110', 'sid=12',
                    'from=IT', 'origin=2', 'newsid=12345', 'direct=7', 'source=auto', 'hint=12345678'):
            self.assertEqual(clean('Ein Text. https://example.org/a.html?%s&id=5' % own),
                             'Ein Text. https://example.org/a.html?%s&id=5' % own)
        # A product of a shop keeps its number, a link that only passes the reader on gives the page it leads to.
        self.assertEqual(clean('Ein Band. https://www.amazon.de/dp/B0EXAMPLE1/ref=redir_mobile?aaxitk=a1b2&qid=100&'
                               'pd_rd_r=c3d4e5f6&sr=1-1-a0b1'), 'Ein Band. https://www.amazon.de/dp/B0EXAMPLE1')
        self.assertEqual(clean('Ein Band. http://www.amazon.de/Ein-Band-Titel/dp/B0EXAMPLE2'),
                         'Ein Band. http://www.amazon.de/Ein-Band-Titel/dp/B0EXAMPLE2')
        self.assertEqual(clean('Ein Text. http://www.google.de/url?sa=t&source=web&cd=4&ved=0abc&url=http%3A%2F%2F'
                               'example.org%2Fein%2520text.doc&ei=abc&usg=def'),
                         'Ein Text. http://example.org/ein%20text.doc')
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
        # line, which is the sentence of the extract, takes it from the deeper line that ends with one. A line
        # with the number of a sense begins another example, and its reference is its own. The editor's word
        # that introduces a quotation, "Ein Vers:", takes none: the verse is not its text. A line of the
        # quotation may end with a colon too, inside its marks. Where several of the deeper lines end with a
        # reference, they are passages with a source each, and the line above them is none of them.
        self.assertEqual([(wikitext.sentence(t, 'Lied', expander), refs) for t, refs in wikitext.example_lines(VERSE)],
                         [('„Wir warten am Morgen,', ['Anna Beispiel: Das Lied']),
                          ('wir warten am Abend.“', ['Anna Beispiel: Das Lied']),
                          ('„Wer wartet, der singt.“', ['Ein Buch']),
                          ('und warten im Haus.“', ['Ein Heft']),
                          ('Wir warten im Wald', ['Ein Band']), ('und warten am See.', ['Ein Band']),
                          ('„Er fragte leise:', ['Ein Stück']), ('– Wartest du?“', ['Ein Stück']),
                          ('„Wir warten hier.“', ['Ein Buch']), ('„Wir warten da.“', ['Ein Heft']),
                          ('„Der nächste Satz.“', ['Ein Blatt'])])
        for line, editor in ((':[2] Ein Vers:', True), (":[1] Ein Beispiel für einen ''Vers:''<br />", True),
                             (":[4] ''1977:''", True), (':[1] Er sagte: „Wir warten.“ Und dann:', True),
                             (':[1] „Er fragte:', False), (':[1] »Er fragte:', False), (':[1] "Er fragte:', False),
                             (':[1] „Er nannte es “Warten“, wenn:', False), ('::folgendes gilt:', False),
                             (':[1] Wir warten im Wald', False)):
            self.assertEqual(wikitext.introduces(line), editor, line)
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
        # A value of a template may end with a space, which the page then shows inside the quotation marks.
        self.assertEqual(wikitext.reference('Ein Lexikon „[[Reise|Die Reise ]]“, „ Heft “ und “Blatt”.', 'warten',
                                            expander, collections.Counter()),
                         'Ein Lexikon „Die Reise“, „Heft“ und “Blatt”.')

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
        rows, unknown, counts, twice = wikitext.render({'warten': lines}, {'warten': wanted}, expander)
        self.assertEqual(rows, {(sentence_hash('„Wir warten heute.“'), 'warten'): 'Anna Beispiel: Die Reise.',
                                (sentence_hash('„Wir warten immer.“'), 'warten'): 'Ein Buch; Ein Heft.',
                                (sentence_hash('Wir warten lange.'), 'warten'): '-',
                                (sentence_hash('Wir warten kurz.'), 'warten'): '-'})
        self.assertEqual(unknown, {'#invoke:Fremd|zeige': 1, 'Fremd': 1})
        self.assertEqual(counts, {'rendered': 2, 'left out': 2,
                                  'given twice on a page with another reference, the first taken': 1})
        self.assertEqual(twice, [('warten', '„Wir warten heute.“', 'Anna Beispiel: Die Reise.', 'Ein Heft', True)])
        # A sentence the extract gives a reference gets a row where its line gives more than the extract kept:
        # several references, of which the extract has the last, or the link to a version of a page, of which
        # it has the words "(Stabilversion)". No row where the line has no more, where two lines with the words
        # of the sentence disagree, or where the extract itself gives the sentence two references.
        version = 'Ein Lexikon „[[w:Spezial:Permanenter Link/123#Die Reise|Reise]]“ (Stabilversion)'
        shown = 'Ein Lexikon „Reise“ (Stabilversion)'
        there = 'https://de.wikipedia.org/wiki/Spezial:Permanenter_Link/123#Die_Reise'
        self.assertEqual(wikitext.page_text(version + ', [[voy:en:Special:Permalink/45|Wien]]'),
                         (shown + ', Wien', [there, 'https://en.wikivoyage.org/wiki/Special:Permalink/45']))
        more = [('„Wir warten immer.“', ['Ein Buch', 'Ein Heft.']), ('Wir warten dort.', [version]),
                ('Wir warten hier.', ['Ein Buch']), ('Wir warten oft.', ['Ein Buch', 'Ein Heft']),
                ('Wir warten oft!', ['Ein Blatt', 'Ein Heft']), ('Wir warten kaum.', ['Ein Buch', 'Ein Heft']),
                ('Wir warten bald.', ['Ein Heft', '{{Fremd}}']), ('Wir warten gern.', [version])]
        whole = {'warten': {'„Wir warten immer.“': {'Ein Heft.'}, 'Wir warten dort.': {shown},
                            'Wir warten hier.': {'Ein Buch'}, 'Wir warten oft.': {'Ein Heft'},
                            'Wir warten kaum.': {'Ein Heft', 'Ein Band'}, 'Wir warten bald.': {'Ein Heft'},
                            'Wir warten gern.': {shown + ' ' + there}}}
        rows, unknown, counts, twice = wikitext.render({'warten': more}, {'warten': {'„Wir warten immer.“'}},
                                                       expander, whole)
        self.assertEqual(rows, {(sentence_hash('„Wir warten immer.“'), 'warten'): 'Ein Buch; Ein Heft.',
                                (sentence_hash('Wir warten dort.'), 'warten'): shown + ' ' + there})
        self.assertEqual(twice, [('warten', 'Wir warten oft.', 'Ein Buch; Ein Heft', 'Ein Blatt; Ein Heft', False)])
        self.assertEqual(counts, {'more than the extract has': 3, 'no more than the extract has': 1,
                                  'more than one reference in the extract, left as it is': 1,
                                  'given twice on a page with another reference, none taken': 1})
        self.assertEqual(wikitext.render({'warten': more[2:3]}, {}, expander, whole)[0], {})

    def test_english_records(self):
        read = build.english_example
        plain = {'text': 'Wir warten.', 'translation': 'We wait.', 'type': 'example'}
        cited = {'text': 'Wir warten hier.', 'ref': '2001, Anna Beispiel, Ein Buch', 'type': 'quotation'}
        alone = {'text': WORK, 'roman': 'Wir warten heute.', 'translation': 'We wait today.', 'type': 'quotation'}
        two = {'text': WORK + '\nWir warten morgen.', 'translation': 'We wait tomorrow.', 'type': 'quotation'}
        verse = {'text': WORK + '\nWir warten\nund warten.', 'type': 'quotation'}
        bare = {'text': '2002, Anna Beispiel, Ein Heft', 'translation': 'We wait.', 'type': 'quotation'}
        cut = {'text': 'Translation: 1970, a line', 'roman': 'Wir warten da.', 'ref': 'Ein Band', 'type': 'quotation'}
        asks = {'text': 'Wir. (please add the primary text of this usage example)', 'type': 'example'}
        names = {'text': 'Wir warten. (Please provide the book title or journal name)', 'ref': 'Ein Buch'}
        # A sentence with its translation, and a quotation with a reference of its own, are read as they are given.
        self.assertEqual(read(plain), ('Wir warten.', None, 'We wait.', 'Wir warten.'))
        self.assertEqual(read(cited)[:2], ('Wir warten hier.', '2001, Anna Beispiel, Ein Buch'))
        # The work stands where the text should: the sentence is in the second field, or on the second line.
        self.assertEqual(read(alone), ('Wir warten heute.', WORK, 'We wait today.', WORK))
        self.assertEqual(read(two), ('Wir warten morgen.', WORK, 'We wait tomorrow.', WORK + ' Wir warten morgen.'))
        # Left out: more lines than a work and a sentence, a work with no sentence, a passage the extract cut (a
        # reference and a second text), and a text that holds a request of the editors.
        for record in (verse, bare, cut, asks, names):
            self.assertIsNone(read(record), record)
        # A release of 11 December 2026 and before is read as it was built: every record as given.
        for record in (alone, two, verse, bare, cut, asks):
            given = build.clean(record['text'])
            self.assertEqual(read(record, as_given=True)[0::3], (given, given))
        # The audit knows every line that is no sentence, and stops when a finished row shows one, or a request.
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / 'en.jsonl.gz'
            with gzip.open(path, 'wt', encoding='utf-8') as f:
                f.write(json.dumps({'word': 'warten', 'senses': [{'examples': [plain, cited, alone, two, verse, bare,
                                                                              cut, asks]}]}) + '\n')
            left = build.english_leftovers(str(path))
        self.assertEqual(left, {sentence_hash(build.clean(t)) for t in (
            WORK, two['text'], verse['text'], bare['text'], cut['text'], asks['text'])})
        db = sqlite3.connect(':memory:')
        self.addCleanup(db.close)
        db.executescript('CREATE TABLE example (entry_id, ord, de, en, ru); CREATE TABLE expression (entry_id, ord, '
                         'de, en, ru); CREATE TABLE government (entry_id, ord, example_de, example_en, example_ru);')
        db.execute("INSERT INTO example VALUES (1, 1, 'Wir warten heute.', 'We wait today.', NULL)")
        db.execute("INSERT INTO government VALUES (1, 1, NULL, NULL, NULL)")
        self.assertEqual(build.audit_examples(db, left), 6)
        for table, values, error in (
                ('example', (WORK, None, None), 'example 1 #2: the work of a quotation as its sentence'),
                ('government', (bare['text'], None, None), 'government 1 #2: the work of a quotation as its sentence'),
                ('example', ('Wir warten.', '(please add an English translation of this quotation)', None),
                 'example 1 #2: a request of an editor'),
                ('expression', ('Wer wartet. (please add an English translation of this usage example)', None, None),
                 'expression 1 #2: a request of an editor')):
            db.execute('INSERT INTO %s VALUES (1, 2, ?, ?, ?)' % table, values)
            with self.assertRaisesRegex(ValueError, error):
                build.audit_examples(db, left)
            db.execute('DELETE FROM %s WHERE ord = 2' % table)

    def test_public_lists(self):
        # The lists of this repository as they are: no row translates a sentence that removed.tsv takes down.
        public = apply_ai_data.public_sentences()
        self.assertGreater(len(public), 1000)
        self.assertEqual(index.read_removed() & set(public), set())
        # And the check itself, against a database: a sentence taken down, and a line dropped from its only entry.
        db = sqlite3.connect(':memory:')
        self.addCleanup(db.close)
        db.executescript('CREATE TABLE example (de); CREATE TABLE expression (de); '
                         'CREATE TABLE government (example_de);')
        h, (name, n, text) = next(iter(public.items()))
        error = r'ai/%s:%d translates a sentence that removed.tsv takes down' % (name, n)
        with self.assertRaisesRegex(ValueError, error):
            apply_ai_data.check_public(db, {h}, {})
        dropped = {('warten', 'verb'): {h}}
        with self.assertRaisesRegex(ValueError, 'translates a line that not-examples.tsv drops and no entry shows'):
            apply_ai_data.check_public(db, set(), dropped)
        db.execute('INSERT INTO example VALUES (?)', (text,))      # another entry still shows the sentence
        apply_ai_data.check_public(db, set(), dropped)

    def test_ledger(self):
        root = self.fixture()
        build_, pack, tool = root / 'build_dict.py', root / 'sources_release.py', root / 'release_ledger.py'

        def make(name):
            folder = root / name
            self.cli(build_, '--release', RELEASE, '--out', folder)
            self.cli(pack, '--release', RELEASE, '--db', folder / 'dict.sqlite', '--sources', folder / 'sources',
                     '--out', folder / ('dict-sources-%s.zip' % RELEASE))
            return folder

        def run(*args):
            proc = subprocess.run([sys.executable, '-I', tool, *args], capture_output=True, text=True)
            self.assertIn(proc.returncode, (0, 1), proc.stderr)
            return proc.returncode, proc.stdout

        def changes(old, new, *more):
            return run('changes', '--old', old / 'dict.sqlite', '--old-sources',
                       old / ('dict-sources-%s.zip' % RELEASE), '--new', new / 'dict.sqlite', '--new-sources',
                       new / 'sources', *more)

        # Two builds of the same sources are equal in everything but the day of the build.
        a, b = make('a'), make('b')
        code, said = run('same', a, b)
        self.assertEqual(code, 0, said)
        self.assertIn('PASS  the 226 parts of the index, as packed', said)
        self.assertIn('equal in everything but the day of the build', said)
        self.assertEqual(changes(a, b)[0], 0)
        # A sentence is taken down and the next of its sense comes in: the removal is decided by the list, the new
        # sentence is open until a reviewer rules on it, and what stayed is listed with its new place.
        (root / 'removed.tsv').write_text(HEADER + sentence_hash('Zwei.') + '\t2026-12-26\ttest\n')
        c = make('c')
        code, said = changes(a, c)
        self.assertEqual(code, 1, said)
        self.assertIn('-> removed.tsv:2 test', said)
        self.assertIn('  gone 1, new 1, moved 1, changed 0, entries with changed government rows 0', said)
        self.assertIn('  open: 1\n    new: x 1 #3', said)
        self.assertIn('  entry            identical', said)
        rulings = root / 'rulings.tsv'
        rulings.write_text('sha256\tentry_id\tsection\truling\treason\n%s\t1\tx\tentered\tread: a plain sentence\n'
                           % sentence_hash('Vier.'))
        code, said = changes(a, c, '--rulings', rulings)
        self.assertEqual(code, 0, said)
        self.assertIn('-> rulings.tsv:2 entered: read: a plain sentence', said)
        self.assertIn('  open: 0', said)
        # A ruling for another entry decides nothing, and a sentence taken down is looked for in its other forms.
        rulings.write_text(rulings.read_text().replace('\t1\tx\t', '\t2\tx\t'))
        self.assertEqual(changes(a, c, '--rulings', rulings)[0], 1)
        for taken, found, how in ((TEXT, 'Der Bus kommt morgen am Bahnhof an.', None),
                                  (TEXT, 'heute am Bahnhof auf den Bus', 'a part of it'),
                                  ('Wir warten heute', 'Er sagt: „Wir warten heute!“', 'holds it whole'),
                                  ('Wir warten heute', 'wir warten heute.', 'the same words')):
            self.assertEqual(ledger.relation(ledger.fold(taken), ledger.fold(found)), how)
        # The two are not the same build, and the comparison says where.
        code, said = run('same', a, c)
        self.assertEqual(code, 1)
        self.assertIn('FAIL  table example', said)
        self.assertIn('FAIL  inputs.json, the commit aside: dict-build/removed.tsv', said)
        self.assertIn('FAIL  the 226 parts of the index, as built: 1 differ', said)
        self.assertIn('FAIL  the 226 parts of the index, as packed: 1 differ', said)

    def test_quotation_policy(self):
        root = self.fixture()
        private = root.parent / 'private/dict-build'
        (private / 'ai/expressions-quotes.tsv').write_text('de\tru\ten\n')
        QUOTED, SAYING, PLAIN = 'Wir warten gern und lange.', 'Wer wartet, der gewinnt.', 'Wir warten morgen.'
        CREDITED = 'Wir warten heute am Bahnhof auf den Bus. (Anna Beispiel)'
        WEB = 'Wir warten heute am Bahnhof auf den Zug. (Internetbeleg)'
        with gzip.open(root / build.SOURCES[0]['path'], 'wt', encoding='utf-8') as f:
            examples = [{'text': TEXT, 'ref': 'test'}, {'text': QUOTED}, {'text': PLAIN}]
            other = [{'text': CREDITED}, {'text': WEB}]
            f.write(json.dumps({'word': 'warten', 'pos': 'verb', 'proverbs': [{'word': SAYING}], 'senses': [
                {'glosses': ['warten'], 'examples': examples}, {'glosses': ['bleiben'], 'examples': other}]}) + '\n')
        verdicts = root / 'quotations.tsv'
        verdicts.write_text(verdicts.read_text() + ''.join(
            '%s\tquotation\t-\ttest\n' % sentence_hash(t) for t in (TEXT, QUOTED, SAYING)))
        sets = root / 'sets'
        sets.mkdir()
        (sets / 'demo.test.wortschatz').write_text(
            json.dumps({'units': [{'de': 'warten', 'sDe': 'Wir lernen heute gern.'}]}))
        db, archive = root / 'out/dict.sqlite', root / 'out' / ('dict-sources-%s.zip' % RELEASE)
        rulings = private / ('rulings-%s.tsv' % RELEASE)
        head = 'sha256\tentry_id\tsection\truling\treason\n'

        def publish():
            self.cli(root / 'build_dict.py', '--release', RELEASE)
            self.cli(root / 'sources_release.py', '--release', RELEASE, '--db', db, '--sources', root / 'out/sources',
                     '--out', archive)
            with zipfile.ZipFile(archive) as z:
                manifest = hashlib.sha256(z.read(RELEASE + '/manifest.json')).hexdigest()
            (root / 'releases.tsv').write_text('release\tdb_sha256\tmanifest_sha256\n%s\t%s\t%s\n'
                                               % (RELEASE, file_sha256(db), manifest))

        def policy(*lines, database=db):
            proc = subprocess.run([sys.executable, '-I', root / 'quotation_policy.py', '--db', database,
                                   '--sets', sets], capture_output=True, text=True)
            self.assertEqual(proc.stderr, '', proc.stderr)
            failed = [line for line in proc.stdout.splitlines() if line.startswith('FAIL')]
            self.assertEqual(proc.returncode, 1 if failed else 0, proc.stdout)
            self.assertEqual(len(failed), len(lines), proc.stdout)
            for line in lines:
                self.assertIn('FAIL  ' + line, proc.stdout)
            self.assertIn('%d failures' % len(lines), proc.stdout.splitlines()[-1])
            self.assertFalse(any(t in proc.stdout for t in (QUOTED, SAYING, PLAIN, WEB)))    # no text is printed
            return proc.stdout

        def at(section, ordinal, text):
            return 'entry 1 %s #%d %s' % (section, ordinal, sentence_hash(text)[:16])

        publish()
        # A quotation with a reference, or with an ending that credits it, is accounted for. One without, a text
        # that names only the web, a preposition example of the model's list (the index gives it no reference) and
        # every expression need a decision: there is none yet, and no file of them.
        bare = 'a quotation (%s) with no reference, no ending that names a source and no decision in the rulings'
        open_ = ('no decision: %s: %s' % (at('x', 3, QUOTED), bare % 'quotations.tsv'),
                 'no decision: %s: %s' % (at('x', 4, WEB), bare % 'a credit in the text'),
                 'no decision: %s: %s' % (at('gv', 1, TEXT), bare % 'quotations.tsv'),
                 'no decision: %s: a quotation (quotations.tsv) with no decision in the rulings' % at('xp', 1, SAYING))
        policy('rulings: %s: [Errno 2]' % rulings, *open_)
        kept = ''.join('%s\t1\t%s\tkept\tread: a plain line\n' % (sentence_hash(t), section)
                       for t, section in ((QUOTED, 'x'), (WEB, 'x'), (TEXT, 'gv'), (SAYING, 'xp')))
        rulings.write_text(head + kept)
        said = policy()
        for name, credited, ruled in (('examples', 2, 2), ('preposition examples', 0, 1), ('expressions', 0, 1)):
            self.assertIn('%-20s %6d quotations: %d with a reference or an ending, %d kept by a ruling'
                          % (name, credited + ruled, credited, ruled), said)
        self.assertIn('0 failures: the database may ship as far as its quotations go', said)
        # A decision for another entry or another section decides nothing here, and to keep a text takes a reason.
        rulings.write_text(head + kept.replace('\t1\tx\t', '\t2\tx\t'))
        policy(*open_[:2])
        rulings.write_text(head + kept.replace('\t1\tgv\t', '\t1\tx\t'))
        policy(open_[2])
        rulings.write_text(head + kept.replace('read: a plain line', ''))
        policy('rulings: %s: line 2: expected a full SHA-256, a ruling and, to keep a text, the reason' % rulings,
               *open_)
        # A text the rulings take down, a sentence of removed.tsv and a line of not-examples.tsv may not be shown.
        rulings.write_text(head + kept + '%s\t1\tx\tremoved\ttest\n' % sentence_hash(PLAIN))
        policy('taken down: %s: the rulings take it down, and it is shown' % at('x', 5, PLAIN))
        rulings.write_text(head + kept)
        (root / 'removed.tsv').write_text(HEADER + sentence_hash(PLAIN) + '\t2026-12-26\ttest\n')
        policy('removed: %s: removed.tsv takes this text down' % at('x', 5, PLAIN))
        (root / 'removed.tsv').write_text(HEADER + sentence_hash(PLAIN)[:60] + 'abcd\t2026-12-26\ttest\n')
        policy('removed: removed.tsv: %s… shares its first 16 digits with a sentence' % sentence_hash(PLAIN)[:16])
        (root / 'removed.tsv').write_text(HEADER)
        (root / 'not-examples.tsv').write_text(
            NOT_EXAMPLES + 'warten\tverb\t%s\t2026-12-26\ttest\n' % sentence_hash(PLAIN))
        policy('removed: %s: not-examples.tsv: no example of this entry' % at('x', 5, PLAIN))
        (root / 'not-examples.tsv').write_text(NOT_EXAMPLES)
        # No text of a built-in set is a quotation of the dictionary: by its hash, and by its words.
        for text in (QUOTED, 'wir warten gern und lange', SAYING.upper()):
            (sets / 'demo.more.wortschatz').write_text(
                json.dumps({'node': {'children': [{'units': [{'line': text}]}]}}))
            policy('sets: demo.more.wortschatz holds a text that is a quotation of the dictionary or was taken down: %s'
                   % sentence_hash(text)[:16])
        (sets / 'demo.more.wortschatz').write_text('{')
        policy('sets: demo.more.wortschatz cannot be read')
        (sets / 'demo.more.wortschatz').unlink()
        # What is missing is a failure, never a pass: the sets, a list, the archive, its approval, the release.
        shutil.move(sets / 'demo.test.wortschatz', root / 'kept.wortschatz')
        policy('sets: no built-in set in %s' % sets)
        shutil.move(root / 'kept.wortschatz', sets / 'demo.test.wortschatz')
        shutil.move(root / 'quotations.tsv', root / 'kept.tsv')
        policy('lists: dict-build/quotations.tsv: [Errno 2]')
        shutil.move(root / 'kept.tsv', root / 'quotations.tsv')
        shutil.move(private.parent, root / 'kept')
        policy('lists: the private repository is not mounted at private/', 'rulings: %s: [Errno 2]' % rulings, *open_)
        shutil.move(root / 'kept', private.parent)
        register = (root / 'releases.tsv').read_text()
        (root / 'releases.tsv').write_text(register[:-5] + 'abcd\n')
        policy('sources: no approved sources archive of release %s' % RELEASE,
               'sources: the references of the examples were not checked: there is no index to read')
        (root / 'releases.tsv').write_text('release\tdb_sha256\tmanifest_sha256\n')
        policy('sources: release %s is not in dict-build/releases.tsv: nothing says which index is its own' % RELEASE)
        (root / 'releases.tsv').write_text(register)
        policy()
        # The archive of another build of the release is not the index of this database.
        shutil.copyfile(db, root / 'other.sqlite')
        with closing(sqlite3.connect(root / 'other.sqlite')) as conn:
            conn.execute("UPDATE meta SET value = 'x' WHERE key = 'built_at'")
            conn.commit()
        policy('sources: %s was checked against another database than %s' % (archive, root / 'other.sqlite'),
               database=root / 'other.sqlite')
        # A development build names no release: it never passes.
        self.cli(root / 'build_dict.py', '--out', root / 'dev')
        said = policy('database: %s names no release (meta.release): a development build' % (root / 'dev/dict.sqlite'),
                      'sources: release (none) is not in dict-build/releases.tsv',
                      'sources: no approved sources archive of release (none)',
                      'sources: the references of the examples were not checked: there is no index to read',
                      'rulings: ', 'no decision: %s' % at('xp', 1, SAYING), database=root / 'dev/dict.sqlite')
        self.assertIn('6 failures: database 1, no decision 1, rulings 1, sources 3', said)

    def fixture(self):
        tmp = tempfile.TemporaryDirectory(dir=HERE)
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name) / 'dict-build'
        root.mkdir()
        for name in ('build_dict.py', 'sources_release.py', 'sources_index.py', 'apply_ai_data.py',
                     'apply_homonym_order.py', 'apply_frequent_norms.py', 'release_ledger.py', 'quotation_policy.py'):
            shutil.copyfile(HERE / name, root / name)
        (root / 'retrieved.tsv').write_text(RETRIEVED)
        (root / 'homonym-order.tsv').write_text('lemma\tpos\n')
        (root / 'removed.tsv').write_text(HEADER)
        (root / 'not-examples.tsv').write_text(NOT_EXAMPLES)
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

    def cli(self, script, *args, error=None, dated=True):
        if dated and Path(script).name == 'build_dict.py':     # the inputs as they are now, retrieved on one day
            root = Path(script).parent
            (root / 'retrieved.tsv').write_text(RETRIEVED + ''.join(
                '%s\t2026-12-01\t%s\n' % (file_sha256(root / s['path']), s['path'])
                for s in build.SOURCES if (root / s['path']).is_file()))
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
        # What a German page says of an expression: a proverb of its list, a word after it that says what it is, a
        # note beside it, and the origin on the expression's own page.
        saying, slogan, noted, own = ('wer wartet, der findet Zeit', 'Warten lohnt sich immer!',
                                      'auf bessere Zeiten warten', 'warten wie ein Stein')
        dumps = {'dewikt': [{'word': 'warten', 'pos': 'verb', 'senses': [{'glosses': ['warten'], 'examples': [
                     {'text': plain}, {'text': verse, 'translation': 'und dann ziehen wir weiter.“'}]}],
                     'proverbs': [{'word': saying}, {'word': slogan}, {'word': 'Werbeslogan'}],
                     'expressions': [{'word': noted, 'note': 'nach einem Lied'}, {'word': 'warten können'}]},
                    {'word': own, 'pos': 'phrase', 'etymology_texts': ['aus einem Gedicht des 19. Jahrhunderts']},
                    {'word': 'warten können', 'pos': 'phrase', 'etymology_texts': ['aus einem Gedicht']}],
                 'enwikt': [{'word': 'warten', 'pos': 'verb', 'senses': [{'glosses': ['to wait'], 'examples': [
                     {'text': 'Wir warten hier\nund schweigen still.', 'english': 'We wait here'}]}]}]}
        for source in build.SOURCES:
            if source['key'] in dumps:
                with gzip.open(root / source['path'], 'wt', encoding='utf-8') as f:
                    f.write(''.join(json.dumps(entry) + '\n' for entry in dumps[source['key']]))
        (root / 'ai/examples.tsv').write_text('de\tru\ten\n' + ''.join('%s\tRU\tEN\n' % t for t in (plain, verse, lines)))
        (root / 'ai/expressions.tsv').write_text(
            'de\tru\ten\neiner warte auf den andern\tRU\twait for one another (Gal. 6:2)\n'
            + ''.join('%s\tRU\tEN\n' % t for t in (saying, slogan, noted, own, 'warten können'))
            + 'nur Warten ist schöner\tRU\tonly waiting is better (advertising slogan)\n'
            + 'Wartegeld\tдевизы\tcurrency\n')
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

        # A second line the extract keeps apart, an unclosed quotation, verse on several lines, a chapter and verse;
        # the signs of the German page, and a kind named in the model's translation. Two words with an origin are
        # an idiom and show nothing, and so does a word that only looks like the Russian for a motto.
        page = {saying: 'saying', slogan: 'noted,saying', noted: 'noted', own: 'origin',
                'nur Warten ist schöner': 'named'}
        self.assertEqual(review(), {verse: 'continued,open', lines: 'lines',
                                    'einer warte auf den andern': 'verse', **page})
        verdicts.write_text('sha256\tverdict\tsigns\tnote\n')
        for text, sign in page.items():   # each of them is decided by a row that names its signs
            self.assertNotIn(text, review((text, 'ordinary', sign)))
            self.assertIn(text, review((text, 'ordinary', '-')))
        decided = [(text, 'ordinary', sign) for text, sign in page.items()]
        # A decided row comes back with a sign it did not show then, not with the ones it showed.
        found = review((lines, 'ordinary', '-'), *decided)
        self.assertEqual(found[lines], 'lines (decided ordinary with no sign)')
        self.assertNotIn(lines, review((lines, 'ordinary', 'lines'), *decided))
        # A public row that the list calls a quotation stops the run: the split is out of date.
        review(('einer warte auf den andern', 'quotation', 'verse'), error='QUOTATION ALREADY')
        review((slogan, 'quotation', 'noted,saying'), error='QUOTATION ALREADY')
        # So does a sentence that the page gives a source the extract lost: the list of wikitext_references.py
        # names it, also where the reference could not be written.
        (root / 'raw/dewiktionary-dump/references.tsv').write_text(
            'sha256\tpage\treference\n%s\twarten\t-\n' % sentence_hash(plain))
        self.assertEqual(review(*decided, error='QUOTATION ALREADY'), {plain: 'QUOTATION ALREADY'})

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
            self.assertIn('The index is the archive at meta.sources_url', meta['attribution'])
            # It promises a reference only where one was recovered, and says whose the quotations are.
            self.assertIn('recovered bibliographic references where available', meta['attribution'])
            self.assertIn('remain with their respective rights holders', meta['attribution'])
            self.assertNotIn('the reference of each quotation are listed', meta['attribution'])
            # The day an input was retrieved is the one of the list: the time of the file says when it was copied.
            self.assertEqual({s['retrieved'] for s in json.loads(meta['sources'])}, {'2026-12-01'})
            # The counts are of the finished database: with the pattern the model's list adds, and its tables.
            counts = json.loads(meta['counts'])
            self.assertEqual((counts['government'], counts['gloss_ai'], counts['government_none']), (1, 0, 0))
            self.assertEqual(counts['government'], conn.execute('SELECT count(*) FROM government').fetchone()[0])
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
        # A release needs the day each of its inputs was retrieved.
        (root / 'retrieved.tsv').write_text(RETRIEVED)
        self.cli(*command, dated=False, error='retrieved.tsv has no day of retrieval for: raw/dewiktionary-de/')
        self.assertEqual(file_sha256(db), before)
        (root / 'removed.tsv').write_text(HEADER + sentence_hash(TEXT) + '\t2026-12-26\ttest\n')
        # A public list does not go on translating a sentence that is taken down: its row moves to the private one.
        self.cli(*command, error='ai/government.tsv:2 translates a sentence that removed.tsv takes down')
        self.assertEqual(file_sha256(db), before)
        public = root / 'ai/government.tsv'
        head, row = public.read_text().splitlines(True)
        public.write_text(head)
        (root.parent / 'private/dict-build/ai/government-quotes.tsv').write_text(head + row)
        self.cli(*command)
        with closing(sqlite3.connect(db)) as conn:
            self.assertEqual(list(conn.execute('SELECT de FROM example ORDER BY ord')), [('Zwei.',), ('Drei.',), ('Vier.',)])
            self.assertEqual(list(conn.execute('SELECT * FROM government')), [])
            self.assertEqual(list(conn.execute('SELECT * FROM expression')), [])

        def examples(folder=out):
            with closing(sqlite3.connect(folder / 'dict.sqlite')) as conn:
                return list(conn.execute('SELECT de, en FROM example ORDER BY ord'))

        # A line that is no example of its entry goes from that entry, and the next example of the sense comes in.
        # The English Wiktionary's request for a translation is no translation; what stands beside it stays.
        request = '(please add an English translation of this quotation)'
        # A quotation whose work the English extract gives as its text: the sentence is shown, the work is its
        # reference. A work with no sentence, a cut passage and a text with a request are left out.
        with gzip.open(root / build.SOURCES[1]['path'], 'wt', encoding='utf-8') as f:
            f.write(json.dumps({'word': 'warten', 'pos': 'verb', 'senses': [{'glosses': ['to wait'], 'examples': [
                {'text': 'Sechs.', 'translation': request, 'type': 'example'},
                {'text': 'Sieben.', 'translation': request + ' Seven.'},
                {'text': WORK, 'roman': 'Acht.', 'translation': 'Eight.', 'type': 'quotation'},
                {'text': '2002, Anna Beispiel, Ein Heft', 'translation': 'Nine.', 'type': 'quotation'},
                {'text': 'Translation: 1970, a line', 'roman': 'Zehn.', 'ref': 'Ein Band', 'translation': 'Ten.'},
                {'text': 'Elf. (please add the primary text of this usage example)', 'translation': 'Eleven.'},
            ]}]}) + '\n')
        (root / 'not-examples.tsv').write_text(
            NOT_EXAMPLES + 'warten\tverb\t%s\t2026-12-26\ttest\n' % sentence_hash('Zwei.'))
        said = self.cli(*command)
        self.assertIn('none of 4 is shown, and no request of an editor', said)
        self.assertEqual(examples(), [('Sechs.', None), ('Sieben.', 'Seven.'), ('Drei.', None), ('Vier.', None),
                                      ('Acht.', 'Eight.')])
        record = json.loads((out / 'sources/000.json').read_bytes())['e']['1']
        self.assertEqual([x.get('r') for x in record['x']], [None, None, 'test', 'test', WORK])
        after = file_sha256(db)
        # The sources of an earlier release again: the lists as they were on its day, in a folder of their own, and
        # the English records as that release read them: the work of the quotation stands as a sentence.
        self.cli(root / 'build_dict.py', '--as-of', '2026-12-11', '--out', root / 'then')
        self.assertEqual([de for de, _ in examples(root / 'then')], ['Sechs.', 'Sieben.', TEXT, 'Zwei.', 'Drei.'])
        self.assertTrue((root / 'then/sources/000.json').is_file())
        self.assertEqual(file_sha256(db), after)
        # The model's lists are applied with the removals of that day too: the pattern whose example was taken down
        # later is there, and is gone from the day of the removal.
        government = 'SELECT pattern, example_de FROM government'
        with closing(sqlite3.connect(root / 'then/dict.sqlite')) as conn:
            self.assertEqual(list(conn.execute(government)), [('auf + Akkusativ', TEXT)])
        self.cli(root / 'build_dict.py', '--as-of', '2026-12-26', '--out', root / 'then')
        self.assertEqual([de for de, _ in examples(root / 'then')], ['Sechs.', 'Sieben.', 'Drei.', 'Vier.', 'Acht.'])
        with closing(sqlite3.connect(root / 'then/dict.sqlite')) as conn:
            self.assertEqual(list(conn.execute(government)), [])
        self.cli(root / 'build_dict.py', '--check-sources', '--out', root / 'then')
        # Read as the first release read them, the work of a quotation is a sentence: with two German lines dropped
        # before its day, the work is the fifth example. Read as today, the sentence it stands for would be.
        (root / 'not-examples.tsv').write_text(NOT_EXAMPLES + ''.join(
            'warten\tverb\t%s\t2026-12-01\ttest\n' % sentence_hash(t) for t in (TEXT, 'Zwei.')))
        self.cli(root / 'build_dict.py', '--as-of', '2026-12-11', '--out', root / 'then')
        self.assertEqual([de for de, _ in examples(root / 'then')], ['Sechs.', 'Sieben.', 'Drei.', 'Vier.', WORK])
        # A row that meets no example of its entry is mistyped or old, and the line it means would stay.
        for row in ('warten\tverb\t%s' % sentence_hash('Zwanzig.'), 'warten\tnoun\t%s' % sentence_hash('Drei.')):
            (root / 'not-examples.tsv').write_text(NOT_EXAMPLES + row + '\t2026-12-26\ttest\n')
            self.cli(*command, error='not-examples.tsv: 1 rows match no example of their entry')
        (root / 'not-examples.tsv').write_text(NOT_EXAMPLES + 'warten\tverb\tabc\t2026-12-26\ttest\n')
        self.cli(*command, error='expected a headword, a part of speech, a full SHA-256')
        (root / 'not-examples.tsv').write_text(NOT_EXAMPLES)
        # A recovered reference that meets no sentence is stale too. Not when its sentence was taken down: the row
        # stays for the index of the release that shows the sentence.
        recovered = root.parent / 'private/dict-build/recovered-references.tsv'
        head, removed = recovered.read_text(), (root / 'removed.tsv').read_text()
        recovered.write_text(head + sentence_hash('Zwanzig.') + '\tEin Buch, Seite 3.\ttest\ttest\n')
        self.cli(*command, error='recovered-references.tsv: 1 rows match nothing')
        (root / 'removed.tsv').write_text(removed + sentence_hash('Zwanzig.') + '\t2026-12-26\ttest\n')
        self.cli(root / 'build_dict.py', '--out', root / 'then')
        recovered.write_text(head)
        (root / 'removed.tsv').write_text(removed)
        # In a build of an earlier release the lists are today's: a row written for a later release meets nothing
        # there, and the build says so and goes on.
        fixes = root.parent / 'private/dict-build/reference-fixes.tsv'
        head = fixes.read_text()
        fixes.write_text(head + hashlib.sha256(b'Ein Buch, Seite 9.').hexdigest() + '\tEin Buch.\ttest\n')
        self.cli(*command, error='reference-fixes.tsv: 1 rows match nothing')
        said = self.cli(root / 'build_dict.py', '--as-of', '2026-12-11', '--out', root / 'then')
        self.assertIn('reference-fixes.tsv: 1 rows meet nothing in the release of 2026-12-11', said)
        fixes.write_text(head)
        self.assertEqual(file_sha256(db), after)
        (root / build.SOURCES[0]['path']).unlink()
        self.cli(*command, error='missing release inputs')

    def test_packaging_and_redaction(self):
        root = self.fixture()
        SAYING = 'Wer wartet, der gewinnt.'   # a saying of the entry and no example of it
        # The second example cites a work whose title is the first: removing the first reports it. The first is a
        # saying of the entry and a headword too, which a redaction leaves and names.
        with gzip.open(root / build.SOURCES[0]['path'], 'wt', encoding='utf-8') as f:
            examples = [{'text': TEXT, 'ref': 'test'}, {'text': 'Zwei.', 'ref': 'Anna Beispiel: ' + TEXT + ' Roman.'},
                        {'text': 'Drei.', 'ref': 'test'}, {'text': 'Vier.', 'ref': 'test'}]
            f.write(json.dumps({'word': 'warten', 'pos': 'verb', 'proverbs': [{'word': TEXT}, {'word': SAYING}],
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
        # A removal of an expression alone: the index has no sentence for it, and the tool says where the
        # dictionary of this release shows the words, which only the next build takes out.
        alone = root / 'alone.tsv'
        alone.write_text(HEADER + sentence_hash(SAYING) + '\t2026-12-26\ttest\n')
        said = self.cli(tool, '--redact', alone, '--db', db, '--from', out / 'a.zip', '--out', out / 'x.zip',
                        error='1 removal(s) are of words the dictionary shows outside its examples')
        self.assertIn('is no sentence of the index, and the dictionary of this release shows its words: entry 1, an '
                      'expression: ' + SAYING, said)
        self.assertFalse((out / 'x.zip').exists())
        removed.write_text(removed.read_text() + sentence_hash(SAYING) + '\t2026-12-26\ttest\n')
        redact = (tool, '--redact', removed, '--db', db, '--titles-checked', '--from')
        self.cli(tool, '--redact', removed, '--db', db, '--from', out / 'a.zip', '--out', out / 'b.zip',
                 error='still hold a removed sentence')
        said = self.cli(*redact, out / 'a.zip', '--out', out / 'b.zip')
        for where in ('entry 1, an expression: ' + TEXT, 'entry 2, its headword: ' + TEXT.rstrip('.')):
            self.assertIn('the dictionary still shows a removed sentence: ' + where, said)
        self.assertIn('shows its words: entry 1, an expression: ' + SAYING, said)
        self.assertIn('1 removal(s) of the list match no sentence of this release', said)   # the earlier one only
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
