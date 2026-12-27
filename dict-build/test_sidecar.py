"""Offline regression tests of the app's sources file. Run with /usr/bin/python3 -I dict-build/test_sidecar.py."""
from contextlib import closing
import fnmatch
import hashlib
import io
import json
from pathlib import Path
import shutil
import sqlite3
import sys
import unittest
from unittest import mock
import urllib.error
import warnings
import zipfile
import zlib

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import sources_index as index
import sources_sidecar as sidecar
import test_sources
from sources_index import file_sha256, sentence_hash

RELEASE = test_sources.RELEASE
TEXT = test_sources.TEXT
REGISTER = 'release\tdb_sha256\tmanifest_sha256\n'


class SidecarTest(unittest.TestCase):
    fixture = test_sources.SourcesTest.fixture
    cli = test_sources.SourcesTest.cli

    def release(self):
        """A release of one entry, built, packed and registered as a real one is: (root, database, archive)."""
        root = self.fixture()
        shutil.copyfile(HERE / 'sources_sidecar.py', root / 'sources_sidecar.py')
        out = root / 'out'
        db, archive = out / 'dict.sqlite', out / 'a.zip'
        self.cli(root / 'build_dict.py', '--release', RELEASE)
        self.cli(root / 'sources_release.py', '--release', RELEASE, '--db', db, '--sources', out / 'sources',
                 '--out', archive)
        self.register(root, db, archive)
        (out / 'app').mkdir()
        return root, db, archive

    def register(self, root, db, archive):
        (root / 'releases.tsv').write_text(REGISTER + '%s\t%s\t%s\n' % (RELEASE, file_sha256(db), self.manifest(archive)[1]))

    def manifest(self, archive):
        with zipfile.ZipFile(archive) as z:
            raw = z.read(RELEASE + '/manifest.json')
        return json.loads(raw), hashlib.sha256(raw).hexdigest()

    def here(self, root):
        """The builder of this folder with the registers of a fixture, for what a test must see from inside."""
        for patch in (mock.patch.object(sidecar, 'published', lambda release: index.published(
                          release, root / 'releases.tsv', root / 'redactions.tsv')),
                      mock.patch.object(sidecar, 'read_removed', lambda: index.read_removed(root / 'removed.tsv'))):
            patch.start()
            self.addCleanup(patch.stop)

    def repack(self, archive, target, change):
        """A copy of the archive with chunk 000 changed and the manifest naming the changed file, as a packer would."""
        manifest = self.manifest(archive)[0]
        with zipfile.ZipFile(archive) as old, zipfile.ZipFile(target, 'w') as new:
            for name in index.CHUNKS + ('README.txt',):
                raw = old.read(RELEASE + '/' + name)
                if name == '000.json':
                    data = json.loads(raw)
                    change(data['e']['1'])
                    raw = index.json_bytes(data)
                    manifest['files'][name] = hashlib.sha256(raw).hexdigest()
                index.write_member(new, RELEASE + '/' + name, raw)
            index.write_member(new, RELEASE + '/manifest.json', index.json_bytes(manifest) + b'\n')

    def test_build_read_and_check(self):
        root, db, archive = self.release()
        tool, built = root / 'sources_sidecar.py', root / 'out/app/dict-sources.sqlite'
        self.cli(tool, '--from', archive, '--db', db, '--out', built)
        self.assertEqual([p.name for p in built.parent.iterdir()], [built.name])   # nothing else left where it ships
        manifest, digest = self.manifest(archive)
        with closing(sqlite3.connect(db)) as conn:
            built_at, = conn.execute("SELECT value FROM meta WHERE key = 'built_at'").fetchone()
        with closing(sqlite3.connect(built)) as conn, zipfile.ZipFile(archive) as z:
            meta = dict(conn.execute('SELECT key, value FROM meta'))
            self.assertEqual(meta.pop('source_manifest').encode(), z.read(RELEASE + '/manifest.json'))
            self.assertEqual(meta, {
                'format_version': '1', 'compression_format': 'zlib', 'chunk_count': '226',
                'dictionary_release': RELEASE, 'dictionary_sha256': file_sha256(db),
                'dictionary_bytes': str(db.stat().st_size), 'dictionary_built_at': built_at,
                'source_manifest_sha256': digest})
            rows = conn.execute('SELECT id, uncompressed_size, compressed_data FROM chunk ORDER BY id').fetchall()
            self.assertEqual([r[0] for r in rows], list(range(226)))
            for i, size, data in rows:   # the exact bytes of the archive, each chunk by itself
                raw = z.read(RELEASE + '/%03d.json' % i)
                self.assertEqual((size, zlib.decompress(data)), (len(raw), raw))
        record = json.loads(sidecar.read(built)[1][0])['e']['1']
        self.assertEqual((record['w'], record['x'][0]['h']), ('warten', sentence_hash(TEXT)[:16]))
        # The same archive gives the same bytes; the file passes the check the App Store archive runs, without it.
        self.cli(tool, '--from', archive, '--db', db, '--out', root / 'out/again.sqlite')
        self.assertEqual(built.read_bytes(), (root / 'out/again.sqlite').read_bytes())
        self.cli(tool, '--check', built, '--db', db)
        self.cli(tool, '--check', built, '--db', db, '--out', built, error='--check takes only --db')
        self.cli(tool, '--from', archive, '--db', db, '--out', db, error='must differ')

    def test_refused_archives(self):
        root, db, archive = self.release()
        out = root / 'out'
        tool, built = root / 'sources_sidecar.py', out / 'app/dict-sources.sqlite'
        self.cli(tool, '--from', archive, '--db', db, '--out', built)
        good = built.read_bytes()
        build = (tool, '--db', db, '--out', built, '--from')

        # A file of the archive that is not the one its manifest names.
        with zipfile.ZipFile(archive) as old, zipfile.ZipFile(out / 'damaged.zip', 'w') as new:
            for name in old.namelist():
                raw = old.read(name)
                index.write_member(new, name, raw.replace(b'"v":1', b'"v": 1') if name.endswith('/000.json') else raw)
        self.cli(*build, out / 'damaged.zip', error='000.json is not the file the manifest names')
        # The text that goes with the archive is one of its files; a file missing, and one there twice.
        def copy(target, change):
            with zipfile.ZipFile(archive) as old, zipfile.ZipFile(target, 'w') as new:
                for name in old.namelist():
                    for raw in change(name, old.read(name)):
                        index.write_member(new, name, raw)
            return target

        self.cli(*build, copy(out / 'readme.zip', lambda name, raw: [raw + b'!' if name.endswith('README.txt') else raw]),
                 error='README.txt is not the file the manifest names')
        self.cli(*build, copy(out / 'missing.zip', lambda name, raw: [] if name.endswith('/007.json') else [raw]),
                 error='unexpected, duplicate or missing archive members')
        with warnings.catch_warnings():
            warnings.simplefilter('ignore')   # zipfile says that the name is there twice, which is the point
            twice = copy(out / 'twice.zip', lambda name, raw: [raw, raw] if name.endswith('/007.json') else [raw])
            swapped = copy(out / 'swapped.zip', lambda name, raw: [raw, raw] if name.endswith('/007.json') else
                           [] if name.endswith('/008.json') else [raw])
        self.cli(*build, twice, error='holds more files than a sources archive does')
        self.cli(*build, swapped, error='unexpected, duplicate or missing archive members')
        # An archive that is whole, registered, and still not the index of this database.
        self.repack(archive, out / 'other.zip', lambda record: record['x'][0].update(s='Wir warten.'))
        self.register(root, db, out / 'other.zip')
        self.cli(*build, out / 'other.zip', error='opening does not match')
        # A correct archive that the register does not name: only to try, and such a file never passes the check.
        self.repack(archive, out / 'new.zip', lambda record: record['x'][0].update(r='Anna Beispiel: Die Reise.'))
        self.cli(*build, out / 'new.zip', error='not the one published')
        self.assertEqual(built.read_bytes(), good)   # a refused build leaves the file that was there
        self.assertEqual([p.name for p in built.parent.iterdir()], [built.name])
        self.cli(tool, '--db', db, '--out', out / 'try.sqlite', '--unpublished', '--from', out / 'new.zip')
        self.assertEqual(json.loads(sidecar.read(out / 'try.sqlite')[1][0])['e']['1']['x'][0]['r'],
                         'Anna Beispiel: Die Reise.')
        self.cli(tool, '--check', out / 'try.sqlite', '--db', db, error='not the one published')
        # A redacted archive: the database still holds the sentence.
        self.register(root, db, archive)
        (root / 'removed.tsv').write_text(test_sources.HEADER + sentence_hash(TEXT) + '\t2026-12-26\ttest\n')
        self.cli(root / 'sources_release.py', '--redact', root / 'removed.tsv', '--replay', '--from', archive,
                 '--out', out / 'redacted.zip')
        for flags in ((), ('--unpublished',)):
            self.cli(*build, out / 'redacted.zip', *flags, error='has redactions')
        # Another database than the release's; a release the register does not have.
        other = out / 'other.sqlite'
        shutil.copyfile(db, other)
        with closing(sqlite3.connect(other)) as conn:
            conn.execute("UPDATE example SET en = 'x' WHERE ord = 1")
            conn.commit()
        self.cli(tool, '--from', archive, '--db', other, '--out', built, error='is not the database of release')
        self.cli(tool, '--check', built, '--db', other, error='is not the database of release')
        (root / 'releases.tsv').write_text(REGISTER)
        self.cli(*build, archive, error='is not in dict-build/releases.tsv')
        self.cli(tool, '--check', built, '--db', db, error='is not in dict-build/releases.tsv')
        self.assertEqual(built.read_bytes(), good)

    def test_refused_files(self):
        root, db, archive = self.release()
        tool, built = root / 'sources_sidecar.py', root / 'out/app/dict-sources.sqlite'
        self.cli(tool, '--from', archive, '--db', db, '--out', built)
        changed = root / 'out/changed.sqlite'

        def change(error, *statements):
            shutil.copyfile(built, changed)
            with closing(sqlite3.connect(changed)) as conn:
                for sql, values in statements:
                    conn.execute(sql, values)
                conn.commit()
            self.cli(tool, '--check', changed, '--db', db, error=error)

        raw = sidecar.read(built)[1][0]
        other = raw.replace(b'"w":"warten"', b'"w":"Warten"')
        self.assertNotEqual(raw, other)
        # A chunk that reads, of the size it names, and is not the published one; one cut short; one missing.
        change('chunk 000.json is not the file the manifest names',
               ('UPDATE chunk SET uncompressed_size = ?, compressed_data = ? WHERE id = 0', (len(other), zlib.compress(other))))
        change('chunk 0 is longer than the size it names', ('UPDATE chunk SET uncompressed_size = 1 WHERE id = 0', ()))
        change('chunk 0 is not of the size it names',
               ('UPDATE chunk SET uncompressed_size = uncompressed_size + 1 WHERE id = 0', ()))
        change('incomplete or truncated', ('UPDATE chunk SET compressed_data = substr(compressed_data, 1, 20) WHERE id = 0', ()))
        change('incomplete or truncated', ('UPDATE chunk SET compressed_data = ? WHERE id = 0', (zlib.compress(raw) + b'x',)))
        change('meta counts 226 chunks, the file holds 225', ('DELETE FROM chunk WHERE id = 225', ()))
        change('meta counts 226 chunks, the file holds more', ("INSERT INTO chunk VALUES (226, 1, x'00')", ()))
        change('unexpected chunk', ("UPDATE chunk SET compressed_data = 'text' WHERE id = 3", ()))
        # More than the app reads: a size named, a packed chunk, a meta value. None of them is unpacked or loaded.
        change('chunk 0 is larger than the app reads',
               ('UPDATE chunk SET uncompressed_size = ? WHERE id = 0', (sidecar.LARGEST_CHUNK + 1,)))
        change('chunk 0 is larger than the app reads', ('UPDATE chunk SET uncompressed_size = 0 WHERE id = 0', ()))
        change('chunk 1 is larger than the app reads',
               ('UPDATE chunk SET compressed_data = zeroblob(?) WHERE id = 1', (sidecar.LARGEST_PACKED + 1,)))
        change('unexpected meta values',
               ("UPDATE meta SET value = ? WHERE key = 'source_manifest'", (' ' * (sidecar.LARGEST_META + 1),)))
        # Meta values that are not this database's, another format, another manifest under the published hash.
        change('meta values are not those of this release and database: dictionary_bytes',
               ("UPDATE meta SET value = '1' WHERE key = 'dictionary_bytes'", ()))
        change('is in format 2', ("UPDATE meta SET value = '2' WHERE key = 'format_version'", ()))
        change('unexpected meta values', ("INSERT INTO meta VALUES ('extra', '1')", ()))
        manifest = self.manifest(archive)[0]
        manifest['counts']['examples'] += 1
        change('not the one published',
               ("UPDATE meta SET value = ? WHERE key = 'source_manifest'", (index.json_bytes(manifest).decode() + '\n',)))
        self.cli(tool, '--check', db, '--db', db, error='is not a sources file')
        # What a file says of itself is settled before any chunk is unpacked: the number of chunks, which is a
        # release's and no other, and the manifest, which is the one published for this database.
        change('meta counts 9999 chunks, a release has 226', ("UPDATE meta SET value = '9999' WHERE key = 'chunk_count'", ()))
        change('meta counts 1 chunks, a release has 226', ("UPDATE meta SET value = '1' WHERE key = 'chunk_count'", ()),
               ('DELETE FROM chunk WHERE id > 0', ()))
        self.here(root)
        for key, value, error in (('chunk_count', '9999', 'a release has 226'),
                                  ('dictionary_bytes', '1', 'are not those of this release and database'),
                                  ('source_manifest', index.json_bytes(manifest).decode() + '\n', 'not the one published'),
                                  ('source_manifest', '{}', 'invalid release manifest')):
            shutil.copyfile(built, changed)
            with closing(sqlite3.connect(changed)) as conn:
                conn.execute('UPDATE meta SET value = ? WHERE key = ?', (value, key))
                conn.commit()
            with mock.patch.object(sidecar, 'unpack', side_effect=AssertionError('a chunk was unpacked')) as unpack:
                with self.assertRaisesRegex(ValueError, error):
                    sidecar.check(changed, db)
                self.assertEqual(unpack.call_count, 0, key)
        # A chunk that is not the manifest's stops the reading there: the chunks after it are not unpacked.
        shutil.copyfile(built, changed)
        with closing(sqlite3.connect(changed)) as conn:
            conn.execute('UPDATE chunk SET uncompressed_size = ?, compressed_data = ? WHERE id = 0', (len(other), zlib.compress(other)))
            conn.commit()
        with mock.patch.object(sidecar, 'unpack', wraps=sidecar.unpack) as unpack:
            with self.assertRaisesRegex(ValueError, 'chunk 000.json is not the file the manifest names'):
                sidecar.check(changed, db)
            self.assertEqual(unpack.call_count, 1)

    def test_limits(self):
        # A packed chunk gives the size its row names, and unpacking stops there: 64 MB of zeros stay packed.
        raw = b'{"v":1,"e":{}}'
        self.assertEqual(sidecar.unpack(zlib.compress(raw), len(raw), 'chunk'), raw)
        bomb = zlib.compress(bytes(64 << 20), 9)
        with mock.patch.object(sidecar.zlib, 'decompressobj', wraps=zlib.decompressobj) as made:
            with self.assertRaisesRegex(ValueError, 'longer than the size it names'):
                sidecar.unpack(bomb, 1000, 'chunk')
            self.assertEqual(made.call_count, 1)
        stream = zlib.decompressobj()
        self.assertEqual(len(stream.decompress(bomb, 1001)), 1001)   # what unpack asks for: one byte past the size
        for data, size in ((zlib.compress(raw), len(raw) + 1), (zlib.compress(raw)[:-4], len(raw)),
                           (zlib.compress(raw) + b'x', len(raw))):
            with self.assertRaisesRegex(ValueError, 'incomplete or truncated'):
                sidecar.unpack(data, size, 'chunk')
        # An archive with a file larger than the app reads, or with more files than an archive has, before unpacking.
        root, db, archive = self.release()
        out = root / 'out'
        build = (root / 'sources_sidecar.py', '--db', db, '--out', out / 'app/dict-sources.sqlite', '--from')
        self.repack(archive, out / 'large.zip', lambda record: record['x'][0].update(r='x' * sidecar.LARGEST_CHUNK))
        self.register(root, db, out / 'large.zip')
        self.cli(*build, out / 'large.zip', error='one larger than the app reads')
        shutil.copyfile(archive, out / 'more.zip')
        with zipfile.ZipFile(out / 'more.zip', 'a') as z:
            z.writestr(RELEASE + '/extra.json', '{}')
        self.cli(*build, out / 'more.zip', error='holds more files than a sources archive does')
        # A manifest longer than the app reads is refused by the size the archive names for it, before it is read.
        with zipfile.ZipFile(archive) as old, zipfile.ZipFile(out / 'padded.zip', 'w') as new:
            for name in old.namelist():
                raw = old.read(name)
                index.write_member(new, name, raw + b' ' * sidecar.LARGEST_META if name.endswith('/manifest.json') else raw)
        with mock.patch.object(sidecar, 'read_manifest', side_effect=AssertionError('the manifest was read')):
            with zipfile.ZipFile(out / 'padded.zip') as padded:
                with self.assertRaisesRegex(ValueError, 'the manifest is larger than the app reads'):
                    sidecar.archive_manifest(padded, 'padded.zip')
        self.cli(*build, out / 'padded.zip', error='the manifest is larger than the app reads')
        self.assertEqual(list((out / 'app').iterdir()), [])

    def test_takedown(self):
        root, db, archive = self.release()
        out = root / 'out'
        tool, built = root / 'sources_sidecar.py', out / 'app/dict-sources.sqlite'
        self.cli(tool, '--from', archive, '--db', db, '--out', built)
        self.cli(tool, '--check', built, '--db', db)
        good = built.read_bytes()
        removal = test_sources.HEADER + '%s\t2026-12-26\ttest\n'
        # A sentence is taken down. From then on neither the file built before nor a new one from the old archive
        # ships with this database: the list alone stops them, before any redaction is made.
        (root / 'removed.tsv').write_text(removal % sentence_hash(TEXT))
        self.cli(tool, '--check', built, '--db', db, error='is still in this build')
        self.cli(tool, '--from', archive, '--db', db, '--out', built, error='is still in this build')
        # The redaction of the published archive is approved (redactions.tsv). The OLD file and the OLD archive are
        # refused by that row too, whatever the list says, and so is the redacted archive: the database is the old one.
        self.cli(root / 'sources_release.py', '--redact', root / 'removed.tsv', '--db', db, '--from', archive,
                 '--out', out / 'redacted.zip')
        (root / 'redactions.tsv').write_text('release\tmanifest_sha256\tdate\n%s\t%s\t2026-12-26\n'
                                             % (RELEASE, self.manifest(out / 'redacted.zip')[1]))
        (root / 'removed.tsv').write_text(test_sources.HEADER)
        self.cli(tool, '--check', built, '--db', db, error='has a redaction approved')
        for flags in ((), ('--unpublished',)):
            self.cli(tool, '--from', archive, '--db', db, '--out', built, *flags, error='has a redaction approved')
            self.cli(tool, '--from', out / 'redacted.zip', '--db', db, '--out', built, *flags, error='has redactions')
        # A removal whose tail is mistyped would leave its sentence in: the first 16 digits are a sentence's.
        (root / 'redactions.tsv').write_text('release\tmanifest_sha256\tdate\n')
        h = sentence_hash(TEXT)
        (root / 'removed.tsv').write_text(removal % (h[:-1] + ('0' if h[-1] != '0' else '1')))
        self.cli(tool, '--check', built, '--db', db, error='shares its first 16 digits')
        # A sentence taken down that is a headword and nothing else: no example, no expression and no example of
        # a preposition has that text, and its entry is still in the database.
        with closing(sqlite3.connect(db)) as con:
            texts = [t for (t,) in con.execute('SELECT de FROM example UNION ALL SELECT de FROM expression UNION ALL '
                                               'SELECT example_de FROM government WHERE example_de IS NOT NULL')]
            self.assertEqual(con.execute("SELECT count(*) FROM entry WHERE lemma = 'warten'").fetchone(), (1,))
        self.assertNotIn('warten', texts)
        (root / 'removed.tsv').write_text(removal % sentence_hash('warten'))
        self.cli(tool, '--check', built, '--db', db, error='is still in this build')
        self.cli(tool, '--from', archive, '--db', db, '--out', built, error='is still in this build')
        # A removal of a sentence this database does not hold changes nothing.
        (root / 'removed.tsv').write_text(removal % sentence_hash('Ein anderer Satz.'))
        self.cli(tool, '--check', built, '--db', db)
        self.assertEqual(built.read_bytes(), good)
        self.assertEqual([p.name for p in built.parent.iterdir()], [built.name])

    def test_temporary_file(self):
        root, db, archive = self.release()
        self.here(root)
        built = root / 'out/app/dict-sources.sqlite'
        built.write_bytes(b'the file of before')
        made = []

        def stopped(source, target):
            made.append(Path(source))
            self.assertTrue(made[0].exists())
            raise OSError('stopped')

        # The copy beside the target has a name of this run alone, which git ignores; a failure removes it.
        with mock.patch.object(sidecar.os, 'replace', stopped), self.assertRaisesRegex(OSError, 'stopped'):
            sidecar.build(archive, db, built)
        name = made[0].name
        self.assertRegex(name, r'^dict-sources\.sqlite\.[^/]+\.part$')
        self.assertEqual([p.name for p in built.parent.iterdir()], [built.name])
        self.assertEqual(built.read_bytes(), b'the file of before')
        ignored = (HERE.parent / '.gitignore').read_text().split()
        self.assertTrue(any(fnmatch.fnmatch(name, pattern) for pattern in ignored), ignored)
        sidecar.build(archive, db, built)
        self.assertEqual([p.name for p in built.parent.iterdir()], [built.name])
        self.assertEqual(oct(built.stat().st_mode & 0o777), '0o644')

    def zipped(self, db, target, member='dict.sqlite'):
        """The database's zip, as it is attached to a release."""
        with zipfile.ZipFile(target, 'w', zipfile.ZIP_DEFLATED) as z:
            z.write(db, member)
        return target

    def test_attached(self):
        root, db, archive = self.release()
        out = root / 'out'
        tool, answer = root / 'sources_sidecar.py', out / 'answer.json'
        name, tag = 'dict-sources-%s.zip' % RELEASE, 'dictionary-' + RELEASE
        db_zip = self.zipped(db, out / ('dict.sqlite-%s.zip' % RELEASE))
        def described(asset, path):
            # An asset as GitHub names it: finished, with the SHA-256 and the size of the file.
            return {'name': asset, 'state': 'uploaded', 'digest': 'sha256:' + file_sha256(path), 'size': path.stat().st_size}

        database, sources = described('dict.sqlite.zip', db_zip), described(name, archive)

        def ask(*assets, error=None, zipped=db_zip, **described):
            # GitHub's description of a release, cut down to what the check reads.
            answer.write_text(json.dumps({'tag_name': tag, 'draft': False, 'assets': list(assets), **described}))
            self.cli(tool, '--attached', archive, '--db-zip', zipped, '--answer', answer, error=error)

        ask(database, sources)
        ask(sources, database, {'name': 'notes.txt', 'state': 'uploaded'})
        # The release with the database alone: the sources are not published, and the message says what to do.
        ask(database, error='the sources are not published: the release %s on GitHub has no %s (it has: dict.sqlite.zip)'
            % (tag, name))
        # gh names an asset after its file: one kept under another name is attached as a copy of the asset's name.
        ask(database, error='cp %s "$D/%s" && gh release upload %s "$D/%s"' % (archive, name, tag, name))
        shutil.copyfile(archive, out / name)
        self.cli(tool, '--attached', out / name, '--db-zip', db_zip, '--answer', answer,
                 error='again:\n  gh release upload %s %s --repo' % (tag, out / name))
        ask(error='(it has: nothing)')
        ask(database, dict(sources, digest='sha256:' + '1' * 64), error='is another file than')
        # The published file is never replaced by reflex: no command that deletes it is offered.
        ask(database, dict(sources, digest='sha256:' + '1' * 64), error='Take the file from the release and check it')
        with self.assertRaises(ValueError) as refusal:
            sidecar.asset([dict(sources, digest='sha256:' + '1' * 64)], name, tag, archive, 'sources are')
        self.assertNotIn('clobber', str(refusal.exception))
        # The size: none, nothing, another one, and what is no number of bytes.
        for size, error in ((None, 'names no size for %s' % name), (0, 'names no size'), (True, 'names no size'),
                            (str(archive.stat().st_size), 'names no size'), (-1, 'names no size'),
                            (archive.stat().st_size + 1, '%d bytes there, %d here' % (archive.stat().st_size + 1, archive.stat().st_size))):
            ask(database, dict(sources, size=size), error=error)
        ask(database, {k: v for k, v in sources.items() if k != 'size'}, error='names no size')
        ask(database, dict(sources, digest=None), error='names no SHA-256')
        ask(database, dict(sources, digest='sha256:' + file_sha256(archive).upper()), error='names no SHA-256')
        ask(database, dict(sources, state='new'), error='is not one finished upload')
        ask(database, sources, sources, error='is not one finished upload')
        ask(database, sources, draft=True, error='is a draft')
        ask(database, sources, tag_name='dictionary-2026-12-11', error='does not describe the release')
        ask('dict.sqlite.zip', error='does not describe the release')
        # The release with the sources alone: the database is not published. Two of them, an upload that did not
        # finish, another zip than the one here.
        ask(sources, error='the database is not published: the release %s on GitHub has no dict.sqlite.zip (it has: %s)'
            % (tag, name))
        ask(sources, error='gh release upload %s "$D/dict.sqlite.zip"' % tag)
        ask(sources, database, database, error='dict.sqlite.zip of the release %s is not one finished upload' % tag)
        ask(sources, dict(database, state='starter'), error='dict.sqlite.zip of the release %s is not one finished' % tag)
        ask(sources, dict(database, digest='sha256:' + '1' * 64), error='dict.sqlite.zip of the release %s is another file' % tag)
        ask(sources, dict(database, digest=None), error='GitHub names no SHA-256 for dict.sqlite.zip')
        ask(sources, dict(database, size=0), error='GitHub names no size for dict.sqlite.zip')
        ask(sources, dict(database, size=db_zip.stat().st_size - 1), error='dict.sqlite.zip of the release %s is another file' % tag)
        # The database's own SHA-256 is not the zip's: an answer that names it for the asset is another file.
        ask(sources, dict(database, digest='sha256:' + file_sha256(db)), error='dict.sqlite.zip of the release %s is another' % tag)
        ask(sources, database, draft=True, error='is a draft')
        # A zip with another database, with two files, with none; a file that is no zip. The zip here is refused
        # whatever GitHub says of it.
        other = out / 'other.sqlite'
        shutil.copyfile(db, other)
        with closing(sqlite3.connect(other)) as conn:
            conn.execute("UPDATE example SET en = 'x' WHERE ord = 1")
            conn.commit()

        def refused(zipped, error):
            ask(sources, described('dict.sqlite.zip', zipped), zipped=zipped, error=error)

        refused(self.zipped(other, out / 'other.zip'), 'does not hold the database of the release')
        two = self.zipped(db, out / 'two.zip')
        with zipfile.ZipFile(two, 'a') as z:
            z.writestr('notes.txt', 'x')
        refused(two, 'holds 2 files')
        with zipfile.ZipFile(out / 'empty.zip', 'w'):
            pass
        refused(out / 'empty.zip', 'holds 0 files')
        refused(db, 'sources_sidecar:')
        # Any name of the one file will do: the bytes decide.
        refused(self.zipped(db, out / 'named.zip', member='2026/dict.db'), None)
        with mock.patch.object(sidecar, 'LARGEST_DATABASE', 10), self.assertRaisesRegex(ValueError, 'larger than a dictionary'):
            sidecar.zipped_database(db_zip, file_sha256(db))
        answer.write_text('<html>')
        self.cli(tool, '--attached', archive, '--db-zip', db_zip, '--answer', answer, error='sources_sidecar:')
        # An archive the register does not name is not the release's, whatever GitHub holds.
        self.repack(archive, out / 'new.zip', lambda record: record['x'][0].update(r='Anna Beispiel: Die Reise.'))
        answer.write_text(json.dumps({'tag_name': tag, 'draft': False, 'assets': [database, described(name, out / 'new.zip')]}))
        self.cli(tool, '--attached', out / 'new.zip', '--db-zip', db_zip, '--answer', answer, error='is not the archive')
        # The database is part of the question: without its zip nothing is asked.
        self.cli(tool, '--attached', archive, '--answer', answer, error='--attached takes --db-zip')
        self.cli(tool, '--attached', archive, '--db-zip', db_zip, '--db', db, error='--attached takes --db-zip')
        self.cli(tool, '--check', archive, '--db', db, '--db-zip', db_zip, error='--attached takes --db-zip')
        # The listing of an archive is held to a sources archive before its manifest is read.
        shutil.copyfile(archive, out / 'more.zip')
        with zipfile.ZipFile(out / 'more.zip', 'a') as z:
            z.writestr(RELEASE + '/extra.json', '{}')
        self.cli(tool, '--attached', out / 'more.zip', '--db-zip', db_zip, '--answer', answer,
                 error='holds more files than a sources archive does')
        # The two files belong together. The register names another database for the release: its zip is attached
        # and held here, and the archive is still the index of the first one.
        register = root / 'releases.tsv'
        rows = register.read_text()
        self.assertEqual(rows.count(file_sha256(db)), 1)
        register.write_text(rows.replace(file_sha256(db), file_sha256(other)))
        ask(sources, described('dict.sqlite.zip', out / 'other.zip'), zipped=out / 'other.zip',
            error='names another database than dict-build/releases.tsv does')
        register.write_text(rows)
        ask(database, sources)

    def test_ask_github(self):
        # The request: the public address of the release, and nothing that tells who asks.
        asked = []

        def answer(request, timeout):
            asked.append(request)
            return io.BytesIO(b'{}')

        with mock.patch.object(sidecar.urllib.request, 'urlopen', answer):
            self.assertEqual(sidecar.ask_github(RELEASE), b'{}')
        self.assertEqual(asked[0].full_url, 'https://api.github.com/repos/%s/releases/tags/dictionary-%s'
                         % (sidecar.REPOSITORY, RELEASE))
        self.assertEqual((asked[0].get_method(), asked[0].data), ('GET', None))
        self.assertEqual(dict(asked[0].header_items()), {'Accept': 'application/vnd.github+json', 'User-agent': 'dict-build'})

        def fails(exc, message):
            with mock.patch.object(sidecar.urllib.request, 'urlopen', side_effect=exc):
                with self.assertRaisesRegex(ValueError, message):
                    sidecar.ask_github(RELEASE)

        fails(urllib.error.HTTPError('u', 404, 'Not Found', {}, None), 'GitHub has no public release dictionary-')
        fails(urllib.error.HTTPError('u', 403, 'rate limit', {}, None), 'GitHub answered 403')
        fails(urllib.error.URLError('no route'), 'cannot ask GitHub')
        fails(TimeoutError('timed out'), 'cannot ask GitHub')
        with mock.patch.object(sidecar.urllib.request, 'urlopen',
                               lambda request, timeout: io.BytesIO(bytes(sidecar.LARGEST_ANSWER + 1))):
            with self.assertRaisesRegex(ValueError, 'longer than a release'):
                sidecar.ask_github(RELEASE)


if __name__ == '__main__':
    unittest.main()
