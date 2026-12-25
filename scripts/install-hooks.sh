#!/bin/zsh
# Makes git run scripts/check-public.sh before every push of this repository. Run once after cloning, and again when
# this script changes: an installed hook stays as it was written.
cd "$(dirname "$0")/.."
# A folder of hooks that core.hooksPath names may serve other repositories too: nothing is written there.
if hooks=$(git config --get core.hooksPath); then
  echo "install-hooks: core.hooksPath is set ($hooks); add the check to that pre-push hook by hand" >&2; exit 1
fi
HOOK=$(git rev-parse --git-path hooks/pre-push) || { echo "install-hooks: not a git repository" >&2; exit 1; }
EXPECTED='#!/bin/zsh
# Installed by scripts/install-hooks.sh: nothing private may be pushed to the public repository. The remote'"'"'s name and,
# on standard input, the refs that go out pass on to the check.
exec "$(git rev-parse --show-toplevel)/scripts/check-public.sh" "$@"'
# Another hook already there is left alone.
if [[ -e $HOOK ]] && ! grep -q '^# Installed by scripts/install-hooks.sh' "$HOOK"; then
  echo "install-hooks: $HOOK is another hook; add the check to it by hand" >&2; exit 1
fi
mkdir -p "$(dirname "$HOOK")" && print -r -- "$EXPECTED" > "$HOOK" && chmod +x "$HOOK" \
  && [[ -x $HOOK && "$(<$HOOK)" == "$EXPECTED" ]] || { echo "install-hooks: $HOOK is not as written" >&2; exit 1; }
echo "installed $HOOK"
