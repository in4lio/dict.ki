#!/usr/bin/env python3
"""Checks the large-model output batches and assembles them into the data files next to this script.

Usage: python3 -I assemble.py <work dir> [--status]
With --status it only reports which batches are done; nothing is written.
Writing sentences requires all three dumps. Move the ignored *-quotes.tsv files to private/dict-build/ai/.
"""
import csv, functools, glob, hashlib, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
from build_dict import SOURCES, clean, english_example, norm_de, read_jsonl_gz
from sources_index import names_a_source, read_quotations, read_removed, read_wikitext_citations, sentence_hash

CYR = re.compile('[а-яёА-ЯЁ]')
PATTERN = re.compile(r'^(?:[a-zäöüß]+ \+ (?:Akkusativ|Dativ|Genitiv)|\+ (?:Akkusativ|Dativ|Genitiv)|\+ Dativ \+ Akkusativ|zu \+ Infinitiv)$')


def batches(work, task):
    return sorted(glob.glob(os.path.join(work, task, 'batch-*.txt')))


def ids_of(batch):
    return [line.split('\t', 1)[0] for line in open(batch, encoding='utf-8') if line.strip()]


def read_out(batch):
    out = batch.replace('batch-', 'out-').replace('.txt', '.tsv')
    if not os.path.exists(out):
        return None
    return [line.rstrip('\n').split('\t') for line in open(out, encoding='utf-8') if line.strip()]


def check_pair(ru, en):
    if not ru.strip() or not en.strip():
        return 'empty field'
    if not CYR.search(ru) and not re.fullmatch(r'[\W\dA-Za-z. -]{1,12}', ru):
        return 'Russian field has no Cyrillic'
    if CYR.search(en):
        return 'English field has Cyrillic'
    return None


def translations(work, task, status):
    keys = json.load(open(os.path.join(work, task, 'keys.json'), encoding='utf-8'))
    good, report, todo = {}, [], []
    for batch in batches(work, task):
        want = ids_of(batch)
        rows = read_out(batch)
        name = os.path.basename(batch)
        if rows is None:
            todo.append(name)
            continue
        got, bad = {}, 0
        for r in rows:
            if len(r) != 3 or r[0] not in want or check_pair(r[1], r[2]):
                bad += 1
                continue
            got[r[0]] = (r[1].strip(), r[2].strip())
        missing = len(want) - len(got)
        if missing or bad:
            report.append('%s: %d of %d usable, %d bad lines' % (name, len(got), len(want), bad))
        if missing > max(3, len(want) // 20):
            todo.append(name)
        good.update(got)
    unsure = sum('(?)' in a or '(?)' in b for a, b in good.values())
    print('%-6s %6d of %6d items done (%d marked unsure); batches to do: %d of %d' %
          (task, len(good), len(keys), unsure, len(todo), len(batches(work, task))))
    for line in report[:12]:
        print('        ' + line)
    return keys, good, todo


def credited(ex, cited):
    """Whether Wiktionary gives an example of an extract a source: a reference, the English Wiktionary's mark of a
    quotation even where it keeps no reference, or a reference in the wikitext of the German page that the extract
    lost, written out or not (`cited`, sources_index.read_wikitext_citations)."""
    text = clean(ex.get('text'))
    return bool(text and (clean(ex.get('ref')) or ex.get('type') == 'quotation' or sentence_hash(text) in cited))


def readings(ex, key):
    """The German texts an example of an extract stands for: its text as given, and for the English extract the
    sentence the dictionary takes from it where that is another line of the record (build_dict.english_example: the
    extract can give the work as the text). The first is the text as given, or '' without one."""
    given = clean(ex.get('text'))
    parts = english_example(ex) if key == 'enwikt' else None
    return [given] + ([parts[0]] if parts and parts[0] != given else [])


@functools.lru_cache(maxsize=1)
def quotation_keys():
    # A reference may survive only on another page or in an example the app omits.
    keys, cited = set(), read_wikitext_citations()
    for source in SOURCES:
        if source['key'].endswith('wikt'):
            for page in read_jsonl_gz(os.path.join(HERE, '..', source['path'])):
                for sense in page.get('senses') or ():
                    for ex in sense.get('examples') or ():
                        if credited(ex, cited):
                            keys.update(norm_de(text) for text in readings(ex, source['key']) if text)
    return keys


REVIEWED = read_quotations()   # dict-build/quotations.tsv


def is_quotation(text, keys):
    # Wiktionary's own marks, the rules of sources_index.names_a_source, and the reviewed list.
    return (norm_de(clean(text)) in keys or names_a_source(clean(text))
            or hashlib.sha256(text.encode('utf-8')).hexdigest() in REVIEWED)


def write_tsv(name, header, rows):
    with open(os.path.join(HERE, name), 'w', encoding='utf-8', newline='') as f:
        w = csv.writer(f, delimiter='\t', lineterminator='\n', quoting=csv.QUOTE_NONE, quotechar=None)
        w.writerow(header)
        w.writerows(rows)


def write_sentences(name, header, rows):
    keys = quotation_keys()
    column = header.index('example_de' if name == 'government' else 'de')
    public, quotes, down = [], [], read_removed()
    for row in rows:
        # A sentence that removed.tsv takes down for another reason than its rights keeps no public row.
        if sentence_hash(row[column]) in down and not is_quotation(row[column], keys):
            continue
        target = quotes if is_quotation(row[column], keys) else public
        target.append(row)
    write_tsv(name + '.tsv', header, public)
    private = name + '-quotes.tsv'
    if quotes or os.path.exists(os.path.join(HERE, private)):
        write_tsv(private, header, quotes)
    print('%s: %d public, %d quotations, %d taken down and left out' % (
        name, len(public), len(quotes), len(rows) - len(public) - len(quotes)))


def main(work, status):
    todo_all = {}
    # expressions and examples: keyed by the German text
    for task in ('expr', 'ex'):
        keys, good, todo = translations(work, task, status)
        todo_all[task] = todo
        if not status and good:
            rows = [[keys[i], *good[i]] for i in sorted(good, key=lambda x: int(x[1:]))]
            # An expression can be a quotation too: "Sein oder Nichtsein, das ist hier die Frage".
            write_sentences('examples' if task == 'ex' else 'expressions', ['de', 'ru', 'en'], rows)
    # glosses: keyed by the fields that identify an entry
    keys, good, todo = translations(work, 'gloss', status)
    todo_all['gloss'] = todo
    if not status and good:
        write_tsv('glosses.tsv', ['lemma', 'pos', 'article', 'key_forms', 'wikt_ru', 'wikt_en', 'ru', 'en'],
                  (keys[i] + list(good[i]) for i in sorted(good, key=lambda x: int(x[1:]))))
    # government
    keys = json.load(open(os.path.join(work, 'gov', 'keys.json'), encoding='utf-8'))
    rows_out, covered, todo, report, none_ids = [], set(), [], [], []
    for batch in batches(work, 'gov'):
        want = ids_of(batch)
        rows = read_out(batch)
        name = os.path.basename(batch)
        if rows is None:
            todo.append(name)
            continue
        seen, bad, per = set(), 0, {}
        for r in rows:
            if r[0] not in want:
                bad += 1
            elif len(r) == 2 and r[1].strip() == 'none':
                seen.add(r[0])
                none_ids.append(r[0])
            elif len(r) == 5 and PATTERN.match(r[1].strip()) and r[2].strip() and not check_pair(r[3], r[4]) and per.get(r[0], 0) < 3:
                seen.add(r[0])
                per[r[0]] = per.get(r[0], 0) + 1
                rows_out.append(keys[r[0]] + [x.strip() for x in r[1:]])
            else:
                bad += 1
        if bad or len(seen) < len(want):
            report.append('%s: %d of %d words covered, %d bad lines' % (name, len(seen), len(want), bad))
        if len(want) - len(seen) > max(3, len(want) // 20):
            todo.append(name)
        covered |= seen
    todo_all['gov'] = todo
    print('%-6s %6d of %6d words done, %d patterns; batches to do: %d of %d' %
          ('gov', len(covered), len(keys), len(rows_out), len(todo), len(batches(work, 'gov'))))
    for line in report[:12]:
        print('        ' + line)
    if not status and rows_out:
        write_sentences('government', ['lemma', 'pos', 'article', 'key_forms', 'wikt_ru', 'wikt_en',
                                       'pattern', 'example_de', 'example_ru', 'example_en'], rows_out)
        # Words judged to have no government worth memorising: recorded so the app can say so instead of asking a model.
        write_tsv('government-none.tsv', ['lemma', 'pos', 'article', 'key_forms', 'wikt_ru', 'wikt_en'],
                  (keys[i] for i in none_ids))
    json.dump(todo_all, open(os.path.join(work, 'todo.json'), 'w'), indent=1)


if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    main(sys.argv[1], '--status' in sys.argv)
