#!/usr/bin/python3 -I
# -*- coding: utf-8 -*-
"""Lays out the word sets for the server: the public catalog and the catalogs behind links of their own.

    /usr/bin/python3 -I scripts/make-catalog.py --out <folder>
    /usr/bin/python3 -I scripts/make-catalog.py --out <folder> --link <name>=private/wortschatz/build/app
    /usr/bin/python3 -I scripts/make-catalog.py --self-test

The server holds no code: it hands out the files this script writes, as they are.

    <folder>/public/catalog.json            the sets the app lists; anyone can download them
    <folder>/public/sets/<set id>.<hash>.wortschatz
    <folder>/links/<name>/catalog.json      the sets behind one link; anyone who has the link
    <folder>/links/<name>/sets/<set id>.<hash>.wortschatz

A link is named by four random lower-case words of 4 to 8 letters, joined by hyphens. Nothing lists the links, so the
name is what keeps those sets apart: keep it out of this repository. What this script prints names a link by its
place among the --link arguments, and any four or more words joined by hyphens (or by %2D, a hyphen in a URL) become
<link>, in its own messages and in those of its argument parser. The app has no key (docs/decisions.md).

A set file is named by its content (the first 16 hex digits of its sha256), so a file once published never changes:
it can be cached for good, and a catalog fetched before a new one still finds its files until the next deploy removes
them (private/server/deploy.sh keeps the files of the catalog it replaces).

The public part is the demo sets the app ships with, DictKI/Resources/demo.*.wortschatz (--public names another folder).
Their sources are in the private repository, private/demo-set, since 25 December 2026. A file goes public only when its
set is in a public namespace and the file is the one the build writes for the revision and the content recorded in
private/demo-set/revisions.txt as committed at HEAD there, byte for byte, so nothing that is not committed reaches the
public catalog. Any other set, the owner's own among them, goes only behind a link.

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
# The namespaces whose sets may be public: the demo sets, which the app ships with.
PUBLIC_NAMESPACES = ('demo',)
# The private repository and, in it, the record of the demo sets' files: "<set id> <revision> <sha256 without revision>".
PRIVATE = os.path.join(REPO, 'private')
DEMO_FOLDER = 'demo-set'
DEMO_REVISIONS = DEMO_FOLDER + '/revisions.txt'
CATALOG_FORMAT = 1
# What the app reads of a catalog (TrainerCatalog.maxSets and maxBytes): a larger one it refuses whole.
MAX_SETS = 1000
MAX_CATALOG_BYTES = 1 << 20
MAX_TEXT = 2000
# The set file format the app reads (TrainerSetFile.format) and the largest file it reads (TrainerSetFile.maxBytes).
SET_FORMATS = (2,)
# the levels a set may name, as the app and build-wortschatz.py take them
LEVELS = ('A1', 'A2', 'B1', 'B2', 'C1', 'C2')
MAX_BYTES = 32 << 20
# the name of a link: four random lower-case words joined by hyphens
LINK_NAME = re.compile(r'[a-z]{4,8}(?:-[a-z]{4,8}){3}')
# what is hidden in a message: anything that looks like the name of a link, valid or not, in any case, also in a URL
NAME_LIKE = re.compile(r'[a-z]+(?:(?:-|%2d)[a-z]+){3,}', re.I)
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
    # the app reads a title of up to 2000 UTF-16 units (TrainerSetFile.maxText)
    if any(len(t.encode('utf-16-le', 'surrogatepass')) // 2 > MAX_TEXT for t in title.values()):
        raise Refused('%s: a title longer than the app reads' % name)
    # The level is optional, one of A1 to C2; the app refuses a set with any other (TrainerSetFile).
    level = doc.get('level')
    if level is not None and level not in LEVELS:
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


def private_commit(commit='HEAD'):
    """-> the full id of a commit of the private repository, which must be private/ itself: when private/ is a plain
    folder, git would find the public repository above it."""
    try:
        top = subprocess.run(['git', '-C', PRIVATE, 'rev-parse', '--show-toplevel'], capture_output=True, check=True).stdout
        sha = subprocess.run(['git', '-C', PRIVATE, 'rev-parse', '--verify', '--quiet', commit + '^{commit}'],
                             capture_output=True, check=True).stdout
    except (subprocess.CalledProcessError, OSError):
        raise Refused('private/: no private repository, or no commit %s in it, so no set goes public' % commit)
    if not os.path.samefile(top.decode('utf-8', 'replace').strip(), PRIVATE) or os.path.samefile(PRIVATE, REPO):
        raise Refused('private/ is not the private repository itself, so no set goes public')
    # nor a worktree of the public repository
    try:
        common = [subprocess.run(['git', '-C', where, 'rev-parse', '--path-format=absolute', '--git-common-dir'],
                                 capture_output=True, check=True).stdout.decode('utf-8', 'replace').strip()
                  for where in (PRIVATE, REPO)]
    except (subprocess.CalledProcessError, OSError):
        raise Refused('private/: cannot tell its repository from the public one, so no set goes public')
    if os.path.samefile(common[0], common[1]):
        raise Refused('private/ is not the private repository itself, so no set goes public')
    return sha.decode('ascii').strip()


def committed_revisions(commit='HEAD'):
    """-> ({set id: (revision, sha256)} of the demo sets as private/demo-set/revisions.txt records them at a commit of
    the private repository, {the ids of the sets whose sources are there}). A set no longer built keeps its line in
    revisions.txt, so only a set with its source at that commit goes public. Refuses when the file cannot be read: then
    nothing goes public."""
    sha = private_commit(commit)
    try:
        text = subprocess.run(['git', '-C', PRIVATE, 'show', '%s:%s' % (sha, DEMO_REVISIONS)],
                              capture_output=True, check=True).stdout.decode('utf-8')
        listed = subprocess.run(['git', '-C', PRIVATE, 'ls-tree', '-z', sha, DEMO_FOLDER + '/'],
                                capture_output=True, check=True).stdout.decode('utf-8')
    except (subprocess.CalledProcessError, OSError, UnicodeDecodeError):
        raise Refused('private/%s: not committed at %s of the private repository, so no set goes public' % (DEMO_REVISIONS, commit))
    # Only plain files count: a link or a folder in the place of a source, or of revisions.txt, is none of them.
    regular = set()
    for item in listed.split('\0'):
        meta, _, name = item.partition('\t')
        if meta.split(' ')[:2] in (['100644', 'blob'], ['100755', 'blob']):
            regular.add(name)
    if DEMO_REVISIONS not in regular:
        raise Refused('private/%s: not a plain file at %s of the private repository, so no set goes public' % (DEMO_REVISIONS, commit))
    recorded = {}
    for line in text.splitlines():
        fields = line.split()
        if fields and not line.startswith('#'):
            if len(fields) != 3 or not (fields[1].isascii() and fields[1].isdigit()):
                raise Refused('private/%s: a line is not "<set id> <revision> <sha256>"' % DEMO_REVISIONS)
            recorded[fields[0]] = (int(fields[1]), fields[2])
    sources = {'demo.' + name[len(DEMO_FOLDER + '/wortschatz_'):-len('.md')] for name in regular
               if name.startswith(DEMO_FOLDER + '/wortschatz_') and name.endswith('.md')}
    return {k: v for k, v in recorded.items() if k in sources}


def as_built(data, recorded):
    """Whether these are the very bytes the build writes for a set whose revision and content are recorded:
    build-wortschatz.py writes the document compactly, format, id and revision first, and records the sha256 of the
    document without its revision."""
    doc = json.loads(data.decode('utf-8'))
    revision, digest = recorded.get(doc['id'], (None, None))
    rest = {k: v for k, v in doc.items() if k not in ('format', 'id', 'revision')}
    final = dict(format=doc['format'], id=doc['id'], revision=doc['revision'], **rest)
    content = {k: v for k, v in final.items() if k != 'revision'}
    try:
        return (doc['revision'] == revision and data == (compact(final) + '\n').encode('utf-8')
                and hashlib.sha256(compact(content).encode('utf-8')).hexdigest() == digest)
    except UnicodeError:
        # a text that JSON allows and UTF-8 does not, such as half of a surrogate pair: never what the build writes
        return False


def compact(document):
    return json.dumps(document, ensure_ascii=False, separators=(',', ':'))


def catalog(folder, public, recorded=None):
    """-> (catalog document, [(file name, bytes)]) for the sets of a folder. A public folder is checked against
    `recorded`, by default the demo sets' revisions committed at HEAD of the private repository."""
    sets, seen = [], set()
    for path in set_files(folder):
        entry, data, order = read_set(path)
        is_public = namespace(entry['id']) in PUBLIC_NAMESPACES
        if public:
            if not is_public:
                raise Refused('%s: set %s is not in a public namespace (%s) and cannot go public'
                              % (path, entry['id'], ', '.join(PUBLIC_NAMESPACES)))
            if recorded is None:
                recorded = committed_revisions()
            if not as_built(data, recorded):
                raise Refused('%s: not the file of the revision committed in private/%s; build the demo sets and '
                              'commit them before publishing them' % (path, DEMO_REVISIONS))
        if entry['id'] in seen:
            raise Refused('%s: set %s twice' % (folder, entry['id']))
        seen.add(entry['id'])
        entry['file'] = 'sets/%s.%s.wortschatz' % (entry['id'], entry['sha256'][:16])
        sets.append((order, entry['id'], entry, data))
    sets.sort(key=lambda s: (s[0], s[1]))
    doc = {'format': CATALOG_FORMAT, 'sets': [s[2] for s in sets]}
    if len(sets) > MAX_SETS or len(catalog_text(doc).encode('utf-8')) > MAX_CATALOG_BYTES:
        raise Refused('%s: more than %d sets or %d bytes of catalog, which the app does not read'
                      % (folder, MAX_SETS, MAX_CATALOG_BYTES))
    return doc, [(s[2]['file'][len('sets/'):], s[3]) for s in sets]


def catalog_text(doc):
    """The catalog as catalog.json holds it."""
    return json.dumps(doc, ensure_ascii=False, indent=1, sort_keys=True) + '\n'


def write_part(root, doc, files):
    os.makedirs(os.path.join(root, 'sets'))
    for name, data in files:
        with open(os.path.join(root, 'sets', name), 'wb') as f:
            f.write(data)
    with open(os.path.join(root, 'catalog.json'), 'w', encoding='utf-8') as f:
        f.write(catalog_text(doc))


def shown(rel, names):
    """A part as it may be printed: a link by its place among the links, never by its name."""
    prefix = 'links' + os.sep
    return rel if not rel.startswith(prefix) else 'link %d' % (names.index(rel[len(prefix):]) + 1)


def masked(text):
    """A message as it may be printed: a path below links/ names a link, so whatever looks like a name is <link>."""
    return NAME_LIKE.sub('<link>', text)


def make(out, public_folder, links, recorded=None):
    """Writes the whole layout into out, which must not exist: into a temporary folder first, then one rename."""
    # The folder as the file system finds it, links and ".." after them resolved; it is the one written, too.
    target = os.path.realpath(out)
    if os.path.lexists(target):
        raise Refused('%s: exists; give a new folder' % out)
    # Xcode ships every file under DictKI/, and a layout holds the sets behind the links, the owner's among them. Every
    # folder above the layout is compared with DictKI/ as a file, so that "dictki" on a Mac counts as DictKI/ too.
    app = os.path.join(REPO, 'DictKI')
    # Without DictKI/ in the checkout its place is still the app's: below the folder that is the repository, as a file,
    # whatever its name is spelt, the folder named "dictki" in any case of letters.
    if not os.path.exists(app):
        below = target
        while os.path.dirname(below) != below:
            parent = os.path.dirname(below)
            if os.path.exists(parent) and os.path.samefile(parent, REPO):
                if os.path.basename(below).lower() == 'dictki':
                    raise Refused('%s: inside DictKI/, whose every file the app ships; give a folder elsewhere' % out)
                break
            below = parent
    above = os.path.dirname(target)
    while True:
        if os.path.exists(above) and os.path.exists(app) and os.path.samefile(above, app):
            raise Refused('%s: inside DictKI/, whose every file the app ships; give a folder elsewhere' % out)
        if os.path.dirname(above) == above:
            break
        above = os.path.dirname(above)
    names = [name for name, _ in links]
    if not all(LINK_NAME.fullmatch(name) for name in names):
        raise Refused('a link name is four lower-case words of 4 to 8 letters, joined by hyphens')
    if len(set(names)) != len(names):
        raise Refused('a link named twice')
    parts = [('public', catalog(public_folder, True, recorded))]
    parts += [(os.path.join('links', name), catalog(folder, False)) for name, folder in links]
    parent = os.path.dirname(target)
    os.makedirs(parent, exist_ok=True)
    work = tempfile.mkdtemp(prefix='.catalog-', dir=parent)
    try:
        for rel, (doc, files) in parts:
            write_part(os.path.join(work, rel), doc, files)
        os.rename(work, target)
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

    def built(set_id, revision):
        """-> (a set file as build-wortschatz.py writes it, its line in revisions.txt as (revision, sha256))."""
        doc = set_doc(set_id, revision=revision)
        final = dict(format=doc['format'], id=doc['id'], revision=revision,
                     **{k: v for k, v in doc.items() if k not in ('format', 'id', 'revision')})
        content = {k: v for k, v in final.items() if k != 'revision'}
        return compact(final) + '\n', (revision, hashlib.sha256(compact(content).encode('utf-8')).hexdigest())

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
        expect('committed' in (refused(lambda: catalog(demo, True, {})) or ''), 'an uncommitted demo file never goes public')
        pub = os.path.join(tmp, 'pub')
        text, record = built('demo.x', 2)
        put(pub, 'demo.x.wortschatz', text)
        rec = {'demo.x': record}
        expect(refused(lambda: catalog(pub, True, rec)) is None, 'a demo file as built for its committed revision goes public')
        expect('committed' in (refused(lambda: catalog(pub, True, {'demo.x': (1, record[1])})) or ''),
               'a demo file of another revision than the committed one never goes public')
        expect('committed' in (refused(lambda: catalog(pub, True, {'demo.x': (2, '0' * 64)})) or ''),
               'a demo file of other content than the committed one never goes public')
        spaced = os.path.join(tmp, 'spaced')
        put(spaced, 'demo.x.wortschatz', json.dumps(json.loads(text)))
        expect('committed' in (refused(lambda: catalog(spaced, True, rec)) or ''),
               'a demo file of the committed content in other bytes never goes public')
        halved = os.path.join(tmp, 'halved')
        odd = dict(json.loads(text))
        odd['node'] = dict(odd['node'], de='Titel \ud800')
        put(halved, 'demo.x.wortschatz', json.dumps(odd))
        expect('committed' in (refused(lambda: catalog(halved, True, rec)) or ''),
               'a demo file with half of a surrogate pair is refused, not a traceback')
        expect('inside DictKI' in (refused(lambda: make(os.path.join(REPO, 'DictKI', 'preview'), pub, [], rec)) or ''),
               'a layout is never written inside DictKI/, which the app ships')
        if os.path.exists(os.path.join(REPO, 'dictki')):
            expect('inside DictKI' in (refused(lambda: make(os.path.join(REPO, 'dictki', 'preview'), pub, [], rec)) or ''),
                   'nor inside it named in other letters, as a Mac allows')
        os.symlink(os.path.join(REPO, 'DictKI', 'Resources'), os.path.join(tmp, 'into-app'))
        expect('inside DictKI' in (refused(lambda: make(os.path.join(tmp, 'into-app', '..', 'preview'), pub, [], rec)) or ''),
               'nor inside it through a link and ".." after it')
        many = os.path.join(tmp, 'many')
        put(many, 'x.a.wortschatz', set_doc('x.a'))
        put(many, 'x.b.wortschatz', set_doc('x.b'))
        saved = MAX_SETS
        globals()['MAX_SETS'] = 1
        try:
            over = refused(lambda: catalog(many, False))
        finally:
            globals()['MAX_SETS'] = saved
        expect('does not read' in (over or ''), 'a catalog larger than the app reads is refused')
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
        for wrong in ('', ' A1', 'a1', 'B3', 'A1\nA2', 'A1\u200b', '\ud800', 'A' * 17, 1, ['A1']):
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
        expect('regular file' in (refused(lambda: catalog(link, False)) or ''), 'a symbolic link to a set file is refused')
        name = 'kiwi-tisch-wolke-garten'
        other = 'brief-sonne-apfel-insel'
        for wrong in ('owner', '0123456789abcdef' * 2, name.upper(), 'kiwi-tisch-wolke', name + '-brief', 'kiw-tisch-wolke-garten',
                      'kiwi-tisch-wolke-gartenzaun', 'kiwi_tisch_wolke_garten', 'kiwi-tisch-wölke-garten', 'kiwi--tisch-wolke-garten',
                      name + '\n', '../' + name, name + '/x'):
            expect('link name' in (refused(lambda: make(os.path.join(tmp, 'o1'), pub, [(wrong, own)], rec)) or ''),
                   'a link name of %r is refused' % wrong)
        expect('twice' in (refused(lambda: make(os.path.join(tmp, 'o1'), pub, [(name, own), (name, own)], rec)) or ''),
               'a link named twice is refused')
        expect(shown(os.path.join('links', other), [name, other]) == 'link 2' and shown('public', [name]) == 'public',
               'a link is printed by its place, never by its name')
        expect(masked('/out/links/%s/sets, %s=x, %s, %s' % (name, other, name.upper(), name.replace('-', '%2D', 1)))
               == '/out/links/<link>/sets, <link>=x, <link>, <link>'
               and masked('tisch-wolke-garten, public/sets') == 'tisch-wolke-garten, public/sets',
               'a message is printed without a link')
        out = os.path.join(tmp, 'o2')
        ok = refused(lambda: make(out, pub, [(name, own)], rec))
        expect(ok is None and os.path.isfile(os.path.join(out, 'public', 'catalog.json'))
               and os.path.isfile(os.path.join(out, 'links', name, first['file'])), 'the layout is written')
        expect('exists' in (refused(lambda: make(out, pub, [], rec)) or ''), 'an existing folder is never written into')
        again = os.path.join(tmp, 'o3')
        make(again, pub, [(name, own)], rec)
        same = all(open(os.path.join(out, r), 'rb').read() == open(os.path.join(again, r), 'rb').read()
                   for r in ('public/catalog.json', 'links/%s/catalog.json' % name))
        expect(same, 'a second run writes the same catalogs')
    print('%d failed' % len(failures) if failures else 'all passed')
    return 1 if failures else 0


class Parser(argparse.ArgumentParser):
    """An argument parser whose refusals, which quote the arguments, never print a link."""

    def error(self, message):
        sys.stderr.write(masked('%s: error: %s\n' % (self.prog, message)))
        sys.exit(2)


def main():
    parser = Parser(description=__doc__.split('\n')[0])
    parser.add_argument('--out', help='a new folder for the layout')
    parser.add_argument('--public', default=RESOURCES, help='the folder of the public sets (default: the app resources)')
    parser.add_argument('--link', action='append', default=[], metavar='NAME=FOLDER', help='the sets behind one link')
    parser.add_argument('--demo-commit', default='HEAD', metavar='COMMIT',
                        help='the commit of the private repository whose revisions.txt the public sets must match')
    parser.add_argument('--self-test', action='store_true')
    args = parser.parse_args()
    if args.self_test:
        return self_test()
    if not args.out:
        parser.error('--out is required')
    links = []
    for spec in args.link:
        name, sep, folder = spec.partition('=')
        if not sep or not folder:
            parser.error('--link takes NAME=FOLDER')
        links.append((name, folder))
    try:
        parts = make(args.out, args.public, links, committed_revisions(args.demo_commit))
    except (Refused, OSError) as e:
        # an error of the file system names a path, and a path below links/ names a link
        print('make-catalog: ' + masked(str(e)), file=sys.stderr)
        return 1
    for rel, doc in parts:
        print(masked('%-16s %d sets, %d units: %s' % (
            shown(rel, [name for name, _ in links]), len(doc['sets']), sum(s['units'] for s in doc['sets']),
            ', '.join('%s r%d' % (s['id'], s['revision']) for s in doc['sets']))))
    return 0


if __name__ == '__main__':
    sys.exit(main())
