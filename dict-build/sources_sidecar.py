#!/usr/bin/python3 -I
"""Build the app's offline copy of a published sources archive, or check a copy that was built."""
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
import zipfile
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources_index import CHUNKS, check_sources, file_sha256, is_int, readonly, registered, release_name
from sources_release import FILES, SHIPPED, read_manifest

# The app's screen "Sources" reads this file (DictCore/Sources/DictCore/SourcesDB.swift): a small SQLite database
# beside dict.sqlite with every chunk of the archive, its JSON bytes exactly as published, compressed one by one, so
# that the app opens one row for an entry. The archive stays the authority; nothing is extracted from Wiktionary a
# second time.
FORMAT = 1
COMPRESSION = 'zlib'   # RFC 1950, with its checksum: the app notices a damaged chunk
LEVEL = 9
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


def identity(manifest, manifest_sha, db_path, unpublished=False, releases=None):
    """The meta values of the file for this archive and database, once they are those of one published release
    (dict-build/releases.tsv). The app has no hash of its database at hand: it compares the release, the size and the
    build time, which this reads from the very file it hashed."""
    release = manifest['release']
    pinned = registered(release, releases) if releases else registered(release)
    if not pinned:
        raise ValueError('release %s is not in dict-build/releases.tsv: publish it first' % release)
    if manifest['db_sha256'] != pinned[0]:
        raise ValueError('the manifest names another database than dict-build/releases.tsv does for %s' % release)
    if manifest['redactions']:
        # The app ships the database, which still holds a sentence taken down.
        raise ValueError('the archive has redactions, and this database still holds those sentences: '
                         'build a new release')
    if manifest_sha != pinned[1] and not unpublished:
        raise ValueError('the manifest is not the one published for %s (dict-build/releases.tsv); '
                         '--unpublished builds a file to try, which the App Store archive refuses' % release)
    size = os.path.getsize(db_path)
    digest = file_sha256(db_path)
    if digest != pinned[0]:
        raise ValueError('%s is not the database of release %s (dict-build/releases.tsv)' % (db_path, release))
    with closing(readonly(db_path)) as db:
        meta = dict(db.execute("SELECT key, value FROM meta WHERE key IN ('release', 'built_at')"))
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


def read(path):
    """The meta values and the chunks of a built file, each decompressed, as the app reads them."""
    with closing(readonly(path)) as db:
        if db.execute('PRAGMA integrity_check').fetchall() != [('ok',)]:
            raise ValueError('%s fails SQLite\'s check' % path)
        tables = sorted(name for (name,) in db.execute("SELECT name FROM sqlite_master WHERE type = 'table'"))
        if tables != ['chunk', 'meta']:
            raise ValueError('%s is not a sources file' % path)
        meta = dict(db.execute('SELECT key, value FROM meta'))
        if meta.get('format_version') != str(FORMAT):
            raise ValueError('%s is in format %s, this script knows %d' % (path, meta.get('format_version'), FORMAT))
        if (sorted(meta) != list(META_KEYS) or not all(isinstance(v, str) for v in meta.values())
                or meta['compression_format'] != COMPRESSION or not re.fullmatch('[1-9][0-9]{0,3}', meta['chunk_count'])):
            raise ValueError('%s: unexpected meta values' % path)
        chunks = []
        for n, (i, size, data) in enumerate(db.execute('SELECT id, uncompressed_size, compressed_data FROM chunk '
                                                       'ORDER BY id')):
            if i != n or not isinstance(data, bytes):
                raise ValueError('%s: unexpected chunk %r' % (path, i))
            raw = zlib.decompress(data)
            if type(size) is not int or len(raw) != size:
                raise ValueError('%s: chunk %d is not of the size it names' % (path, i))
            chunks.append(raw)
        if len(chunks) != int(meta['chunk_count']):
            raise ValueError('%s: %d chunks, meta counts %s' % (path, len(chunks), meta['chunk_count']))
    return meta, chunks


def build(archive_path, db_path, out_path, unpublished=False, releases=None):
    """Check the archive against its manifest, the register and the database, entry by entry with the packer's own
    check, and write the file from exactly the bytes checked. Returns its meta values and the counts."""
    with zipfile.ZipFile(archive_path) as archive, tempfile.TemporaryDirectory() as stage:
        manifest = read_manifest(archive)
        check_manifest(manifest)
        prefix = manifest['release'] + '/'
        raw_manifest = archive.read(prefix + 'manifest.json')
        meta = identity(manifest, sha256(raw_manifest), db_path, unpublished, releases)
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
            rows.append((CHUNKS.index(name), len(raw), zlib.compress(raw, LEVEL)))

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
        out_path = Path(out_path)
        part = out_path.with_name('.' + out_path.name + '.part')
        try:
            shutil.copyfile(built, part)
            part.replace(out_path)
        finally:
            part.unlink(missing_ok=True)
    return meta, counts


def check(path, db_path, releases=None):
    """Hold a built file to the register and the database without the archive: the published manifest it carries
    names every chunk by its SHA-256, and the packer's check compares each entry with the database. This is what the
    App Store archive requires of the file. Returns its meta values and the counts."""
    meta, chunks = read(path)
    raw_manifest = meta['source_manifest'].encode('utf-8')
    manifest = json.loads(raw_manifest)
    check_manifest(manifest)
    expected = identity(manifest, sha256(raw_manifest), db_path, releases=releases)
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


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--from', dest='archive', type=Path, metavar='ZIP', help='the sources archive of a release')
    mode.add_argument('--check', type=Path, metavar='FILE', help='a file built before, checked without the archive')
    parser.add_argument('--db', type=Path, required=True, help='the database of that release, as the app ships it')
    parser.add_argument('--out', type=Path, help='with --from: DictKI/Resources/dict-sources.sqlite')
    parser.add_argument('--unpublished', action='store_true',
                        help='with --from: take an archive whose manifest dict-build/releases.tsv does not name yet, '
                             'to try it; the App Store archive refuses the file')
    args = parser.parse_args()
    if args.archive and not args.out or args.check and (args.out or args.unpublished):
        parser.error('building requires --from, --db and --out; --check takes only --db')
    if args.out and args.out.resolve() in (args.archive.resolve(), args.db.resolve()):
        parser.error('--out must differ from the input files')
    try:
        if args.check:
            path = args.check
            meta, counts = check(path, args.db)
        else:
            path = args.out
            meta, counts = build(args.archive, args.db, path, args.unpublished)
            if args.unpublished and registered(meta['dictionary_release'])[1] != meta['source_manifest_sha256']:
                print('sources_sidecar: built from an archive that is not the published one: a file to try, never '
                      'to ship', file=sys.stderr)
        print('%s: release %s, %d chunks, %d entries, %d examples, %d government rows'
              % (path, meta['dictionary_release'], len(CHUNKS), counts['entries'], counts['examples'],
                 counts['government']))
        print('Manifest SHA-256:', meta['source_manifest_sha256'])
        print('File SHA-256: %s (%d bytes)' % (file_sha256(path), os.path.getsize(path)))
    except (OSError, sqlite3.Error, zipfile.BadZipFile, zlib.error, ValueError, KeyError, TypeError,
            AttributeError) as exc:
        parser.exit(1, 'sources_sidecar: %s\n' % exc)


if __name__ == '__main__':
    main()
