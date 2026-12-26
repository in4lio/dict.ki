#!/usr/bin/python3 -I
"""Build the app's offline copy of a published sources archive, check a copy that was built, or ask GitHub whether
the archive is the one attached to its release."""
import argparse
from contextlib import closing
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sqlite3
import sys
import tempfile
import urllib.error
import urllib.request
import zipfile
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources_index import (CHUNKS, check_removal_tails, check_sources, file_sha256, is_int, published, read_removed,
                           readonly, release_name)
from sources_release import FILES, SHIPPED, read_manifest

# The app's screen "Sources" reads this file (DictCore/Sources/DictCore/SourcesDB.swift): a small SQLite database
# beside dict.sqlite with every chunk of the archive, its JSON bytes exactly as published, compressed one by one, so
# that the app opens one row for an entry. The archive stays the authority; nothing is extracted from Wiktionary a
# second time.
FORMAT = 1
COMPRESSION = 'zlib'   # RFC 1950, with its checksum: the app notices a damaged chunk
LEVEL = 9
# What the app reads and no more (SourcesDB.swift has the same numbers): a chunk of release 2026-12-11 is at most
# 0.44 MB of JSON and 0.15 MB packed, its manifest 18 kB. A file beyond these is refused here, where it can be mended.
LARGEST_CHUNK = 4 << 20
LARGEST_PACKED = 2 << 20
LARGEST_META = 1 << 20
# Where a release is published: the archive is attached to the release dictionary-<release> of this repository, under
# the name ASSET gives it. GitHub's API answers for a public repository without credentials.
REPOSITORY = 'in4lio/dict.ki'
API = 'https://api.github.com/repos/%s/releases/tags/dictionary-%s'
ASSET = 'dict-sources-%s.zip'
LARGEST_ANSWER = 4 << 20
META_KEYS = ('chunk_count', 'compression_format', 'dictionary_built_at', 'dictionary_bytes', 'dictionary_release',
             'dictionary_sha256', 'format_version', 'source_manifest', 'source_manifest_sha256')
SCHEMA = ('CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
          'CREATE TABLE chunk (id INTEGER PRIMARY KEY, uncompressed_size INTEGER NOT NULL, '
          'compressed_data BLOB NOT NULL)')


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def is_sha256(value):
    return isinstance(value, str) and re.fullmatch('[0-9a-f]{64}', value) is not None


def check_manifest(manifest):
    """A manifest as sources_release.py writes it, wherever it was read from. read_manifest holds an archive's to its
    members and leaves the hashes, the database and the counts unread."""
    counts = manifest.get('counts') if isinstance(manifest, dict) else None
    if (not isinstance(manifest, dict) or not is_int(manifest.get('format'), 1)
            or not isinstance(manifest.get('release'), str) or not is_int(manifest.get('chunks'), len(CHUNKS))
            or not isinstance(manifest.get('files'), dict) or sorted(manifest['files']) != list(FILES)
            or not all(is_sha256(v) for v in manifest['files'].values()) or not is_sha256(manifest.get('db_sha256'))
            or not isinstance(manifest.get('redactions'), list)
            or not isinstance(counts, dict) or set(counts) != {'entries', 'examples', 'government'}
            or not all(type(v) is int and v >= 0 for v in counts.values())):
        raise ValueError('invalid release manifest')
    release_name(manifest['release'])


def identity(manifest, manifest_sha, db_path, unpublished=False):
    """The meta values of the file for this archive and database, once they are those of one published release
    (dict-build/releases.tsv) that nothing was taken down from. The app has no hash of its database at hand: it
    compares the release, the size and the build time, which this reads from the very file it hashed."""
    release = manifest['release']
    pub = published(release)
    if not pub:
        raise ValueError('release %s is not in dict-build/releases.tsv: publish it first' % release)
    if manifest['db_sha256'] != pub['db']:
        raise ValueError('the manifest names another database than dict-build/releases.tsv does for %s' % release)
    # The app ships the database, and a redaction changes only the index: the sentence taken down is still in it. So
    # neither the redacted archive nor the one before it makes a file to ship.
    if manifest['redactions']:
        raise ValueError('the archive has redactions, and this database still holds those sentences: '
                         'build a new release')
    if len(pub['all']) > 1:
        raise ValueError('release %s has a redaction approved in dict-build/redactions.tsv, and its database still '
                         'holds the sentence taken down: the app needs a new release of the dictionary' % release)
    if manifest_sha != pub['now'] and not unpublished:
        raise ValueError('the manifest is not the one published for %s (dict-build/releases.tsv); '
                         '--unpublished builds a file to try, which the App Store archive refuses' % release)
    size = os.path.getsize(db_path)
    digest = file_sha256(db_path)
    if digest != pub['db']:
        raise ValueError('%s is not the database of release %s (dict-build/releases.tsv)' % (db_path, release))
    with closing(readonly(db_path)) as db:
        meta = dict(db.execute("SELECT key, value FROM meta WHERE key IN ('release', 'built_at')"))
        # A removal that no redaction has reached yet: the list alone keeps this database from shipping.
        check_removal_tails((t for (t,) in db.execute(
            'SELECT de FROM example UNION ALL SELECT de FROM expression UNION ALL '
            'SELECT example_de FROM government WHERE example_de IS NOT NULL')), read_removed())
    # As the app reads it (DictionaryDB.release): only the first database lacks the key.
    named = meta['release'] if 'release' in meta else SHIPPED[0] if (release, digest) == SHIPPED else None
    if named != release:
        raise ValueError('the database says it is of release %r, the archive is of %s' % (named, release))
    return {'format_version': str(FORMAT), 'dictionary_release': release, 'dictionary_sha256': digest,
            'dictionary_bytes': str(size), 'dictionary_built_at': meta.get('built_at') or '',
            'source_manifest_sha256': manifest_sha, 'chunk_count': str(len(CHUNKS)),
            'compression_format': COMPRESSION}


def write(path, meta, rows):
    """A new file with these meta values and chunks. Nothing in it depends on the time or the place of the run, so the
    same archive gives the same bytes (with the same SQLite and zlib, as /usr/bin/python3 has them)."""
    with closing(sqlite3.connect(path, isolation_level=None)) as db:
        for pragma in ('page_size = 4096', 'auto_vacuum = NONE', 'encoding = "UTF-8"', 'journal_mode = OFF',
                       'synchronous = OFF'):
            db.execute('PRAGMA ' + pragma).fetchall()
        db.execute('BEGIN')
        for statement in SCHEMA:
            db.execute(statement)
        db.executemany('INSERT INTO meta VALUES (?, ?)', sorted(meta.items()))
        db.executemany('INSERT INTO chunk VALUES (?, ?, ?)', sorted(rows))
        db.execute('COMMIT')


def unpack(data, size, where):
    """A chunk's JSON from its packed bytes, never more of it than the size its row names."""
    stream = zlib.decompressobj()
    raw = stream.decompress(data, size + 1)
    if len(raw) > size or stream.unconsumed_tail:
        raise ValueError('%s is longer than the size it names' % where)
    if len(raw) != size or not stream.eof or stream.unused_data:
        raise ValueError('%s is not of the size it names: incomplete or truncated' % where)
    return raw


def read(path):
    """The meta values and the chunks of a built file, each decompressed, as the app reads them. A size is checked
    before the value it belongs to is taken, so a file that is not one of ours is refused, not read into memory."""
    with closing(readonly(path)) as db:
        if db.execute('PRAGMA integrity_check').fetchall() != [('ok',)]:
            raise ValueError('%s fails SQLite\'s check' % path)
        tables = sorted(name for (name,) in db.execute("SELECT name FROM sqlite_master WHERE type = 'table'"))
        if tables != ['chunk', 'meta']:
            raise ValueError('%s is not a sources file' % path)
        rows, longest = db.execute('SELECT count(*), max(length(CAST(key AS BLOB)) + length(CAST(value AS BLOB))) '
                                   'FROM meta').fetchone()
        if rows > len(META_KEYS) or (longest or 0) > LARGEST_META:
            raise ValueError('%s: unexpected meta values' % path)
        meta = dict(db.execute('SELECT key, value FROM meta'))
        if meta.get('format_version') != str(FORMAT):
            raise ValueError('%s is in format %s, this script knows %d' % (path, meta.get('format_version'), FORMAT))
        if (sorted(meta) != list(META_KEYS) or not all(isinstance(v, str) for v in meta.values())
                or meta['compression_format'] != COMPRESSION or not re.fullmatch('[1-9][0-9]{0,3}', meta['chunk_count'])):
            raise ValueError('%s: unexpected meta values' % path)
        sizes = db.execute('SELECT id, uncompressed_size, typeof(compressed_data), length(compressed_data) '
                           'FROM chunk ORDER BY id').fetchmany(int(meta['chunk_count']) + 1)
        if len(sizes) != int(meta['chunk_count']):
            raise ValueError('%s: meta counts %s chunks, the file holds %s' % (
                path, meta['chunk_count'], 'more' if len(sizes) > int(meta['chunk_count']) else len(sizes)))
        chunks = []
        for n, (i, size, kind, packed) in enumerate(sizes):
            if i != n or kind != 'blob' or type(size) is not int:
                raise ValueError('%s: unexpected chunk %r' % (path, i))
            if not 0 < size <= LARGEST_CHUNK or packed > LARGEST_PACKED:
                raise ValueError('%s: chunk %d is larger than the app reads, or empty' % (path, i))
            data, = db.execute('SELECT compressed_data FROM chunk WHERE id = ?', (i,)).fetchone()
            chunks.append(unpack(data, size, '%s: chunk %d' % (path, i)))
    return meta, chunks


def build(archive_path, db_path, out_path, unpublished=False):
    """Check the archive against its manifest, the register and the database, entry by entry with the packer's own
    check, and write the file from exactly the bytes checked. Returns its meta values and the counts."""
    with zipfile.ZipFile(archive_path) as archive, tempfile.TemporaryDirectory() as stage:
        # Before anything is unpacked: a member is read whole, up to the size the archive names for it.
        members = archive.infolist()
        if len(members) > len(FILES) + 1 or any(m.file_size > LARGEST_CHUNK for m in members):
            raise ValueError('%s holds more files than a sources archive does, or one larger than the app reads'
                             % archive_path)
        manifest = read_manifest(archive)
        check_manifest(manifest)
        prefix = manifest['release'] + '/'
        raw_manifest = archive.read(prefix + 'manifest.json')
        if len(raw_manifest) > LARGEST_META:
            raise ValueError('the manifest is larger than the app reads')
        meta = identity(manifest, sha256(raw_manifest), db_path, unpublished)
        meta['source_manifest'] = raw_manifest.decode('utf-8')
        sources = Path(stage) / 'sources'
        sources.mkdir()
        for name in FILES:
            data = archive.read(prefix + name)
            if name in CHUNKS:
                (sources / name).write_bytes(data)
            elif sha256(data) != manifest['files'][name]:
                raise ValueError('%s is not the file the manifest names' % name)
        rows = []

        def add(name, raw):
            if sha256(raw) != manifest['files'][name]:
                raise ValueError('%s is not the file the manifest names' % name)
            packed = zlib.compress(raw, LEVEL)
            if not raw or len(packed) > LARGEST_PACKED:
                raise ValueError('%s is larger than the app reads, or empty' % name)
            rows.append((CHUNKS.index(name), len(raw), packed))

        counts = check_sources(db_path, sources, on_chunk=add)
        if counts != manifest['counts']:
            raise ValueError('the manifest counts %s, the database %s' % (manifest['counts'], counts))
        if file_sha256(db_path) != meta['dictionary_sha256']:
            raise ValueError('database changed during verification')
        built = Path(stage) / 'built.sqlite'
        write(built, meta, rows)
        # Read back whole, as the app will read it, against the bytes that were checked.
        again, chunks = read(built)
        if again != meta or chunks != [(sources / name).read_bytes() for name in CHUNKS]:
            raise ValueError('the file written does not read back as the archive')
        # The staging folder is elsewhere: everything in the app's resources ships, also what a stopped run leaves.
        # Beside the target stands only the copy about to take its place, under a name of this run alone
        # ("dict-sources.sqlite.<random>.part", which .gitignore and scripts/check-public.sh know), so two builds
        # do not write into one file.
        out_path = Path(out_path)
        handle, part = tempfile.mkstemp(prefix=out_path.name + '.', suffix='.part', dir=out_path.parent)
        try:
            with os.fdopen(handle, 'wb') as target, open(built, 'rb') as source:
                shutil.copyfileobj(source, target)
            os.chmod(part, 0o644)
            os.replace(part, out_path)
        finally:
            if os.path.exists(part):
                os.unlink(part)
    return meta, counts


def check(path, db_path):
    """Hold a built file to the register and the database without the archive: the published manifest it carries
    names every chunk by its SHA-256, and the packer's check compares each entry with the database. It proves the
    content, not the bytes of the file: the App Store archive builds the file again and compares the two whole.
    Returns its meta values and the counts."""
    meta, chunks = read(path)
    raw_manifest = meta['source_manifest'].encode('utf-8')
    manifest = json.loads(raw_manifest)
    check_manifest(manifest)
    expected = identity(manifest, sha256(raw_manifest), db_path)
    expected['source_manifest'] = meta['source_manifest']
    if meta != expected:
        raise ValueError('%s: meta values are not those of this release and database: %s' % (
            path, ', '.join(sorted(k for k in expected if meta[k] != expected[k]))))
    with tempfile.TemporaryDirectory() as stage:
        for name, raw in zip(CHUNKS, chunks):
            if sha256(raw) != manifest['files'][name]:
                raise ValueError('%s: chunk %s is not the file the manifest names' % (path, name))
            (Path(stage) / name).write_bytes(raw)
        counts = check_sources(db_path, stage)
    if counts != manifest['counts']:
        raise ValueError('the manifest counts %s, the database %s' % (manifest['counts'], counts))
    if file_sha256(db_path) != meta['dictionary_sha256']:
        raise ValueError('database changed during verification')
    return meta, counts


def ask_github(release):
    """GitHub's description of the release dictionary-<release>, as its public API gives it. The request names the
    repository and the release and carries nothing else: no credentials, no cookies."""
    url = API % (REPOSITORY, release)
    request = urllib.request.Request(url, headers={'Accept': 'application/vnd.github+json', 'User-Agent': 'dict-build'})
    try:
        with urllib.request.urlopen(request, timeout=30) as response:
            answer = response.read(LARGEST_ANSWER + 1)
    except urllib.error.HTTPError as exc:
        if exc.code == 404:
            raise ValueError('GitHub has no public release dictionary-%s of %s: publish the release, with the '
                             'database and the sources archive attached' % (release, REPOSITORY))
        raise ValueError('GitHub answered %d to %s: try again later' % (exc.code, url))
    except OSError as exc:   # no network, no name, a timeout
        raise ValueError('cannot ask GitHub (%s): this check needs the network, at %s' % (exc, url))
    if len(answer) > LARGEST_ANSWER:
        raise ValueError('GitHub\'s answer is longer than a release\'s description')
    return answer


def attached(archive_path, answer):
    """Require the archive to be the file attached to the GitHub release dictionary-<release>, where the licence lets
    anyone take the sources the app shows. `answer` is GitHub's description of that release (ask_github), which names
    each attached file with its SHA-256. Returns the release and the archive's SHA-256."""
    with zipfile.ZipFile(archive_path) as archive:
        manifest = read_manifest(archive)
        release = manifest['release']
        manifest_sha = sha256(archive.read(release + '/manifest.json'))
    pub = published(release)
    if not pub or manifest_sha != pub['now']:
        raise ValueError('%s is not the archive approved now for %s (dict-build/releases.tsv, '
                         'dict-build/redactions.tsv)' % (archive_path, release))
    name, tag, digest = ASSET % release, 'dictionary-' + release, file_sha256(archive_path)
    described = json.loads(answer)
    assets = described.get('assets') if isinstance(described, dict) else None
    if (not isinstance(assets, list) or not all(isinstance(a, dict) for a in assets)
            or described.get('tag_name') != tag):
        raise ValueError('GitHub\'s answer does not describe the release %s' % tag)
    if described.get('draft') is not False:
        raise ValueError('the release %s is a draft on GitHub: publish it' % tag)
    found = [a for a in assets if a.get('name') == name]
    if not found:
        raise ValueError(
            'the sources are not published: the release %s on GitHub has no %s (it has: %s). Attach the archive, then '
            'run this again:\n  gh release upload %s %s --repo %s'
            % (tag, name, ', '.join(sorted(str(a.get('name')) for a in assets)) or 'nothing', tag, archive_path,
               REPOSITORY))
    if len(found) > 1 or found[0].get('state') != 'uploaded':
        raise ValueError('%s of the release %s is not one finished upload: attach it again' % (name, tag))
    theirs = found[0].get('digest')
    if not isinstance(theirs, str) or not re.fullmatch('sha256:[0-9a-f]{64}', theirs):
        raise ValueError('GitHub names no SHA-256 for %s of the release %s: attach the file again' % (name, tag))
    if theirs != 'sha256:' + digest:
        raise ValueError(
            '%s of the release %s is another file than %s (SHA-256 %s there, %s here): the app must show the '
            'sources as published. Take the archive from the release, or replace the one attached:\n'
            '  gh release upload %s %s --repo %s --clobber'
            % (name, tag, archive_path, theirs[7:], digest, tag, archive_path, REPOSITORY))
    return release, digest


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--from', dest='archive', type=Path, metavar='ZIP', help='the sources archive of a release')
    mode.add_argument('--check', type=Path, metavar='FILE', help='a file built before, checked without the archive')
    mode.add_argument('--attached', type=Path, metavar='ZIP',
                      help='the sources archive of a release: require GitHub to hold this very file, attached to the '
                           'release dictionary-<release>. Needs the network')
    parser.add_argument('--db', type=Path, help='the database of that release, as the app ships it')
    parser.add_argument('--out', type=Path, help='with --from: DictKI/Resources/dict-sources.sqlite')
    parser.add_argument('--unpublished', action='store_true',
                        help='with --from: take an archive whose manifest dict-build/releases.tsv does not name yet, '
                             'to try it; the App Store archive refuses the file')
    parser.add_argument('--answer', type=Path, metavar='JSON',
                        help='with --attached: GitHub\'s description of the release, saved before, in place of '
                             'asking GitHub (the tests use it)')
    args = parser.parse_args()
    if (args.archive and not (args.out and args.db) or args.check and (args.out or args.unpublished or not args.db)
            or args.attached and (args.out or args.unpublished or args.db) or args.answer and not args.attached):
        parser.error('building requires --from, --db and --out; --check takes only --db; --attached only --answer')
    if args.out and args.out.resolve() in (args.archive.resolve(), args.db.resolve()):
        parser.error('--out must differ from the input files')
    try:
        if args.attached:
            with zipfile.ZipFile(args.attached) as archive:
                release = read_manifest(archive)['release']
            if args.answer and args.answer.stat().st_size > LARGEST_ANSWER:
                raise ValueError('%s is longer than a release\'s description' % args.answer)
            answer = args.answer.read_bytes() if args.answer else ask_github(release)
            release, digest = attached(args.attached, answer)
            print('%s is attached to the release dictionary-%s of %s\nArchive SHA-256: %s'
                  % (args.attached, release, REPOSITORY, digest))
            return
        if args.check:
            path = args.check
            meta, counts = check(path, args.db)
        else:
            path = args.out
            meta, counts = build(args.archive, args.db, path, args.unpublished)
            if args.unpublished and published(meta['dictionary_release'])['now'] != meta['source_manifest_sha256']:
                print('sources_sidecar: built from an archive that is not the published one: a file to try, never '
                      'to ship', file=sys.stderr)
        print('%s: release %s, %d chunks, %d entries, %d examples, %d government rows'
              % (path, meta['dictionary_release'], len(CHUNKS), counts['entries'], counts['examples'],
                 counts['government']))
        print('Manifest SHA-256:', meta['source_manifest_sha256'])
        print('File SHA-256: %s (%d bytes)' % (file_sha256(path), os.path.getsize(path)))
    except (OSError, sqlite3.Error, zipfile.BadZipFile, zlib.error, ValueError, KeyError, TypeError,
            AttributeError) as exc:   # ValueError takes a JSON that does not parse as well
        parser.exit(1, 'sources_sidecar: %s\n' % exc)


if __name__ == '__main__':
    main()
