#!/usr/bin/env python3
"""Checks the large-model output batches and assembles them into the data files next to this script.

Usage: python3 -I assemble.py <work dir> [--status]
With --status it only reports which batches are done; nothing is written.
"""
import csv, glob, json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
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


def main(work, status):
    todo_all = {}
    # expressions and examples: keyed by the German text
    for task, name in (('expr', 'expressions.tsv'), ('ex', 'examples.tsv')):
        keys, good, todo = translations(work, task, status)
        todo_all[task] = todo
        if not status and good:
            with open(os.path.join(HERE, name), 'w', encoding='utf-8', newline='') as f:
                w = csv.writer(f, delimiter='\t', lineterminator='\n', quoting=csv.QUOTE_NONE, quotechar=None, escapechar=None)
                w.writerow(['de', 'ru', 'en'])
                for i in sorted(good, key=lambda x: int(x[1:])):
                    w.writerow([keys[i], good[i][0], good[i][1]])
    # glosses: keyed by the fields that identify an entry
    keys, good, todo = translations(work, 'gloss', status)
    todo_all['gloss'] = todo
    if not status and good:
        with open(os.path.join(HERE, 'glosses.tsv'), 'w', encoding='utf-8', newline='') as f:
            w = csv.writer(f, delimiter='\t', lineterminator='\n', quoting=csv.QUOTE_NONE, quotechar=None, escapechar=None)
            w.writerow(['lemma', 'pos', 'article', 'key_forms', 'wikt_ru', 'wikt_en', 'ru', 'en'])
            for i in sorted(good, key=lambda x: int(x[1:])):
                w.writerow(keys[i] + list(good[i]))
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
        with open(os.path.join(HERE, 'government.tsv'), 'w', encoding='utf-8', newline='') as f:
            w = csv.writer(f, delimiter='\t', lineterminator='\n', quoting=csv.QUOTE_NONE, quotechar=None, escapechar=None)
            w.writerow(['lemma', 'pos', 'article', 'key_forms', 'wikt_ru', 'wikt_en', 'pattern', 'example_de', 'example_ru', 'example_en'])
            w.writerows(rows_out)
        # Words judged to have no government worth memorising: recorded so the app can say so instead of asking a model.
        with open(os.path.join(HERE, 'government-none.tsv'), 'w', encoding='utf-8', newline='') as f:
            w = csv.writer(f, delimiter='\t', lineterminator='\n', quoting=csv.QUOTE_NONE, quotechar=None, escapechar=None)
            w.writerow(['lemma', 'pos', 'article', 'key_forms', 'wikt_ru', 'wikt_en'])
            w.writerows(keys[i] for i in none_ids)
    json.dump(todo_all, open(os.path.join(work, 'todo.json'), 'w'), indent=1)


if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    main(sys.argv[1], '--status' in sys.argv)
