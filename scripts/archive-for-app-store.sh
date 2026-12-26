#!/bin/zsh
# Builds the archive of dict.ki for the App Store and opens it in Xcode's Organizer, where "Distribute App" sends it to
# App Store Connect. Nothing is uploaded by this script.
#
# What the archive needs besides the code, all of it ignored by git:
#   DictKI/Resources/dict.sqlite          the dictionary: the database of the release dictionary-2026-12-11
#   DictKI/Resources/demo.*.wortschatz    the built-in A1 sets (scripts/build-wortschatz.py --sets private/demo-set)
#   DictKI/Resources/licenses.json        the licence texts of the libraries; this script writes it
# Everything in DictKI/Resources ships, so the script refuses anything else there, and a set that is not the committed
# revision of an A1 set (scripts/make-catalog.py checks that, with the private repository mounted). The A1 sets must be
# all there, as private/demo-set/order.txt lists them, and pass the app's own trainer check (dicteval). The archived app
# is then compared with what was checked, by sha256: never with the folder, which could have changed meanwhile.
#
# Usage: scripts/archive-for-app-store.sh [--no-open]
set -euo pipefail
cd "$(dirname "$0")/.."
OPEN=1
[[ "${1:-}" == "--no-open" ]] && OPEN=0

fail() { print -u2 "archive: $1"; exit 1; }
RES=DictKI/Resources
BUNDLE_ID=com.mobiusprompt.dictki
# The database published as the release dictionary-2026-12-11 (LicensesScreen.databaseRelease): the app must ship that
# very file, since the release is where its licence lets anyone take it. A new database needs a new release first.
RELEASED_DB=eb2bed1e774cf39b709eb6cddf69e063d0848e9b41949e6fb0dfb07cf2c98508

# 1. What will ship.
for f in $RES/*(DN); do
  [[ -f $f && ! -L $f ]] || fail "${f:t} in $RES is not a plain file"
  case "${f:t}" in
    dict.sqlite|demo.*.wortschatz|licenses.json) ;;
    *) fail "${f:t} is in $RES, and everything there ships: only the dictionary, the built-in sets and the licences belong there" ;;
  esac
done
[[ -s $RES/dict.sqlite ]] || fail "$RES/dict.sqlite is missing"
[[ "$(shasum -a 256 $RES/dict.sqlite | cut -d' ' -f1)" == $RELEASED_DB ]] ||
  fail "$RES/dict.sqlite is not the database of the release dictionary-2026-12-11: publish it as a new release, then update RELEASED_DB here and LicensesScreen.databaseRelease"
[[ "$(sqlite3 -readonly $RES/dict.sqlite 'PRAGMA quick_check;')" == ok ]] || fail "$RES/dict.sqlite fails SQLite's check"
sets=($RES/demo.*.wortschatz(N))
(( ${#sets} > 0 )) || fail "no built-in sets in $RES (scripts/build-wortschatz.py --sets private/demo-set)"
layout=$(mktemp -d)
trap 'rm -rf "$layout"' EXIT
/usr/bin/python3 -I scripts/make-catalog.py --out "$layout/out" >/dev/null ||
  fail "the built-in sets are not the committed revisions of the A1 sets (see the message above)"
# The checked sets, "<sha256> <file name>" a line, and the whole of them: every set private/demo-set/order.txt names.
/usr/bin/python3 -I - "$layout/out/public/catalog.json" private/demo-set/order.txt private/demo-set/namespace.txt \
    >"$layout/sets.txt" <<'PY' || fail "the built-in sets are not the whole A1 inventory (see the message above)"
import json, sys
catalog = json.load(open(sys.argv[1], encoding="utf-8"))["sets"]
words = lambda path: [l.strip() for l in open(path, encoding="utf-8") if l.strip() and not l.startswith("#")]
namespace = words(sys.argv[3])[0]
wanted = {f"{namespace}.{name}" for name in words(sys.argv[2])}
found = {s["id"] for s in catalog}
if found != wanted:
    sys.exit(f"archive: built-in sets {sorted(found)}, but private/demo-set/order.txt wants {sorted(wanted)}")
if any(s.get("level") != "A1" for s in catalog):
    sys.exit("archive: a built-in set is not at level A1")
for s in sorted(catalog, key=lambda s: s["id"]):
    print(s["sha256"], s["id"] + ".wortschatz")
PY
DICTEVAL=DictCore/.xcbuild/Build/Products/Release/dicteval
(cd DictCore && xcodebuild -scheme dicteval -configuration Release -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath .xcbuild -skipMacroValidation -skipPackagePluginValidation build >"$layout/dicteval.log" 2>&1) ||
  { grep -m 20 -E "error:" "$layout/dicteval.log" || true; fail "dicteval did not build"; }
"$DICTEVAL" --check-trainer $RES >"$layout/trainer.log" 2>&1 ||
  { tail -20 "$layout/trainer.log"; fail "the built-in sets fail the trainer check"; }

# 2. The licence texts, from the very checkouts the archive is built from.
xcodebuild -resolvePackageDependencies -project DictKI.xcodeproj -scheme DictKI -derivedDataPath .xcbuild-archive \
  >"$layout/resolve.log" 2>&1 || { tail -20 "$layout/resolve.log"; fail "the packages could not be resolved"; }
/usr/bin/python3 -I scripts/make-licenses.py .xcbuild-archive/SourcePackages/checkouts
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
    $TEAM archive >"$LOG" 2>&1; then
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
codesign --verify --deep --strict "$APP" 2>"$layout/codesign.log" || { cat "$layout/codesign.log"; fail "the archived app's signature does not verify"; }
sha() { shasum -a 256 "$1" | cut -d' ' -f1 }
[[ -f "$APP/dict.sqlite" && "$(sha "$APP/dict.sqlite")" == $RELEASED_DB ]] || fail "the archived dictionary is not the released one"
[[ -f "$APP/licenses.json" && "$(sha "$APP/licenses.json")" == $LICENSES_SHA ]] || fail "the archived licences are not the ones collected"
# Every set file anywhere in the app, against the sets that were checked.
archived=$(cd "$APP" && find . -name '*.wortschatz' -print0 | xargs -0 -n1 shasum -a 256 | sed 's#  \./# #' | sort -k2)
[[ "$archived" == "$(sort -k2 "$layout/sets.txt")" ]] || {
  print -u2 "archived:\n$archived\nchecked:\n$(cat "$layout/sets.txt")"; fail "the archived sets are not the sets that were checked"; }
# The same content as the reviewed manifest, whatever plist format the copy took.
reviewed=$(plutil -convert json -o - DictKI/PrivacyInfo.xcprivacy) || fail "DictKI/PrivacyInfo.xcprivacy is not a plist"
shipped=$(plutil -convert json -o - "$APP/PrivacyInfo.xcprivacy" 2>/dev/null) || fail "the archived app has no readable privacy manifest"
[[ $shipped == $reviewed ]] || fail "the archived privacy manifest is not DictKI/PrivacyInfo.xcprivacy"

print "archive: $ARCHIVE, version $version ($build), $(du -sh "$APP" | cut -f1)"
(( OPEN )) && open "$ARCHIVE"
exit 0
