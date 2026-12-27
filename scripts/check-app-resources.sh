#!/bin/zsh
# Checks what ships in the app besides the code: everything in DictKI/Resources, and the privacy manifest. Every script
# that makes an archive of the app for other people calls it as scripts/archive-for-app-store.sh does: before the
# archive, which writes a receipt of what was checked, and after it, to hold the archived app to that receipt. In
# between, the project's own build phase holds DictKI/Resources to the receipt before anything is copied: xcodebuild
# gets the receipt's folder as DICTKI_RESOURCES_RECEIPT, and without it the project refuses to archive.
#
#   scripts/check-app-resources.sh --receipt DIR               check the resources and write the receipt into DIR
#   scripts/check-app-resources.sh --receipt DIR --resources   hold DictKI/Resources to that receipt (the build phase)
#   scripts/check-app-resources.sh --receipt DIR --app APP     hold a built DictKI.app to that receipt
#   scripts/check-app-resources.sh --app APP                   check the resources now, in a folder of its own, and
#                                                              hold a built DictKI.app to them: for an archive made before
#
# DIR is a new, empty folder outside the project that the caller made for this run (mktemp -d) and removes afterwards.
#
# The first form requires:
#   - nothing in DictKI/Resources but the dictionary, its sources, the built-in sets and the licence texts;
#   - dict.sqlite to be the database of the newest release in dict-build/releases.tsv, and the lists of dict-build
#     that say what is published, what was taken down, what the quotation policy counts and what is left out of an
#     entry or with it (LISTS below) to be as committed;
#   - nothing taken down from that release: no approved redaction, no removed sentence still in the database;
#   - the sources archive of the release, dict-build/out/dict-sources-<release>.zip, and the zip of its database,
#     dict-build/out/dict.sqlite-<release>.zip, to be the files attached to the release dictionary-<release> on GitHub
#     (its public API is asked once: this needs the network);
#   - dict-sources.sqlite to be, byte for byte, what dict-build/sources_sidecar.py builds from that archive, and the
#     app's own reader to find every entry's record in it (dicteval --check-sources);
#   - the quotation policy to be met (dict-build/quotation_policy.py);
#   - the built-in sets to be the committed revisions of the A1 sets, all of them, passing the app's trainer check
#     (the private repository mounted at private/);
#   - the privacy manifest to be as committed.
set -euo pipefail
SELF=${0:A}
FROM=$PWD
cd "${SELF:h}/.."

fail() { print -u2 "resources: $1"; exit 1; }
RES=DictKI/Resources
RECEIPT=
APP=
HOLD=
while (( $# )); do
  case $1 in
    --receipt) RECEIPT=${2:-}; shift 2 || fail "--receipt takes a folder" ;;
    --app) APP=${2:-}; shift 2 || fail "--app takes a built DictKI.app" ;;
    --resources) HOLD=1; shift ;;
    *) print -u2 "resources: unknown option $1"; exit 2 ;;
  esac
done
# A folder and an app are named from where the caller stands.
[[ -z $RECEIPT || $RECEIPT == /* ]] || RECEIPT=$FROM/$RECEIPT
[[ -z $APP || $APP == /* ]] || APP=$FROM/$APP
sha() { shasum -a 256 "$1" | cut -d' ' -f1 }
# A file whole, with the line ends that $(<file) would drop: a last line that does not end is seen.
whole() { local text; text=$(cat -- "$1"; print -n x) && REPLY=${text%x} }
# The newest release of the register: a release is named by its day, with ".2" and so on for a later one of that day.
newest() { awk -F'\t' 'NR > 1 { print $1 }' dict-build/releases.tsv | sort -t. -k1,1 -k2,2n | tail -1 }
# The lists of dict-build that decide what may ship: what is published, what was taken down, what the quotation
# policy reads besides, and what is left out by hand: a line that is no example of an entry, a preposition that is
# none of a word, an entry whole. This line is the one place that names them. The first form requires each to be as
# committed, the receipt holds one number for all of them, and its list of inputs lets the project's build phase
# read them. A receipt made for fewer lists holds another number and is refused like any other that is out of date.
LISTS=(releases.tsv redactions.tsv removed.tsv quotations.tsv not-examples.tsv not-government.tsv
       suppressed-entries.tsv)
# Their names and SHA-256, as one number. It fails when a list is missing or cannot be read.
registers() { shasum -a 256 dict-build/${^LISTS} | shasum -a 256 | cut -d' ' -f1 }
DIGEST='[0-9a-f]{64}'
# The list of the checked files, for the project's build phase: Xcode lets a script phase read only what a list
# like this names. scripts/archive-inputs.xcfilelist stands in for it while there is no receipt.
INPUTS=archive-inputs.xcfilelist

if [[ -n $APP && -z $RECEIPT ]]; then
  # An archive made before: a check of now, in a folder of this run alone, and the app held to it.
  [[ -z $HOLD ]] || fail "--resources goes with --receipt alone"
  own=$(mktemp -d)
  trap 'rm -rf "$own"' EXIT
  /bin/zsh "$SELF" --receipt "$own" || exit 1
  /bin/zsh "$SELF" --receipt "$own" --app "$APP"
  exit
fi
[[ -n $RECEIPT && -d $RECEIPT ]] || fail "--receipt takes a folder made for this run (mktemp -d)"
[[ -z $HOLD || -z $APP ]] || fail "--resources and --app are two checks: one at a time"

if [[ -n $HOLD || -n $APP ]]; then
  # The receipt first: finished, whole, and made for the registers as they are now.
  for f in receipt.txt resources.txt sets.txt privacy.json; do
    [[ -f $RECEIPT/$f && ! -L $RECEIPT/$f ]] || fail "$RECEIPT holds no finished check: run scripts/check-app-resources.sh --receipt first"
  done
  whole "$RECEIPT/receipt.txt"
  [[ $REPLY =~ "^dict\.ki resources receipt 2"$'\n'"release ([^ "$'\n'"]+)"$'\n'"registers ($DIGEST)"$'\n'"resources ($DIGEST)"$'\n'"sets ($DIGEST)"$'\n'"privacy ($DIGEST)"$'\n'"finished"$'\n'"$" ]] ||
    fail "$RECEIPT/receipt.txt is not the receipt of a finished check"
  RELEASE=$match[1]
  now=$(registers) || fail "a list of dict-build is missing or cannot be read here (${LISTS}): $RECEIPT/$INPUTS names what the build may read"
  [[ $match[2] == $now && $RELEASE == "$(newest)" ]] ||
    fail "the receipt was made for release $RELEASE and other lists than dict-build has now: check again"
  [[ $match[3] == "$(sha "$RECEIPT/resources.txt")" && $match[4] == "$(sha "$RECEIPT/sets.txt")" && $match[5] == "$(sha "$RECEIPT/privacy.json")" ]] ||
    fail "the files of $RECEIPT are not the ones its receipt names"
  # Exactly the dictionary and its sources, each once with its SHA-256, and a last line that ends.
  whole "$RECEIPT/resources.txt"
  [[ $REPLY =~ "^($DIGEST) dict\.sqlite"$'\n'"($DIGEST) dict-sources\.sqlite"$'\n'"$" ]] ||
    fail "$RECEIPT/resources.txt does not name the dictionary and its sources, each once with its SHA-256"
  typeset -A checked=(dict.sqlite $match[1] dict-sources.sqlite $match[2])
  # The dictionary the receipt names is the one the register has for its release: the receipt is not taken at its
  # word for that.
  registered=$(awk -F'\t' -v r="$RELEASE" 'NR > 1 && $1 == r { print $2 }' dict-build/releases.tsv) || fail "dict-build/releases.tsv cannot be read"
  [[ $registered == ${checked[dict.sqlite]} ]] ||
    fail "the receipt names another dictionary than dict-build/releases.tsv has for release $RELEASE: check again"
  whole "$RECEIPT/sets.txt"
  [[ $REPLY == *$'\n' ]] || fail "$RECEIPT/sets.txt is cut short"
  typeset -A sets
  for line in "${(@f)${REPLY%$'\n'}}"; do
    [[ $line =~ "^($DIGEST) ([A-Za-z0-9_.-]+\.wortschatz)$" && -z ${sets[$match[2]]:-} ]] || fail "$RECEIPT/sets.txt is not a list of sets, each once with its SHA-256"
    sets[$match[2]]=$match[1]
  done
  (( ${#sets} > 0 )) || fail "$RECEIPT/sets.txt names no set"
fi

if [[ -n $HOLD ]]; then
  # The folder the archive is about to copy, against what was checked: the same files and no other. The licence
  # texts are written after the check, by the script that archives, which answers for them.
  for f in $RES/*(DN); do
    name=${f:t}
    [[ -f $f && ! -L $f ]] || fail "$name in $RES is not a plain file"
    [[ $name == licenses.json ]] && continue
    digest=${checked[$name]:-${sets[$name]:-}}
    [[ -n $digest ]] || fail "$name is in $RES and was not there when the resources were checked: everything there ships"
    # Xcode lets its script phase read only the files it is told of: the receipt's own list, $INPUTS.
    now=$(sha $f 2>/dev/null) || now=
    [[ -n $now ]] || fail "$RES/$name cannot be read here: $RECEIPT/$INPUTS does not name it"
    [[ $now == $digest ]] || fail "$RES/$name is not the file that was checked: check again"
  done
  for name in ${(k)checked} ${(k)sets}; do
    [[ -f $RES/$name ]] || fail "$RES/$name was checked and is not there any more"
  done
  print "resources: $RES holds what was checked for release $RELEASE"
  exit 0
fi

if [[ -n $APP ]]; then
  # The built app against what was checked, by SHA-256: never against the folder, which could have changed meanwhile.
  [[ -d $APP ]] || fail "$APP is not an app"
  for name in dict.sqlite dict-sources.sqlite; do
    [[ -f "$APP/$name" && ! -L "$APP/$name" && "$(sha "$APP/$name")" == ${checked[$name]} ]] || fail "$name of the built app is not the file that was checked"
  done
  # Every set file anywhere in the app, against the sets that were checked.
  built=$(cd "$APP" && find . -name '*.wortschatz' -print0 | xargs -0 -n1 shasum -a 256 | sed 's#  \./# #' | sort -k2)
  [[ "$built" == "$(sort -k2 "$RECEIPT/sets.txt")" ]] || {
    print -u2 "built:\n$built\nchecked:\n$(cat "$RECEIPT/sets.txt")"; fail "the sets of the built app are not the sets that were checked"; }
  # No other database, no archive and nothing a build of the sources leaves behind, anywhere in the app.
  stray=$(cd "$APP" && find . \( -iname '*.sqlite*' -o -iname '*.db' -o -iname '*.zip' -o -iname '*.part' -o -iname '*.tsv' \
    -o -iname 'dict-sources*' -o -iname 'manifest.json' \) ! -path ./dict.sqlite ! -path ./dict-sources.sqlite | sort)
  [[ -z $stray ]] || { print -u2 "$stray"; fail "the built app holds files that were not checked: a database, an archive or a leftover of the sources"; }
  # The same content as the committed manifest, whatever plist format the copy took.
  shipped=$(plutil -convert json -o - "$APP/PrivacyInfo.xcprivacy" 2>/dev/null) || fail "the built app has no readable privacy manifest"
  [[ $shipped == "$(<"$RECEIPT/privacy.json")" ]] || fail "the privacy manifest of the built app is not DictKI/PrivacyInfo.xcprivacy as committed"
  print "resources: the built app holds what was checked for release $RELEASE"
  exit 0
fi

# The receipt is written into a folder of this run alone: nothing of another run can pass for it, and nothing of the
# caller's is touched.
# Asked in two steps: a folder that cannot be listed is not an empty one.
held=$(ls -A "$RECEIPT") || fail "$RECEIPT cannot be read: --receipt takes a new folder made for this run (mktemp -d)"
[[ -z $held ]] || fail "$RECEIPT is not empty: --receipt takes a new folder made for this run (mktemp -d)"

# 1. Only what belongs there.
for f in $RES/*(DN); do
  [[ -f $f && ! -L $f ]] || fail "${f:t} in $RES is not a plain file"
  case "${f:t}" in
    dict.sqlite|dict-sources.sqlite|demo.*.wortschatz|licenses.json) ;;
    *) fail "${f:t} is in $RES, and everything there ships: only the dictionary, its sources, the built-in sets and the licences belong there" ;;
  esac
done

# 2. The dictionary: the very database published as the release dictionary-<release>, since the release is where its
# licence lets anyone take it. A new database needs a new release, and its row in dict-build/releases.tsv, first.
[[ -s $RES/dict.sqlite ]] || fail "$RES/dict.sqlite is missing"
[[ "$(sqlite3 -readonly $RES/dict.sqlite 'PRAGMA quick_check;')" == ok ]] || fail "$RES/dict.sqlite fails SQLite's check"
# The release is in meta; only the first database lacks the key, and that one is pinned by its SHA-256 below
# (DictionaryDB.firstRelease). A development build has an empty release and never ships.
case $(sqlite3 -readonly $RES/dict.sqlite "SELECT count(*) || ':' || ifnull(max(value), '') FROM meta WHERE key = 'release'") in
  0:) RELEASE=2026-12-11 ;;
  1:) fail "$RES/dict.sqlite is a development build (empty meta.release): build the database with --release" ;;
  1:*) RELEASE=$(sqlite3 -readonly $RES/dict.sqlite "SELECT value FROM meta WHERE key = 'release'") ;;
  *) fail "$RES/dict.sqlite has more than one meta.release" ;;
esac
[[ $RELEASE =~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}(\.[1-9][0-9]?)?$' ]] || fail "meta.release of $RES/dict.sqlite is not a release name: $RELEASE"
# The lists say what is published, what was taken down and what counts as a quotation. They count as the repository
# has them: a row that is only in the working folder has published and decided nothing. Git is asked in two steps:
# a question it cannot answer is not the answer "nothing changed".
for list in $LISTS; do
  git ls-files --error-unmatch -- dict-build/$list >/dev/null 2>&1 || fail "dict-build/$list is not in the repository"
  changed=$(git status --porcelain -- dict-build/$list) || fail "git cannot say whether dict-build/$list is as committed"
  [[ -z $changed ]] ||
    fail "dict-build/$list has changes that are not committed: commit it first, so that the repository says what is published, taken down and decided"
done
REGISTERS=$(registers) || fail "a list of dict-build cannot be read (${LISTS})"
row=$(awk -F'\t' -v r="$RELEASE" 'NR > 1 && $1 == r' dict-build/releases.tsv)
[[ -n $row && $row != *$'\n'* ]] || fail "release $RELEASE is not in dict-build/releases.tsv (once, with its database and manifest): publish it first"
fields=("${(@ps:\t:)row}")
RELEASED_DB=${fields[2]}
[[ ${#fields} == 3 && $RELEASED_DB =~ "^$DIGEST$" && ${fields[3]} =~ "^$DIGEST$" ]] ||
  fail "dict-build/releases.tsv: the row of $RELEASE is not a release, a database SHA-256 and a manifest SHA-256"
[[ "$(sha $RES/dict.sqlite)" == $RELEASED_DB ]] ||
  fail "$RES/dict.sqlite is not the database of the release dictionary-$RELEASE (dict-build/releases.tsv)"
# The newest release and no other: an older database may hold what a later release left out on purpose.
NEWEST=$(newest)
[[ $RELEASE == $NEWEST ]] ||
  fail "$RES/dict.sqlite is of release $RELEASE, and dict-build/releases.tsv has a newer one, $NEWEST: the app ships the newest dictionary"

# 3. The sources, which the screen "Sources" of every card reads. They and the database must be the published ones:
# the archive the register names and the zip of the database, both attached to the release on GitHub. GitHub is
# asked first, as it answers at once. The zip is the file that was uploaded: GitHub's SHA-256 of it answers for the
# database inside, which is read from the zip here and held to the register.
ARCHIVE=dict-build/out/dict-sources-$RELEASE.zip
DB_ZIP=dict-build/out/dict.sqlite-$RELEASE.zip
BUILD="/usr/bin/python3 -I dict-build/sources_sidecar.py --from $ARCHIVE --db $RES/dict.sqlite --out $RES/dict-sources.sqlite"
[[ -s $RES/dict-sources.sqlite ]] || fail "$RES/dict-sources.sqlite is missing: $BUILD"
[[ -s $ARCHIVE ]] || fail "$ARCHIVE is missing: the sources archive of the release dictionary-$RELEASE, which $RES/dict-sources.sqlite is built from and compared with"
[[ -s $DB_ZIP ]] || fail "$DB_ZIP is missing: the zip of the database as it is attached to the release dictionary-$RELEASE under the name dict.sqlite.zip"
/usr/bin/python3 -I dict-build/sources_sidecar.py --attached $ARCHIVE --db-zip $DB_ZIP >/dev/null ||
  fail "release $RELEASE is not published as the app would ship it: its sources and its database, attached to the release on GitHub (see the message above)"
# A copy is checked: its SHA-256 is what the built app is held to. The file is built again from the archive and the two
# compared whole, as the builder gives the same bytes for the same input. Building holds the archive's manifest to the
# register, every chunk to the manifest, the whole index to the database row by row, and refuses a release that
# anything was taken down from (dict-build/redactions.tsv, dict-build/removed.tsv against the database).
cp $RES/dict-sources.sqlite "$RECEIPT/dict-sources.sqlite"
mkdir "$RECEIPT/again"
/usr/bin/python3 -I dict-build/sources_sidecar.py --from $ARCHIVE --db $RES/dict.sqlite --out "$RECEIPT/again/dict-sources.sqlite" >/dev/null ||
  fail "$ARCHIVE does not build the sources of release $RELEASE (see the message above)"
SOURCES_SHA=$(sha "$RECEIPT/dict-sources.sqlite")
[[ $SOURCES_SHA == "$(sha "$RECEIPT/again/dict-sources.sqlite")" ]] ||
  fail "$RES/dict-sources.sqlite is not the file $ARCHIVE builds: build it again: $BUILD"
rm -r "$RECEIPT/again"
DICTEVAL=DictCore/.xcbuild/Build/Products/Release/dicteval
(cd DictCore && xcodebuild -scheme dicteval -configuration Release -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath .xcbuild -skipMacroValidation -skipPackagePluginValidation build >"$RECEIPT/dicteval.log" 2>&1) ||
  { grep -m 20 -E "error:" "$RECEIPT/dicteval.log" || tail -20 "$RECEIPT/dicteval.log"; fail "dicteval did not build"; }
# The app's own reader: every entry has its record, and the reader refuses what it must.
"$DICTEVAL" --check-sources "$RECEIPT/dict-sources.sqlite" $RES/dict.sqlite >"$RECEIPT/sources.log" 2>&1 ||
  { grep -v "^ok " "$RECEIPT/sources.log" | tail -20 || true; fail "the app does not read $RES/dict-sources.sqlite as the sources of this dictionary"; }
rm "$RECEIPT/dict-sources.sqlite"

# 4. The quotation policy: every sentence and expression of the database that the project counts as a quotation has
# a reference, an ending or a recorded decision, and no built-in set carries a quotation of the dictionary. One
# command answers for it and says what is missing. Without the command nothing ships. The sets it read are held to
# the checked ones below.
POLICY=dict-build/quotation_policy.py
[[ -f $POLICY ]] || fail "$POLICY is missing: it checks that every quotation of the dictionary has a reference, an ending or a recorded decision and that no built-in set carries one. Nothing ships without that check"
POLICY_SETS=$(cd $RES && shasum -a 256 demo.*.wortschatz(N) | sed 's/  / /' | sort -k2)
/usr/bin/python3 -I $POLICY --db $RES/dict.sqlite --sets $RES ||
  fail "the quotation policy is not met (see the message above): a quotation of $RES/dict.sqlite without a reference, an ending or a recorded decision, or a built-in set that carries a quotation of the dictionary"

# 5. The built-in sets. One commit of the private repository answers for them: their revisions and the list of them,
# as committed there.
sets=($RES/demo.*.wortschatz(N))
(( ${#sets} > 0 )) || fail "no built-in sets in $RES (scripts/build-wortschatz.py --sets private/demo-set)"
DEMO_COMMIT=$(git -C private rev-parse HEAD) || fail "the private repository is not mounted at private/"
for f in order.txt namespace.txt; do
  git -C private show "$DEMO_COMMIT:demo-set/$f" >"$RECEIPT/$f" || fail "demo-set/$f is not committed in the private repository"
done
/usr/bin/python3 -I scripts/make-catalog.py --demo-commit "$DEMO_COMMIT" --out "$RECEIPT/out" >/dev/null ||
  fail "the built-in sets are not the committed revisions of the A1 sets (see the message above)"
# The checked sets, "<sha256> <file name>" a line, and the whole of them: every set order.txt names at that commit.
/usr/bin/python3 -I - "$RECEIPT/out/public/catalog.json" "$RECEIPT/order.txt" "$RECEIPT/namespace.txt" \
    >"$RECEIPT/sets.part" <<'PY' || fail "the built-in sets are not the whole A1 inventory (see the message above)"
import json, sys
catalog = json.load(open(sys.argv[1], encoding="utf-8"))["sets"]
words = lambda path: [l.strip() for l in open(path, encoding="utf-8") if l.strip() and not l.startswith("#")]
namespace = words(sys.argv[3])[0]
wanted = {f"{namespace}.{name}" for name in words(sys.argv[2])}
found = {s["id"] for s in catalog}
if found != wanted:
    sys.exit(f"resources: built-in sets {sorted(found)}, but demo-set/order.txt, as committed, wants {sorted(wanted)}")
if any(s.get("level") != "A1" for s in catalog):
    sys.exit("resources: a built-in set is not at level A1")
for s in sorted(catalog, key=lambda s: s["id"]):
    print(s["sha256"], s["id"] + ".wortschatz")
PY
# The checked copies, not the folder: they are what the built app is held to.
"$DICTEVAL" --check-trainer "$RECEIPT/out/public/sets" >"$RECEIPT/trainer.log" 2>&1 ||
  { grep -v "^ok " "$RECEIPT/trainer.log" | tail -20 || true; fail "the built-in sets fail the trainer check"; }
[[ "$(sort -k2 "$RECEIPT/sets.part")" == $POLICY_SETS ]] ||
  fail "the built-in sets changed during the check: the quotation policy read other files than the ones checked here"
rm -r "$RECEIPT/out"

# 6. The privacy manifest as committed: the app must carry that one.
git diff --quiet HEAD -- DictKI/PrivacyInfo.xcprivacy || fail "DictKI/PrivacyInfo.xcprivacy has changes that are not committed"
git show HEAD:DictKI/PrivacyInfo.xcprivacy | plutil -convert json -o "$RECEIPT/privacy.part" -- - ||
  fail "DictKI/PrivacyInfo.xcprivacy is not a plist"

# The receipt. Its last file says that the check finished, for which release and registers, and which files of the
# folder are its own: it is written last, and whole or not at all.
[[ "$(sha $RES/dict.sqlite)" == $RELEASED_DB ]] || fail "$RES/dict.sqlite changed during the check"
now=$(registers) || fail "a list of dict-build cannot be read (${LISTS})"
[[ $now == $REGISTERS ]] || fail "the lists of dict-build changed during the check"
print "$RELEASED_DB dict.sqlite\n$SOURCES_SHA dict-sources.sqlite" >"$RECEIPT/resources.txt"
mv "$RECEIPT/sets.part" "$RECEIPT/sets.txt"
{ { print -l dict.sqlite dict-sources.sqlite; cut -d' ' -f2 "$RECEIPT/sets.txt" } | sed 's#^#$(SRCROOT)/'$RES'/#'
  print -l '$(SRCROOT)/dict-build/'${^LISTS} } >"$RECEIPT/$INPUTS"
mv "$RECEIPT/privacy.part" "$RECEIPT/privacy.json"
print "dict.ki resources receipt 2\nrelease $RELEASE\nregisters $REGISTERS\nresources $(sha "$RECEIPT/resources.txt")\nsets $(sha "$RECEIPT/sets.txt")\nprivacy $(sha "$RECEIPT/privacy.json")\nfinished" >"$RECEIPT/receipt.part"
mv "$RECEIPT/receipt.part" "$RECEIPT/receipt.txt"
print "resources: release $RELEASE, the dictionary, its sources and ${#sets} built-in sets passed"
