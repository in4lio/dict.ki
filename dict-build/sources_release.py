#!/usr/bin/python3 -I
"""Package a checked sources index, or redact a copy of a published sources archive."""
import argparse
import datetime
from contextlib import closing
import hashlib
import json
from pathlib import Path
import re
import sqlite3
import sys
import tempfile
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources_index import (CHUNKS, SOURCE_FOOTER, SentenceFinder, check_sources, file_sha256, is_int, json_bytes,
                           published, read_removed, readonly, release_name, sentence_hash, write_member)

# The one database shipped before meta.release, pinned in scripts/archive-for-app-store.sh.
SHIPPED = ('2026-12-11', 'eb2bed1e774cf39b709eb6cddf69e063d0848e9b41949e6fb0dfb07cf2c98508')
FILES = CHUNKS + ('README.txt',)


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def package(archive, release, db_path, sources):
    digest = file_sha256(db_path)
    with closing(readonly(db_path)) as db:
        row = db.execute("SELECT value FROM meta WHERE key = 'release'").fetchone()
    if row is None:
        if (release, digest) != SHIPPED:
            raise ValueError('missing meta.release: only the pinned database with --release 2026-12-11 is accepted')
    elif not row[0]:
        raise ValueError('a development build (empty meta.release) belongs to no release; build with --release')
    else:
        if release is not None and release != row[0]:
            raise ValueError('requested release does not match meta.release')
        release = release_name(row[0])

    files = {}

    def add(name, data):
        files[name] = sha256(data)
        write_member(archive, release + '/' + name, data)

    counts = check_sources(db_path, sources, on_chunk=add)
    if file_sha256(db_path) != digest:
        raise ValueError('database changed during verification')
    readme = '%s\nRelease: %s\nDatabase SHA-256: %s\n' % (SOURCE_FOOTER, release, digest)
    add('README.txt', readme.encode('utf-8'))
    return dict(format=1, release=release, chunks=len(CHUNKS), db_sha256=digest, counts=counts,
                files=files, redactions=[])


def read_manifest(old):
    names = old.namelist()
    if not names:
        raise ValueError('empty archive')
    release = release_name(names[0].split('/')[0])
    expected = [release + '/' + name for name in FILES + ('manifest.json',)]
    if sorted(names) != expected:
        raise ValueError('unexpected, duplicate or missing archive members')
    manifest = json.loads(old.read(release + '/manifest.json'))
    if (not is_int(manifest.get('format'), 1) or manifest.get('release') != release
            or not is_int(manifest.get('chunks'), len(CHUNKS))
            or sorted(manifest['files']) != list(FILES)):
        raise ValueError('invalid release manifest')
    hashes = manifest['redactions']
    if hashes != sorted(set(hashes)) or any(not re.fullmatch('[0-9a-f]{64}', h) for h in hashes):
        raise ValueError('invalid previous redactions')
    return manifest


def redact_chunk(raw, requested, previous, matched, seen):
    data = json.loads(raw.decode('utf-8'))
    if type(data.get('v')) is not int or data['v'] != 1:
        raise ValueError('unknown chunk version')
    changed = False
    for record in data['e'].values():
        for key in ('x', 'gv'):
            for item in record.get(key, ()):
                if key == 'gv' and set(item) == {'pt'}:
                    continue
                h = item['h']
                if not re.fullmatch('[0-9a-f]{16}', h):
                    raise ValueError('invalid sentence hash')
                if h in previous:
                    if item != {'removed': 1, 'h': h}:
                        raise ValueError('incomplete previous redaction')
                    seen.add(h)
                elif 'removed' in item:
                    raise ValueError('unlisted previous redaction')
                elif h in requested:
                    item.clear()
                    item.update(removed=1, h=h)
                    matched.add(requested[h])
                    changed = True
    return json_bytes(data) if changed else raw


def check_full_hashes(db_path, wanted, db_sha256):
    """The sentences of the database with these full hashes, {hash: text}. The index keeps 16 digits; a mistyped
    tail would pass there and miss the sentence in the next build. Only the hashes that hit this release are
    checked: the list is cumulative, and a later release lacks earlier removals."""
    if file_sha256(db_path) != db_sha256:
        raise ValueError('--db is not the database of this release (its manifest names another SHA-256)')
    with closing(readonly(db_path)) as db:
        found = {sentence_hash(t): t for (t,) in db.execute(
            'SELECT de FROM example UNION SELECT example_de FROM government WHERE example_de IS NOT NULL')}
    missing = sorted(wanted - set(found))
    if missing:
        raise ValueError('not the SHA-256 of a sentence of this database: ' + ', '.join(h[:16] + '…' for h in missing))
    return {h: found[h] for h in wanted}


def still_quoted(references, texts):
    """Where a removed sentence is still part of a reference, as the title of the work it cites or a quotation:
    [(where, reference)]."""
    finder = SentenceFinder(texts)
    return [(where, ref) for where, ref in references if finder.spans(ref)]


def still_shown(db_path, texts):
    """Where the dictionary still shows a removed sentence whole, as an expression of an entry or as a headword:
    [(where, text)], word by word, case and punctuation aside. A redaction takes a sentence out of the examples of
    the index. The same words as a saying or a headword are other rows of the database, which stays as it is in this
    release; the index names them without a hash (`xp`, `w`) and has no way to take them out."""
    def words(text):
        return tuple(re.findall(r'\w+', text.lower()))
    removed = {words(t) for t in texts}
    with closing(readonly(db_path)) as db:
        rows = db.execute("SELECT 'entry ' || id || ', its headword', lemma FROM entry UNION ALL "
                          "SELECT 'entry ' || entry_id || ', an expression', de FROM expression")
        return sorted({(where, text) for where, text in rows if words(text) in removed})


def shown_alone(db_path, hashes):
    """The expressions and headwords of the database that these full hashes name: [(hash, where, text)]. A removal
    may be of an expression alone. The index has no sentence for it and nothing to take out; the list still takes
    it out of the dictionary in the next build (build_dict.py, removed.tsv)."""
    with closing(readonly(db_path)) as db:
        rows = db.execute("SELECT 'entry ' || entry_id || ', an expression', de FROM expression UNION ALL "
                          "SELECT 'entry ' || id || ', its headword', lemma FROM entry")
        return sorted({(sentence_hash(text), where, text) for where, text in rows if sentence_hash(text) in hashes})


def redact(archive, old_path, removed, db_path=None, titles_checked=False):
    """removed: the full hashes, read once by the caller. db_path: the release's database, to check the full hash of
    every removal; None only to replay a redaction already checked so (the deploy script). titles_checked: the
    references that still hold a removed sentence were read, and it is the title of the work they cite."""
    with zipfile.ZipFile(old_path) as old:
        manifest = read_manifest(old)
        prefix = manifest['release'] + '/'
        if db_path:
            # A redaction to approve starts from the archive approved now, never from an unapproved replay.
            pub = published(manifest['release'])
            if not pub or sha256(old.read(prefix + 'manifest.json')) != pub['now']:
                raise ValueError('--from is not the archive approved now for this release (dict-build/releases.tsv, '
                                 'redactions.tsv)')
        prior = set(manifest['redactions'])
        # The public index carries only the first 16 digits. Keep full hashes in the audit trail.
        previous = {h[:16] for h in prior}
        requested = {h[:16]: h for h in removed - prior}
        if len(set(requested) | previous) != len(removed | prior):
            raise ValueError('ambiguous sentence hash prefix')
        if not requested:
            raise ValueError('nothing new to redact')
        matched, seen, references = set(), set(), []
        for name in FILES:
            raw = old.read(prefix + name)
            if sha256(raw) != manifest['files'][name]:
                raise ValueError('manifest hash mismatch for ' + name)
            if name in CHUNKS:
                raw = redact_chunk(raw, requested, previous, matched, seen)
                if db_path:
                    for key, record in json.loads(raw.decode('utf-8'))['e'].items():
                        for kind in ('x', 'gv'):
                            for n, item in enumerate(record.get(kind, ()), 1):
                                if item.get('r'):
                                    references.append(('entry %s %s %d' % (key, kind, n), item['r']))
            manifest['files'][name] = sha256(raw)
            write_member(archive, prefix + name, raw)
        if previous != seen:
            raise ValueError('previous redactions missing from archive')
        unmatched = sorted(requested[k] for k in set(requested) - {h[:16] for h in matched})
        alone = shown_alone(db_path, set(unmatched)) if db_path and unmatched else []
        for h, where, text in alone:
            # Said for each one: the archive that comes out of this run does not take these words anywhere.
            print('sources_release: removal %s… is no sentence of the index, and the dictionary of this release '
                  'shows its words: %s: %s. A redaction cannot take them out: an expression leaves the dictionary '
                  'with the next build, a headword is an entry for a person to decide on' % (h[:16], where, text),
                  file=sys.stderr)
        unmatched = sorted(set(unmatched) - {h for h, _, _ in alone})
        if unmatched:
            # A cumulative list holds removals of other releases. A typo in the first 16 digits looks the same.
            print('sources_release: %d removal(s) of the list match no sentence of this release: %s'
                  % (len(unmatched), ', '.join(h[:16] + '…' for h in unmatched)), file=sys.stderr)
        if not matched:
            raise ValueError('nothing new to redact in the index' + (
                ': %d removal(s) are of words the dictionary shows outside its examples, see above'
                % len({h for h, _, _ in alone}) if alone else ''))
        if db_path:
            texts = check_full_hashes(db_path, prior | matched, manifest['db_sha256'])
            # Not an error: the next build takes an expression out with its sentence (removed.tsv), a headword is
            # an entry of its own for a person to decide on.
            for where, text in still_shown(db_path, [texts[h] for h in matched]):
                print('sources_release: the dictionary still shows a removed sentence: %s: %s' % (where, text),
                      file=sys.stderr)
            quoted = still_quoted(references, [texts[h] for h in matched])
            for where, ref in quoted:
                print('sources_release: %s keeps a removed sentence in its reference: %s' % (where, ref),
                      file=sys.stderr)
            if quoted and not titles_checked:
                raise ValueError('%d reference(s) still hold a removed sentence. Where it is a quotation, this '
                                 'archive cannot stay as it is: remove the example that cites it as well, or '
                                 'publish a corrected archive (dict-build/README.md, Takedown), and correct the '
                                 'reference in private/dict-build/reference-fixes.tsv for the next release. Only '
                                 'where it is the title of the work cited, run again with --titles-checked'
                                 % len(quoted))
        manifest['redactions'] = sorted(prior | matched)
        return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--release', type=release_name, metavar='YYYY-MM-DD[.N]')
    mode.add_argument('--redact', type=Path, metavar='REMOVED.tsv')
    parser.add_argument('--db', type=Path, help='with --redact: the database of the release, to check each full hash')
    parser.add_argument('--titles-checked', action='store_true',
                        help='with --db: a removed sentence still in a reference is the title of the work it cites')
    parser.add_argument('--replay', action='store_true',
                        help='with --redact: redo a checked redaction without the database (the deploy script)')
    parser.add_argument('--sources', type=Path)
    parser.add_argument('--from', dest='existing', type=Path, metavar='ZIP')
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    if args.redact:
        if not args.existing or args.sources or bool(args.db) == args.replay or (args.titles_checked and not args.db):
            parser.error('--redact requires --from, --out, and --db (or --replay); --titles-checked only with --db')
    elif args.existing or not args.db or not args.sources:
        parser.error('packaging requires --db and --sources')
    for path in (args.existing, args.redact, args.db):
        if path and path.resolve() == args.out.resolve():
            parser.error('--out must differ from the input files')

    try:
        # A failed check must never leave a partial release at the destination.
        with tempfile.TemporaryDirectory(dir=args.out.parent) as stage:
            tmp = Path(stage) / 'release.zip'
            with zipfile.ZipFile(tmp, 'w') as archive:
                if args.redact:
                    manifest = redact(archive, args.existing, read_removed(args.redact), args.db, args.titles_checked)
                else:
                    manifest = package(archive, args.release, args.db, args.sources)
                # With its newline, as the server keeps it: the hash printed below is the hash of the file served.
                data = json_bytes(manifest) + b'\n'
                write_member(archive, manifest['release'] + '/manifest.json', data)
            tmp.replace(args.out)
        print('Archive SHA-256:', file_sha256(args.out))
        print('Manifest SHA-256:', sha256(data))
        if args.redact and args.db:
            # Checked against the database: the deploy and the smoke test take it once it is in the register.
            print('Approve it with this row in dict-build/redactions.tsv:\n%s\t%s\t%s'
                  % (manifest['release'], sha256(data), datetime.date.today().isoformat()))
    except (OSError, sqlite3.Error, zipfile.BadZipFile, ValueError, KeyError, TypeError) as exc:
        parser.exit(1, 'sources_release: %s\n' % exc)


if __name__ == '__main__':
    main()
