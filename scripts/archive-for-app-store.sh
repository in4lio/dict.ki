#!/bin/zsh
# Builds the archive of dict.ki for the App Store and opens it in Xcode's Organizer, where "Distribute App" sends it to
# App Store Connect. Nothing is uploaded by this script.
#
# What the archive needs besides the code, all of it ignored by git:
#   DictKI/Resources/dict.sqlite          the dictionary: the database of the release dictionary-2026-12-11
#   DictKI/Resources/demo.*.wortschatz    the built-in A1 sets (scripts/build-wortschatz.py --sets private/demo-set)
#   DictKI/Resources/licenses.json        the licence texts of the libraries; this script writes it
# and, on the website, the sources index of that database's release, which the link "Sources" of every card opens.
# Everything in DictKI/Resources ships, so the script refuses anything else there, and a set that is not the committed
# revision of an A1 set (scripts/make-catalog.py checks that, with the private repository mounted). The A1 sets must be
# all there, as private/demo-set/order.txt lists them at the same commit, and pass the app's own trainer check
# (dicteval). The archived app is then compared with what was checked, by sha256: never with the folder, which could
# have changed meanwhile. This script is the only way to make the archive for the App Store: Product > Archive in Xcode
# would skip the licence texts and every check.
#
# The archive has no tools for development: the section "Debugging" of Settings is not in it (DICTKI_DEVELOPMENT_TOOLS).
#
# Usage: scripts/archive-for-app-store.sh [--no-open] [--testflight]
set -euo pipefail
cd "$(dirname "$0")/.."
OPEN=1
TESTFLIGHT=0
for arg in "$@"; do
  case $arg in
    --no-open) OPEN=0 ;;
    --testflight) TESTFLIGHT=1 ;;
    *) print -u2 "archive: unknown option $arg"; exit 2 ;;
  esac
done

fail() { print -u2 "archive: $1"; exit 1; }
RES=DictKI/Resources
BUNDLE_ID=com.mobiusprompt.dictki

# 1. What will ship.
for f in $RES/*(DN); do
  [[ -f $f && ! -L $f ]] || fail "${f:t} in $RES is not a plain file"
  case "${f:t}" in
    dict.sqlite|demo.*.wortschatz|licenses.json) ;;
    *) fail "${f:t} is in $RES, and everything there ships: only the dictionary, the built-in sets and the licences belong there" ;;
  esac
done
[[ -s $RES/dict.sqlite ]] || fail "$RES/dict.sqlite is missing"
[[ "$(sqlite3 -readonly $RES/dict.sqlite 'PRAGMA quick_check;')" == ok ]] || fail "$RES/dict.sqlite fails SQLite's check"
# The link "Sources" of every card opens the index of this database's release on the website: it must be up there,
# whole, and be the index of this very database (dict-build/sources_release.py, then the server's deploy-sources.sh).
# The release is in meta; only the first database lacks the key, and that one is pinned above
# (DictionaryDB.firstRelease). A development build has an empty release and never ships.
case $(sqlite3 -readonly $RES/dict.sqlite "SELECT count(*) || ':' || ifnull(max(value), '') FROM meta WHERE key = 'release'") in
  0:) RELEASE=2026-12-11 ;;
  1:) fail "$RES/dict.sqlite is a development build (empty meta.release): build the database with --release" ;;
  1:*) RELEASE=$(sqlite3 -readonly $RES/dict.sqlite "SELECT value FROM meta WHERE key = 'release'") ;;
  *) fail "$RES/dict.sqlite has more than one meta.release" ;;
esac
[[ $RELEASE =~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}(\.[1-9][0-9]?)?$' ]] || fail "meta.release of $RES/dict.sqlite is not a release name: $RELEASE"
# The app must ship the very database published as the release dictionary-<release>, since the release is where its
# licence lets anyone take it, with the manifest of its sources index as published: both are in dict-build/releases.tsv.
# A new database needs a new release, and its row, first.
row=$(awk -F'\t' -v r="$RELEASE" 'NR > 1 && $1 == r' dict-build/releases.tsv)
[[ -n $row && $row != *$'\n'* ]] || fail "release $RELEASE is not in dict-build/releases.tsv (once, with its database and manifest): publish it first"
fields=("${(@ps:\t:)row}")
RELEASED_DB=${fields[2]}
RELEASED_MANIFEST=${fields[3]}
[[ ${#fields} == 3 && $RELEASED_DB =~ '^[0-9a-f]{64}$' && $RELEASED_MANIFEST =~ '^[0-9a-f]{64}$' ]] ||
  fail "dict-build/releases.tsv: the row of $RELEASE is not a release, a database SHA-256 and a manifest SHA-256"
[[ "$(shasum -a 256 $RES/dict.sqlite | cut -d' ' -f1)" == $RELEASED_DB ]] ||
  fail "$RES/dict.sqlite is not the database of the release dictionary-$RELEASE (dict-build/releases.tsv)"
# A build for TestFlight only (--testflight) skips this check while the sources are not on the website: the link
# "Sources" of its cards leads nowhere, so such a build is never submitted for review.
if (( TESTFLIGHT )); then
  print -u2 "archive: --testflight: the sources of release $RELEASE on the website are not checked; this build is for TestFlight only, never submit it for review"
else
SOURCES=https://mobiusprompt.com/dict.ki/sources
sources=$(mktemp -d)
fetch() { curl -fsS --compressed --max-time 60 "$@"; }
fetch -o $sources/manifest.json "$SOURCES/$RELEASE/manifest.json" ||
  { rm -rf $sources; fail "the sources of release $RELEASE are not on the website ($SOURCES/$RELEASE/manifest.json)"; }
# The manifest names every file by its SHA-256, so the published one pins the whole index, even what the database
# cannot check (which Wiktionary a sentence came from).
[[ "$(shasum -a 256 $sources/manifest.json | cut -d' ' -f1)" == $RELEASED_MANIFEST ]] ||
  { rm -rf $sources; fail "the manifest of release $RELEASE on the website is not the published one (dict-build/releases.tsv)"; }
fetch -o $sources/page.html "$SOURCES/" && fetch -o $sources/sources.js "$SOURCES/sources.js" ||
  { rm -rf $sources; fail "the sources page or its script does not load from $SOURCES/"; }
# The page and its script must be the reviewed ones in private/site, byte for byte. Every file of the release is fetched
# and checked against the manifest, then entry by entry against this database with the packer's own check
# (dict-build/sources_index.py): about 90 MB, a minute or two.
for f in index.html sources.js; do
  cmp -s private/site/dict.ki/sources/$f $sources/${${f/index.html/page.html}} ||
    { rm -rf $sources; fail "the sources page on the website is not private/site/dict.ki/sources/$f: deploy the pages (private/server/deploy-site.sh)"; }
done
/usr/bin/python3 -I - list $sources "$RELEASE" "$RELEASED_DB" "$SOURCES" <<'PY' > $sources/files.cfg ||
import json, re, sys
_, folder, release, db, base = sys.argv[1:]
manifest = json.load(open(f"{folder}/manifest.json", encoding="utf-8"))
def exactly(value, wanted): return type(value) is type(wanted) and value == wanted   # True is not 1 on the page
problems = []
if not isinstance(manifest, dict): sys.exit("archive: sources: the manifest is not an object")
if not exactly(manifest.get("format"), 1): problems.append(f"the manifest is in format {manifest.get('format')!r}, this script knows 1")
if not exactly(manifest.get("release"), release): problems.append(f"the manifest names release {manifest.get('release')!r}")
if not exactly(manifest.get("db_sha256"), db): problems.append("the manifest names another database")
if manifest.get("redactions") != []:
    problems.append("the release has redactions, and this database still holds those quotations: build a new release")
chunks = manifest.get("chunks")
if type(chunks) is not int or chunks < 1: problems.append(f"chunks is {chunks!r}")
else:
    files = manifest.get("files") if isinstance(manifest.get("files"), dict) else {}
    want = {"%03d.json" % i for i in range(chunks)} | {"README.txt"}
    if set(files) != want: problems.append("the manifest does not list exactly the files of %d chunks and README.txt" % chunks)
    if not all(isinstance(v, str) and re.fullmatch("[0-9a-f]{64}", v) for v in files.values()): problems.append("a hash in the manifest is malformed")
    for name in sorted(want):
        print(f'url = "{base}/{release}/{name}?v={str(files.get(name, ""))[:16]}"\noutput = "{folder}/{name}"')
for p in problems: print("archive: sources:", p, file=sys.stderr)
sys.exit(1 if problems else 0)
PY
  { rm -rf $sources; fail "the sources on the website are not those of this database (see above)"; }
fetch --retry 3 --retry-connrefused --fail-early --parallel --parallel-max 4 -K $sources/files.cfg ||
  { rm -rf $sources; fail "a file of the sources of release $RELEASE does not load"; }
/usr/bin/python3 -I - check $sources $RES/dict.sqlite "$PWD/dict-build" <<'PY' || { rm -rf $sources; fail "the sources on the website are damaged or not those of this database (see above)"; }
import hashlib, json, os, sys
_, folder, db, build = sys.argv[1:]
sys.path.append(build)   # after the standard library, so that no file there can stand in for one of its modules
from sources_index import CHUNKS, check_sources
manifest = json.load(open(f"{folder}/manifest.json", encoding="utf-8"))
problems = []
if manifest["chunks"] != len(CHUNKS): problems.append(f"chunks is {manifest['chunks']}, the packer cuts {len(CHUNKS)}")
for name, digest in sorted(manifest["files"].items()):
    path = f"{folder}/{name}"
    if not os.path.isfile(path): problems.append(f"{name} did not load")
    elif hashlib.sha256(open(path, "rb").read()).hexdigest() != digest: problems.append(f"{name} is not the file the manifest names")
if not problems:
    try:
        counts = check_sources(db, folder)
        if counts != manifest.get("counts"): problems.append(f"the manifest counts {manifest.get('counts')}, the database {counts}")
    except Exception as error:
        problems.append(f"not the index of this database: {error}")
for p in problems: print("archive: sources:", p, file=sys.stderr)
sys.exit(1 if problems else 0)
PY
rm -rf $sources
fi
sets=($RES/demo.*.wortschatz(N))
(( ${#sets} > 0 )) || fail "no built-in sets in $RES (scripts/build-wortschatz.py --sets private/demo-set)"
layout=$(mktemp -d)
trap 'rm -rf "$layout"' EXIT
# One commit of the private repository answers for the sets: their revisions and the list of them, as committed there.
DEMO_COMMIT=$(git -C private rev-parse HEAD) || fail "the private repository is not mounted at private/"
for f in order.txt namespace.txt; do
  git -C private show "$DEMO_COMMIT:demo-set/$f" >"$layout/$f" || fail "demo-set/$f is not committed in the private repository"
done
/usr/bin/python3 -I scripts/make-catalog.py --demo-commit "$DEMO_COMMIT" --out "$layout/out" >/dev/null ||
  fail "the built-in sets are not the committed revisions of the A1 sets (see the message above)"
# The checked sets, "<sha256> <file name>" a line, and the whole of them: every set order.txt names at that commit.
/usr/bin/python3 -I - "$layout/out/public/catalog.json" "$layout/order.txt" "$layout/namespace.txt" \
    >"$layout/sets.txt" <<'PY' || fail "the built-in sets are not the whole A1 inventory (see the message above)"
import json, sys
catalog = json.load(open(sys.argv[1], encoding="utf-8"))["sets"]
words = lambda path: [l.strip() for l in open(path, encoding="utf-8") if l.strip() and not l.startswith("#")]
namespace = words(sys.argv[3])[0]
wanted = {f"{namespace}.{name}" for name in words(sys.argv[2])}
found = {s["id"] for s in catalog}
if found != wanted:
    sys.exit(f"archive: built-in sets {sorted(found)}, but demo-set/order.txt, as committed, wants {sorted(wanted)}")
if any(s.get("level") != "A1" for s in catalog):
    sys.exit("archive: a built-in set is not at level A1")
for s in sorted(catalog, key=lambda s: s["id"]):
    print(s["sha256"], s["id"] + ".wortschatz")
PY
DICTEVAL=DictCore/.xcbuild/Build/Products/Release/dicteval
(cd DictCore && xcodebuild -scheme dicteval -configuration Release -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath .xcbuild -skipMacroValidation -skipPackagePluginValidation build >"$layout/dicteval.log" 2>&1) ||
  { grep -m 20 -E "error:" "$layout/dicteval.log" || tail -20 "$layout/dicteval.log"; fail "dicteval did not build"; }
# The checked copies, not the folder: they are what the comparison at the end holds the archive to.
"$DICTEVAL" --check-trainer "$layout/out/public/sets" >"$layout/trainer.log" 2>&1 ||
  { grep -v "^ok " "$layout/trainer.log" | tail -20 || true; fail "the built-in sets fail the trainer check"; }
# The privacy manifest as committed: the archive must carry that one.
git diff --quiet HEAD -- DictKI/PrivacyInfo.xcprivacy || fail "DictKI/PrivacyInfo.xcprivacy has changes that are not committed"
reviewed=$(git show HEAD:DictKI/PrivacyInfo.xcprivacy | plutil -convert json -o - -- -) ||
  fail "DictKI/PrivacyInfo.xcprivacy is not a plist"

# 2. The licence texts, from the very checkouts the archive is built from.
xcodebuild -resolvePackageDependencies -project DictKI.xcodeproj -scheme DictKI -derivedDataPath .xcbuild-archive \
  >"$layout/resolve.log" 2>&1 || { tail -20 "$layout/resolve.log"; fail "the packages could not be resolved"; }
/usr/bin/python3 -I scripts/make-licenses.py .xcbuild-archive/SourcePackages/checkouts --release
LICENSES_SHA=$(shasum -a 256 $RES/licenses.json | cut -d' ' -f1)

# 3. The archive. The Apple developer team is not in the project file: from the environment or private/signing.env.
[[ -f private/signing.env ]] && source private/signing.env
TEAM=()
[[ -n "${DEVELOPMENT_TEAM:-}" ]] && TEAM=(DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM)
ARCHIVE=.xcbuild-archive/DictKI.xcarchive
LOG=.xcbuild-archive/archive.log
rm -rf "$ARCHIVE"
if ! xcodebuild -project DictKI.xcodeproj -scheme DictKI -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath .xcbuild-archive -archivePath "$ARCHIVE" \
    -disableAutomaticPackageResolution -skipMacroValidation -skipPackagePluginValidation -allowProvisioningUpdates \
    $TEAM DICTKI_DEVELOPMENT_TOOLS=NO archive >"$LOG" 2>&1; then
  grep -m 20 -E "error:" "$LOG" || true
  fail "xcodebuild failed: $LOG"
fi

# 4. What was archived.
APP="$ARCHIVE/Products/Applications/DictKI.app"
[[ -x "$APP/DictKI" ]] || fail "the archive holds no app"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Info.plist" }
[[ "$(plist CFBundleIdentifier)" == $BUNDLE_ID ]] || fail "the archived app is not $BUNDLE_ID"
version=$(plist CFBundleShortVersionString)
build=$(plist CFBundleVersion)
[[ -n $version && -n $build ]] || fail "the archived app has no version"
[[ "$(plist DictKIDevelopmentTools)" == NO ]] || fail "the archived app has the tools for development (DictKIDevelopmentTools)"
# The archive's own description, which Organizer and App Store Connect read.
aplist() { /usr/libexec/PlistBuddy -c "Print :ApplicationProperties:$1" "$ARCHIVE/Info.plist" }
[[ "$(aplist CFBundleIdentifier)" == $BUNDLE_ID && "$(aplist ApplicationPath)" == Applications/DictKI.app &&
   "$(aplist CFBundleShortVersionString)" == $version && "$(aplist CFBundleVersion)" == $build ]] ||
  fail "the archive's Info.plist does not describe the archived app"
codesign --verify --deep --strict "$APP" 2>"$layout/codesign.log" || { cat "$layout/codesign.log"; fail "the archived app's signature does not verify"; }
sha() { shasum -a 256 "$1" | cut -d' ' -f1 }
[[ -f "$APP/dict.sqlite" && "$(sha "$APP/dict.sqlite")" == $RELEASED_DB ]] || fail "the archived dictionary is not the released one"
[[ -f "$APP/licenses.json" && "$(sha "$APP/licenses.json")" == $LICENSES_SHA ]] || fail "the archived licences are not the ones collected"
# Every set file anywhere in the app, against the sets that were checked.
archived=$(cd "$APP" && find . -name '*.wortschatz' -print0 | xargs -0 -n1 shasum -a 256 | sed 's#  \./# #' | sort -k2)
[[ "$archived" == "$(sort -k2 "$layout/sets.txt")" ]] || {
  print -u2 "archived:\n$archived\nchecked:\n$(cat "$layout/sets.txt")"; fail "the archived sets are not the sets that were checked"; }
# The same content as the committed manifest, whatever plist format the copy took.
shipped=$(plutil -convert json -o - "$APP/PrivacyInfo.xcprivacy" 2>/dev/null) || fail "the archived app has no readable privacy manifest"
[[ $shipped == $reviewed ]] || fail "the archived privacy manifest is not DictKI/PrivacyInfo.xcprivacy as committed"

print "archive: $ARCHIVE, version $version ($build), $(du -sh "$APP" | cut -f1)"
(( TESTFLIGHT )) && print -u2 "archive: made with --testflight: for TestFlight only, never submit this build for review"
(( OPEN )) && open "$ARCHIVE"
exit 0
