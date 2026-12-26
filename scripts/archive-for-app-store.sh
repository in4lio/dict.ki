#!/bin/zsh
# Builds the archive of dict.ki for the App Store and opens it in Xcode's Organizer, where "Distribute App" sends it to
# App Store Connect. Nothing is uploaded by this script.
#
# What the archive needs besides the code, all of it ignored by git:
#   DictKI/Resources/dict.sqlite          the dictionary: the database of the release dictionary-2026-12-11
#   DictKI/Resources/dict-sources.sqlite  where its entries come from, for the screen "Sources": built from the sources
#                                         archive of that release (dict-build/sources_sidecar.py)
#   DictKI/Resources/demo.*.wortschatz    the built-in A1 sets (scripts/build-wortschatz.py --sets private/demo-set)
#   DictKI/Resources/licenses.json        the licence texts of the libraries; this script writes it
# Everything in DictKI/Resources ships, so the script refuses anything else there, and a set that is not the committed
# revision of an A1 set (scripts/make-catalog.py checks that, with the private repository mounted). The A1 sets must be
# all there, as private/demo-set/order.txt lists them at the same commit, and pass the app's own trainer check
# (dicteval). The archived app is then compared with what was checked, by sha256: never with the folder, which could
# have changed meanwhile. This script is the only way to make the archive for the App Store: Product > Archive in Xcode
# would skip the licence texts and every check.
#
# The archive has no tools for development: the section "Debugging" of Settings is not in it (DICTKI_DEVELOPMENT_TOOLS).
#
# Usage: scripts/archive-for-app-store.sh [--no-open]
set -euo pipefail
cd "$(dirname "$0")/.."
OPEN=1
for arg in "$@"; do
  case $arg in
    --no-open) OPEN=0 ;;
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
    dict.sqlite|dict-sources.sqlite|demo.*.wortschatz|licenses.json) ;;
    *) fail "${f:t} is in $RES, and everything there ships: only the dictionary, its sources, the built-in sets and the licences belong there" ;;
  esac
done
[[ -s $RES/dict.sqlite ]] || fail "$RES/dict.sqlite is missing"
[[ "$(sqlite3 -readonly $RES/dict.sqlite 'PRAGMA quick_check;')" == ok ]] || fail "$RES/dict.sqlite fails SQLite's check"
# The release is in meta; only the first database lacks the key, and that one is pinned by its SHA-256 below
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
# The screen "Sources" of every card reads dict-sources.sqlite. It is checked below, once dicteval is built.
[[ -s $RES/dict-sources.sqlite ]] ||
  fail "$RES/dict-sources.sqlite is missing: /usr/bin/python3 -I dict-build/sources_sidecar.py --from <dict-sources-$RELEASE.zip> --db $RES/dict.sqlite --out $RES/dict-sources.sqlite"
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
# The sources, on a copy: its SHA-256 is what the comparison at the end holds the archive to. The file must be the one
# dict-build/sources_sidecar.py builds from the archive whose manifest dict-build/releases.tsv names for this database.
# The builder's own check holds the file's manifest to that row, every chunk to the manifest by its SHA-256, and the
# whole index to the database, row by row. Then dicteval reads the file as the app does: every entry has its record.
cp $RES/dict-sources.sqlite "$layout/dict-sources.sqlite"
SOURCES_SHA=$(shasum -a 256 "$layout/dict-sources.sqlite" | cut -d' ' -f1)
[[ "$(sqlite3 -readonly "$layout/dict-sources.sqlite" "SELECT group_concat(value, ' ') FROM (SELECT value FROM meta WHERE key IN ('dictionary_sha256', 'source_manifest_sha256') ORDER BY key)")" == "$RELEASED_DB $RELEASED_MANIFEST" ]] ||
  fail "$RES/dict-sources.sqlite does not name the database and the manifest of release $RELEASE (dict-build/releases.tsv): build it again with dict-build/sources_sidecar.py"
/usr/bin/python3 -I dict-build/sources_sidecar.py --check "$layout/dict-sources.sqlite" --db $RES/dict.sqlite >/dev/null ||
  fail "$RES/dict-sources.sqlite is not the sources of release $RELEASE as published (see the message above): build it again with dict-build/sources_sidecar.py"
"$DICTEVAL" --check-sources "$layout/dict-sources.sqlite" $RES/dict.sqlite >"$layout/sources.log" 2>&1 ||
  { grep -v "^ok " "$layout/sources.log" | tail -20 || true; fail "the app does not read $RES/dict-sources.sqlite as the sources of this dictionary"; }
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
[[ -f "$APP/dict-sources.sqlite" && "$(sha "$APP/dict-sources.sqlite")" == $SOURCES_SHA ]] || fail "the archived sources are not the file that was checked"
[[ -f "$APP/licenses.json" && "$(sha "$APP/licenses.json")" == $LICENSES_SHA ]] || fail "the archived licences are not the ones collected"
# Every set file anywhere in the app, against the sets that were checked.
archived=$(cd "$APP" && find . -name '*.wortschatz' -print0 | xargs -0 -n1 shasum -a 256 | sed 's#  \./# #' | sort -k2)
[[ "$archived" == "$(sort -k2 "$layout/sets.txt")" ]] || {
  print -u2 "archived:\n$archived\nchecked:\n$(cat "$layout/sets.txt")"; fail "the archived sets are not the sets that were checked"; }
# The same content as the committed manifest, whatever plist format the copy took.
shipped=$(plutil -convert json -o - "$APP/PrivacyInfo.xcprivacy" 2>/dev/null) || fail "the archived app has no readable privacy manifest"
[[ $shipped == $reviewed ]] || fail "the archived privacy manifest is not DictKI/PrivacyInfo.xcprivacy as committed"

print "archive: $ARCHIVE, version $version ($build), $(du -sh "$APP" | cut -f1)"
(( OPEN )) && open "$ARCHIVE"
exit 0
