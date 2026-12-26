#!/bin/zsh
# Builds the archive of dict.ki for the App Store and opens it in Xcode's Organizer, where "Distribute App" sends it to
# App Store Connect. Nothing is uploaded by this script.
#
# What the archive needs besides the code, all of it ignored by git:
#   DictKI/Resources/dict.sqlite          the dictionary (dict-build/build_dict.py, or the release dictionary-2026-12-11)
#   DictKI/Resources/demo.*.wortschatz    the built-in A1 sets (scripts/build-wortschatz.py)
#   DictKI/Resources/licenses.json        the licence texts of the libraries; this script writes it
#
# Usage: scripts/archive-for-app-store.sh [--no-open]
set -euo pipefail
cd "$(dirname "$0")/.."
OPEN=1
[[ "${1:-}" == "--no-open" ]] && OPEN=0

fail() { print -u2 "archive: $1"; exit 1; }
[[ -s DictKI/Resources/dict.sqlite ]] || fail "DictKI/Resources/dict.sqlite is missing"
sets=(DictKI/Resources/demo.*.wortschatz(N))
(( ${#sets} > 0 )) || fail "no built-in sets in DictKI/Resources (scripts/build-wortschatz.py --sets private/demo-set)"
for f in DictKI/Resources/*(.N); do
  case "${f:t}" in
    dict.sqlite|demo.*.wortschatz|licenses.json) ;;
    *) fail "${f:t} is in DictKI/Resources, and everything there ships: only the dictionary, the built-in sets and the licences belong there" ;;
  esac
done

# The Apple developer team is not in the project file: from the environment or from private/signing.env.
[[ -f private/signing.env ]] && source private/signing.env
TEAM=()
[[ -n "${DEVELOPMENT_TEAM:-}" ]] && TEAM=(DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM)

xcodebuild -resolvePackageDependencies -project DictKI.xcodeproj -scheme DictKI -derivedDataPath .xcbuild-archive >/dev/null
/usr/bin/python3 -I scripts/make-licenses.py .xcbuild-archive/SourcePackages/checkouts

ARCHIVE=.xcbuild-archive/DictKI.xcarchive
rm -rf "$ARCHIVE"
xcodebuild -project DictKI.xcodeproj -scheme DictKI -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath .xcbuild-archive -archivePath "$ARCHIVE" \
  -skipMacroValidation -skipPackagePluginValidation -allowProvisioningUpdates $TEAM archive | grep -E "error:|ARCHIVE" || true
[[ -d "$ARCHIVE" ]] || fail "the archive was not made"

APP="$ARCHIVE/Products/Applications/DictKI.app"
for f in dict.sqlite licenses.json PrivacyInfo.xcprivacy; do
  [[ -s "$APP/$f" ]] || fail "$f is not in the archived app"
done
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Info.plist"; }
print "archive: $ARCHIVE, version $(plist CFBundleShortVersionString) ($(plist CFBundleVersion)), $(du -sh "$APP" | cut -f1)"
(( OPEN )) && open "$ARCHIVE"
exit 0
