#!/bin/zsh
# Builds the archive of dict.ki for the App Store and opens it in Xcode's Organizer, where "Distribute App" sends it to
# App Store Connect. Nothing is uploaded by this script.
#
# What the archive needs besides the code, all of it ignored by git:
#   DictKI/Resources/dict.sqlite          the dictionary: the database of the release dictionary-2026-12-11
#   DictKI/Resources/demo.*.wortschatz    the built-in A1 sets (scripts/build-wortschatz.py --sets private/demo-set)
#   DictKI/Resources/licenses.json        the licence texts of the libraries; this script writes it
# Everything in DictKI/Resources ships, so the script refuses anything else there, and a set that is not the committed
# revision of an A1 set (scripts/make-catalog.py checks that, with the private repository mounted).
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

# 2. The licence texts, from the very checkouts the archive is built from.
xcodebuild -resolvePackageDependencies -project DictKI.xcodeproj -scheme DictKI -derivedDataPath .xcbuild-archive \
  >"$layout/resolve.log" 2>&1 || { tail -20 "$layout/resolve.log"; fail "the packages could not be resolved"; }
/usr/bin/python3 -I scripts/make-licenses.py .xcbuild-archive/SourcePackages/checkouts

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
  grep -E "error:" "$LOG" | head -20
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
for f in $RES/*(DN); do
  cmp -s "$f" "$APP/${f:t}" || fail "${f:t} in the archived app differs from $RES"
done
for f in "$APP"/*.wortschatz(N); do
  [[ -f $RES/${f:t} ]] || fail "${f:t} is in the archived app but not in $RES"
done
plutil -lint -s "$APP/PrivacyInfo.xcprivacy" || fail "the archived app has no valid privacy manifest"

print "archive: $ARCHIVE, version $version ($build), $(du -sh "$APP" | cut -f1)"
(( OPEN )) && open "$ARCHIVE"
exit 0
