#!/bin/zsh
# Runs the self-test on this Mac for every downloaded open model and for instant search alone.
# Usage: scripts/eval-on-mac.sh [ru|en]      Results: docs/eval/eval-results.txt
set -euo pipefail
cd "$(dirname "$0")/.."
LANG_CODE="${1:-ru}"
DB="DictKI/Resources/dict.sqlite"
( cd DictCore && xcodebuild -scheme dicteval -configuration Release -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath .xcbuild -skipMacroValidation -skipPackagePluginValidation build | grep -E "error:|BUILD" || true )
BIN=DictCore/.xcbuild/Build/Products/Release/dicteval
{
  echo "Self-test on $(sysctl -n machdep.cpu.brand_string), $(date '+%Y-%m-%d %H:%M'), language $LANG_CODE"
  echo "Times are for this Mac; an iPhone is slower."
  echo
  "$BIN" "$DB" none "$LANG_CODE" --verbose | grep -v "^dictionary entries"
  for m in gemma4_e2b gemma4_e4b qwen3_4b qwen35_2b; do
    echo; echo "=== $m, the model decides every query (approach A)"
    "$BIN" "$DB" "$m" "$LANG_CODE" --always | grep -v -E "^dictionary entries|^model status|^model prepared"
    echo; echo "=== $m, the model only when the search is unsure (hybrid)"
    "$BIN" "$DB" "$m" "$LANG_CODE" --hybrid | grep -v -E "^dictionary entries|^model status|^model prepared"
  done
} | tee docs/eval/eval-results.txt
