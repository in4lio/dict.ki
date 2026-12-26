#!/bin/zsh
# Builds the prototype and installs it on a paired iPhone (development signing).
# The iPhone must be unlocked and on the same network as this Mac (or connected by cable).
# Usage: scripts/install-on-iphone.sh [--no-build] [device identifier]   (default: first paired iPhone)
set -euo pipefail
cd "$(dirname "$0")/.."
BUILD=1
if [[ "${1:-}" == "--no-build" ]]; then BUILD=0; shift; fi
DEVICE="${1:-}"
if [[ -z "$DEVICE" ]]; then
  TMP=$(mktemp)
  xcrun devicectl list devices --json-output "$TMP" >/dev/null 2>&1 || true
  DEVICE=$(/usr/bin/python3 - "$TMP" <<'PY'
import json, sys
try:
    devices = json.load(open(sys.argv[1]))["result"]["devices"]
except Exception:
    devices = []
for d in devices:
    hw = d.get("hardwareProperties", {})
    conn = d.get("connectionProperties", {})
    if hw.get("platform") == "iOS" and hw.get("reality") != "simulated" and "iPhone" in (hw.get("productType") or "") and conn.get("pairingState") == "paired":
        print(d.get("identifier", "")); break
PY
)
  rm -f "$TMP"
fi
[[ -n "$DEVICE" ]] || { echo "No paired iPhone found. Connect it by cable or pair it in Xcode (Window > Devices and Simulators)."; exit 1; }
if [[ $BUILD == 1 ]]; then
  # The Apple developer team is not in the project file. It comes from the environment or from private/signing.env,
  # a file with one line: DEVELOPMENT_TEAM=XXXXXXXXXX
  [[ -f private/signing.env ]] && source private/signing.env
  TEAM=()
  [[ -n "${DEVELOPMENT_TEAM:-}" ]] && TEAM=(DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM)
  # The licence texts of the libraries go into the app (its page "Licences and sources"), from the checkouts this
  # build uses: the packages are resolved first, then the texts collected.
  xcodebuild -resolvePackageDependencies -project DictKI.xcodeproj -scheme DictKI -derivedDataPath .xcbuild-app >/dev/null
  /usr/bin/python3 -I scripts/make-licenses.py .xcbuild-app/SourcePackages/checkouts
  # A failed build stops here, so that the app of an earlier build is never installed in its place. This is a build
  # for development, so it has the section "Debugging" of Settings, which a Release build lacks by itself
  # (DICTKI_DEVELOPMENT_TOOLS, AppModel.developmentTools).
  LOG=.xcbuild-app/build.log
  if ! xcodebuild -project DictKI.xcodeproj -scheme DictKI -configuration Release \
      -destination 'generic/platform=iOS' -derivedDataPath .xcbuild-app \
      -disableAutomaticPackageResolution -skipMacroValidation -skipPackagePluginValidation -allowProvisioningUpdates \
      $TEAM DICTKI_DEVELOPMENT_TOOLS=YES build >"$LOG" 2>&1; then
    grep -m 20 -E "error:" "$LOG" || true
    echo "The build failed: $LOG"; exit 1
  fi
  echo "** BUILD SUCCEEDED **"
fi
xcrun devicectl device install app --device "$DEVICE" .xcbuild-app/Build/Products/Release-iphoneos/DictKI.app
