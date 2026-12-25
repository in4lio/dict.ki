#!/bin/zsh
# Checks that nothing private is tracked in this repository, which is public. Run it before every push;
# scripts/install-hooks.sh makes git run it by itself. It looks at tracked files only. Exit code 1 when it finds something.
cd "$(dirname "$0")/.."
bad=0
# What is printed never shows four or more words joined by hyphens (or by %2D, a hyphen in a URL): that is the form of
# a link's name of the word-set server (below).
hide() { LC_ALL=C sed -E 's/[A-Za-z]+((-|%2[dD])[A-Za-z]+){3,}/<link>/g'; }
report() { if [[ -n "$2" ]]; then echo "check-public: $1"; echo "$2" | hide | cut -c1-160 | sed 's/^/  /'; bad=1; fi }
# a command that failed: always a finding, with whatever it said
failed() { report "$1" "${2:-(it said nothing)}"; }
# What the commands write to standard error goes through the same filter.
exec 2> >(hide >&2)

# Paths that belong to the private repository.
private_paths='^(private/|wortschatz/|docs/research/|docs/project-state\.md|docs/review-|docs/before-publishing\.md|docs/plans/|experiments/homonym-experiment/|dict-build/ai/work/|PRODUCT\.md|\.impeccable/|scripts/testflight\.sh|scripts/ExportOptions\.plist|DictKI/Resources/wortschatz\.json|DictKI/Resources/dict\.sqlite)'
# No word set is public since 25 December 2026: the demo sets the app ships with are built from private/demo-set into
# DictKI/Resources, which git ignores there, and the owner's sets never go into the app. A file of a set, a folder of
# sets or the source of one, wherever it stands and in any case of letters, as the file system of a Mac does not tell
# them apart.
set_paths='(^|/)(demo-set|wortschatz)/|\.wortschatz$|(^|/)wortschatz[^/]*\.(json|md)$'
# paths <list of paths> <where>: reports the private ones and the word sets among them; grep failing is a finding too
paths() {
  local found
  found=$(print -r -- "$1" | grep -E -e "$private_paths")
  (( $? > 1 )) && failed "grep failed on the paths $2" "$found"
  report "paths that belong to the private repository $2" "$found"
  found=$(print -r -- "$1" | grep -i -E -e "$set_paths")
  (( $? > 1 )) && failed "grep failed on the paths $2" "$found"
  report "a word set $2" "$found"
}
if tracked=$(git ls-files 2>&1); then paths "$tracked" "are tracked"; else failed "cannot list the tracked files" "$tracked"; fi
# A commit not yet pushed goes out whole, so a file added in one and deleted in the next is looked for too: in the
# tree of every commit on a branch or HEAD that no remote has.
if outgoing=$(git rev-list --branches HEAD --not --remotes 2>&1); then
  for c in ${(f)outgoing}; do
    if tree=$(git ls-tree -r --name-only "$c" 2>&1); then paths "$tree" "in commit ${c:0:9}, not yet pushed"
    else failed "cannot read a commit not yet pushed" "${c:0:9}"; fi
  done
else
  failed "cannot list the commits not yet pushed" "$outgoing"
fi

report "account data, a home path or a secret" "$(git grep -n -I -E \
  'DEVELOPMENT_TEAM = [A-Z0-9]{6,}|<key>teamID</key>|/Users/[A-Za-z0-9_]+/|api[_-]?key *[:=]|BEGIN [A-Z ]*PRIVATE KEY|password *[:=]' \
  -- . ':!dict-build/ai' ':!dict-build/raw' ':!scripts/check-public.sh')"

# The names of the word-set server's links (private/server/server.env, when the private repository is mounted): nothing
# lists them, so the name is what keeps those sets apart. Every four or more words joined by hyphens in that file count
# as a name, however it is written there; deploy.sh takes DICTKI_LINKS only as one literal line, so the two read the
# same names. Looked for in any case of letters, with a hyphen also written %2D as in a URL, in the tracked files
# (binary ones too) and their paths, and in every commit not yet on a remote (the branches and HEAD): its message, its
# changes and the paths it touches. A command that fails is reported, never taken for "not found".
if [[ -e private/server/server.env ]]; then
  if [[ ! -r private/server/server.env ]]; then
    failed "cannot read private/server/server.env" "its link names are not checked"
  else
    words='[a-z]+(-[a-z]+){3,}'
    found=$(LC_ALL=C grep -oiE -e "$words" private/server/server.env); (( $? > 1 )) && failed "cannot read private/server/server.env" "$found"
    names=(${(f)"$(print -r -- $found | sort -u)"})
    # deploy.sh takes the names from this line only, so it must hold them
    links=$(LC_ALL=C grep -e '^DICTKI_LINKS=' private/server/server.env)
    if [[ -n $links ]] && ! print -r -- $links | LC_ALL=C grep -qiE -e "$words"; then
      failed "no link name found in DICTKI_LINKS of private/server/server.env" "it is not written as words joined by hyphens"
    fi
    if files=$(git ls-files 2>&1); then :; else failed "cannot list the tracked files" "$files"; files=''; fi
    for name in $names; do
      pattern=${name//-/(-|%2d)}
      found=$(git grep -l -a -i -E -e "$pattern" -- . 2>&1)
      case $? in
        0) report "the name of a link of the word-set server in a tracked file" "$found" ;;
        1) ;;
        *) failed "git grep failed" "$found" ;;
      esac
      found=$(print -r -- $files | LC_ALL=C grep -i -E -e "$pattern")
      case $? in
        0) report "the name of a link of the word-set server in the path of a tracked file" "$found" ;;
        1) ;;
        *) failed "grep failed on the paths of the tracked files" "$found" ;;
      esac
    done
    if (( ${#names} )); then
      if commits=$(git rev-list --branches HEAD --not --remotes 2>&1); then
        found=()
        for c in ${(f)commits}; do
          if ! shown=$(git show -m -p --text --format=%B "$c" 2>&1); then failed "cannot read a commit not yet pushed" "$c"; continue; fi
          for name in $names; do
            # grep in the C locale reads any bytes, binary files' too
            print -rn -- $shown | LC_ALL=C grep -aqiE -e "${name//-/(-|%2d)}"
            case $? in
              0) found+=(${c:0:9}); break ;;
              1) ;;
              *) failed "grep failed on a commit not yet pushed" "${c:0:9}" ;;
            esac
          done
        done
        report "the name of a link of the word-set server in a commit not yet pushed" "${(F)found}"
      else
        failed "cannot list the commits not yet pushed" "$commits"
      fi
    fi
  fi
fi

report "an e-mail address outside the commit trailers" "$(git grep -n -I -E '[A-Za-z0-9._%+-]+@(gmail|icloud|me|yahoo|outlook|hotmail|proton|protonmail|mail)\.[a-z]+' \
  -- . ':!dict-build/ai' ':!dict-build/raw')"

report "documentation that is not in English" "$(git grep -l -I -P '[А-Яа-яЁё]' -- '*.md' ':!dict-build/ai')"

[[ $bad == 0 ]] && echo "check-public: nothing private is tracked"
exit $bad
