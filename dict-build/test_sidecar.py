"""Offline regression tests of the app's sources file. Run with /usr/bin/python3 -I dict-build/test_sidecar.py."""
from contextlib import closing
import hashlib
import json
from pathlib import Path
import shutil
import sqlite3
import sys
import unittest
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
        change('chunk 0 is not of the size it names', ('UPDATE chunk SET uncompressed_size = 1 WHERE id = 0', ()))
        change('incomplete or truncated', ('UPDATE chunk SET compressed_data = substr(compressed_data, 1, 20) WHERE id = 0', ()))
        change('225 chunks', ('DELETE FROM chunk WHERE id = 225', ()))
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


if __name__ == '__main__':
    unittest.main()
