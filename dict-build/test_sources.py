"""Offline regression tests. Run with /usr/bin/python3 -I dict-build/test_sources.py."""
from contextlib import closing
import gzip
import json
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
import zipfile

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import build_dict as build
from sources_index import file_sha256, sentence_hash

RELEASE = '2026-12-26.2'
TEXT = 'Wir warten heute am Bahnhof auf den Bus.'
HEADER = 'sha256\tdate\treason\n'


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

    def fixture(self):
        tmp = tempfile.TemporaryDirectory(dir=HERE)
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name) / 'dict-build'
        root.mkdir()
        for name in ('build_dict.py', 'sources_release.py', 'sources_index.py', 'apply_ai_data.py',
                     'apply_homonym_order.py', 'apply_frequent_norms.py'):
            shutil.copyfile(HERE / name, root / name)
        (root / 'homonym-order.tsv').write_text('lemma\tpos\n')
        (root / 'removed.tsv').write_text(HEADER)
        (root / 'ai').mkdir()
        (root / 'ai/government.tsv').write_text(
            'lemma\tpos\tarticle\tkey_forms\twikt_ru\twikt_en\tpattern\texample_de\texample_ru\texample_en\n'
            'warten\tverb\t\t\t\t\tauf + Akkusativ\t' + TEXT + '\tRU\tEN\n')
        private = root.parent / 'private/dict-build/ai'
        private.mkdir(parents=True)
        (private / 'examples-quotes.tsv').write_text('de\tru\ten\n')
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

    def cli(self, script, *args, error=None):
        proc = subprocess.run([sys.executable, '-I', script, *args], capture_output=True, text=True)
        if error is None:
            self.assertEqual(proc.returncode, 0, proc.stderr)
        else:
            self.assertNotEqual(proc.returncode, 0)
            self.assertIn(error, proc.stderr)

    def test_strict_build_and_removal(self):
        root = self.fixture()
        command = (root / 'build_dict.py', '--release', RELEASE)
        self.cli(*command)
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
        (root / 'removed.tsv').write_text(HEADER + sentence_hash(TEXT) + '\t2026-12-26\ttest\n')
        self.cli(*command)
        with closing(sqlite3.connect(db)) as conn:
            self.assertEqual(list(conn.execute('SELECT de FROM example ORDER BY ord')), [('Zwei.',), ('Drei.',), ('Vier.',)])
            self.assertEqual(list(conn.execute('SELECT * FROM government')), [])
        (root / build.SOURCES[0]['path']).unlink()
        self.cli(*command, error='missing release inputs')

    def test_packaging_and_redaction(self):
        root = self.fixture()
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
        redact = (tool, '--redact', removed, '--db', db, '--from')
        self.cli(*redact, out / 'a.zip', '--out', out / 'b.zip')
        self.cli(tool, '--redact', removed, '--replay', '--from', out / 'a.zip', '--out', out / 'r.zip')
        self.assertEqual((out / 'b.zip').read_bytes(), (out / 'r.zip').read_bytes())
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
