#!/bin/zsh
# Checks that nothing private is tracked in this repository, which is public. Run it before every push;
# scripts/install-hooks.sh makes git run it by itself. It looks at the tracked files, and at what goes out: the tree and
# the changes of every commit, the names of the refs and the text of annotated tags. Exit code 1 when it finds
# something.
#
# Run by hand it takes for outgoing the commits of the branches, the tags and HEAD that origin does not have. The
# pre-push hook passes the remote's name, and on standard input git names the refs that go out: their commits are looked
# at, less what the remote-tracking refs of that remote hold. Those refs are trusted: the history before 25 December
# 2026 holds the demo sets, published then, and would be found again in every push of a new branch.
cd "$(dirname "$0")/.."
bad=0
remote=${1:-origin}
# What is printed never shows four or more words joined by hyphens (or by %2D, a hyphen in a URL): that is the form of
# a link's name of the word-set server (below).
hide() { LC_ALL=C sed -E 's/[A-Za-z]+((-|%2[dD])[A-Za-z]+){3,}/<link>/g'; }
report() { if [[ -n "$2" ]]; then echo "check-public: $1"; echo "$2" | hide | cut -c1-160 | sed 's/^/  /'; bad=1; fi }
# a command that failed: always a finding, with whatever it said
failed() { report "$1" "${2:-(it said nothing)}"; }
# What the commands write to standard error goes through the same filter.
exec 2> >(hide >&2)
errors=$(mktemp -t check-public) || { echo "check-public: cannot make a temporary file"; exit 1; }
trap 'rm -f "$errors"' EXIT

# Paths that belong to the private repository, in any case of letters, as the file system of a Mac does not tell them
# apart. A folder counts with or without what lies in it: a submodule stands under its bare name.
private_paths='^((private|wortschatz|docs/research|docs/plans|experiments/homonym-experiment|dict-build/ai/work|\.impeccable)(/|$)|dict-build/ai/[^/]*-quotes\.tsv$|docs/project-state\.md|docs/review-|docs/before-publishing\.md|PRODUCT\.md|scripts/testflight\.sh|scripts/ExportOptions\.plist|DictKI/Resources/wortschatz\.json|DictKI/Resources/dict\.sqlite|(.*/)?dict-sources[^/]*\.(sqlite|zip)[^/]*$)'
# No word set is public since 25 December 2026: the demo sets the app ships with are built from private/demo-set into
# DictKI/Resources, which git ignores there, and the owner's sets never go into the app. A file of a set, a folder of
# sets or the source of one, wherever it stands and in any case of letters.
set_paths='(^|/)(demo-set|wortschatz)(/|$)|\.wortschatz$|(^|/)wortschatz[^/]*\.(json|md)$'
# paths <list of paths> <where>: reports the private ones and the word sets among them; grep failing is a finding too
paths() {
  local found
  found=$(print -r -- "$1" | grep -i -E -e "$private_paths")
  (( $? > 1 )) && failed "grep failed on the paths $2" "$found"
  report "paths that belong to the private repository $2" "$found"
  found=$(print -r -- "$1" | grep -i -E -e "$set_paths")
  (( $? > 1 )) && failed "grep failed on the paths $2" "$found"
  report "word sets $2" "$found"
}
# names <git command...>: the paths a git command lists with -z, one a line, never quoted as git quotes an unusual
# name. A path with a line break in it would read as two, so it is refused.
names() {
  local out nul=$'\0' nl=$'\n'
  out=$(git -c core.quotePath=false "$@" 2>&1) || { print -rn -- "$out"; return 1; }
  [[ $out == *$nl* ]] && { print -rn -- "a path holds a line break"; return 1; }
  print -rn -- "${out//$nul/$nl}"
}
# hits <what> <git grep arguments...>: reports the files git grep names; one that fails, or says anything on standard
# error, is a finding too, as git grep says "no match" after a file it could not read
hits() {
  local what=$1 found st; shift
  : > $errors || { failed "git grep was not run: $what" "cannot write its diagnostics to a temporary file"; return; }
  found=$(git grep "$@" 2>$errors); st=$?
  if [[ -s $errors ]] || (( st > 1 )); then failed "git grep failed: $what" "$(cat $errors)"; : > $errors; fi
  (( st == 0 )) && report "$what" "$found"
}

if tracked=$(names ls-files -z); then paths "$tracked" "are tracked"; else failed "cannot list the tracked files" "$tracked"; tracked=''; fi

# What goes out
refnames=()
tags=()
if (( $# )) && [[ ! -t 0 ]]; then
  tips=()
  while read -r lref sha rref rsha; do
    refnames+=($lref $rref)
    [[ $sha =~ '^0+$' ]] && continue
    tips+=($sha)
    if kind=$(git cat-file -t $sha 2>&1); then [[ $kind == tag ]] && tags+=($sha)
    else failed "cannot read an object that goes out" "${sha:0:9}"; fi
  done
else
  tips=(--branches --tags HEAD)
  if all=$(git for-each-ref --format='%(if:equals=tag)%(objecttype)%(then)%(objectname)%(end)' refs/tags 2>&1); then
    tags=(${(f)all})
  else
    failed "cannot list the tags" "$all"
  fi
fi
outgoing=''
if (( ${#tips} )) && ! outgoing=$(git rev-list $tips --not --remotes=$remote 2>&1); then
  failed "cannot list the commits not yet pushed" "$outgoing"; outgoing=''
fi
commits=(${(f)outgoing})

secrets='DEVELOPMENT_TEAM = [A-Z0-9]{6,}|<key>teamID</key>|/Users/[A-Za-z0-9_]+/|api[_-]?key *[:=]|BEGIN [A-Z ]*PRIVATE KEY|password *[:=]'
mails='[A-Za-z0-9._%+-]+@(gmail|icloud|me|yahoo|outlook|hotmail|proton|protonmail|mail)\.[a-z]+'
# Only the names of the files are printed, never the line: it may hold the secret.
hits "account data, a home path or a secret" -l -I -E -e "$secrets" -- . ':!dict-build/ai' ':!dict-build/raw' ':!scripts/check-public.sh'
hits "an e-mail address outside the commit trailers" -l -I -E -e "$mails" -- . ':!dict-build/ai' ':!dict-build/raw'
hits "documentation that is not in English" -l -I -P '[А-Яа-яЁё]' -- '*.md' ':!dict-build/ai'

# A commit goes out whole, so what was added in one and taken away in the next is looked for too: in its tree.
for c in $commits; do
  if tree=$(names ls-tree -r -z --name-only "$c"); then paths "$tree" "in commit ${c:0:9}, not yet pushed"
  else failed "cannot read a commit not yet pushed" "${c:0:9}: $tree"; fi
  hits "account data, a home path or a secret in commit ${c:0:9}, not yet pushed" -l -I -E -e "$secrets" "$c" \
    -- . ':!dict-build/ai' ':!dict-build/raw' ':!scripts/check-public.sh'
  hits "an e-mail address in commit ${c:0:9}, not yet pushed" -l -I -E -e "$mails" "$c" -- . ':!dict-build/ai' ':!dict-build/raw'
done

# The names of the word-set server's links (private/server/server.env, when the private repository is mounted): nothing
# lists them, so the name is what keeps those sets apart. Every four or more words joined by hyphens in that file count
# as a name, however it is written there; deploy.sh takes DICTKI_LINKS only as one literal line, so the two read the
# same names. Looked for in any case of letters, with a hyphen also written %2D as in a URL, in the tracked files
# (binary ones too) and their paths, and in what goes out: every commit's message, changes and paths, the names of the
# refs and the text of annotated tags. A command that fails is reported, never taken for "not found".
if [[ -e private/server/server.env ]]; then
  if [[ ! -r private/server/server.env ]]; then
    failed "cannot read private/server/server.env" "its link names are not checked"
  else
    words='[a-z]+(-[a-z]+){3,}'
    found=$(LC_ALL=C grep -oiE -e "$words" private/server/server.env); (( $? > 1 )) && failed "cannot read private/server/server.env" "$found"
    names=(${(u)${(f)found}})
    # deploy.sh takes the names from this line only, so it must hold them
    links=$(LC_ALL=C grep -e '^DICTKI_LINKS=' private/server/server.env); (( $? > 1 )) && failed "cannot read private/server/server.env" "$links"
    if [[ -n $links ]] && ! print -r -- $links | LC_ALL=C grep -qiE -e "$words"; then
      failed "no link name found in DICTKI_LINKS of private/server/server.env" "it is not written as words joined by hyphens"
    fi
    # what goes out besides the commits: the refs' names and the annotated tags, a tag of a tag too
    outside=${(F)refnames}
    for t in $tags; do
      while true; do
        if ! text=$(git cat-file -p $t 2>&1); then failed "cannot read an annotated tag" "${t:0:9}"; break; fi
        outside+=$'\n'$text
        t=${${(M)${(f)text}:#object *}#object }
        kind=$(git cat-file -t "$t" 2>&1) || { failed "cannot read what an annotated tag names" "${t:0:9}"; break; }
        [[ $kind == tag ]] || break
      done
    done
    for name in $names; do
      pattern=${name//-/(-|%2d)}
      hits "the name of a link of the word-set server in a tracked file" -l -a -i -E -e "$pattern" -- .
      found=$(print -r -- $tracked | LC_ALL=C grep -i -E -e "$pattern")
      case $? in
        0) report "the name of a link of the word-set server in the path of a tracked file" "$found" ;;
        1) ;;
        *) failed "grep failed on the paths of the tracked files" "$found" ;;
      esac
      print -rn -- $outside | LC_ALL=C grep -aqiE -e "$pattern"
      case $? in
        0) report "the name of a link of the word-set server in a ref's name or an annotated tag that goes out" "(not shown)" ;;
        1) ;;
        *) failed "grep failed on the refs that go out" "" ;;
      esac
    done
    if (( ${#names} )); then
      found=()
      for c in $commits; do
        if ! shown=$(git show -m -p --text --format=%B "$c" 2>&1); then failed "cannot read a commit not yet pushed" "${c:0:9}"; continue; fi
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
    fi
  fi
fi

[[ $bad == 0 ]] && echo "check-public: nothing private is tracked"
exit $bad
