"""Offline regression tests. Run with /usr/bin/python3 -I dict-build/test_sources.py."""
import collections
from contextlib import closing, redirect_stdout
import gzip
import hashlib
import io
import json
from pathlib import Path
import re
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
import quotation_policy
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
SUPPRESSED = 'sha256\tpos\tdate\treason\n'
NOT_GOVERNMENT = 'lemma\tpos\tpattern\tsentence\tdate\tnote\n'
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
        # The mark of an omission says that a text is cut from a longer one, whatever its length; another mark of an
        # excerpt counts in a text of eight words or more.
        for cut in ('Wir […] warten.', '[...] warten wir.', 'Dann (…) kam er.'):
            self.assertTrue(index.names_a_source(cut), cut)
        self.assertFalse(index.names_a_source('Wir warten … und warten.'))
        self.assertFalse(index.names_a_source('Ein Text bei Wikisource steht.'))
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
        # Two sentences share a reference, and a note in it belongs to one of them: a row keyed by the reference and
        # the sentence corrects it under that sentence alone, and comes before a row for the reference everywhere.
        self.assertEqual(index.reference_key(own), hashlib.sha256(own.encode()).hexdigest())
        under = dict(fixes, **{index.reference_key(own, TEXT): 'Anna Beispiel: Die Reise.'})
        self.assertEqual(reference([source(own)], fixes=under), 'Anna Beispiel: Die Reise.')
        self.assertEqual(reference([source(own)], 'Anders.', fixes=under), fixed)
        self.assertEqual(reference([source(own)], 'Anders.', fixes={index.reference_key(own, TEXT): 'x'}), own)
        # What the extract keeps of a template it could not fill is a piece, an author or a page, and is not shown:
        # another Wiktionary's whole reference, a recovered one or the page's wikitext gives the reference.
        damaged = 'Fehlender Parameter (Hilfe) Anna Beispiel: In: Zeitung. Abgerufen am 1. Mai 2020.'
        self.assertTrue(index.is_damaged(damaged))
        self.assertTrue(index.is_damaged(':Vorlage:Per-Ein Blatt'))   # a template Wiktionary does not have
        self.assertTrue(index.is_damaged('Ein Amt: Register, abgefragt am :Vorlage:TAG_2. Oktober 2011'))
        self.assertFalse(index.is_damaged('Anna Beispiel: Die Reise. In: Zeitung.'))
        # What the template of a book prints where the page gives it no edition or no title is no reference either.
        self.assertTrue(index.is_damaged('Anna Beispiel: Ein Buch. Bitte eine Auflage des Werkes angeben. Seite 3'))
        self.assertTrue(index.is_damaged('Zumindest der Titel muss angegeben sein'))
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
        # Left out too, where the line that would be the sentence is no German one: a passage of an English writer
        # who uses the German word, and a verse with its translation after a dash on the same line.
        english = {'text': WORK + '\nIt was the sense of his own Werden that he had with him all the time.',
                   'type': 'quotation'}
        beside = {'text': WORK + '\nWir warten hier am Tor — We are waiting here at the gate', 'type': 'quotation'}
        for record in (english, beside):
            self.assertIsNone(read(record), record)
        self.assertTrue(build.reads_english(english['text'].split('\n')[1]))
        for german in ('Wir warten heute am Bahnhof auf den Bus.', 'Mir san a Volk, des wo gern wartet, so is des.',
                       'Der Song war in den Charts, und das Team war happy.'):
            self.assertFalse(build.reads_english(german), german)
        # Eligible for a place: a sentence that Wiktionary translates, and a quotation whose translation it still
        # asks for, which is shown without one. A sentence with no translation and no request is not. The English
        # beside a quotation whose reference names a translation carries that name, or is left out where the marked
        # text would be longer than an example may be: an unmarked parallel text is never shown.
        request = '(please add an English translation of this quotation)'
        named = '2001, Anna Beispiel, Ein Buch (with ABC translation)'
        page = {'word': 'warten', 'senses': [{'glosses': ['to wait'], 'examples': [
            {'text': 'Eins.', 'translation': request, 'ref': 'Ein Buch', 'type': 'quotation'},
            {'text': 'Zwei.', 'type': 'example'},
            {'text': 'Drei.', 'translation': 'Three.', 'ref': named, 'type': 'quotation'}]}]}
        taken = build.extract_en(page, 'warten', 'verb', set())['senses'][0]['ex']
        self.assertEqual([(c.text, c.translation) for c in taken], [('Eins.', None), ('Drei.', 'Three. (ABC)')])
        self.assertEqual(build.parallel_translation('Three.', "Ein Buch (with Anna Beispiel's translation)"),
                         'Three. (Anna Beispiel)')
        self.assertEqual(build.parallel_translation('Three. (ABC)', named), 'Three. (ABC)')
        self.assertEqual(build.parallel_translation('Three.', 'Ein Buch'), 'Three.')
        self.assertIsNone(build.parallel_translation('T' * (build.MAX_EX - 3), named))
        self.assertIsNone(build.parallel_translation(None, named))
        # The English title of a work, which the reference gives in square brackets after the German one, is no
        # translation of the sentence taken from the work. The extract gives it as one in two shapes: the brackets
        # closed on the title, and a space before the closing one. The sentence keeps its place and its credit and
        # has no English; a translation of the sentence beside the same reference stays.
        titled = '2001, Anna Beispiel, Ein Buch [A Book], Ort: Verlag, page 5:'
        spaced = '2001 [1991], Anna Beispiel, Ein Buch […] [A Book […] ], Ort: Verlag:'
        page = {'word': 'warten', 'senses': [{'glosses': ['to wait'], 'examples': [
            {'text': 'Vier.', 'translation': 'A Book', 'ref': titled, 'type': 'quotation'},
            {'text': 'Fünf.', 'translation': 'A Book […]', 'ref': spaced, 'type': 'quotation'},
            {'text': 'Sechs.', 'translation': 'Six.', 'ref': titled, 'type': 'quotation'}]}]}
        taken = build.extract_en(page, 'warten', 'verb', set())['senses'][0]['ex']
        self.assertEqual([(c.text, c.translation, c.source.ref) for c in taken],
                         [('Vier.', None, titled), ('Fünf.', None, spaced), ('Sechs.', 'Six.', titled)])
        self.assertIsNone(build.title_translation('A Book', titled))
        self.assertIsNone(build.title_translation('A Book […]', spaced))
        for kept, ref in (('A book', titled), ('A Book of Hours', titled), ('Book', titled), ('A Book', None),
                          ('A Book', 'Ein Buch, A Book'), (None, titled)):
            self.assertEqual(build.title_translation(kept, ref), kept, (kept, ref))
        given = build.extract_en(page, 'warten', 'verb', set(), as_given=True)['senses'][0]['ex']
        self.assertEqual([c.translation for c in given], ['A Book', 'A Book […]', 'Six.'])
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
                 'expression 1 #2: a request of an editor'),
                ('expression', (WORK, None, None), 'expression 1 #2: the work of a quotation as its sentence')):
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
        # A record of a reading decides the new sentence only when it names the card that is shown: the text, its
        # translations and what the index says of it. A reading with no card, or of another card, decides nothing.
        rulings = root / 'rulings.tsv'
        head = 'sha256\tentry_id\tsection\truling\treason\tcard\n'
        card = re.search(r'\n      card ([0-9a-f]{64})\n', said).group(1)

        def ruled(entry='1', reason='read: a plain sentence', read=card, ruling='entered'):
            rulings.write_text(head + '%s\t%s\tx\t%s\t%s\t%s\n' % (sentence_hash('Vier.'), entry, ruling, reason, read))
            return changes(a, c, '--rulings', rulings)

        code, said = ruled(read='-')
        self.assertEqual(code, 1, said)
        self.assertIn('-> OPEN: it was read on another card (none named): rulings.tsv:2 entered', said)
        code, said = ruled(read=card[:60] + 'abcd')
        self.assertEqual(code, 1, said)
        self.assertIn('-> OPEN: it was read on another card (%s)' % card[:16], said)
        code, said = ruled()
        self.assertEqual(code, 0, said)
        self.assertIn('-> rulings.tsv:2 entered: read: a plain sentence', said)
        self.assertIn('  open: 0', said)
        # A ruling for another entry decides nothing; nor does one whose reason says that nothing is decided, or a
        # ruling of another kind with the right card.
        self.assertEqual(ruled(entry='2')[0], 1)
        self.assertEqual(ruled(entry='-')[0], 1)
        self.assertEqual(ruled(reason='NOT DECIDED: for the owner')[0], 1)
        for reason in ('PENDING', 'read; tbd', 'NOT  DECIDED: two spaces', 'To   Be  Decided'):
            self.assertEqual(ruled(reason=reason)[0], 1, reason)
        code, said = ruled(ruling='open', reason='read: a plain sentence')      # the status for it, whatever the reason
        self.assertEqual(code, 1, said)
        self.assertIn('-> OPEN: no record of a reading', said)
        self.assertEqual(ruled(ruling='representation')[0], 1)
        ruled()
        # What only one of the databases has is open: a table, a value of `meta` that does not follow the build
        # (unless the command line names it), a second preposition row with the pattern and the example of the first.
        def variant(name, *statements):
            folder = root / name
            shutil.copytree(c, folder)
            with closing(sqlite3.connect(folder / 'dict.sqlite')) as conn:
                for statement in statements:
                    conn.execute(statement)
                conn.commit()
            return folder

        def tail(old, new, *args):
            code, said = changes(old, new, '--rulings', rulings, *args)
            return code, said[said.index('## 5.'):]

        code, said = tail(a, variant('t', 'CREATE TABLE extra (x)'))
        self.assertEqual(code, 1, said)
        self.assertIn('    tables: extra is only in the second database', said)
        code, said = tail(variant('t2', 'CREATE TABLE extra (x)'), c)
        self.assertIn('    tables: extra is only in the first database', said)
        m = variant('m', "UPDATE meta SET value = 'x' WHERE key = 'attribution'")
        code, said = tail(a, m)
        self.assertEqual(code, 1, said)
        self.assertIn('    attribution: OPEN', said)
        self.assertIn('  open: 1\n    meta: attribution', said)
        code, said = tail(a, m, '--meta', 'attribution')
        self.assertEqual(code, 0, said)
        self.assertIn('    attribution: approved on the command line', said)
        g = variant('g', 'INSERT INTO government (entry_id, ord, pattern, example_de, example_ru, example_en, ai) '
                    'SELECT entry_id, ord + 1, pattern, example_de, example_ru, example_en, ai FROM government')
        code, said = tail(a, g)
        self.assertEqual(code, 1, said)
        self.assertIn('  entries whose government rows changed: 1', said)
        self.assertIn('    government: new 1 #2', said)
        # A sentence taken down is looked for in its other forms.
        for taken, found, how in ((TEXT, 'Der Bus kommt morgen am Bahnhof an.', None),
                                  (TEXT, 'heute am Bahnhof auf den Bus', 'a part of it'),
                                  ('Wir warten heute', 'Er sagt: „Wir warten heute!“', 'holds it whole'),
                                  ('Wir warten heute', 'wir warten heute.', 'the same words')):
            self.assertEqual(ledger.relation(ledger.fold(taken), ledger.fold(found)), how)
        # A close form is looked for among the texts that share a run of three words with the text taken down, or
        # all its words: the comparison of the letters would call a short text with one other letter close, and the
        # search does not come to it. With three words in common before the letter that differs it is found.
        near = variant('near', "UPDATE example SET de = 'Die neue Strasze' WHERE de = 'Drei.'",
                       "UPDATE example SET de = 'Wir sehen die neue Strasze' WHERE de = 'Vier.'")
        self.assertEqual(ledger.relation(ledger.fold('Die neue Straße'), ledger.fold('Die neue Strasze')),
                         'close to it')
        self.assertEqual(ledger.other_forms({'Die neue Straße': '-'}, near / 'dict.sqlite', lists=False), [])
        hits = ledger.other_forms({'Wir sehen die neue Straße': '-'}, near / 'dict.sqlite', lists=False)
        self.assertEqual([(text, how) for _, _, _, _, text, how in hits],
                         [('Wir sehen die neue Strasze', 'close to it')])
        # The two are not the same build, and the comparison says where.
        code, said = run('same', a, c)
        self.assertEqual(code, 1)
        self.assertIn('FAIL  table example', said)
        self.assertIn('FAIL  inputs.json, the commit aside: dict-build/removed.tsv', said)
        self.assertIn('FAIL  the 226 parts of the index, as built: 1 differ', said)
        self.assertIn('FAIL  the 226 parts of the index, as packed: 1 differ', said)
        # One sentence may show two patterns: each row has its record in the index, found by the pattern too, and
        # its own card. The row that is new is open until it is read; the one that stayed is not.
        patterns = root / 'ai/government.tsv'
        row = patterns.read_text().split('\n')[1]
        patterns.write_text(patterns.read_text() + row.replace('auf + Akkusativ', '+ Dativ') + '\n')
        p = make('p')
        code, said = tail(c, p, '--meta', 'ai_data')        # the count of the patterns follows
        self.assertEqual(code, 1, said)
        self.assertIn('  open: 1\n    government: new 1 #2', said)
        self.assertNotIn('records of the index', said)
        cards = re.findall(r' \| card ([0-9a-f]{64})\n        -> OPEN: no record of a reading', said)
        self.assertEqual(len(cards), 1, said)
        rulings = root / 'read.tsv'
        rulings.write_text('sha256\tentry_id\tsection\truling\treason\tcard\n%s\t1\tgv\tentered\tread\t%s\n'
                           % (sentence_hash(TEXT), cards[0]))
        code, said = tail(c, p, '--meta', 'ai_data', '--rulings', rulings)
        self.assertEqual(code, 0, said)
        self.assertIn('  open: 0', said)
        code, said = tail(p, c, '--meta', 'ai_data')
        self.assertNotIn('records of the index', said)
        # The record of the second row changes in the index and nothing else does: the card of that row is another
        # one, so its reading decides nothing any more. A lookup by the sentence alone would find the first record
        # and print the old card.
        def indexed(name, change, source=p):
            folder = root / name
            shutil.copytree(source, folder)
            for path in sorted((folder / 'sources').glob('[0-9]*.json')):
                data = json.loads(path.read_text(encoding='utf-8'))
                if '1' in data['e']:
                    change(data['e']['1'])
                    path.write_text(json.dumps(data, ensure_ascii=False), encoding='utf-8')
            return folder

        def second_row(record):
            self.assertEqual([x['pt'] for x in record['gv']], ['auf + Akkusativ', '+ Dativ'])
            record['gv'][1]['g'] = 'another sense'

        code, said = tail(c, indexed('p2', second_row), '--meta', 'ai_data', '--rulings', rulings)
        self.assertEqual(code, 1, said)
        self.assertIn('-> OPEN: it was read on another card (%s)' % cards[0][:16], said)
        self.assertNotIn(' | card %s\n' % cards[0], said)
        # An index that does not answer the government rows one for one gives no card at all.
        code, said = tail(c, indexed('p3', lambda record: record['gv'].reverse()), '--meta', 'ai_data',
                          '--rulings', rulings)
        self.assertEqual(code, 1, said)
        self.assertIn('the new index answers the government rows of each entry one for one: NO, 1 entries', said)
        self.assertIn('    government: the new index and the rows of 1 entries', said)
        self.assertIn('    index: the new build: entry 1: record 1 of its government rows is of another sentence or '
                      'another pattern than row 1', said)
        # A sentence that stayed and has no record in the new index is open, though no record of the new index
        # differs from its record in the old one: the names of the database and of the index are walked together.
        def without_one(record):
            record['x'] = [x for x in record['x'] if x['h'] != sentence_hash('Drei.')[:16]]

        code, said = changes(c, indexed('p4', without_one, source=c), '--rulings', root / 'rulings.tsv')
        self.assertEqual(code, 1, said)
        self.assertIn('x 1 %s: 0 records of the index for 1 sentences in 1 rows of the entry'
                      % sentence_hash('Drei.')[:16], said)
        # A record of the index that no sentence of the entry answers is open too.
        def one_more(record):
            record['x'].append(dict(record['x'][0], h='0123456789abcdef'))

        code, said = changes(c, indexed('p5', one_more, source=c), '--rulings', root / 'rulings.tsv')
        self.assertEqual(code, 1, said)
        self.assertIn('x 1 0123456789abcdef: 1 records of the index for 0 sentences in 0 rows of the entry', said)
        # A reference changes. reference-fixes.tsv explains the change only where the reference it is keyed by is the
        # one the old index shows: a row for another reference with the same new value explains nothing. A ruling
        # `reference` decides it when it names the card that the new build shows, and only then.
        fixes = root / 'reference-fixes.tsv'

        def cited(record):
            for x in record['x']:
                if x['h'] == sentence_hash('Drei.')[:16]:
                    x['r'] = 'Anna Beispiel: Ein Buch'

        q = indexed('q', cited, source=c)
        fixes.write_text('sha256\treference\tnote\n%s\tAnna Beispiel: Ein Buch\ttest\n'
                         % hashlib.sha256('Ein Heft'.encode()).hexdigest())
        code, said = changes(c, q, '--rulings', root / 'rulings.tsv')
        self.assertEqual(code, 1, said)
        self.assertNotIn('reference-fixes.tsv: the reference the old index shows', said)
        card = re.search(r'\n      card ([0-9a-f]{64})\n      -> OPEN: no ruling `reference`', said).group(1)
        fixes.write_text('sha256\treference\tnote\n%s\tAnna Beispiel: Ein Buch\ttest\n'
                         % hashlib.sha256('test'.encode()).hexdigest())
        code, said = changes(c, q, '--rulings', root / 'rulings.tsv')
        self.assertEqual(code, 0, said)
        self.assertIn('reference-fixes.tsv: the reference the old index shows, as corrected by hand', said)
        # A row for the old reference under this sentence alone explains it too; under another sentence it does not.
        for sentence, code in (('Drei.', 0), ('Vier.', 1)):
            fixes.write_text('sha256\treference\tnote\n%s\tAnna Beispiel: Ein Buch\ttest\n'
                             % index.reference_key('test', sentence))
            self.assertEqual(changes(c, q, '--rulings', root / 'rulings.tsv')[0], code, sentence)
        fixes.write_text('sha256\treference\tnote\n')
        both = root / 'both.tsv'
        for read, code in (('-', 1), (card[:60] + 'abcd', 1), (card, 0)):
            both.write_text((root / 'rulings.tsv').read_text() + '%s\t1\tx\treference\tread: the book is its source'
                            '\t%s\n' % (sentence_hash('Drei.'), read))
            self.assertEqual(changes(c, q, '--rulings', both)[0], code)
        # The same for a sentence whose translation changed: the ruling `changed` names the new card.
        t = variant('t3', "UPDATE example SET en = 'Three!' WHERE de = 'Drei.'")
        code, said = changes(c, t, '--rulings', root / 'rulings.tsv')
        self.assertEqual(code, 1, said)
        card = re.search(r'\n      card ([0-9a-f]{64})\n      -> OPEN: no ruling `changed`', said).group(1)
        for read, code in (('-', 1), (card[:60] + 'abcd', 1), (card, 0)):
            both.write_text((root / 'rulings.tsv').read_text()
                            + '%s\t1\tx\tchanged\tread: a better translation\t%s\n' % (sentence_hash('Drei.'), read))
            self.assertEqual(changes(c, t, '--rulings', both)[0], code)
        # Two rows of an entry show one sentence under one pattern, each with its record. The record of the second
        # changes: its card is another one than the card of the first, and a ruling read on the first decides nothing.
        twice = ('INSERT INTO government (entry_id, ord, pattern, example_de, example_ru, example_en, ai) '
                 'SELECT entry_id, ord + 1, pattern, example_de, example_ru, example_en, ai FROM government')

        def doubled(sense):
            return lambda record: record['gv'].append(dict(record['gv'][0], g=sense))

        o2 = indexed('o2', doubled('one sense'), source=variant('o2v', twice))
        n2 = indexed('n2', doubled('another sense'), source=variant('n2v', twice))

        def between(*more):
            return run('changes', '--old', o2 / 'dict.sqlite', '--old-sources', o2 / 'sources',
                       '--new', n2 / 'dict.sqlite', '--new-sources', n2 / 'sources', *more)

        shown = ledger.Build(n2 / 'dict.sqlite', n2 / 'sources')
        row = shown.government[1][1]
        first, second = (ledger.card_digest(shown, 1, 'gv', TEXT, (row[1],) + tuple(row[3:]), nth) for nth in (1, 2))
        self.assertNotEqual(first, second)
        code, said = between()
        self.assertEqual(code, 1, said)
        self.assertIn('(row 2 of 2 that show it)', said)
        self.assertIn('      card %s\n      -> OPEN: no ruling `reference`' % second, said)
        for read, code in ((first, 1), (second, 0)):
            both.write_text('sha256\tentry_id\tsection\truling\treason\tcard\n%s\t1\tgv\treference\tread\t%s\n'
                            % (sentence_hash(TEXT), read))
            self.assertEqual(between('--rulings', both)[0], code, read)
        # A row that shows a pattern alone answers an example of that pattern that went, one for one: a row more
        # than the examples that went is open.
        alone = "INSERT INTO government (entry_id, ord, pattern) VALUES (1, %d, 'auf + Akkusativ')"
        went = 'UPDATE government SET example_de = NULL, example_ru = NULL, example_en = NULL, ai = 0'
        surplus = 'OPEN: a row of the pattern alone, and no example of the pattern went for it'
        explained = '-> the pattern alone: its example is gone'

        def patterns_alone(n, keep=True):
            def change(record):
                record['gv'] = record['gv'][:1 if keep else 0] + [{'pt': 'auf + Akkusativ'} for _ in range(n)]
            return change

        code, said = tail(c, indexed('b2', patterns_alone(2), source=variant('b2v', alone % 2, alone % 3)))
        self.assertEqual((said.count(surplus), said.count(explained)), (2, 0), said)
        code, said = tail(c, indexed('b1', patterns_alone(1, keep=False), source=variant('b1v', went)))
        self.assertEqual((said.count(surplus), said.count(explained)), (0, 1), said)
        code, said = tail(c, indexed('b3', patterns_alone(2, keep=False), source=variant('b3v', went, alone % 2)))
        self.assertEqual((said.count(surplus), said.count(explained)), (1, 1), said)
        # The whole of a build: a record of the index that names no sentence, and an entry that only the index has,
        # are open, though no sentence lacks its record.
        code, said = changes(c, indexed('p6', lambda record: record['x'].append({'s': 'x'}), source=c),
                             '--rulings', root / 'rulings.tsv')
        self.assertEqual(code, 1, said)
        self.assertIn('    index: the new build: entry 1: 4 records of the index for 3 examples', said)
        p7 = root / 'p7'
        shutil.copytree(c, p7)
        part = sorted((p7 / 'sources').glob('[0-9]*.json'))[0]
        data = json.loads(part.read_text(encoding='utf-8'))
        data['e']['7777'] = {'w': 'x', 'p': 'noun', 'pg': {'de': ['x']}}
        part.write_text(json.dumps(data, ensure_ascii=False), encoding='utf-8')
        code, said = changes(c, p7, '--rulings', root / 'rulings.tsv')
        self.assertEqual(code, 1, said)
        self.assertIn('    index: the new build: entry 7777: in the index and not in the database', said)
        # The README of an archive names its database once, in its field: one without the value is equal to none.
        b9 = root / 'b9'
        shutil.copytree(b, b9)
        name = 'dict-sources-%s.zip' % RELEASE
        with zipfile.ZipFile(b / name) as z, zipfile.ZipFile(b9 / name, 'w') as out:
            for member in z.namelist():
                raw = z.read(member)
                out.writestr(member, raw.replace(file_sha256(b / 'dict.sqlite').encode(), b'')
                             if member.endswith('README.txt') else raw)
        code, said = run('same', a, b9)
        self.assertEqual(code, 1, said)
        self.assertIn('FAIL  README.txt names its database once, in its field', said)
        self.assertIn('FAIL  README.txt, the SHA-256 of the database aside', said)

    def test_index_population(self):
        # The rows of a database and the records of an index answer each other one for one, or a line says where.
        def population(statements=(), change=None):
            db = sqlite3.connect(':memory:')
            self.addCleanup(db.close)
            db.executescript(
                'CREATE TABLE entry (id, lemma, pos, en, ru, freq_rank); CREATE TABLE example (entry_id, ord, de);'
                'CREATE TABLE government (entry_id, ord, pattern, example_de);'
                'CREATE TABLE expression (entry_id, ord, de);'
                "INSERT INTO entry VALUES (1, 'warten', 'verb', 'wait', NULL, 1), (2, 'Bus', 'noun', 'bus', NULL, 2);"
                "INSERT INTO example VALUES (1, 1, 'Eins.'), (1, 2, 'Zwei.');"
                "INSERT INTO government VALUES (1, 1, 'auf + Akkusativ', 'Drei.'), (1, 2, 'an + Dativ', NULL);"
                "INSERT INTO expression VALUES (1, 1, 'Bus'), (1, 2, 'kein Eintrag');")
            for statement in statements:
                db.execute(statement)
            records = {1: {'w': 'warten', 'p': 'verb', 'pg': {'de': ['warten']},
                           'x': [{'h': sentence_hash(t)[:16]} for t in ('Eins.', 'Zwei.')],
                           'gv': [{'pt': 'auf + Akkusativ', 'h': sentence_hash('Drei.')[:16]}, {'pt': 'an + Dativ'}],
                           'xp': [['Bus', 2]]},
                       2: {'w': 'Bus', 'p': 'noun', 'pg': {'de': ['Bus']}}}
            if change:
                change(records)
            return index.index_population(db, records)

        self.assertEqual(population(), [])
        for found, statements, change in (
                ('entry 1: 1 records of the index for 2 examples', (), lambda r: r[1]['x'].pop()),
                ('entry 1: 3 records of the index for 2 examples', (), lambda r: r[1]['x'].append({'s': 'x'})),
                ('entry 1: record 2 of its examples is of another sentence or another pattern than row 2', (),
                 lambda r: r[1]['x'].reverse() or r[1]['x'].reverse() or r[1]['x'][1].update(h='0123456789abcdef')),
                ('entry 1: record 1 of its government rows is of another sentence or another pattern than row 1', (),
                 lambda r: r[1]['gv'][0].update(pt='an + Dativ')),
                ('entry 1: record 2 of its government rows is of another sentence or another pattern than row 2', (),
                 lambda r: r[1]['gv'][1].update(h=sentence_hash('Drei.')[:16])),
                # two government rows at one place, with a record for each: the rows are not numbered one by one
                ('entry 1: its rows of the table government are not numbered from 1 without a gap or a repeat',
                 ('UPDATE government SET ord = 1',), None),
                ('entry 1: its rows of the table example are not numbered from 1 without a gap or a repeat',
                 ('UPDATE example SET ord = 3 WHERE ord = 2',), None),
                ('entry 3: in the index and not in the database', (), lambda r: r.update({3: dict(r[2])})),
                ('entry 2: in the database and not in the index', (), lambda r: r.pop(2)),
                ('entry 2: the index names another headword or part of speech', (), lambda r: r[2].update(p='verb')),
                ('table example: 1 rows of entry 9, which the database does not have',
                 ("INSERT INTO example VALUES (9, 1, 'Neun.')",), None),
                ('entry 1: its links are not those of its expressions', (), lambda r: r[1].update(xp=[])),
                ('entry 2: its record of the index is no record', (), lambda r: r.update({2: []}))):
            self.assertIn(found, population(statements, change), found)
        # A line holds numbers and the names of tables: a number that is none is not printed.
        said = population(("UPDATE example SET entry_id = 'Anna Beispiel' WHERE ord = 2",))
        self.assertTrue(said and not any('Anna' in line for line in said), said)
        # And the field of the README that names the database of an archive.
        digest = 'ab' * 32
        readme = 'Words.\nRelease: %s\nDatabase SHA-256: %s\n' % (RELEASE, digest)
        self.assertEqual(index.readme_without_database(readme, digest),
                         'Words.\nRelease: %s\nDatabase SHA-256: \n' % RELEASE)
        for bad in (readme.replace(digest, ''), readme.replace('Database SHA-256: ' + digest + '\n', ''),
                    readme + 'Database SHA-256: %s\n' % digest, readme + digest + '\n',
                    readme.replace('Database SHA-256: ', 'Database: '), readme.replace(digest, digest + ' x')):
            self.assertIsNone(index.readme_without_database(bad, digest), bad)
        self.assertIsNone(index.readme_without_database(readme, None))

    def test_quotation_policy_prints_a_bounded_list(self):
        # A database without its index fails in every example: the first rows of a kind are printed, every one is
        # counted, and the exit status follows the count.
        def said(every):
            policy, out = quotation_policy.Policy(every), io.StringIO()
            with redirect_stdout(out):
                for n in range(quotation_policy.SHOWN + 30):
                    policy.fail('no verdict', 'row %d' % n)
                policy.fail('sources', 'no archive')
            self.assertEqual(policy.failures, {'no verdict': quotation_policy.SHOWN + 30, 'sources': 1})
            return out.getvalue().splitlines()

        lines = said(False)
        self.assertEqual(len(lines), quotation_policy.SHOWN + 2)
        self.assertEqual(lines[-2], 'FAIL  no verdict: more of this kind are counted and not printed (--all prints '
                         'every one)')
        self.assertEqual(lines[-1], 'FAIL  sources: no archive')
        self.assertEqual(len(said(True)), quotation_policy.SHOWN + 31)

    def test_quotation_policy(self):
        root = self.fixture()
        private = root.parent / 'private/dict-build'
        QUOTED, SAYING, PLAIN = 'Wir warten gern und lange.', 'Wer wartet, der gewinnt.', 'Wir warten morgen.'
        CREDITED = 'Wir warten heute am Bahnhof auf den Bus. (Anna Beispiel)'
        WEB = 'Wir warten heute am Bahnhof auf den Zug. (Internetbeleg)'
        SPOKEN, CUT, LOST = '„Wartest du schon lange hier?“', 'Wir […] warten.', 'Der Zug kommt bald.'
        TRANSLATED = 'Der Zug wartet am Bahnsteig.'
        with gzip.open(root / build.SOURCES[0]['path'], 'wt', encoding='utf-8') as f:
            examples = [{'text': TEXT, 'ref': 'test'}, {'text': QUOTED}, {'text': PLAIN}]
            other = [{'text': CREDITED}, {'text': WEB}]
            f.write(json.dumps({'word': 'warten', 'pos': 'verb', 'proverbs': [{'word': SAYING}], 'senses': [
                {'glosses': ['warten'], 'examples': examples}, {'glosses': ['bleiben'], 'examples': other}]}) + '\n')
            # A text in quotation marks, an omission mark in three words, a reference that names nothing (the index
            # gets none), and a sentence whose translation the classifier keeps private.
            more = [{'text': SPOKEN}, {'text': CUT}, {'text': LOST, 'ref': 'Internetbeleg'}]
            f.write(json.dumps({'word': 'Zug', 'pos': 'noun', 'senses': [
                {'glosses': ['Zug'], 'examples': more}, {'glosses': ['Bahn'], 'examples': [{'text': TRANSLATED}]}]})
                    + '\n')
        (private / 'ai/examples-quotes.tsv').write_text('de\tru\ten\n%s\tRU\tEN\n' % TRANSLATED)
        (private / 'ai/expressions-quotes.tsv').write_text('de\tru\ten\n')
        verdicts = root / 'quotations.tsv'
        verdicts.write_text(verdicts.read_text() + ''.join(
            '%s\tquotation\t-\ttest\n' % sentence_hash(t) for t in (TEXT, QUOTED, SAYING)))
        sets = root / 'sets'
        sets.mkdir()
        (sets / 'demo.test.wortschatz').write_text(
            json.dumps({'units': [{'de': 'warten', 'sDe': 'Wir lernen heute gern.'}]}))
        db, archive = root / 'out/dict.sqlite', root / 'out' / ('dict-sources-%s.zip' % RELEASE)
        rulings = private / ('rulings-%s.tsv' % RELEASE)
        accepted = private / ('acceptance-%s.json' % RELEASE)
        head = 'sha256\tentry_id\tsection\truling\treason\tde\n'
        missing = 'acceptance: release %s has no acceptance (private/dict-build/acceptance-%s.json)' % (
            RELEASE, RELEASE)

        def publish():
            self.cli(root / 'build_dict.py', '--release', RELEASE)
            self.cli(root / 'sources_release.py', '--release', RELEASE, '--db', db, '--sources', root / 'out/sources',
                     '--out', archive)
            with zipfile.ZipFile(archive) as z:
                manifest = hashlib.sha256(z.read(RELEASE + '/manifest.json')).hexdigest()
            (root / 'releases.tsv').write_text('release\tdb_sha256\tmanifest_sha256\n%s\t%s\t%s\n'
                                               % (RELEASE, file_sha256(db), manifest))

        def policy(*lines, database=db, more=()):
            proc = subprocess.run([sys.executable, '-I', root / 'quotation_policy.py', '--db', database,
                                   '--sets', sets, *more], capture_output=True, text=True)
            self.assertEqual(proc.stderr, '', proc.stderr)
            failed = [line for line in proc.stdout.splitlines() if line.startswith('FAIL')]
            self.assertEqual(proc.returncode, 1 if failed else 0, proc.stdout)
            self.assertEqual(len(failed), len(lines), proc.stdout)
            for line in lines:
                self.assertIn('FAIL  ' + line, proc.stdout)
            self.assertIn('%d failures' % len(lines), proc.stdout)
            # No text is printed, and no path: a path is what the caller supplied.
            self.assertFalse(any(t in proc.stdout for t in (QUOTED, SAYING, PLAIN, WEB, SPOKEN, LOST, str(root))))
            return proc.stdout

        def at(section, text):
            table, column = {'x': ('example', 'de'), 'gv': ('government', 'example_de'),
                             'xp': ('expression', 'de')}[section]
            with closing(sqlite3.connect(db)) as conn:
                found = conn.execute('SELECT entry_id, ord FROM %s WHERE %s = ?' % (table, column),
                                     (text,)).fetchone()
            self.assertIsNotNone(found, 'the database does not show this text of the test (%s)' % section)
            return 'entry %d %s #%d %s' % (*found[:1], section, found[1], sentence_hash(text)[:16])

        def row(text, section, ruling='kept', reason='read: a plain line', entry=None):
            entry = at(section, text).split()[1] if entry is None else entry
            return '%s\t%s\t%s\t%s\t%s\t%s\n' % (sentence_hash(text), entry, section, ruling, reason, text)

        publish()
        # A quotation with a reference is accounted for. Without one, a verdict, a private translation, a credit or
        # an omission mark in the text or a label of the web is a sign, and a sign needs a decision that the text
        # stays: an ending alone accounts for nothing, nor does the length of the text. Every expression needs the
        # decision. A text in quotation marks needs a verdict. There are no rulings yet, and no acceptance.
        bare = 'a quotation (%s) with no reference and no decision in the rulings that it stays here'
        signs = ((QUOTED, 'x', 'quotations.tsv'), (CREDITED, 'x', 'a credit or an omission mark in the text'),
                 (WEB, 'x', 'a credit or an omission mark in the text'),
                 (CUT, 'x', 'a credit or an omission mark in the text'),
                 (TRANSLATED, 'x', 'a private translation'), (TEXT, 'gv', 'quotations.tsv'))
        open_ = ['no decision: %s: %s' % (at(section, text), bare % why) for text, section, why in signs]
        open_.append('no decision: %s: a quotation (quotations.tsv) with no decision in the rulings that it stays here'
                     % at('xp', SAYING))
        spoken = 'no verdict: %s: opens with a quotation mark and has no reference, no verdict' % at('x', SPOKEN)
        unread = 'rulings: the rulings of the release cannot be read (%s)'
        policy(unread % 'FileNotFoundError', spoken, missing, *open_)
        kept = [row(text, section) for text, section, _ in signs] + [row(SAYING, 'xp')]
        rulings.write_text(head + ''.join(kept))
        said = policy(spoken, missing)
        for name, quotations, credited, ruled in (('examples', 6, 1, 5), ('preposition examples', 1, 0, 1),
                                                  ('expressions', 1, 0, 1)):
            self.assertIn('%-20s %6d quotations: %d with a reference, %d kept by a ruling'
                          % (name, quotations, credited, ruled), said)
        # The verdict of a reader settles the text in quotation marks: ordinary speech, or someone's words.
        verdicts.write_text(verdicts.read_text() + '%s\tordinary\t-\tinvented dialogue\n' % sentence_hash(SPOKEN))
        self.assertIn('1 more in quotation marks, read as ordinary', policy(missing))

        # The false passes of the first gate. A decision for another entry or another section decides nothing; a
        # record that a sentence entered is no decision to keep a quotation; and a row that cannot be a ruling stops
        # the reading with its line and the kind of the error: a hash that is not the hash of its text, a hash in
        # capitals, a word that is no ruling, no reason, no entry or no section for a decision to keep, and a text
        # that is kept and taken down in one place.
        rulings.write_text(head + ''.join(kept).replace(row(QUOTED, 'x'), row(QUOTED, 'x', entry='7')))
        policy(open_[0], missing)
        rulings.write_text(head + ''.join(kept).replace(row(TEXT, 'gv'), row(TEXT, 'x', entry='1')))
        policy(open_[5], missing)
        rulings.write_text(head + ''.join(kept).replace(row(QUOTED, 'x'), row(QUOTED, 'x', ruling='entered')))
        policy(open_[0], missing)
        # Nor is a row that keeps a text with a reason that says nothing is decided: it is a ruling by its form only.
        for reason in ('NOT DECIDED: for the owner', 'read; not decided yet', 'to be decided', 'PENDING', 'tbd',
                       'NOT  DECIDED: two spaces'):
            rulings.write_text(head + ''.join(kept).replace(row(QUOTED, 'x'), row(QUOTED, 'x', reason=reason)))
            policy(open_[0], missing)
        # The status for it is the ruling `open`: a row that waits for its decision keeps nothing, whatever it says.
        rulings.write_text(head + ''.join(kept).replace(row(QUOTED, 'x'), row(QUOTED, 'x', ruling='open')))
        policy(open_[0], missing)
        rulings.write_text(head + ''.join(kept).replace(row(SAYING, 'xp'),
                                                        row(SAYING, 'xp', 'credited', 'UNDECIDED')))
        policy(open_[6], missing)
        line = len(kept) + 2
        for bad in (row(PLAIN, 'x').replace(PLAIN, QUOTED),
                    row(PLAIN, 'x').replace(sentence_hash(PLAIN), sentence_hash(PLAIN).upper()),
                    row(PLAIN, 'x', ruling='approved'), row(PLAIN, 'x', reason=' '), row(PLAIN, 'x', entry=''),
                    row(PLAIN, 'x').replace('\tx\t', '\t\t'), row(QUOTED, 'x', ruling='removed')):
            rulings.write_text(head + ''.join(kept) + bad)
            policy(unread % ('ValueError, line %d' % line), missing, *open_)
        rulings.write_text('sha256\tentry_id\tsection\truling\treason\n')
        policy(unread % 'ValueError', missing, *open_)
        # A text the rulings take down, a sentence of removed.tsv and a line of not-examples.tsv may not be shown.
        rulings.write_text(head + ''.join(kept) + row(PLAIN, 'x', ruling='removed', reason='test'))
        policy('taken down: %s: the rulings take it down, and it is shown' % at('x', PLAIN), missing)
        (root / 'removed.tsv').write_text(HEADER + sentence_hash(PLAIN) + '\t2026-12-26\ttest\n')
        policy('taken down: %s: the rulings take it down, and it is shown' % at('x', PLAIN),
               'removed: %s: removed.tsv takes this text down' % at('x', PLAIN), missing)
        # Every hash of removed.tsv needs its text in the rulings: without it no other form can be looked for.
        rulings.write_text(head + ''.join(kept))
        policy('removed: %s: removed.tsv takes this text down' % at('x', PLAIN),
               'removed: 1 texts of removed.tsv have no row `removed` in the rulings, first %s'
               % sentence_hash(PLAIN)[:16], missing)
        (root / 'removed.tsv').write_text(HEADER + sentence_hash(PLAIN)[:60] + 'abcd\t2026-12-26\ttest\n')
        policy('removed: a hash of removed.tsv shares its first 16 digits with a sentence that is shown',
               'removed: 1 texts of removed.tsv have no row `removed` in the rulings', missing)
        # Another form of a text taken down is found: the same words, a text that holds it, a headword. It stays
        # only where a ruling `representation` says so, and one whose reason says that nothing is decided says nothing.
        OTHER, HELD = 'wir warten morgen', 'Wir warten gern'
        for taken, found in ((OTHER, 'example 1 #%s %s: has the same words as' % (at('x', PLAIN).split('#')[1][0],
                                                                                 sentence_hash(PLAIN)[:16])),
                             (HELD, 'example 1 #%s %s: holds' % (at('x', QUOTED).split('#')[1][0],
                                                                  sentence_hash(QUOTED)[:16]))):
            (root / 'removed.tsv').write_text(HEADER + sentence_hash(taken) + '\t2026-12-26\ttest\n')
            down = '%s\t-\t-\tremoved\ttest\t%s\n' % (sentence_hash(taken), taken)
            rulings.write_text(head + ''.join(kept) + down)
            policy('removed: %s a text that was taken down, and no ruling `representation` has decided that it stays'
                   % found, missing)
            shown = PLAIN if taken == OTHER else QUOTED
            rulings.write_text(head + ''.join(kept) + down
                               + row(shown, 'x', 'representation', 'NOT DECIDED: to be read'))
            policy('removed: %s a text that was taken down' % found, missing)
            rulings.write_text(head + ''.join(kept) + down + row(shown, 'x', 'representation', 'another sentence'))
            policy(missing)
        (root / 'removed.tsv').write_text(HEADER + sentence_hash('warten') + '\t2026-12-26\ttest\n')
        rulings.write_text(head + ''.join(kept) + '%s\t-\t-\tremoved\ttest\twarten\n' % sentence_hash('warten'))
        # A headword that is taken down fails as a headword, and in the built-in set that teaches the word.
        policy('removed: entry 1: its headword is a text that removed.tsv takes down',
               'sets: set 1 of the folder holds a text that is a quotation of the dictionary or was taken down: %s'
               % sentence_hash('warten')[:16], missing)
        (root / 'removed.tsv').write_text(HEADER)
        rulings.write_text(head + ''.join(kept))
        (root / 'not-examples.tsv').write_text(
            NOT_EXAMPLES + 'warten\tverb\t%s\t2026-12-26\ttest\n' % sentence_hash(PLAIN))
        policy('removed: %s: not-examples.tsv: no example of this entry' % at('x', PLAIN), missing)
        (root / 'not-examples.tsv').write_text(NOT_EXAMPLES)
        # No text of a built-in set is a quotation of the dictionary: by its hash, and by its words against every
        # quotation that is shown, also one whose credit is a reference of the index.
        for text in (QUOTED, 'wir warten gern und lange', SAYING.upper(), TEXT.lower(), TRANSLATED):
            (sets / 'demo.more.wortschatz').write_text(
                json.dumps({'node': {'children': [{'units': [{'line': text}]}]}}))
            policy('sets: set 1 of the folder holds a text that is a quotation of the dictionary or was taken down: %s'
                   % sentence_hash(text)[:16], missing)
        (sets / 'demo.more.wortschatz').write_text('{')
        policy('sets: set 1 of the folder cannot be read (JSONDecodeError, line 1)', missing)
        (sets / 'demo.more.wortschatz').unlink()
        # What is missing or cannot be read is a failure, never a pass, and an error repeats nothing that a file
        # holds: the sets, a list, a date in a list, the private lists, the archive, its approval, the release.
        shutil.move(sets / 'demo.test.wortschatz', root / 'kept.wortschatz')
        policy('sets: no built-in set in the folder of the sets', missing)
        shutil.move(root / 'kept.wortschatz', sets / 'demo.test.wortschatz')
        shutil.move(root / 'quotations.tsv', root / 'kept.tsv')
        policy('lists: dict-build/quotations.tsv cannot be read (FileNotFoundError)', spoken, missing)
        shutil.move(root / 'kept.tsv', root / 'quotations.tsv')
        (root / 'removed.tsv').write_text(HEADER + sentence_hash(OTHER) + '\t2026-13-45 Anna Beispiel\ttest\n')
        self.assertNotIn('Anna', policy('lists: dict-build/removed.tsv cannot be read (ValueError)', missing))
        (root / 'removed.tsv').write_text(HEADER)
        quotes = private / 'ai/examples-quotes.tsv'
        shutil.move(quotes, root / 'kept.tsv')
        policy('lists: private/dict-build/ai/examples-quotes.tsv cannot be read (FileNotFoundError)', missing)
        quotes.write_text('text\tru\ten\n')
        policy('lists: private/dict-build/ai/examples-quotes.tsv cannot be read (ValueError)', missing)
        shutil.move(root / 'kept.tsv', quotes)
        shutil.move(private.parent, root / 'kept')
        policy('lists: the private repository is not mounted at private/', unread % 'FileNotFoundError', missing,
               *open_[:4], *open_[5:])
        shutil.move(root / 'kept', private.parent)
        register = (root / 'releases.tsv').read_text()
        no_index = 'sources: the references of the examples were not checked: there is no index to read'
        # The manifest approved for the release is another one; the database approved for it is another one.
        (root / 'releases.tsv').write_text(register[:-5] + 'abcd\n')
        policy('sources: no approved sources archive of the release of the database', no_index, missing)
        pinned = register.split('\n')[1].split('\t')
        (root / 'releases.tsv').write_text(register.replace(pinned[1], pinned[1][:60] + 'abcd'))
        policy('sources: releases.tsv names another database for this release than the one that is read', missing)
        (root / 'releases.tsv').write_text('release\tdb_sha256\tmanifest_sha256\n')
        policy('sources: the release of the database is not in dict-build/releases.tsv', no_index, missing)
        (root / 'releases.tsv').write_text('release\tdb_sha256\n')
        policy('sources: dict-build/releases.tsv or redactions.tsv cannot be read (ValueError)',
               'sources: the release of the database is not in dict-build/releases.tsv', no_index, missing)
        (root / 'releases.tsv').write_text(register)
        # An archive with a member that is not the one its manifest names is no index.
        shutil.copyfile(archive, root / 'kept.zip')
        with zipfile.ZipFile(root / 'kept.zip') as z, zipfile.ZipFile(archive, 'w') as out:
            for name in z.namelist():
                out.writestr(name, z.read(name) + (b' ' if name.endswith(index.CHUNKS[0]) else b''))
        policy('sources: the sources archive cannot be read as one (ValueError)', no_index, missing)
        shutil.move(root / 'kept.zip', archive)

        # The acceptance. It is written when every check passes, and one more: a text that an extract gives with a
        # source and the index without needs the decision too.
        lost = 'no decision: %s: an extract gives it with a source, the index has no reference for it' % at('x', LOST)
        said = policy(lost, more=['--accept'])
        self.assertIn('the acceptance is not written', said)
        self.assertFalse(accepted.exists())
        kept.append(row(LOST, 'x'))
        rulings.write_text(head + ''.join(kept))
        said = policy(more=['--accept'])
        self.assertIn('extracts                  1 more examples that an extract gives with a source', said)
        self.assertIn('acceptance: written to private/dict-build/acceptance-%s.json' % RELEASE, said)
        record = json.loads(accepted.read_text())
        self.assertEqual((record['release'], record['db_sha256'], record['rulings_sha256']),
                         (RELEASE, file_sha256(db), file_sha256(rulings)))
        self.assertEqual(sorted(record['public']), ['not-examples.tsv', 'not-government.tsv', 'quotations.tsv',
                                                    'removed.tsv', 'suppressed-entries.tsv'])
        self.assertEqual(record['format'], quotation_policy.FORMAT)
        self.assertIn('0 failures: the database may ship as far as its quotations go', policy())
        # A list that changed after the acceptance fails, whichever it is; so do other sets. The stale review is
        # replaced only when the command says that a new review stands behind it.
        was = 'not what was accepted for release ' + RELEASE
        rulings.write_text(head + ''.join(kept) + row(PLAIN, 'x', 'changed', 'another translation'))
        policy('acceptance: the list of the rulings: ' + was)
        quotes.write_text('de\tru\ten\n')
        policy('acceptance: the list of the rulings: ' + was,
               'acceptance: private/dict-build/ai/examples-quotes.tsv: ' + was)
        quotes.write_text('de\tru\ten\n%s\tRU\tEN\n' % TRANSLATED)
        (root / 'not-examples.tsv').write_text(
            NOT_EXAMPLES + 'Zug\tverb\t%s\t2026-12-26\ttest\n' % sentence_hash(PLAIN))
        (sets / 'demo.more.wortschatz').write_text(json.dumps({'units': [{'de': 'Zug'}]}))
        policy('acceptance: the list of the rulings: ' + was, 'acceptance: dict-build/not-examples.tsv: ' + was,
               'acceptance: the built-in sets: ' + was)
        (root / 'not-examples.tsv').write_text(NOT_EXAMPLES)
        (sets / 'demo.more.wortschatz').unlink()
        said = policy('acceptance: the list of the rulings: not what was accepted for this release before',
                      more=['--accept'])
        self.assertIn('the acceptance is not written: --replace says that a new review stands behind it', said)
        self.assertIn('acceptance: replaced, after a new review: the list of the rulings',
                      policy(more=['--accept', '--replace']))
        policy()
        # The same inputs built again: another database by the time of its build, the same content. The gate refuses
        # the acceptance of the first build, and the same command writes it for this one without a new review.
        content = record['content_sha256']
        publish()
        policy('acceptance: the database: ' + was, 'acceptance: the sources archive: ' + was)
        said = policy(more=['--accept'])
        self.assertIn('acceptance: the same content and the same lists as accepted before; it names this build now',
                      said)
        record = json.loads(accepted.read_text())
        self.assertEqual((record['content_sha256'], record['db_sha256']), (content, file_sha256(db)))
        policy()
        # The archive of the release is not the index of another database, and the acceptance is not of it either.
        shutil.copyfile(db, root / 'other.sqlite')
        with closing(sqlite3.connect(root / 'other.sqlite')) as conn:
            conn.execute("UPDATE meta SET value = 'x' WHERE key = 'built_at'")
            conn.commit()
        policy('sources: releases.tsv names another database for this release than the one that is read',
               'sources: the sources archive was checked against another database than the one that is read',
               'acceptance: the database: ' + was, 'acceptance: the sources archive: ' + was,
               database=root / 'other.sqlite')
        # A release that is no name of a release is neither printed nor used in a path.
        with closing(sqlite3.connect(root / 'other.sqlite')) as conn:
            conn.execute("UPDATE meta SET value = '../../Anna Beispiel' WHERE key = 'release'")
            conn.commit()
        self.assertNotIn('Anna', policy('database: meta.release is not the name of a release',
                                        database=root / 'other.sqlite'))
        # A development build names no release: it never passes.
        self.cli(root / 'build_dict.py', '--out', root / 'dev')
        said = policy('database: the database names no release (meta.release): a development build',
                      'sources: the release of the database is not in dict-build/releases.tsv', no_index,
                      unread % 'ValueError', 'no decision: ', 'acceptance: no release, so no acceptance',
                      database=root / 'dev/dict.sqlite')
        self.assertIn('6 failures: acceptance 1, database 1, no decision 1, rulings 1, sources 2', said)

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
        (root / 'suppressed-entries.tsv').write_text(SUPPRESSED)
        (root / 'not-government.tsv').write_text(NOT_GOVERNMENT)
        (root / 'ai').mkdir()
        (root / 'ai/government.tsv').write_text(
            'lemma\tpos\tarticle\tkey_forms\twikt_ru\twikt_en\tpattern\texample_de\texample_ru\texample_en\n'
            'warten\tverb\t\t\t\t\tauf + Akkusativ\t' + TEXT + '\tRU\tEN\n')
        private = root.parent / 'private/dict-build/ai'
        private.mkdir(parents=True)
        (private / 'examples-quotes.tsv').write_text('de\tru\ten\n')
        (root / 'reference-fixes.tsv').write_text('sha256\treference\tnote\n')
        (root / 'recovered-references.tsv').write_text('sha256\treference\tfrom\tnote\n')
        wikitext = root / 'raw/dewiktionary-dump/references.tsv'   # a release input: see wikitext_references.py
        wikitext.parent.mkdir(parents=True)
        wikitext.write_text('sha256\tpage\treference\n')
        (wikitext.parent / index.WIKITEXT_DUMP.name).write_bytes(b'')     # and the dump it was read from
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

    def test_not_government(self):
        # A pattern that is not the word's gets no row, and nothing else changes: the sentence that stood under it
        # stays under the other pattern and among the examples.
        root = self.fixture()
        dewikt = next(root / s['path'] for s in build.SOURCES if s['key'] == 'dewikt')
        with gzip.open(dewikt, 'wt', encoding='utf-8') as f:
            sense = {'glosses': ['warten'], 'examples': [{'text': TEXT, 'ref': 'test'}],
                     'categories': ['Verb mit Präposition auf + Akkusativ', 'Verb mit Präposition an + Dativ']}
            f.write(json.dumps({'word': 'warten', 'pos': 'verb', 'senses': [sense]}) + '\n')
        listed = root / 'not-government.tsv'

        def make(name, rows='', error=None):
            listed.write_text(NOT_GOVERNMENT + rows)
            self.cli(root / 'build_dict.py', '--release', RELEASE, '--out', root / name, error=error)
            if error:
                return None
            with closing(sqlite3.connect(root / name / 'dict.sqlite')) as conn:
                return (conn.execute('SELECT pattern, example_de FROM government ORDER BY ord').fetchall(),
                        [de for de, in conn.execute('SELECT de FROM example')],
                        json.loads(conn.execute("SELECT value FROM meta WHERE key = 'counts'").fetchone()[0]))

        rows, examples, _ = make('a')
        self.assertEqual(rows, [('auf + Akkusativ', TEXT), ('an + Dativ', TEXT)])
        wrong = 'warten\tverb\tan + Dativ\t-\t2026-12-26\ttest\n'
        rows, shown, counts = make('b', wrong)
        self.assertEqual((rows, shown), ([('auf + Akkusativ', TEXT)], examples))
        self.assertEqual(counts['build_stats']['patterns of government left out as wrong (not-government.tsv)'], 1)
        self.assertIn('dict-build/not-government.tsv', json.loads((root / 'b/inputs.json').read_text())['files'])
        # The row of the model's list is not added in place of a pattern that the list says is wrong: an entry whose
        # patterns of Wiktionary are all left out gets the model's rows, and this one is none of them.
        rows, _, _ = make('c', wrong + 'warten\tverb\tauf + Akkusativ\t-\t2026-12-26\ttest\n')
        self.assertEqual(rows, [])
        # The ledger decides the row that is gone by the list, and the sentence is not a sentence taken down.
        for name in ('a', 'b'):
            self.cli(root / 'sources_release.py', '--release', RELEASE, '--db', root / name / 'dict.sqlite',
                     '--sources', root / name / 'sources', '--out', root / name / ('dict-sources-%s.zip' % RELEASE))
        listed.write_text(NOT_GOVERNMENT + wrong)
        proc = subprocess.run([sys.executable, '-I', root / 'release_ledger.py', 'changes', '--old',
                               root / 'a/dict.sqlite', '--old-sources', root / 'a' / ('dict-sources-%s.zip' % RELEASE),
                               '--new', root / 'b/dict.sqlite', '--new-sources', root / 'b/sources'],
                              capture_output=True, text=True)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn('-> not-government.tsv:2 test', proc.stdout)
        self.assertIn('  gone 0, new 0, moved 0, changed 0, entries with changed government rows 1', proc.stdout)
        self.assertIn('  open: 0', proc.stdout)
        # A row of the list that meets no pattern of its entry stops the build, and so does a list that is no list.
        make('d', 'warten\tverb\tin + Dativ\t-\t2026-12-26\ttest\n',
             error='not-government.tsv: 1 rows match no pattern of their entry')
        make('d', 'Zug\tnoun\tan + Dativ\t-\t2026-12-26\ttest\n',
             error='not-government.tsv: 1 rows match no pattern of their entry')
        # A sentence that holds the preposition and does not show the pattern is passed over for that pattern alone:
        # the row stands without it, the other pattern keeps it, and it stays an example.
        unfit = 'warten\tverb\tan + Dativ\t%s\t2026-12-26\ttest\n' % hashlib.sha256(TEXT.encode()).hexdigest()
        rows, shown, counts = make('e', unfit)
        self.assertEqual((rows, shown), ([('auf + Akkusativ', TEXT), ('an + Dativ', None)], examples))
        self.assertEqual(counts['build_stats']['sentences passed over for a pattern of government '
                                               '(not-government.tsv)'], 1)
        self.cli(root / 'sources_release.py', '--release', RELEASE, '--db', root / 'e/dict.sqlite',
                 '--sources', root / 'e/sources', '--out', root / 'e' / ('dict-sources-%s.zip' % RELEASE))
        proc = subprocess.run([sys.executable, '-I', root / 'release_ledger.py', 'changes', '--old',
                               root / 'a/dict.sqlite', '--old-sources', root / 'a' / ('dict-sources-%s.zip' % RELEASE),
                               '--new', root / 'e/dict.sqlite', '--new-sources', root / 'e/sources'],
                              capture_output=True, text=True)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertIn('-> not-government.tsv:2 test', proc.stdout)
        self.assertIn('-> the pattern alone: its example is gone', proc.stdout)
        self.assertIn('  open: 0', proc.stdout)
        # A row that names a sentence which its pattern would not show stops the build: a sentence of another
        # entry, or a sentence that does not hold the preposition.
        make('d', 'warten\tverb\tan + Dativ\t%s\t2026-12-26\ttest\n' % ('0' * 64),
             error='not-government.tsv: 1 rows name a sentence that their pattern would not show')
        for bad in (wrong + wrong, 'warten\tverb\tan + Dativ\t-\t2026-12-26\n', unfit + wrong, wrong + unfit,
                    'warten\tVerb\tan + Dativ\t-\t2026-12-26\tx\n', 'warten\tverb\t\t-\t2026-12-26\ttest\n',
                    'warten\tverb\tan + Dativ\t-\tyesterday\ttest\n', 'warten\tverb\tan + Dativ\t2026-12-26\ttest\n',
                    'warten\tverb\tan + Dativ\tabc\t2026-12-26\ttest\n', unfit + unfit):
            make('d', bad, error='not-government.tsv')
        listed.write_text('lemma\tpos\tpattern\tdate\tnote\n')
        self.cli(root / 'build_dict.py', '--release', RELEASE, '--out', root / 'd', error='not-government.tsv')

    def test_sense_fixes(self):
        # A sense corrected by hand: the dictionary and the index show the corrected sense, a row must meet the sense
        # it corrects, and the ledger takes exactly that change as decided and every other change of a sense as open.
        root = self.fixture()
        dewikt = next(root / s['path'] for s in build.SOURCES if s['key'] == 'dewikt')
        WAS, NOW, MUSHROOM = 'Pilze (ungiftig)', 'giftiger Pilz', 'Der Ritterling ist eine Pilzsorte.'
        with gzip.open(dewikt, 'wt', encoding='utf-8') as f:
            f.write(json.dumps({'word': 'warten', 'pos': 'verb', 'senses': [
                {'glosses': ['warten'], 'examples': [{'text': TEXT, 'ref': 'test'}]}]}) + '\n')
            f.write(json.dumps({'word': 'Ritterling', 'pos': 'noun', 'senses': [
                {'glosses': [WAS], 'sense_index': '1', 'examples': [{'text': MUSHROOM}]}]}) + '\n')
        listed, head = root / 'sense-fixes.tsv', 'lemma\tpos\tsense\tgloss\tcorrected\tdate\tnote\n'
        row = 'Ritterling\tnoun\t1\t%s\t%s\t2026-12-28\ttest\n' % (WAS, NOW)

        def make(name, rows=None, error=None):
            if rows is None:
                listed.unlink(missing_ok=True)
            else:
                listed.write_text(head + rows)
            folder = root / name
            self.cli(root / 'build_dict.py', '--release', RELEASE, '--out', folder, error=error)
            if error:
                return None
            self.cli(root / 'sources_release.py', '--release', RELEASE, '--db', folder / 'dict.sqlite',
                     '--sources', folder / 'sources', '--out', folder / ('dict-sources-%s.zip' % RELEASE))
            with closing(sqlite3.connect(folder / 'dict.sqlite')) as conn:
                (entry,), = conn.execute("SELECT id FROM entry WHERE lemma = 'Ritterling'")
                senses = [de for de, in conn.execute('SELECT de FROM sense WHERE entry_id = ?', (entry,))]
                counts = json.loads(conn.execute("SELECT value FROM meta WHERE key = 'counts'").fetchone()[0])
            records = {}
            for path in sorted((folder / 'sources').glob('[0-9]*.json')):
                records.update(json.loads(path.read_text(encoding='utf-8'))['e'])
            return folder, senses, [x.get('g') for x in records[str(entry)]['x']], counts

        def changes(old, new):
            proc = subprocess.run([sys.executable, '-I', root / 'release_ledger.py', 'changes', '--old',
                                   old / 'dict.sqlite', '--old-sources', old / ('dict-sources-%s.zip' % RELEASE),
                                   '--new', new / 'dict.sqlite', '--new-sources', new / 'sources'],
                                  capture_output=True, text=True)
            self.assertIn(proc.returncode, (0, 1), proc.stderr)
            return proc.returncode, proc.stdout

        a, senses, cards, _ = make('a')
        self.assertEqual((senses, cards), ([WAS], [WAS]))
        b, senses, cards, counts = make('b', row)
        self.assertEqual((senses, cards), ([NOW], [NOW]))
        self.assertEqual(counts['build_stats']['senses corrected by hand (sense-fixes.tsv)'], 1)
        self.assertIn('dict-build/sense-fixes.tsv', json.loads((b / 'inputs.json').read_text())['files'])
        # A row that meets no sense stops the build: the page says something else by now, or it is another sense.
        make('bad', row.replace('ungiftig', 'essbar'), error='sense-fixes.tsv: 1 rows match no sense of the German extract')
        make('bad', row.replace('\t1\t', '\t2\t'), error='sense-fixes.tsv: 1 rows match no sense of the German extract')
        for bad in (row + row, row.replace(NOW, WAS), row.replace('2026-12-28', 'today'), row.replace('\ttest', '\t'),
                    row.replace(NOW, NOW + '  ')):
            make('bad', bad, error='sense-fixes.tsv:')
        # The ledger: the sense of the table and the sense of the card, each changed as the row says and in nothing else.
        listed.write_text(head + row)
        code, said = changes(a, b)
        self.assertEqual(code, 0, said)
        self.assertIn('      g: %s\n       -> %s\n      -> sense-fixes.tsv:2 the sense corrected by hand: test'
                      % (WAS, NOW), said)
        self.assertIn('  sense            differs: 1 rows only in the old, 1 only in the new: 1 senses that '
                      'sense-fixes.tsv corrects, and nothing else', said)
        self.assertIn('  open: 0', said)
        # Without the row, or with a row of another headword, both changes are open.
        for rows in ('', row.replace('Ritterling\t', 'Steinpilz\t')):
            listed.write_text(head + rows)
            code, said = changes(a, b)
            self.assertEqual(code, 1, said)
            self.assertIn('  open: 2', said)
            self.assertIn('    tables: sense', said)
        # Another change of the same sense, of its row or of its card, is open though the row of the list stands.
        listed.write_text(head + row)
        tagged = root / 'tagged'
        shutil.copytree(b, tagged)
        with closing(sqlite3.connect(tagged / 'dict.sqlite')) as conn:
            conn.execute("UPDATE sense SET tags = 'Mykologie' WHERE de = ?", (NOW,))
            conn.commit()
        code, said = changes(a, tagged)
        self.assertEqual(code, 1, said)
        self.assertIn('    tables: sense', said)
        cut = root / 'cut'
        shutil.copytree(b, cut)
        for path in sorted((cut / 'sources').glob('[0-9]*.json')):
            data = json.loads(path.read_text(encoding='utf-8'))
            for record in data['e'].values():
                for x in record.get('x', ()):
                    if x.get('g') == NOW:
                        x['g'] = 'ein Pilz'
            path.write_text(json.dumps(data, ensure_ascii=False), encoding='utf-8')
        code, said = changes(a, cut)
        self.assertEqual(code, 1, said)
        self.assertIn('-> OPEN: no ruling `reference`', said)
        self.assertNotIn('-> sense-fixes.tsv:2', said)

    def test_quotation_policy_holds_what_it_reads(self):
        # The gaps that a review of the gate found, one by one, on a small release that passes.
        root = self.fixture()
        private = root.parent / 'private/dict-build'
        ANGLED = '›Wartest du schon lange?‹ fragte sie.'
        dewikt = next(root / s['path'] for s in build.SOURCES if s['key'] == 'dewikt')
        with gzip.open(dewikt, 'wt', encoding='utf-8') as f:
            sense = {'glosses': ['warten'], 'examples': [{'text': TEXT, 'ref': 'test'}, {'text': ANGLED}],
                     'categories': ['Verb mit Präposition auf + Akkusativ', 'Verb mit Präposition an + Dativ']}
            f.write(json.dumps({'word': 'warten', 'pos': 'verb', 'senses': [sense]}) + '\n')
            f.write(json.dumps({'word': 'Zug', 'pos': 'noun', 'senses': [
                {'glosses': ['Zug'], 'examples': [{'text': 'Der Zug kommt bald.'}]}]}) + '\n')
        (private / 'ai/expressions-quotes.tsv').write_text('de\tru\ten\n')
        sets = root / 'sets'
        sets.mkdir()
        (sets / 'demo.test.wortschatz').write_text(json.dumps({'units': [{'de': 'warten', 'sDe': 'Wir lernen gern.'}]}))
        db, archive = root / 'out/dict.sqlite', root / 'out' / ('dict-sources-%s.zip' % RELEASE)
        rulings, accepted = private / ('rulings-%s.tsv' % RELEASE), private / ('acceptance-%s.json' % RELEASE)
        head = 'sha256\tentry_id\tsection\truling\treason\tde\n'
        self.cli(root / 'build_dict.py', '--release', RELEASE)
        self.cli(root / 'sources_release.py', '--release', RELEASE, '--db', db, '--sources', root / 'out/sources',
                 '--out', archive)

        def pin(database=db):
            with zipfile.ZipFile(archive) as z:
                manifest = hashlib.sha256(z.read(RELEASE + '/manifest.json')).hexdigest()
            (root / 'releases.tsv').write_text('release\tdb_sha256\tmanifest_sha256\n%s\t%s\t%s\n'
                                               % (RELEASE, file_sha256(database), manifest))

        def gate(*more, database=db):
            proc = subprocess.run([sys.executable, '-I', root / 'quotation_policy.py', '--db', database,
                                   '--sets', sets, *more], capture_output=True, text=True)
            self.assertEqual(proc.stderr, '', proc.stderr)
            failed = [line[6:] for line in proc.stdout.splitlines() if line.startswith('FAIL  ')]
            self.assertEqual(proc.returncode, 1 if failed else 0, proc.stdout)
            self.assertFalse(any(t in proc.stdout for t in (ANGLED, 'Anna', str(root))), proc.stdout)
            return failed, proc.stdout

        def has(failed, start):
            self.assertTrue(any(line.startswith(start) for line in failed), '%s\n%s' % (start, '\n'.join(failed)))

        with closing(sqlite3.connect(db)) as conn:
            ids = dict(conn.execute('SELECT lemma, id FROM entry'))
            place = conn.execute('SELECT entry_id, ord FROM example WHERE de = ?', (ANGLED,)).fetchone()
        pin()
        rulings.write_text(head)
        # A text that opens with a single angled quotation mark is a text in quotation marks: it needs its verdict.
        failed, _ = gate()
        self.assertEqual(failed[:1], ['no verdict: entry %d x #%d %s: opens with a quotation mark and has no '
                                      'reference, no verdict in quotations.tsv and no decision in the rulings'
                                      % (*place, sentence_hash(ANGLED)[:16])])
        self.assertEqual(len(failed), 2, failed)
        verdicts = root / 'quotations.tsv'
        verdicts.write_text(verdicts.read_text() + '%s\tordinary\t-\tinvented dialogue\n' % sentence_hash(ANGLED))
        # The list of the references read from the wikitext is an input of the acceptance: without it nothing is
        # accepted, though every other check passes.
        cited = root / 'raw/dewiktionary-dump/references.tsv'
        shutil.move(cited, root / 'kept.tsv')
        failed, said = gate('--accept')
        self.assertEqual(failed, ['extracts: dict-build/raw/dewiktionary-dump/references.tsv is missing: the '
                                  'sentences that only the wikitext cites cannot be told (wikitext_references.py '
                                  'writes the list)'])
        self.assertIn('the acceptance is not written', said)
        self.assertFalse(accepted.exists())
        shutil.move(root / 'kept.tsv', cited)
        self.assertEqual(gate('--accept')[0], [])
        self.assertEqual(gate()[0], [])
        record = json.loads(accepted.read_text())

        # An acceptance without one of its fields, or with one of another kind, or of an earlier format, is none: the
        # ordinary gate fails, and only a new review writes another one.
        def without(key):
            return {k: v for k, v in record.items() if k != key}

        none = 'acceptance: the acceptance of release %s is none: it ' % RELEASE
        for bad in (without('content_sha256'), without('extract_quotations'), without('sets'), without('accepted'),
                    dict(record, format=1), dict(record, content_sha256='abc'), dict(record, db_sha256=7),
                    dict(record, public=without('public')['private']), dict(record, sets={}),
                    dict(record, private={'a.tsv': 'x'}), dict(record, extract_quotations='0'),
                    dict(record, extract_quotations=-1), dict(record, extract_quotations=True),
                    dict(record, format=2.0), dict(record, accepted='2026-99-00'),
                    dict(record, accepted='yesterday'), [record], 'accepted'):
            accepted.write_text(json.dumps(bad))
            failed, _ = gate()
            self.assertEqual(len(failed), 1, failed)
            has(failed, none + 'lacks a field that an acceptance of format 2 holds')
            failed, said = gate('--accept')
            has(failed, 'acceptance: the acceptance on file is none: it lacks a field')
            self.assertIn('the acceptance is not written: --replace says that a new review stands behind it', said)
        accepted.write_text('{')
        has(gate()[0], none + 'cannot be read (JSONDecodeError')
        self.assertIn('acceptance: replaced, after a new review: the acceptance on file was none',
                      gate('--accept', '--replace')[1])
        self.assertEqual(gate()[0], [])
        record = json.loads(accepted.read_text())
        # The count of the comparison with the extracts is held when an acceptance is written again: with the same
        # content and the same lists it is the same, and another one is no acceptance of the same thing.
        accepted.write_text(json.dumps(dict(record, extract_quotations=record['extract_quotations'] + 1)))
        failed, said = gate('--accept')
        self.assertEqual(failed, ['acceptance: the count of the quotations that only an extract gives with a source '
                                  '(%d accepted before, %d now): not what was accepted for this release before'
                                  % (record['extract_quotations'] + 1, record['extract_quotations'])])
        self.assertIn('the acceptance is not written', said)
        self.assertIn('acceptance: replaced, after a new review: the count of the quotations',
                      gate('--accept', '--replace')[1])
        self.assertEqual(json.loads(accepted.read_text()), record)

        # The manifest and the README of the archive are content: with other counts in the manifest, or other words
        # in the README, and new pins, the archive is not what was accepted, and the same command does not accept it
        # as the same content built again.
        def repack(change=None, chunk=None):
            shutil.copyfile(archive, root / 'kept.zip')
            folder = RELEASE + '/'
            with zipfile.ZipFile(root / 'kept.zip') as z, zipfile.ZipFile(archive, 'w') as out:
                manifest = json.loads(z.read(folder + 'manifest.json'))
                members = {name[len(folder):]: z.read(name) for name in z.namelist()}
                if chunk:
                    for name in index.CHUNKS:
                        data = json.loads(members[name])
                        if str(ids['warten']) in data['e']:
                            chunk(data['e'][str(ids['warten'])])
                            members[name] = json.dumps(data, ensure_ascii=False).encode('utf-8')
                            manifest['files'][name] = hashlib.sha256(members[name]).hexdigest()
                if change:
                    members['README.txt'] = change(manifest, members['README.txt'].decode('utf-8')).encode('utf-8')
                    manifest['files']['README.txt'] = hashlib.sha256(members['README.txt']).hexdigest()
                members['manifest.json'] = json.dumps(manifest, sort_keys=True).encode('utf-8')
                for name in z.namelist():
                    out.writestr(name, members[name[len(folder):]])
            pin()

        def restore():
            shutil.move(root / 'kept.zip', archive)
            pin()

        def counts(manifest, readme):
            manifest['counts']['examples'] += 1
            return readme

        was = 'acceptance: the content of the database and its archive: not what was accepted for '
        for change in (counts, lambda manifest, readme: readme + 'Another word.\n'):
            repack(change)
            failed, _ = gate()
            self.assertEqual(failed, ['acceptance: the sources archive: not what was accepted for release ' + RELEASE,
                                      was + 'release ' + RELEASE])
            failed, said = gate('--accept')
            self.assertEqual(failed, [was + 'this release before'])
            self.assertIn('the acceptance is not written', said)
            restore()
        self.assertEqual(gate()[0], [])
        # The README names the database of the archive once, in its field: without the value, or with it twice, it
        # is no README that the packer wrote, and it is not taken for the accepted one with the value left aside.
        for change in (lambda manifest, readme: readme.replace(manifest['db_sha256'], ''),
                       lambda manifest, readme: readme + 'Database SHA-256: %s\n' % manifest['db_sha256']):
            repack(change)
            has(gate()[0], 'sources: the README of the sources archive does not name the database of its manifest '
                'once, in its field')
            has(gate('--accept')[0], 'sources: the README of the sources archive does not name the database')
            restore()
        self.assertEqual(gate()[0], [])
        # The database and the index answer each other one for one: an example without its record is a failure,
        # though the sentence needs no credit, and so is a record that names no sentence.
        for change, found in ((lambda entry: entry['x'].pop(), '1 records of the index for 2 examples'),
                              (lambda entry: entry['x'].append({'s': 'x'}), '3 records of the index for 2 examples')):
            repack(chunk=change)
            has(gate()[0], 'sources: the database and the index: entry %d: %s' % (ids['warten'], found))
            restore()
        self.assertEqual(gate()[0], [])
        # A record of the index answers its government row: the row at its place, of its pattern and its sentence.
        repack(chunk=lambda entry: entry['gv'].reverse())
        has(gate()[0], 'sources: entry %d: the index does not answer its government rows one for one' % ids['warten'])
        restore()

        # An entry that suppressed-entries.tsv leaves out is not in the database, and the numbers that no entry has
        # are the ones that `meta` names, as many as the list leaves out.
        (root / 'suppressed-entries.tsv').write_text(SUPPRESSED + '%s\tnoun\t2026-12-26\ttest\n' % sentence_hash('Zug'))
        failed, _ = gate()
        self.assertEqual(failed, [
            'suppressed: entry %d: suppressed-entries.tsv leaves this entry out, and it is in the database'
            % ids['Zug'],
            'suppressed: 0 numbers have no entry, and suppressed-entries.tsv leaves out 1 entries',
            'acceptance: dict-build/suppressed-entries.tsv: not what was accepted for release ' + RELEASE])
        (root / 'suppressed-entries.tsv').write_text(SUPPRESSED)

        def other(*statements):
            shutil.copyfile(db, root / 'other.sqlite')
            with closing(sqlite3.connect(root / 'other.sqlite')) as conn:
                for statement in statements:
                    conn.execute(*statement) if isinstance(statement, tuple) else conn.execute(statement)
                conn.commit()
            return gate(database=root / 'other.sqlite')[0]

        with closing(sqlite3.connect(db)) as conn:
            meta = json.loads(conn.execute("SELECT value FROM meta WHERE key = 'counts'").fetchone()[0])
        self.assertEqual(meta['entry_ids_free'], [])
        named = ("UPDATE meta SET value = ? WHERE key = 'counts'", (json.dumps(dict(meta, entry_ids_free=[7])),))
        has(other(named), 'suppressed: meta.counts.entry_ids_free does not name the 0 numbers that no entry has')
        first = min(ids.values())
        failed = other('DELETE FROM example WHERE entry_id = %d' % first,
                       'DELETE FROM government WHERE entry_id = %d' % first, 'DELETE FROM entry WHERE id = %d' % first)
        has(failed, 'suppressed: meta.counts.entry_ids_free does not name the 1 numbers that no entry has')
        has(failed, 'suppressed: 1 numbers have no entry, and suppressed-entries.tsv leaves out 0 entries')
        # A number that is no number, and a part of speech that the builder does not write, are counted before a
        # line could print them: nothing of them is printed (gate() looks for the name in every output).
        for statement in ("UPDATE example SET ord = 'Anna Beispiel' WHERE entry_id = %d" % first,
                          "UPDATE government SET entry_id = 'Anna Beispiel' WHERE ord = 1",
                          "UPDATE entry SET pos = 'Anna Beispiel' WHERE id = %d" % first,
                          "UPDATE example SET ord = 1.5 WHERE entry_id = %d" % first):
            failed = other(statement)
            self.assertEqual(len(failed), 1, failed)
            self.assertRegex(failed[0], r'^database: \d rows name an entry or a place with something that is no whole '
                             'number, or an entry with a part of speech that the builder does not write: nothing more '
                             'is read$')

        # Two government rows at one place, each with its record, are not rows numbered one by one.
        has(other('UPDATE government SET ord = 1 WHERE entry_id = %d' % ids['warten']),
            'sources: the database and the index: entry %d: its rows of the table government are not numbered from 1 '
            'without a gap or a repeat' % ids['warten'])

        # A pattern that not-government.tsv says is not the word's is no row of its entry.
        (root / 'not-government.tsv').write_text(NOT_GOVERNMENT + 'warten\tverb\tan + Dativ\t-\t2026-12-26\ttest\n')
        failed, _ = gate()
        self.assertEqual(failed, ['removed: entry %d gv #2: not-government.tsv: no pattern of this entry'
                                  % ids['warten'], 'acceptance: dict-build/not-government.tsv: not what was accepted '
                                  'for release ' + RELEASE])
        # Nor is a sentence that the list says does not show a pattern the example of that pattern.
        with closing(sqlite3.connect(db)) as conn:
            shown, = conn.execute('SELECT example_de FROM government WHERE entry_id = ? AND ord = 2',
                                  (ids['warten'],)).fetchone()
        (root / 'not-government.tsv').write_text(NOT_GOVERNMENT + 'warten\tverb\tan + Dativ\t%s\t2026-12-26\ttest\n'
                                                 % sentence_hash(shown))
        failed, _ = gate()
        self.assertEqual(failed, ['removed: entry %d gv #2: not-government.tsv: no sentence of this pattern'
                                  % ids['warten'], 'acceptance: dict-build/not-government.tsv: not what was accepted '
                                  'for release ' + RELEASE])
        (root / 'not-government.tsv').write_text(NOT_GOVERNMENT)
        self.assertEqual(gate()[0], [])
        # A ruling on a preposition example names no pattern: it holds for every government row of the entry that
        # shows the sentence, here under two patterns. The list above decides for one pattern alone.
        with closing(sqlite3.connect(db)) as conn:
            places = [o for (o,) in conn.execute('SELECT ord FROM government WHERE entry_id = ? AND example_de = ? '
                                                 'ORDER BY ord', (ids['warten'], shown))]
        self.assertEqual(places, [1, 2])
        rulings.write_text(head + '%s\t%d\tgv\tremoved\ttest\t%s\n' % (sentence_hash(shown), ids['warten'], shown))
        self.assertEqual([line for line in gate()[0] if line.startswith('taken down: ')],
                         ['taken down: entry %d gv #%d %s: the rulings take it down, and it is shown'
                          % (ids['warten'], n, sentence_hash(shown)[:16]) for n in places])
        rulings.write_text(head)
        self.assertEqual(gate()[0], [])

        # A text that was taken down is looked for in the built-in sets by its words too, as a quotation is: three
        # words or more, whatever the capitals and the punctuation. Two words are no finding.
        TAKEN = 'Wir fahren morgen früh.'
        (root / 'removed.tsv').write_text(HEADER + sentence_hash(TAKEN) + '\t2026-12-26\ttest\n')
        rulings.write_text(head + '%s\t-\t-\tremoved\ttest\t%s\n' % (sentence_hash(TAKEN), TAKEN))
        for text, found in ((TAKEN, True), ('wir fahren morgen früh', True), ('WIR FAHREN — morgen früh!', True),
                            ('Wir fahren', False)):
            (sets / 'demo.more.wortschatz').write_text(json.dumps({'units': [{'de': 'fahren', 'sDe': text}]}))
            failed = [line for line in gate()[0] if line.startswith('sets: ')]
            self.assertEqual(failed, ['sets: set 1 of the folder holds a text that is a quotation of the dictionary or '
                                      'was taken down: %s' % sentence_hash(text)[:16]] if found else [], text)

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
        recovered = root / 'recovered-references.tsv'
        head, removed = recovered.read_text(), (root / 'removed.tsv').read_text()
        recovered.write_text(head + sentence_hash('Zwanzig.') + '\tEin Buch, Seite 3.\ttest\ttest\n')
        self.cli(*command, error='recovered-references.tsv: 1 rows match nothing')
        (root / 'removed.tsv').write_text(removed + sentence_hash('Zwanzig.') + '\t2026-12-26\ttest\n')
        self.cli(root / 'build_dict.py', '--out', root / 'then')
        recovered.write_text(head)
        (root / 'removed.tsv').write_text(removed)
        # In a build of an earlier release the lists are today's: a row written for a later release meets nothing
        # there, and the build says so and goes on.
        fixes = root / 'reference-fixes.tsv'
        head = fixes.read_text()
        fixes.write_text(head + hashlib.sha256(b'Ein Buch, Seite 9.').hexdigest() + '\tEin Buch.\ttest\n')
        self.cli(*command, error='reference-fixes.tsv: 1 rows match nothing')
        said = self.cli(root / 'build_dict.py', '--as-of', '2026-12-11', '--out', root / 'then')
        self.assertIn('reference-fixes.tsv: 1 rows meet nothing in the release of 2026-12-11', said)
        fixes.write_text(head)
        self.assertEqual(file_sha256(db), after)
        (root / build.SOURCES[0]['path']).unlink()
        self.cli(*command, error='missing release inputs')

    def test_corrections_and_suppression(self):
        root = self.fixture()
        private = root.parent / 'private/dict-build'
        build_, pack, out = root / 'build_dict.py', root / 'sources_release.py', root / 'out'
        JOINED, SLIP, WRONG, PHRASE = 'Drei. Ein Buch, Seite 3', 'Fünf.', 'Sechs.', 'im Zuge'
        expressions = 'SELECT entry_id, de, en FROM expression ORDER BY entry_id, ord'
        with gzip.open(root / build.SOURCES[0]['path'], 'wt', encoding='utf-8') as f:
            examples = [{'text': TEXT, 'ref': 'test'}, {'text': 'Zwei.'}, {'text': JOINED}]
            f.write(json.dumps({'word': 'warten', 'pos': 'verb',
                                'senses': [{'glosses': ['warten'], 'examples': examples}]}) + '\n')
            for word, text in (('Ziel', 'Das Ziel ist nah.'), ('Zug', 'Der Zug kommt.')):
                f.write(json.dumps({'word': word, 'pos': 'noun',
                                    'senses': [{'glosses': [word], 'examples': [{'text': text}]}]}) + '\n')
        with gzip.open(root / build.SOURCES[1]['path'], 'wt', encoding='utf-8') as f:
            f.write(json.dumps({'word': 'Zug', 'pos': 'noun', 'derived': [{'word': PHRASE, 'english': 'in the train'}],
                                'senses': [{'glosses': ['train'], 'examples': [
                                    {'text': SLIP, 'translation': 'Fiev.', 'type': 'example'},
                                    {'text': WRONG, 'translation': 'Seven.', 'type': 'example'},
                                    {'text': 'Sieben.', 'ref': '2001, Anna Beispiel, Ein Buch (with ABC translation)',
                                     'translation': 'Seven of them.', 'type': 'quotation'}]}]}) + '\n')

        def make(folder=out, error=None):
            said = self.cli(build_, '--release', RELEASE, '--out', folder, error=error)
            if error is None:
                self.cli(pack, '--release', RELEASE, '--db', folder / 'dict.sqlite', '--sources', folder / 'sources',
                         '--out', folder / ('dict-sources-%s.zip' % RELEASE))
            return said

        def shown(folder=out, sql='SELECT entry_id, de, en FROM example ORDER BY entry_id, ord'):
            with closing(sqlite3.connect(folder / 'dict.sqlite')) as conn:
                return list(conn.execute(sql))

        make(root / 'before')
        self.assertEqual(shown(root / 'before', 'SELECT id, lemma FROM entry ORDER BY id'),
                         [(1, 'warten'), (2, 'Ziel'), (3, 'Zug')])
        self.assertIn((1, JOINED, None), shown(root / 'before'))
        # The English beside a quotation whose reference names a translation is that translation, a parallel text:
        # it carries the name.
        self.assertIn((3, 'Sieben.', 'Seven of them. (ABC)'), shown(root / 'before'))
        self.assertEqual(shown(root / 'before', expressions), [(3, PHRASE, 'in the train')])
        # A text an extract joined to its source is repaired before anything hashes it; a translation of
        # Wiktionary's that is wrong is corrected or left out. Each row is read, and each must meet what it corrects.
        fixes, wrong = private / 'text-fixes.tsv', private / 'translation-fixes.tsv'
        fixes.write_text('sha256\ttext\treference\tnote\n%s\tDrei.\tEin Buch, Seite 3\ttest\n' % sentence_hash(JOINED))
        wrong.write_text('sha256\tlang\twas\tnow\tnote\n%s\ten\tFiev.\tFive.\ttest\n%s\ten\tSeven.\t-\ttest\n'
                         '%s\ten\tin the train\t-\ttest\n'
                         % (sentence_hash(SLIP), sentence_hash(WRONG), sentence_hash(PHRASE)))
        said = make()
        self.assertIn('texts repaired by hand (text-fixes.tsv)', said)
        rows = shown()
        self.assertIn((1, 'Drei.', None), rows)
        self.assertNotIn(JOINED, [de for _, de, _ in rows])
        self.assertIn((3, SLIP, 'Five.'), rows)
        self.assertIn((3, WRONG, None), rows)
        # The list corrects the translation of an expression too, by the SHA-256 of the expression: left out here.
        self.assertEqual(shown(sql=expressions), [(3, PHRASE, None)])
        record = json.loads((out / 'sources/000.json').read_bytes())['e']['1']
        self.assertEqual([x.get('r') for x in record['x']], ['test', None, 'Ein Buch, Seite 3'])
        inputs = json.loads((out / 'inputs.json').read_bytes())
        for name in ('text-fixes.tsv', 'translation-fixes.tsv'):
            self.assertIn('private/dict-build/' + name, inputs['files'])
        self.assertIn('dict-build/suppressed-entries.tsv', inputs['files'])
        kept = fixes.read_text(), wrong.read_text()
        fixes.write_text(kept[0] + '%s\tZwanzig.\t=\ttest\n' % sentence_hash('Zwanzig. Ein Heft'))
        make(root / 'bad', error='text-fixes.tsv: 1 rows match no text of an extract')
        fixes.write_text(kept[0])
        wrong.write_text(kept[1].replace('Fiev.', 'Fife.'))
        make(root / 'bad', error='the translation is no longer the one the row corrects')
        wrong.write_text(kept[1] + '%s\tru\tDwadzat.\tDwadzat!\ttest\n' % sentence_hash('Zwanzig.'))
        make(root / 'bad', error='translation-fixes.tsv: 1 rows correct no translation that is shown')
        wrong.write_text(kept[1])
        # The rows of an expression, as the build hands them over: the row of the list is met, and a translation that
        # is not the one it corrects stops the build.
        fix, met = {(sentence_hash('auf Zeit'), 'en'): ('on time', None)}, set()
        rows = [['auf Zeit', 'on time', 'na wremja', 'idiom'], ['Zeit haben', 'on time', None, 'idiom']]
        build.fix_translations(1, rows, fix, met)
        self.assertEqual(rows, [['auf Zeit', None, 'na wremja', 'idiom'], ['Zeit haben', 'on time', None, 'idiom']])
        self.assertEqual(met, set(fix))
        self.assertRaises(ValueError, build.fix_translations, 1, [['auf Zeit', 'in time', None, 'idiom']], fix, set())

        # An entry a release leaves out keeps its number: it has no row in any table and no record in the index,
        # the count of the entries follows, and every other entry keeps the number it had.
        listed = root / 'suppressed-entries.tsv'
        listed.write_text(SUPPRESSED + '%s\tnoun\t2026-12-26\ttest\n' % sentence_hash('Ziel'))
        said = make()
        self.assertEqual(shown(sql='SELECT id, lemma FROM entry ORDER BY id'), [(1, 'warten'), (3, 'Zug')])
        for table in ('sense', 'form', 'example', 'expression', 'government', 'rev'):
            self.assertEqual(shown(sql='SELECT count(*) FROM %s WHERE entry_id = 2' % table), [(0,)], table)
        counts = json.loads(shown(sql="SELECT value FROM meta WHERE key = 'counts'")[0][0])
        self.assertEqual((counts['entry'], counts['entry_ids_free']), (2, [2]))
        self.assertEqual(json.loads((out / 'sources/001.json').read_bytes())['e'], {})
        self.assertEqual(json.loads((out / 'sources/002.json').read_bytes())['e']['3']['w'], 'Zug')
        self.cli(build_, '--check-sources', '--out', out)
        # The ledger takes the entry that is gone as decided by its row of the list, and by nothing else.
        tool = root / 'release_ledger.py'
        args = [sys.executable, '-I', tool, 'changes', '--old', root / 'before/dict.sqlite', '--old-sources',
                root / 'before' / ('dict-sources-%s.zip' % RELEASE), '--new', out / 'dict.sqlite', '--new-sources',
                out / ('dict-sources-%s.zip' % RELEASE)]
        said = subprocess.run(args, capture_output=True, text=True).stdout
        self.assertIn('- 2 Ziel|noun is left out; its number stays free and no other number moves\n'
                      '      -> suppressed-entries.tsv:2 test', said)
        self.assertIn('entries: 3 and 2; left out with an approval: 1; every other number names the same headword: yes',
                      said)
        self.assertNotIn('entries: the ids differ', said)
        listed.write_text(SUPPRESSED)
        said = subprocess.run(args, capture_output=True, text=True).stdout
        self.assertIn('ENTRIES DIFFER: 1 ids, first [2]: OPEN', said)
        # A row of the list names one entry: a headword the dictionary does not have stops the build.
        listed.write_text(SUPPRESSED + '%s\tnoun\t2026-12-26\ttest\n' % sentence_hash('Zwanzig'))
        make(root / 'bad', error='suppressed-entries.tsv: 1 rows, 0 entries')
        # The checks of a database say with their exit status whether one of them fails.
        proc = subprocess.run([sys.executable, '-I', build_, '--check', '--out', out], capture_output=True, text=True)
        self.assertEqual(proc.returncode, 1, proc.stderr)
        self.assertRegex(proc.stdout, r'\n\d+ checks fail: 1\. abhängen')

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
