#!/bin/zsh
# Builds the archive of dict.ki for the App Store and opens it in Xcode's Organizer, where "Distribute App" sends it to
# App Store Connect. Nothing is uploaded by this script.
#
# What the archive needs besides the code, all of it ignored by git:
#   DictKI/Resources/dict.sqlite          the dictionary: the database of a published release (dict-build/releases.tsv)
#   DictKI/Resources/dict-sources.sqlite  where its entries come from, for the screen "Sources": built from the sources
#                                         archive of that release (dict-build/sources_sidecar.py)
#   DictKI/Resources/demo.*.wortschatz    the built-in A1 sets (scripts/build-wortschatz.py --sets private/demo-set)
#   DictKI/Resources/licenses.json        the licence texts of the libraries; this script writes it
#   dict-build/out/dict-sources-<release>.zip   the sources archive itself, as attached to the release on GitHub
#   dict-build/out/dict.sqlite-<release>.zip    the zip of the database, as attached there under the name dict.sqlite.zip
# Everything in DictKI/Resources ships. scripts/check-app-resources.sh says what it requires of each file, checks it
# and writes a receipt. The project's build phase holds the folder to that receipt before anything is copied, and the
# archived app is then compared with it, by SHA-256: never with the folder, which could have changed meanwhile. This
# script is the only way to make the archive for the App Store: Product > Archive in Xcode would skip the licence
# texts and every check, so the project refuses an archive without the receipt's folder, DICTKI_RESOURCES_RECEIPT,
# which is passed below once the checks are through.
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
layout=$(mktemp -d)
trap 'rm -rf "$layout"' EXIT
scripts/check-app-resources.sh --receipt "$layout" || fail "what would ship did not pass its checks (see the message above)"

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
    $TEAM DICTKI_DEVELOPMENT_TOOLS=NO DICTKI_RESOURCES_RECEIPT="$layout" archive >"$LOG" 2>&1; then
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
[[ -f "$APP/licenses.json" && "$(shasum -a 256 "$APP/licenses.json" | cut -d' ' -f1)" == $LICENSES_SHA ]] ||
  fail "the archived licences are not the ones collected"
# The dictionary, its sources, the sets and the privacy manifest, against what was checked.
scripts/check-app-resources.sh --receipt "$layout" --app "$APP" || fail "the archived app does not hold what was checked (see the message above)"

print "archive: $ARCHIVE, version $version ($build), $(du -sh "$APP" | cut -f1)"
(( OPEN )) && open "$ARCHIVE"
exit 0
