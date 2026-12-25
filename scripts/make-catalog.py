#!/usr/bin/python3 -I
# -*- coding: utf-8 -*-
"""Lays out the word sets for the server: the public catalog and the catalogs of private keys.

    /usr/bin/python3 -I scripts/make-catalog.py --out <folder>
    /usr/bin/python3 -I scripts/make-catalog.py --out <folder> --key owner=private/wortschatz/build/app
    /usr/bin/python3 -I scripts/make-catalog.py --self-test

The server holds no code: it hands out the files this script writes, as they are.

    <folder>/public/catalog.json            the sets anyone can download
    <folder>/public/sets/<set id>.<hash>.wortschatz
    <folder>/keys/<name>/catalog.json       the sets of one key, handed out only with that key
    <folder>/keys/<name>/sets/<set id>.<hash>.wortschatz

A set file is named by its content (the first 16 hex digits of its sha256), so a file once published never changes:
it can be cached for good, and a catalog fetched before a new one still finds its files until the next deploy removes
them (private/server/deploy.sh keeps the files of the catalog it replaces).

The public part is the demo sets the app ships with, DictKI/Resources/demo.*.wortschatz (--public names another folder).
A file goes public only when its set is in a public namespace and the file is the one committed in this repository at
HEAD, byte for byte, so nothing that is not already published reaches the public catalog. Any other set, the owner's own
among them, goes only under a key.

A catalog lists, for every set: its id, revision and format, its title in German and Russian (and English when the set
has one), its level when the set names one, the number of its
units, and the path, size and sha256 of its file. The app compares the size and the hash before it installs a file. The
output depends only on the files read, so a second run writes the same bytes. The checks here are the shape the app
needs to list a set; whether the app can read and train it, dicteval --check-trainer decides, with the app's own code
(deploy.sh runs it on every file before copying).

Standard library only.
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RESOURCES = os.path.join(REPO, 'DictKI', 'Resources')
# The namespaces whose sets may be public: the demo sets are built from demo-set/, which is public.
PUBLIC_NAMESPACES = ('demo',)
CATALOG_FORMAT = 1
# The set file format the app reads (TrainerSetFile.format) and the largest file it reads (TrainerSetFile.maxBytes).
SET_FORMATS = (2,)
# a level as the app takes it: one line of 1 to 16 characters
LEVEL = re.compile(r'[^\x00-\x1f\x7f-\x9f\u2028\u2029]{1,16}')
MAX_BYTES = 32 << 20
KEY_NAME = re.compile(r'[a-z0-9][a-z0-9-]{0,31}')
# The value of the Caddy map for a request without a known key (private/server/dictki.caddy): never a key's name.
NO_KEY = 'nokey'
SET_ID = re.compile(r'[a-z0-9_-]+(?:\.[a-z0-9_-]+)?')


class Refused(Exception):
    pass


def namespace(set_id):
    """'demo.themen' -> 'demo'; a set without a namespace ('themen', the owner's own) -> None."""
    return set_id.split('.', 1)[0] if '.' in set_id else None


def read_set(path):
    """-> (the catalog entry without its path, the file's bytes). Refuses a file the app could not take as a set."""
    name = os.path.basename(path)
    if os.path.getsize(path) > MAX_BYTES:
        raise Refused('%s: larger than the app reads' % name)
    with open(path, 'rb') as f:
        data = f.read()
    try:
        doc = json.loads(data.decode('utf-8'))
    except (UnicodeDecodeError, ValueError) as e:
        raise Refused('%s: not a set file (%s)' % (name, e))
    if not isinstance(doc, dict):
        raise Refused('%s: not a set file' % name)
    set_id, revision, fmt, node, units = (doc.get(k) for k in ('id', 'revision', 'format', 'node', 'units'))
    if not isinstance(set_id, str) or not SET_ID.fullmatch(set_id):
        raise Refused('%s: no valid set id' % name)
    if name != set_id + '.wortschatz':
        raise Refused('%s: the file of set %s must be named %s.wortschatz' % (name, set_id, set_id))
    order = doc.get('order')
    # The least values the app takes (TrainerSetFile): a revision and a format from 1, an order from 0.
    for field, value, least in (('revision', revision, 1), ('format', fmt, 1), ('order', order, 0)):
        if not isinstance(value, int) or isinstance(value, bool) or not least <= value < 1 << 31:
            raise Refused('%s: no valid %s' % (name, field))
    if fmt not in SET_FORMATS:
        raise Refused('%s: format %d; the app reads %s' % (name, fmt, ', '.join(map(str, SET_FORMATS))))
    if not isinstance(node, dict) or not isinstance(units, list) or not units:
        raise Refused('%s: no tree or no units' % name)
    if not all(isinstance(u, dict) and isinstance(u.get('id'), str) and u['id'] for u in units):
        raise Refused('%s: a unit without an id' % name)
    # The English title is optional in a set file, as it is in the source of a set.
    title = {lang: node.get(lang) for lang in ('de', 'ru', 'en') if isinstance(node.get(lang), str) and node[lang].strip()}
    if 'de' not in title or 'ru' not in title:
        raise Refused('%s: the set has no title in German and Russian' % name)
    # The level is optional, a short line such as "A1"; the app refuses a set with any other (TrainerSetFile).
    level = doc.get('level')
    if level is not None and not (isinstance(level, str) and LEVEL.fullmatch(level) and level.strip() == level):
        raise Refused('%s: no valid level' % name)
    entry = {
        'id': set_id,
        'revision': revision,
        'format': fmt,
        'title': title,
        **({'level': level} if level is not None else {}),
        'units': len(units),
        'size': len(data),
        'sha256': hashlib.sha256(data).hexdigest(),
    }
    return entry, data, order


def set_files(folder):
    """The set files of a folder: regular files named *.wortschatz, links and folders refused."""
    if not os.path.isdir(folder):
        raise Refused('%s: no such folder' % folder)
    paths = []
    for name in sorted(os.listdir(folder)):
        if not name.endswith('.wortschatz'):
            continue
        path = os.path.join(folder, name)
        if os.path.islink(path) or not os.path.isfile(path):
            raise Refused('%s: not a regular file' % path)
        paths.append(path)
    if not paths:
        raise Refused('%s: no set files' % folder)
    return paths


def committed(path):
    """-> the bytes of this file at HEAD of this repository, or None when it is not committed there."""
    rel = os.path.relpath(os.path.realpath(path), os.path.realpath(REPO))
    if rel.startswith('..'):
        return None
    try:
        return subprocess.run(['git', '-C', REPO, 'show', 'HEAD:' + rel], capture_output=True, check=True).stdout
    except (subprocess.CalledProcessError, OSError):
        return None


def catalog(folder, public):
    """-> (catalog document, [(file name, bytes)]) for the sets of a folder."""
    sets, seen = [], set()
    for path in set_files(folder):
        entry, data, order = read_set(path)
        is_public = namespace(entry['id']) in PUBLIC_NAMESPACES
        if public:
            if not is_public:
                raise Refused('%s: set %s is not in a public namespace (%s) and cannot go public'
                              % (path, entry['id'], ', '.join(PUBLIC_NAMESPACES)))
            if committed(path) != data:
                raise Refused('%s: not the file committed at HEAD; commit the demo sets before publishing them' % path)
        if entry['id'] in seen:
            raise Refused('%s: set %s twice' % (folder, entry['id']))
        seen.add(entry['id'])
        entry['file'] = 'sets/%s.%s.wortschatz' % (entry['id'], entry['sha256'][:16])
        sets.append((order, entry['id'], entry, data))
    sets.sort(key=lambda s: (s[0], s[1]))
    doc = {'format': CATALOG_FORMAT, 'sets': [s[2] for s in sets]}
    return doc, [(s[2]['file'][len('sets/'):], s[3]) for s in sets]


def write_part(root, doc, files):
    os.makedirs(os.path.join(root, 'sets'))
    for name, data in files:
        with open(os.path.join(root, 'sets', name), 'wb') as f:
            f.write(data)
    with open(os.path.join(root, 'catalog.json'), 'w', encoding='utf-8') as f:
        json.dump(doc, f, ensure_ascii=False, indent=1, sort_keys=True)
        f.write('\n')


def make(out, public_folder, keys):
    """Writes the whole layout into out, which must not exist: into a temporary folder first, then one rename."""
    if os.path.lexists(out):
        raise Refused('%s: exists; give a new folder' % out)
    names = [name for name, _ in keys]
    for name in names:
        if not KEY_NAME.fullmatch(name) or name == NO_KEY:
            raise Refused('%s: a key name is lower-case letters, digits and "-", at most 32, and not "%s"' % (name, NO_KEY))
    if len(set(names)) != len(names):
        raise Refused('a key named twice')
    parts = [('public', catalog(public_folder, True))]
    parts += [(os.path.join('keys', name), catalog(folder, False)) for name, folder in keys]
    parent = os.path.dirname(os.path.abspath(out))
    os.makedirs(parent, exist_ok=True)
    work = tempfile.mkdtemp(prefix='.catalog-', dir=parent)
    try:
        for rel, (doc, files) in parts:
            write_part(os.path.join(work, rel), doc, files)
        os.rename(work, out)
    except BaseException:
        shutil.rmtree(work, ignore_errors=True)
        raise
    return [(rel, doc) for rel, (doc, _) in parts]


def self_test():
    """Checks the refusals and the output on sets written for the test; writes only into a temporary folder."""
    failures = []

    def expect(ok, what):
        print(('ok    ' if ok else 'FAIL  ') + what)
        if not ok:
            failures.append(what)

    def set_doc(set_id, revision=1, units=2, order=1):
        return {'format': 2, 'id': set_id, 'revision': revision, 'order': order,
                'node': {'id': set_id, 'de': 'Titel', 'ru': 'Название', 'en': 'Title', 'units': [], 'children': []},
                'units': [{'id': 'u%d' % i} for i in range(units)]}

    def put(folder, name, doc):
        os.makedirs(folder, exist_ok=True)
        with open(os.path.join(folder, name), 'w', encoding='utf-8') as f:
            f.write(doc if isinstance(doc, str) else json.dumps(doc))

    def refused(fn):
        try:
            fn()
        except Refused as e:
            return str(e)
        return None

    with tempfile.TemporaryDirectory() as tmp:
        own = os.path.join(tmp, 'own')
        put(own, 'b.wortschatz', set_doc('b', order=2))
        put(own, 'a.wortschatz', set_doc('a', units=3, order=1))
        doc, files = catalog(own, False)
        expect([s['id'] for s in doc['sets']] == ['a', 'b'], 'sets in the order of the files')
        first = doc['sets'][0]
        expect(first['units'] == 3 and first['file'] == 'sets/a.%s.wortschatz' % first['sha256'][:16],
               'units, and a path named by the content')
        data = dict(files)[first['file'][len('sets/'):]]
        expect(doc['sets'][0]['sha256'] == hashlib.sha256(data).hexdigest() and doc['sets'][0]['size'] == len(data),
               'size and hash of the file')
        expect('public namespace' in (refused(lambda: catalog(own, True)) or ''), 'a set without namespace never goes public')
        demo = os.path.join(tmp, 'demo')
        put(demo, 'demo.x.wortschatz', set_doc('demo.x'))
        expect('committed' in (refused(lambda: catalog(demo, True)) or ''), 'an uncommitted demo file never goes public')
        bad = os.path.join(tmp, 'bad')
        put(bad, 'c.wortschatz', set_doc('d'))
        expect('must be named' in (refused(lambda: catalog(bad, False)) or ''), 'the file name must match the set')
        put(bad, 'c.wortschatz', '{"id": "c"')
        expect('not a set file' in (refused(lambda: catalog(bad, False)) or ''), 'a broken file is refused')
        put(bad, 'c.wortschatz', set_doc('c', units=0))
        expect('no units' in (refused(lambda: catalog(bad, False)) or ''), 'a set without units is refused')
        broken = set_doc('c')
        broken['units'] = [None]
        put(bad, 'c.wortschatz', broken)
        expect('without an id' in (refused(lambda: catalog(bad, False)) or ''), 'a unit without an id is refused')
        broken = set_doc('c')
        del broken['order']
        put(bad, 'c.wortschatz', broken)
        expect('valid order' in (refused(lambda: catalog(bad, False)) or ''), 'a set without its order is refused')
        leveled = os.path.join(tmp, 'leveled')
        put(leveled, 'e.wortschatz', dict(set_doc('e'), level='A1'))
        expect(catalog(leveled, False)[0]['sets'][0].get('level') == 'A1' and 'level' not in first,
               'a level goes into the catalog, and a set without one has none there')
        for wrong in ('', ' A1', 'A1\nA2', 'A' * 17, 1):
            put(bad, 'c.wortschatz', dict(set_doc('c'), level=wrong))
            expect('valid level' in (refused(lambda: catalog(bad, False)) or ''), 'a level of %r is refused, as by the app' % (wrong,))
        put(bad, 'c.wortschatz', set_doc('c', revision=0))
        expect('valid revision' in (refused(lambda: catalog(bad, False)) or ''), 'revision 0 is refused, as by the app')
        broken = set_doc('c')
        broken['format'] = 3
        put(bad, 'c.wortschatz', broken)
        expect('the app reads' in (refused(lambda: catalog(bad, False)) or ''), 'a format the app does not read is refused')
        link = os.path.join(tmp, 'link')
        os.makedirs(link)
        os.symlink(os.path.join(own, 'a.wortschatz'), os.path.join(link, 'a.wortschatz'))
        expect('regular file' in (refused(lambda: catalog(link, False)) or ''), 'a link is refused')
        expect('key name' in (refused(lambda: make(os.path.join(tmp, 'o1'), RESOURCES, [('Owner', own)])) or ''),
               'a key name is checked')
        expect('key name' in (refused(lambda: make(os.path.join(tmp, 'o1'), RESOURCES, [(NO_KEY, own)])) or ''),
               'the name for no key is not a key name')
        out = os.path.join(tmp, 'o2')
        ok = refused(lambda: make(out, RESOURCES, [('owner', own)]))
        expect(ok is None and os.path.isfile(os.path.join(out, 'public', 'catalog.json'))
               and os.path.isfile(os.path.join(out, 'keys', 'owner', first['file'])), 'the layout is written')
        expect('exists' in (refused(lambda: make(out, RESOURCES, [])) or ''), 'an existing folder is never written into')
        again = os.path.join(tmp, 'o3')
        make(again, RESOURCES, [('owner', own)])
        same = all(open(os.path.join(out, r), 'rb').read() == open(os.path.join(again, r), 'rb').read()
                   for r in ('public/catalog.json', 'keys/owner/catalog.json'))
        expect(same, 'a second run writes the same catalogs')
    print('%d failed' % len(failures) if failures else 'all passed')
    return 1 if failures else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    parser.add_argument('--out', help='a new folder for the layout')
    parser.add_argument('--public', default=RESOURCES, help='the folder of the public sets (default: the app resources)')
    parser.add_argument('--key', action='append', default=[], metavar='NAME=FOLDER', help='the sets of one key')
    parser.add_argument('--self-test', action='store_true')
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if not args.out:
        parser.error('--out is required')
    keys = []
    for spec in args.key:
        name, sep, folder = spec.partition('=')
        if not sep or not folder:
            parser.error('--key takes NAME=FOLDER')
        keys.append((name, folder))
    try:
        parts = make(args.out, args.public, keys)
    except Refused as e:
        print('make-catalog: ' + str(e), file=sys.stderr)
        return 1
    for rel, doc in parts:
        print('%-16s %d sets, %d units: %s' % (rel, len(doc['sets']), sum(s['units'] for s in doc['sets']),
                                              ', '.join('%s r%d' % (s['id'], s['revision']) for s in doc['sets'])))
    return 0


if __name__ == '__main__':
    sys.exit(main())
