#!/bin/zsh
# Checks that nothing private is tracked in this repository, which is public. Run it before every push;
# scripts/install-hooks.sh makes git run it by itself. It looks at tracked files only. Exit code 1 when it finds something.
cd "$(dirname "$0")/.."
bad=0
report() { if [[ -n "$2" ]]; then echo "check-public: $1"; echo "$2" | cut -c1-160 | sed 's/^/  /'; bad=1; fi }

report "paths that belong to the private repository are tracked" "$(git ls-files | grep -E \
  '^(private/|wortschatz/|docs/research/|docs/project-state\.md|docs/review-|docs/before-publishing\.md|docs/plans/|experiments/homonym-experiment/|dict-build/ai/work/|PRODUCT\.md|\.impeccable/|scripts/testflight\.sh|scripts/ExportOptions\.plist|DictKI/Resources/wortschatz\.json|DictKI/Resources/dict\.sqlite)')"

# Xcode ships every file under DictKI/, so the only files of sets there are the demo sets in Resources:
# "demo.<name>", built from demo-set/wortschatz_<name>.md.
report "a file of a word set in the app's folder that is not a demo set from demo-set/" "$(git ls-files 'DictKI/*.wortschatz' | \
  while read -r f; do [[ $f =~ '^DictKI/Resources/demo\.[A-Za-z0-9_-]+\.wortschatz$' && -n "$(git --literal-pathspecs ls-files -- "demo-set/wortschatz_${${f:t:r}#demo.}.md")" ]] || echo "$f"; done)"

# A link in a demo set could lead to private material while the names look right.
report "a link among the demo sets" "$(git ls-files -s -- demo-set 'DictKI/*.wortschatz' | awk '$1 == "120000" { print $4 }')"

report "account data, a home path or a secret" "$(git grep -n -I -E \
  'DEVELOPMENT_TEAM = [A-Z0-9]{6,}|<key>teamID</key>|/Users/[A-Za-z0-9_]+/|api[_-]?key *[:=]|BEGIN [A-Z ]*PRIVATE KEY|password *[:=]' \
  -- . ':!dict-build/ai' ':!dict-build/raw' ':!scripts/check-public.sh')"

# The names of the word-set server's links (private/server/server.env, when the private repository is mounted): nothing
# lists them, so the name is what keeps those sets apart. Only file names and commits are printed, never a name.
if [[ -f private/server/server.env ]]; then
  for name in $(sed -nE 's/^DICTKI_LINKS="?([^"]*)"?$/\1/p' private/server/server.env | tr ' ' '\n' | cut -d= -f1); do
    [[ $name =~ '^[0-9a-f]{32}$' ]] || continue
    report "the name of a link of the word-set server in a tracked file" "$(git grep -l -I -F -e "$name" -- .)"
    report "the name of a link of the word-set server in a commit message" "$(git log --format='%h %s' --grep="$name" -F)"
  done
fi

report "an e-mail address outside the commit trailers" "$(git grep -n -I -E '[A-Za-z0-9._%+-]+@(gmail|icloud|me|yahoo|outlook|hotmail|proton|protonmail|mail)\.[a-z]+' \
  -- . ':!dict-build/ai' ':!dict-build/raw')"

report "documentation that is not in English" "$(git grep -l -I -P '[А-Яа-яЁё]' -- '*.md' ':!demo-set' ':!dict-build/ai')"

[[ $bad == 0 ]] && echo "check-public: nothing private is tracked"
exit $bad
