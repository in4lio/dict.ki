#!/usr/bin/env python3
"""Exports the work a large language model does once, when the dictionary is built:
translations of expressions and examples, missing glosses, and government patterns (prepositions and cases).

Writes numbered batch files and a key file per task into <work dir>/<task>/.
Usage: python3 -I export_tasks.py <dict.sqlite> <work dir>
"""
import collections, json, os, sqlite3, sys

TOP = 5000          # "frequent words": entries with a frequency rank up to this
SIZE = {'expr': 450, 'ex': 280, 'gloss': 300, 'gov': 140}


def clean(s):
    return ' '.join((s or '').replace('\t', ' ').split())


def write(work, task, items):
    """items: [(key, fields...)] already in priority order."""
    d = os.path.join(work, task)
    os.makedirs(d, exist_ok=True)
    keys = {}
    n = SIZE[task]
    prefix = {'expr': 'X', 'ex': 'E', 'gloss': 'W', 'gov': 'V'}[task]
    for b in range(0, len(items), n):
        lines = []
        for i, (key, *fields) in enumerate(items[b:b + n], b + 1):
            keys['%s%d' % (prefix, i)] = key
            lines.append('\t'.join(['%s%d' % (prefix, i)] + [clean(f) for f in fields]))
        open(os.path.join(d, 'batch-%03d.txt' % (b // n + 1)), 'w', encoding='utf-8').write('\n'.join(lines) + '\n')
    json.dump(keys, open(os.path.join(d, 'keys.json'), 'w', encoding='utf-8'), ensure_ascii=False)
    print('%-6s %6d items, %3d batches' % (task, len(items), (len(items) + n - 1) // n))


def known(ru, en):
    return ' / '.join(x for x in ('ru: ' + ru if ru else '', 'en: ' + en if en else '') if x)


def main(path, work):
    db = sqlite3.connect('file:%s?mode=ro' % path, uri=True)
    big = 10 ** 9

    # expressions: idioms and collocations of every word, derived words of frequent words
    texts = {}
    for de, ru, en, kind, lemma, rank in db.execute(
            "SELECT x.de, x.ru, x.en, x.kind, e.lemma, e.freq_rank FROM expression x JOIN entry e ON e.id = x.entry_id"):
        if kind == 'derived' and not (rank and rank <= TOP):
            continue
        t = texts.setdefault(de, {'ru': None, 'en': None, 'kind': kind, 'lemma': lemma, 'rank': rank or big})
        t['ru'] = t['ru'] or ru
        t['en'] = t['en'] or en
        if (rank or big) < t['rank']:
            t['rank'], t['lemma'] = rank, lemma
    items = [(de, de, t['kind'], t['lemma'], known(t['ru'], t['en'])) for de, t in
             sorted(texts.items(), key=lambda kv: (kv[1]['rank'], kv[0])) if not (t['ru'] and t['en'])]
    write(work, 'expr', items)

    # examples of frequent words, and the example sentences of the government table
    texts = {}
    for de, ru, en, lemma, rank in db.execute(
            "SELECT x.de, x.ru, x.en, e.lemma, e.freq_rank FROM example x JOIN entry e ON e.id = x.entry_id WHERE e.freq_rank <= ?", (TOP,)):
        t = texts.setdefault(de, {'ru': None, 'en': None, 'lemma': lemma, 'rank': rank})
        t['ru'] = t['ru'] or ru
        t['en'] = t['en'] or en
        if rank < t['rank']:
            t['rank'], t['lemma'] = rank, lemma
    # After apply_ai_data, only untranslated Wiktionary rows still need a batch.
    applied = any(col[1] == 'ai' for col in db.execute('PRAGMA table_info(government)'))
    for de, lemma, rank in db.execute(
            "SELECT g.example_de, e.lemma, e.freq_rank FROM government g JOIN entry e ON e.id = g.entry_id "
            "WHERE g.example_de IS NOT NULL" + (" AND g.ai = 0" if applied else "")):
        texts.setdefault(de, {'ru': None, 'en': None, 'lemma': lemma, 'rank': rank or big})
    items = [(de, de, t['lemma'], known(t['ru'], t['en'])) for de, t in
             sorted(texts.items(), key=lambda kv: (kv[1]['rank'], kv[0])) if not (t['ru'] and t['en'])]
    write(work, 'ex', items)

    # glosses: ranked entries that lack a Russian or an English gloss
    items = []
    for i, lemma, pos, article, forms, rank, ru, en in db.execute(
            "SELECT id, lemma, pos, article, key_forms, freq_rank, ru, en FROM entry WHERE freq_rank IS NOT NULL AND (ru IS NULL OR en IS NULL) ORDER BY freq_rank"):
        senses = [s for (s,) in db.execute("SELECT de FROM sense WHERE entry_id = ? AND de IS NOT NULL ORDER BY n LIMIT 3", (i,))]
        head = (article + ' ' if article else '') + lemma + ' (' + pos + ('; ' + forms if forms else '') + ')'
        items.append(([lemma, pos, article or '', forms or '', ru or '', en or ''], head, known(ru, en), ' | '.join(s[:110] for s in senses)))
    write(work, 'gloss', items)

    # government: frequent verbs, adjectives and nouns without any pattern in the dictionary
    items = []
    for i, lemma, pos, article, forms, ru, en in db.execute(
            "SELECT id, lemma, pos, article, key_forms, ru, en FROM entry e WHERE freq_rank <= ? AND pos IN ('verb', 'adj', 'noun') "
            "AND (ru IS NOT NULL OR en IS NOT NULL) AND NOT EXISTS (SELECT 1 FROM government g WHERE g.entry_id = e.id) ORDER BY freq_rank", (TOP,)):
        head = (article + ' ' if article else '') + lemma + ' (' + pos + ('; ' + forms if forms else '') + ')'
        items.append(([lemma, pos, article or '', forms or '', ru or '', en or ''], head, known((ru or '')[:60], (en or '')[:60])))
    write(work, 'gov', items)


if __name__ == '__main__':
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(sys.argv[1], sys.argv[2])
