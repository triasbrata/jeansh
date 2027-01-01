#!/bin/bash
# Runs the release flow's own steps for real, in throwaway repos:
#
#   - every call of one workflow from another: what GitHub checks before a run
#     starts, which the steps' own shell never sees;
#   - tag.yml's `next`: app commits gathering to ten, a `Release: feature`
#     trailer releasing at once, what counts towards neither, and the rc
#     numbering after a failed candidate;
#   - release.yml's notes: which commits a release's notes cover, against a
#     stand-in for R2 and for tool/release_notes.py, so nothing leaves this
#     machine;
#   - release.yml's feed: latest.json from R2 as the builds leave it, Windows'
#     binary-mode SHA256SUMS included, and with DESKTOP_TARGETS as it is, 2.0
#     on macOS only: the others kept under `older` as the last feed had them;
#   - tag.yml's issue for a failed candidate, and promote closing it, against
#     a stand-in for gh;
#   - rc.yml, the 2.0 candidate's: the version off the branch, a tag already
#     there, the Mac app's own identity, the helpers, the prerelease that is
#     never latest, and that it touches no R2, store or feed.
#
# Needs python3 with PyYAML, to read the steps out of the workflows, and jq.
#
#   tool/test_release_flow.sh
set -uo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

RELEASE_EVERY=$(python3 - "$root/.github/workflows" "$work" <<'PY'
import os, sys, yaml
flows, work = sys.argv[1:]
def step(path, job, match):
    steps = yaml.safe_load(open(os.path.join(flows, path)))['jobs'][job]['steps']
    return next(s for s in steps if match(s))
nxt = step('tag.yml', 'next', lambda s: s.get('id') == 'next')
open(os.path.join(work, 'next.sh'), 'w').write(nxt['run'])
notes = step('release.yml', 'notes', lambda s: 'release notes' in s.get('name', ''))
open(os.path.join(work, 'notes.sh'), 'w').write(notes['run'])
feed = step('release.yml', 'feed', lambda s: 'latest.json' in s.get('name', ''))
open(os.path.join(work, 'feed.sh'), 'w').write(feed['run'])
release = yaml.safe_load(open(os.path.join(flows, 'release.yml')))
open(os.path.join(work, 'targets'), 'w').write(release['env']['DESKTOP_TARGETS'])
open(os.path.join(work, 'matrix'), 'w').write(
    str(release['jobs']['desktop']['strategy']['matrix']))
version = step('release.yml', 'version', lambda s: s.get('id') == 'v')
open(os.path.join(work, 'release_version.sh'), 'w').write(version['run'])
issue = step('tag.yml', 'issue', lambda s: 'run' in s)
open(os.path.join(work, 'issue.sh'), 'w').write(issue['run'])
close = step('tag.yml', 'promote', lambda s: 'issue' in s.get('name', ''))
open(os.path.join(work, 'close.sh'), 'w').write(close['run'])
for job, out, match in (
        ('version', 'rc_version.sh', lambda s: s.get('id') == 'v'),
        ('mac', 'rc_mac.sh', lambda s: s.get('name') == 'Build Wren RC'),
        ('agent', 'rc_agent.sh', lambda s: s.get('name') == 'Build jeansh-agent'),
        ('publish', 'rc_publish.sh', lambda s: 'prerelease' in s.get('name', ''))):
    open(os.path.join(work, out), 'w').write(step('rc.yml', job, match)['run'])
print(nxt['env']['RELEASE_EVERY'])
PY
) || exit 1
export RELEASE_EVERY
[ "$RELEASE_EVERY" = 10 ] || { echo "these cases assume RELEASE_EVERY=10, tag.yml has $RELEASE_EVERY"; exit 1; }

# Every step runs the way GitHub runs a bash `run:`, and not otherwise: -e
# and pipefail are what turn a failed lookup into a failed job, and a step
# run without them can pass here and fail there.
step_shell="bash --noprofile --norc -eo pipefail"

fails=0
pass() { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n      %s\n' "$1" "$2"; fails=$((fails+1)); }

## Every call of one workflow from another ##################################

# What GitHub checks before it starts a run, and refuses the whole run over
# with no job ever created: a called workflow's jobs may ask for no more than
# the job calling it grants, and a call may pass no input the called workflow
# does not declare, nor leave out one it requires. actionlint checks none of
# this; tag.yml once failed every run on the first of them.
calls=$(python3 - "$root/.github/workflows" <<'PY'
import os, sys, yaml
flows = sys.argv[1]
LEVEL = {'none': 0, 'read': 1, 'write': 2}
# With no permissions anywhere, this repository's token reads, and no more.
DEFAULT = {'contents': 'read'}

def perms(p, fallback):
    if p is None:
        return fallback
    if isinstance(p, str):  # read-all, write-all
        return {'*': p.split('-')[0]}
    return p

def level(grant, scope):
    return LEVEL[grant.get(scope, grant.get('*', 'none'))]

def load(name):
    doc = yaml.safe_load(open(os.path.join(flows, name)))
    return doc, doc.get('on', doc.get(True)) or {}   # YAML 1.1 reads on: as True

bad = []
for name in sorted(f for f in os.listdir(flows) if f.endswith(('.yml', '.yaml'))):
    doc, _ = load(name)
    for job_id, job in doc.get('jobs', {}).items():
        uses = job.get('uses', '')
        if not uses.startswith('./.github/workflows/'):
            continue
        callee = os.path.basename(uses)
        where = f'{name} job {job_id} calling {callee}'
        grant = perms(job.get('permissions'), perms(doc.get('permissions'), DEFAULT))
        cdoc, con = load(callee)
        call = (con.get('workflow_call') or {}) if isinstance(con, dict) else {}
        for k_id, k in cdoc.get('jobs', {}).items():
            want = perms(k.get('permissions'), perms(cdoc.get('permissions'), grant))
            for scope, lvl in want.items():
                if LEVEL[lvl] > level(grant, scope):
                    bad.append(f"{where}: its job {k_id} asks for {scope}: {lvl}, "
                               f"but {job_id} grants {scope}: {grant.get(scope, grant.get('*', 'none'))}")
        declared = call.get('inputs') or {}
        given = job.get('with') or {}
        for key in given:
            if key not in declared:
                bad.append(f'{where}: passes input {key}, which {callee} does not declare')
        for key, spec in declared.items():
            if (spec or {}).get('required') and key not in given:
                bad.append(f'{where}: leaves out {key}, which {callee} requires')
        secrets = job.get('secrets')
        if isinstance(secrets, dict):
            for key in secrets:
                if key not in (call.get('secrets') or {}):
                    bad.append(f'{where}: passes secret {key}, which {callee} does not declare')
        print(f'checked {where}')
for line in bad:
    print('BAD ' + line)
PY
) || { echo "could not read the workflows"; exit 1; }
if grep -q '^BAD ' <<< "$calls"; then
  fail "every call of one workflow from another would start" "$(sed -n 's/^BAD //p' <<< "$calls")"
elif grep -q '^checked ' <<< "$calls"; then
  pass "every call of one workflow from another would start ($(grep -c '^checked ' <<< "$calls") checked)"
else
  fail "every call of one workflow from another would start" "no calls found to check"
fi

repo() {
  rm -rf "$work/repo"; mkdir -p "$work/repo/lib"; cd "$work/repo"
  git init -q -b main .
  git config user.email ci@invalid; git config user.name CI
  git config commit.gpgsign false; git config tag.gpgsign false
  echo 'version: 1.0.66+67' > pubspec.yaml
  git add -A; git commit -qm one
  git tag -a v1.0.67 -m 'Jeansh 1.0.67, build 68'
  n=0
}
app()  { n=$((n+1)); echo "$n" > lib/f.dart; git add -A; git commit -qm "${2:-app $n}" ${1:+-m "$1"}; }
docs() { n=$((n+1)); echo "$n" > README.md;  git add -A; git commit -qm "docs $n" ${1:+-m "$1"}; }

## tag.yml's next ###########################################################

# expect <what> <the rc tag it should make, or '' for no release>
expect() {
  export GITHUB_OUTPUT=$work/out; : > "$GITHUB_OUTPUT"
  log=$($step_shell "$work/next.sh" 2>&1); code=$?
  got=$(sed -n 's/^rc=//p' "$GITHUB_OUTPUT")
  if [ $code -eq 0 ] && [ "$got" = "$2" ]; then pass "$1"
  else fail "$1" "want ${2:-no release}, got ${got:-no release} (exit $code): $log"; fi
}

repo
for _ in 1 2 3; do app; done
expect "3 app commits are not a release yet" ""

for _ in 1 2 3 4 5; do docs; done
expect "commits that do not change the app do not count" ""

docs 'Release: feature'
expect "a feature trailer on a commit that does not change the app is ignored" ""

git checkout -qb side; app; app; git checkout -q main
git merge -q --no-ff side -m 'Merge side'
expect "a merge commit is not counted, the commits it brings are" ""

for _ in 1 2 3 4; do app; done
expect "9 app commits are still not" ""

app
expect "the 10th app commit is a release" "v1.0.68-rc.1"

git tag -a v1.0.68-rc.1 -m 'Jeansh 1.0.68, build 69'
app
expect "after a failed rc, the next app commit tries again as rc.2" "v1.0.68-rc.2"

git tag -a v1.0.68 -m 'Jeansh 1.0.68, build 69'
app
expect "once released, the count starts again" ""

app 'Release: feature'
expect "a feature is a release at once" "v1.0.69-rc.1"

git tag -a v1.0.69 -m 'Jeansh 1.0.69, build 70'
app 'Release: bugfix'
expect "another Release value is not a feature" ""

app 'release:  Feature '
expect "the trailer is read regardless of case and spacing" "v1.0.70-rc.1"

## release.yml's notes ######################################################

# R2, as far as the notes step uses it: site/releases.json, read and written.
mkdir -p "$work/bin"
cat > "$work/bin/aws" <<'SH'
#!/bin/bash
list=$R2_LIST
case " $* " in
  *" head-object "*) [ -f "$list" ] || { echo 'An error occurred (404) when calling the HeadObject operation: Not Found' >&2; exit 254; } ;;
  *" s3 cp "*)
    src=${@: -2:1}; dest=${@: -1}
    if [ "${src#s3://}" != "$src" ]; then cp "$list" "$dest"; else cp "$src" "$list"; fi ;;
  *) echo "stub aws: unexpected $*" >&2; exit 1 ;;
esac
SH
chmod +x "$work/bin/aws"

# GitHub, as far as the notes step uses it: a pull request's title and
# description, which $GH_PULLS_FAIL refuses, and the release's notes, kept.
# The descriptions come back as GitHub's API gives them, more than the
# title and body the step asks --jq for.
cat > "$work/bin/gh" <<'SH'
#!/bin/bash
case "$1 $2" in
  "api repos/o/r/pulls/"*)
    [ -z "${GH_PULLS_FAIL:-}" ] || { echo 'HTTP 403: Resource not accessible by integration' >&2; exit 1; }
    n=${2##*/}
    printf '{"title": "PR %s", "body": "How: tap %s."}\n' "$n" "$n" ;;
  "release edit")
    [ "$3" = "$TAG" ] || { echo "stub gh: edits $3, not $TAG" >&2; exit 1; }
    cp "${@: -1}" "$RUNNER_TEMP/release-body" ;;
  *) echo "stub gh: unexpected $*" >&2; exit 1 ;;
esac
SH
chmod +x "$work/bin/gh"

# notes <what> <tag> <list as JSON, or '' for none> <subjects wanted> <subjects not wanted>
#       [<pull requests wanted, as title=feature ...>]
# Subjects are of commits the model is handed outside a pull request; with
# a fifth argument, the pull requests it is handed are exactly those.
notes() {
  export R2_LIST=$work/releases.json RUNNER_TEMP=$work/run
  rm -rf "$RUNNER_TEMP" "$R2_LIST"; mkdir -p "$RUNNER_TEMP"
  [ -z "$3" ] || printf '%s' "$3" > "$R2_LIST"
  # The model stands in as a copy of what it would have been handed, and
  # writes a release body of its own.
  mkdir -p tool
  printf '%s\n' 'import shutil, sys' 'a = sys.argv' \
    'shutil.copy(a[a.index("--changes") + 1], a[-1] + ".changes")' \
    'shutil.copy(a[a.index("--prs") + 1], a[-1] + ".prs")' \
    'open(a[a.index("--body") + 1], "w").write("the notes\n")' > tool/release_notes.py
  local name=${2#v}
  log=$(PATH=$work/bin:$PATH TAG=$2 NAME=$name BUILD=1 GITHUB_REPOSITORY=o/r GH_TOKEN=x \
    OPENROUTER_API_KEY=x AWS_ACCESS_KEY_ID=x AWS_SECRET_ACCESS_KEY=x R2_ENDPOINT=x R2_BUCKET=b \
    $step_shell "$work/notes.sh" 2>&1); code=$?
  rm -rf tool
  got=$(cat "$RUNNER_TEMP/releases.json.changes" 2>/dev/null)
  local bad=""
  for s in $4; do grep -qx "\* $s" <<< "$got" || bad="$bad missing $s;"; done
  for s in $5; do grep -qx "\* $s" <<< "$got" && bad="$bad has $s;"; done
  if [ $# -ge 6 ]; then
    prs=$(jq -r '"\(.title)=\(.feature)"' "$RUNNER_TEMP/releases.json.prs" 2>/dev/null | tr '\n' ' ')
    [ "$prs" = "$6" ] || bad="$bad pull requests '$prs', not '$6';"
  fi
  [ "$(cat "$RUNNER_TEMP/release-body" 2>/dev/null)" = "the notes" ] ||
    bad="$bad the release's notes were not written;"
  if [ $code -eq 0 ] && [ -z "$bad" ]; then pass "$1"
  else fail "$1" "exit $code;$bad $(tail -n 1 <<< "$log")"; fi
}

repo
app '' a1; git tag -a v1.0.68 -m 'Jeansh 1.0.68, build 69'
app '' b1; git tag -a v1.0.69-rc.1 -m 'Jeansh 1.0.69, build 70'
app '' b2; git tag -a v1.0.69 -m 'Jeansh 1.0.69, build 70'
app '' c1; git tag -a v1.0.70 -m 'Jeansh 1.0.70, build 71'
docs; app '' d1; git tag -a v1.0.71 -m 'Jeansh 1.0.71, build 72'

notes "the notes cover the commits since the last release with notes" \
  v1.0.69 '[{"version":"1.0.68"},{"version":"1.0.67"}]' "b1 b2" "a1 c1"

notes "a failed candidate before the release does not cut them short" \
  v1.0.69 '[]' "b1 b2" "a1"

notes "a release whose build went red has its changes in the next one's notes" \
  v1.0.70 '[{"version":"1.0.68"},{"version":"1.0.67"}]' "b1 b2 c1" "a1"

notes "notes written again for the same release cover the same commits" \
  v1.0.70 '[{"version":"1.0.70"},{"version":"1.0.68"}]' "b1 b2 c1" "a1"

notes "a tag released again by hand counts from the release before it" \
  v1.0.69 '[{"version":"1.0.71"},{"version":"1.0.70"}]' "b1 b2" "a1 c1 d1"

notes "with no list yet, from the release before" \
  v1.0.71 '' "d1" "c1"

notes "a listed version with no tag falls back to the release before" \
  v1.0.71 '[{"version":"9.9.9"}]' "d1" "c1"

# pr <number, or '' for a merge of no pull request> <branch> <title> <commit>...
# A commit given as name:feature carries Release: feature; one given as - is
# a docs change.
pr() {
  local number=$1 branch=$2 title=$3; shift 3
  git checkout -qb "$branch"
  for c in "$@"; do
    case $c in
      -) docs ;;
      *:feature) app 'Release: feature' "${c%:feature}" ;;
      *) app '' "$c" ;;
    esac
  done
  git checkout -q main
  if [ -n "$number" ]; then
    git merge -q --no-ff "$branch" -m "Merge pull request #$number from o/$branch" -m "$title"
  else
    git merge -q --no-ff "$branch" -m "Merge branch '$branch'"
  fi
}
pr 7 feat "Folder download" p1:feature p2
pr 8 fix "A fix" q1
pr 9 readme "Docs" -
pr '' other "" r1
app '' e1
git tag -a v1.0.72 -m 'Jeansh 1.0.72, build 73'

notes "each pull request goes in with its description, a feature marked" \
  v1.0.72 '[{"version":"1.0.71"}]' "e1 r1" "d1 p1 p2 q1" "PR 7=true PR 8=false "

GH_PULLS_FAIL=1 notes "a pull request GitHub will not describe goes in as its commits" \
  v1.0.72 '[{"version":"1.0.71"}]' "e1 r1" "d1" "Folder download=true A fix=false "
fallback=$(jq -r 'select(.title == "Folder download") | .body' "$RUNNER_TEMP/releases.json.prs")
if grep -qx '\* p1' <<< "$fallback" && grep -qx '\* p2' <<< "$fallback"; then
  pass "its commits stand in for its description"
else
  fail "its commits stand in for its description" "body: $fallback"
fi

## release.yml's feed #######################################################

# R2's desktop/, as the feed step reads it: each target's SHA256SUMS, and an
# object's size by its key. Anything not in $FIXTURES is a 404, as R2 says it.
mkdir -p "$work/feedbin"
cat > "$work/feedbin/aws" <<'SH'
#!/bin/bash
args=("$@")
case " $* " in
  *" s3 cp "*) src=${args[${#args[@]}-2]}; cp "$FIXTURES/${src#*/desktop/}" "${args[${#args[@]}-1]}" ;;
  *" head-object "*)
    for i in "${!args[@]}"; do [ "${args[$i]}" = --key ] && key=${args[$((i+1))]}; done
    [ -f "$FIXTURES/${key#desktop/}" ] || { echo 'An error occurred (404) when calling the HeadObject operation: Not Found' >&2; exit 254; }
    echo $(($(wc -c < "$FIXTURES/${key#desktop/}"))) ;;
  *) echo "stub aws: unexpected $*" >&2; exit 1 ;;
esac
SH
chmod +x "$work/feedbin/aws"
# The latest release's latest.json, $BEFORE: the one gh call the step makes.
cat > "$work/feedbin/gh" <<'SH'
#!/bin/bash
[ "$1 $2 $3 $5 $6" = "release download --repo --pattern latest.json" ] ||
  { echo "stub gh: unexpected $*" >&2; exit 1; }
[ -f "${BEFORE:-}" ] || { echo 'release not found' >&2; exit 1; }
while [ "$1" != --dir ]; do shift; done
mkdir -p "$2" && cp "$BEFORE" "$2/latest.json"
SH
chmod +x "$work/feedbin/gh"

# One release in R2 as the release builds leave it: Linux and macOS write
# SHA256SUMS in text mode, and Windows' Git Bash in binary mode, "<hash> *<name>".
# put <target> <label> is one target's build, replacing what it had.
export FIXTURES=$work/r2
put() {
  local d=$FIXTURES/$1 mode=--text
  rm -rf "$d"; mkdir -p "$d"
  case $1 in
    linux)   printf 'linux' > "$d/Jeansh-$2-linux-x64.tar.gz" ;;
    windows) printf 'windows!' > "$d/Jeansh-$2-windows-x64.zip"; mode=--binary ;;
    macos)   printf 'mac zip' > "$d/Jeansh-$2-macos.zip"
             printf 'mac dmg!!' > "$d/Jeansh-$2-macos.dmg" ;;
  esac
  (cd "$d" && sha256sum $mode -- * > SHA256SUMS)
}
builds() { put linux "$1"; put windows "$1"; put macos "$1"; }

# feed <label> [targets, all three if none] -> runs the step for that release,
# the latest release's feed being $BEFORE; $feed_out is latest.json
feed() {
  export RUNNER_TEMP=$work/feedrun; rm -rf "$RUNNER_TEMP"; mkdir -p "$RUNNER_TEMP"
  feed_log=$(PATH=$work/feedbin:$PATH NAME=${1%+*} BUILD=${1#*+} LABEL=$1 \
    DESKTOP_TARGETS=${2:-linux windows macos} GH_TOKEN=x GITHUB_REPOSITORY=o/r \
    AWS_ACCESS_KEY_ID=x AWS_SECRET_ACCESS_KEY=x R2_ENDPOINT=x R2_BUCKET=b \
    $step_shell "$work/feed.sh" 2>&1); feed_code=$?
  feed_out=$(cat "$RUNNER_TEMP/latest.json" 2>/dev/null)
}

builds 1.0.73+77
feed 1.0.73+77
want() { # want <target> <file>
  local f=$FIXTURES/$1/$2
  jq -e --arg t "$1" --arg p "desktop/$1/$2" --arg s "$(sha256sum < "$f" | cut -c1-64)" \
    --argjson z "$(($(wc -c < "$f")))" \
    '.platforms[$t] == {path: $p, size: $z, sha256: $s}' <<< "$feed_out" > /dev/null
}
if [ $feed_code -eq 0 ] && want linux Jeansh-1.0.73+77-linux-x64.tar.gz &&
   want windows Jeansh-1.0.73+77-windows-x64.zip && want macos Jeansh-1.0.73+77-macos.zip &&
   jq -e '.version == "1.0.73" and .build == 77 and (has("older") | not)' <<< "$feed_out" > /dev/null; then
  pass "the feed reads every build, Windows' binary-mode SHA256SUMS too"
else
  fail "the feed reads every build, Windows' binary-mode SHA256SUMS too" "exit $feed_code: $(tail -n 2 <<< "$feed_log") $feed_out"
fi

builds 1.0.72+76
feed 1.0.73+77
if [ $feed_code -ne 0 ] && grep -q "not this release's 1.0.73+77" <<< "$feed_log"; then
  pass "a feed whose builds in R2 are not this release's is refused"
else
  fail "a feed whose builds in R2 are not this release's is refused" "exit $feed_code: $(tail -n 1 <<< "$feed_log")"
fi

builds 1.0.73+77
rm "$FIXTURES/windows/Jeansh-1.0.73+77-windows-x64.zip"
feed 1.0.73+77
if [ $feed_code -ne 0 ] && grep -q "names Jeansh-1.0.73+77-windows-x64.zip for windows, and R2 has no such object" <<< "$feed_log"; then
  pass "a build SHA256SUMS names but R2 does not hold is named in the error"
else
  fail "a build SHA256SUMS names but R2 does not hold is named in the error" "exit $feed_code: $(tail -n 1 <<< "$feed_log")"
fi

## release.yml's DESKTOP_TARGETS ############################################

# The switch as it is: Wren 2.0 is built for macOS only. Turning a platform on
# changes this line with it.
mkdir -p "$work/v" && echo 'version: 2.0.0+200' > "$work/v/pubspec.yaml"
: > "$work/out"
log=$(cd "$work/v" && DESKTOP_TARGETS=$(cat "$work/targets") TAG= \
  GITHUB_OUTPUT=$work/out $step_shell "$work/release_version.sh" 2>&1)
if grep -qx 'targets=\["macos"\]' "$work/out" &&
   grep -qF "{'target': '\${{ fromJSON(needs.version.outputs.targets) }}'}" "$work/matrix"; then
  pass "a release builds macOS only, one desktop job for each of DESKTOP_TARGETS"
else
  fail "a release builds macOS only, one desktop job for each of DESKTOP_TARGETS" \
    "$(cat "$work/out") $(cat "$work/matrix") $log"
fi

# A dry run of 2.0's feed, after a 1.x release of all three. The file it must
# write is the one test/update_mac_only_feed_test.dart hands the updater.
fixture=$root/test/fixtures/update/latest_mac_only.json
feed_is() { # feed_is <what> <jq filter that must hold of $feed_out>
  if [ $feed_code -eq 0 ] && jq -e --slurpfile f "$fixture" --slurpfile b "$work/1x.json" \
       "$2" <<< "$feed_out" > /dev/null; then pass "$1"
  else fail "$1" "exit $feed_code: $(tail -n 2 <<< "$feed_log") $feed_out"; fi
}
feed_fails() { # feed_fails <what> <what the log says>
  if [ $feed_code -ne 0 ] && grep -q "$2" <<< "$feed_log"; then pass "$1"
  else fail "$1" "exit $feed_code: $(tail -n 2 <<< "$feed_log") $feed_out"; fi
}
builds 1.0.178+182
feed 1.0.178+182
echo "$feed_out" > "$work/1x.json"
put macos 2.0.0+200

BEFORE=$work/1x.json feed 2.0.0+200 macos
echo "$feed_out" > "$work/2.json"
feed_is "2.0's feed offers macOS only, and keeps the 1.x builds under older" '. == $f[0]'
BEFORE=$work/2.json feed 2.0.0+200 macos
feed_is "released again, the feed is the same" '. == $f[0]'

put windows 2.0.0+200
BEFORE=$work/2.json feed 2.0.0+200 'macos windows'
echo "$feed_out" > "$work/2w.json"
feed_is "a platform turned on is back under platforms, the other stays under older" \
  '(.platforms | keys) == ["macos", "windows"] and (.platforms.windows.path | contains("2.0.0+200")) and
   .older == ($f[0].older | del(.platforms.windows))'
BEFORE=$work/2w.json feed 2.0.0+200 macos
feed_fails "a platform turned off again is refused rather than kept at another's version" \
  "no windows build to keep"

put linux 2.0.0+200
BEFORE=$work/2.json feed 2.0.0+200 'linux windows macos'
feed_is "with every platform on, the feed is as it was: no older" \
  '(.platforms | keys) == ["linux", "macos", "windows"] and (has("older") | not)'

builds 1.0.178+182; put macos 2.0.0+200
BEFORE= feed 2.0.0+200 macos
feed_fails "no feed to keep the others from stops the release" "could not read the latest release's latest.json"
rm "$FIXTURES/linux/Jeansh-1.0.178+182-linux-x64.tar.gz"
BEFORE=$work/1x.json feed 2.0.0+200 macos
feed_fails "a kept build that is gone from R2 stops the release" "linux build the feed keeps.*is not in R2"

## tag.yml's issue, and promote closing it ##################################

# gh, as far as those steps use it: `issue list` answers with $GH_ISSUES, and
# everything else is written down rather than done.
cat > "$work/bin/gh" <<'SH'
#!/bin/bash
case "$1 $2" in
  "issue list") printf '%s' "$GH_ISSUES" ;;
  "issue create"|"issue comment"|"issue close")
    out="$1 $2"; shift 2
    while [ $# -gt 0 ]; do
      case $1 in --repo) shift 2 ;; --title) out="$out title=[$2]"; shift 2 ;;
        --body|--comment) shift 2 ;; *) out="$out $1"; shift ;; esac
    done
    echo "$out" >> "$GH_LOG" ;;
  *) echo "stub gh: unexpected $*" >&2; exit 1 ;;
esac
SH
chmod +x "$work/bin/gh"

# gh_step <what> <script> <open issues as JSON> <the one call it should make, or ''>
gh_step() {
  export GH_LOG=$work/gh.log GH_ISSUES=$3; : > "$GH_LOG"
  log=$(PATH=$work/bin:$PATH GH_TOKEN=x GITHUB_REPOSITORY=o/r GITHUB_SHA=abc TAG=v1.0.73 \
    RC=v1.0.73-rc.2 LABEL=1.0.73+74 RUN=https://run $step_shell "$work/$2" 2>&1); code=$?
  got=$(cat "$GH_LOG")
  if [ $code -eq 0 ] && [ "$got" = "$4" ]; then pass "$1"
  else fail "$1" "want [${4}], got [${got}] (exit $code): $(tail -n 1 <<< "$log")"; fi
}

title='v1.0.73 did not pass its end-to-end tests'
gh_step "a failed candidate with no issue for its release opens one" \
  issue.sh '[]' "issue create title=[$title]"
gh_step "a later failed candidate of the same release adds to its issue" \
  issue.sh "[{\"number\":5,\"title\":\"$title\"}]" "issue comment 5"
gh_step "another release's issue is not the one" \
  issue.sh '[{"number":4,"title":"v1.0.72 did not pass its end-to-end tests"}]' "issue create title=[$title]"
gh_step "promoting closes the release's issue" \
  close.sh "[{\"number\":4,\"title\":\"v1.0.72 did not pass its end-to-end tests\"},{\"number\":5,\"title\":\"$title\"}]" "issue close 5"
gh_step "promoting with no issue closes nothing" \
  close.sh '[]' ""

## rc.yml ###################################################################

# What must be true of the file whatever its steps say: it starts from an rc/
# branch and nothing else, only its publishing job may write, after both
# builds, and nothing in it reaches a store, R2, v1's latest.json or the
# website.
rc_bad=$(python3 - "$root/.github/workflows/rc.yml" <<'PY'
import re, sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
on = doc.get('on', doc.get(True))   # YAML 1.1 reads on: as True
if on != {'push': {'branches': ['rc/**']}}:
    print(f'it is started by {on}')
if doc.get('permissions') != {'contents': 'read'}:
    print(f"the workflow's permissions are {doc.get('permissions')}")
jobs = doc['jobs']
for name, job in jobs.items():
    perms = job.get('permissions')
    if name == 'publish':
        if perms != {'contents': 'write'}:
            print(f'publish may {perms}')
    elif perms is not None:
        print(f'{name} has permissions of its own: {perms}')
    if 'environment' in job:
        print(f'{name} is in an environment, so it can reach its secrets')
    if 'uses' in job or 'secrets' in job:
        print(f'{name} calls another workflow')
if not {'mac', 'agent'} <= set(jobs['publish'].get('needs', [])):
    print('publish does not wait for both builds')
# Comments out: a step may well say what it keeps away from.
for job in jobs.values():
    for s in job.get('steps', []):
        if 'run' in s:
            s['run'] = '\n'.join(l for l in s['run'].splitlines() if not l.lstrip().startswith('#'))
text = yaml.safe_dump(doc)
for word in ('secrets.', 'vars.', 'aws ', 's3://', 'R2_', 'release.sh',
             'release.yml', 'tag.yml', 'play', 'PLAY_', 'releases.json', 'release_notes',
             'JEANSH_SENTRY_DSN', 'build_apple.sh'):
    if word in text:
        print(f'it names {word}')
if re.search(r'(?<!rc-)latest\.json', text):
    print('it names v1 latest.json')
PY
) || rc_bad='could not read rc.yml'
if [ -z "$rc_bad" ]; then
  pass "rc.yml starts from rc/ branches, writes in publish alone, reaches no R2, store or v1 feed"
else
  fail "rc.yml starts from rc/ branches, writes in publish alone, reaches no R2, store or v1 feed" "$rc_bad"
fi

# The tags rc.yml reads, on a "server" of this machine's own.
git init -q --bare -b main "$work/server/o/r"
git clone -q "$work/server/o/r" "$work/seed" 2>/dev/null
( cd "$work/seed" &&
  git -c user.name=CI -c user.email=ci@invalid -c commit.gpgsign=false commit -q --allow-empty -m one &&
  git -c user.name=CI -c user.email=ci@invalid -c tag.gpgsign=false tag -a v2.0.0-rc.2 -m two &&
  git -c tag.gpgsign=false tag v2.0.0-rc.10 &&
  git push -q origin HEAD:main --tags )

# rc_version <what> <branch> <the name it should give, or '' to be refused> [repository]
rc_version() {
  : > "$work/rc.out"
  log=$(BRANCH=$2 GITHUB_SERVER_URL=$work/server GITHUB_REPOSITORY=${4:-o/r} \
    GITHUB_OUTPUT=$work/rc.out $step_shell "$work/rc_version.sh" 2>&1); code=$?
  got=$(sed -n 's/^name=//p' "$work/rc.out")
  # Refused is a failed step; given is a passed one.
  if [ "$got" = "$3" ] && [ $((code == 0)) = $((${#3} > 0)) ]; then
    pass "$1"
  else
    fail "$1" "want [$3], got [$got] (exit $code): $(tail -n 1 <<< "$log")"
  fi
}

rc_version "an rc branch gives its version" rc/2.0.0-rc.1 2.0.0-rc.1
rc_version "a two-digit rc and patch too" rc/2.10.12-rc.11 2.10.12-rc.11
for bad in rc/2.0.0 rc/2.0.0-rc.0 rc/2.0.0-rc.01 rc/02.0.0-rc.1 rc/2.0-rc.1 \
  rc/v2.0.0-rc.1 rc/2.0.0-beta.1 rc/2.0.0-rc.1-again rc/x/2.0.0-rc.1 main \
  'rc/2.0.0-rc.1$(id)'; do
  rc_version "branch $bad is refused" "$bad" ""
done
rc_version "a version whose tag exists is refused" rc/2.0.0-rc.2 ""
rc_version "a lightweight tag counts too" rc/2.0.0-rc.10 ""
rc_version "tags that cannot be read refuse, rather than pass" rc/2.0.0-rc.1 "" o/nowhere

# The Mac app, with stand-ins for Flutter and Apple's tools, in a copy of
# what the step changes.
mkdir -p "$work/macbin"
cat > "$work/macbin/flutter" <<'SH'
#!/bin/bash
printf '%s\n' "flutter $*" >> "$RC_LOG"
name=$(sed -n 's/^PRODUCT_NAME = //p' macos/Runner/Configs/AppInfo.xcconfig)
app="build/macos/Build/Products/Release/$name.app/Contents"
mkdir -p "$app/MacOS"; : > "$app/MacOS/Jeansh"; : > "$app/Info.plist"
SH
cat > "$work/macbin/lipo" <<'SH'
#!/bin/bash
echo "$RC_ARCHS"
SH
cat > "$work/macbin/ditto" <<'SH'
#!/bin/bash
echo "the app" > "${@: -1}"
SH
for tool in plutil codesign; do
  printf '#!/bin/bash\necho "%s $*" >> "$RC_LOG"\n' "$tool" > "$work/macbin/$tool"
done
chmod +x "$work/macbin"/*

# rc_mac <archs> [xcconfig to start from]
rc_mac() {
  rm -rf "$work/mac"; mkdir -p "$work/mac/macos/Runner/Configs"
  cp "${2:-$root/macos/Runner/Configs/AppInfo.xcconfig}" "$work/mac/macos/Runner/Configs/AppInfo.xcconfig"
  : > "$work/rc.log"
  log=$(cd "$work/mac" && PATH=$work/macbin:$PATH RC_LOG=$work/rc.log RC_ARCHS=$1 \
    NAME=2.0.0-rc.1 GITHUB_RUN_NUMBER=7 $step_shell "$work/rc_mac.sh" 2>&1); code=$?
}

rc_mac 'x86_64 arm64'
config=$work/mac/macos/Runner/Configs/AppInfo.xcconfig
built=$(grep '^flutter ' "$work/rc.log")
want='flutter build macos --release --build-name 2.0.0 --build-number 7 --dart-define JEANSH_VERSION=2.0.0-rc.1+7 --dart-define JEANSH_UPDATE_HOST=https://github.com/triasbrata/wren/releases/download --dart-define MACOS_KEYCHAIN_SERVICE=dev.triasbrata.sshbox.rc'
if [ $code -eq 0 ] && [ "$built" = "$want" ]; then
  pass "the candidate is built with its version, public RC update host, and a keychain service of its own"
else
  fail "the candidate is built with its version, public RC update host, and a keychain service of its own" \
    "exit $code: $built $(tail -n 1 <<< "$log")"
fi
if grep -qx 'PRODUCT_NAME = Wren RC' "$config" &&
   grep -qx 'PRODUCT_BUNDLE_IDENTIFIER = dev.triasbrata.sshbox.rc' "$config" &&
   grep -qx 'EXECUTABLE_NAME = Jeansh' "$config"; then
  pass "it is Wren RC under its own bundle id"
else
  fail "it is Wren RC under its own bundle id" "$(grep -v '^//' "$config")"
fi
signed='plutil -replace CFBundleShortVersionString -string 2.0.0-rc.1 build/macos/Build/Products/Release/Wren RC.app/Contents/Info.plist
codesign --force --sign - --entitlements macos/Runner/Release.entitlements build/macos/Build/Products/Release/Wren RC.app
codesign --verify --deep --strict build/macos/Build/Products/Release/Wren RC.app'
if [ "$(grep -v '^flutter ' "$work/rc.log")" = "$signed" ]; then
  pass "the plist says the rc, then it is signed and the signature checked"
else
  fail "the plist says the rc, then it is signed and the signature checked" "$(cat "$work/rc.log")"
fi
zip=Wren-RC-2.0.0-rc.1-macos.zip
if (cd "$work/mac/dist/rc" && shasum -a 256 -c "$zip.sha256") > /dev/null 2>&1; then
  pass "the zip is there with its SHA-256"
else
  fail "the zip is there with its SHA-256" "$(ls "$work/mac/dist/rc" 2>&1)"
fi
rc_mac arm64
if [ $code -ne 0 ] && [ ! -e "$work/mac/dist/rc/$zip" ]; then
  pass "a build with no Intel half is not packaged"
else
  fail "a build with no Intel half is not packaged" "exit $code"
fi
grep -v '^PRODUCT_BUNDLE_IDENTIFIER' "$root/macos/Runner/Configs/AppInfo.xcconfig" > "$work/noid.xcconfig"
rc_mac 'x86_64 arm64' "$work/noid.xcconfig"
if [ $code -ne 0 ] && [ ! -s "$work/rc.log" ]; then
  pass "a config that will not take the candidate's id stops before the build"
else
  fail "a config that will not take the candidate's id stops before the build" "exit $code"
fi

# The helpers, from a stand-in for tools/build_agent.sh.
rm -rf "$work/agent"; mkdir -p "$work/agent/tools" "$work/agent/agent"
echo "the licences" > "$work/agent/agent/THIRD_PARTY_NOTICES.md"
cat > "$work/agent/tools/build_agent.sh" <<'SH'
#!/bin/bash
for t in linux-amd64 linux-arm64 darwin-arm64 darwin-amd64 windows-amd64 windows-arm64; do
  exe=; case $t in windows-*) exe=.exe ;; esac
  mkdir -p "build/agent/$t"; echo "$t $JEANSH_AGENT_VERSION" > "build/agent/$t/jeansh-agent$exe"
done
SH
chmod +x "$work/agent/tools/build_agent.sh"
log=$(cd "$work/agent" && JEANSH_AGENT_VERSION=2.0.0-rc.1 $step_shell "$work/rc_agent.sh" 2>&1); code=$?
if [ $code -eq 0 ] && [ "$(wc -l < "$work/agent/dist/agent/jeansh-agent.SHA256SUMS" | tr -d ' ')" = 6 ] &&
   grep -q '2.0.0-rc.1' "$work/agent/dist/agent/jeansh-agent-windows-arm64.exe" &&
   cmp -s "$work/agent/agent/THIRD_PARTY_NOTICES.md" "$work/agent/dist/agent/THIRD_PARTY_NOTICES.md" &&
   (cd "$work/agent/dist/agent" && sha256sum -c jeansh-agent.SHA256SUMS) > /dev/null 2>&1; then
  pass "six helpers with the version stamped, their sums and their licences"
else
  fail "six helpers with the version stamped, their sums and their licences" "exit $code: $(tail -n 2 <<< "$log")"
fi

# gh, as far as publishing uses it: each release tag is a folder under $RC_RELEASE.
mkdir -p "$work/rcbin"
cat > "$work/rcbin/gh" <<'SH'
#!/bin/bash
echo "gh $*" >> "$RC_LOG"
verb="$1 $2"; tag=$3; shift 3
rel="$RC_RELEASE/$tag"
case $verb in
  "release view") [ -d "$rel" ] ;;
  "release create") mkdir -p "$rel" ;;
  "release upload")
    for f; do case $f in --*) break ;; esac; cp "$f" "$rel/"; done
    if [ -n "${RC_CORRUPT:-}" ] && [ -f "$rel/$RC_CORRUPT" ]; then
      echo damage >> "$rel/$RC_CORRUPT"
    fi ;;
  "release download")
    pattern=
    while [ $# -gt 0 ]; do
      case $1 in
        --dir) dir=$2; shift ;;
        --pattern) pattern=$2; shift ;;
      esac
      shift
    done
    if [ -n "$pattern" ]; then
      cp "$rel"/$pattern "$dir/"
    else
      cp "$rel"/* "$dir/"
    fi ;;
  *) echo "stub gh: unexpected $verb $*" >&2; exit 1 ;;
esac
SH
chmod +x "$work/rcbin/gh"

# rc_publish -> runs the step on the helpers just built
rc_publish() {
  rm -rf "$work/agent/check" "$work/agent/check-feed" "$work/agent/dist/mac/rc-latest.json"
  : > "$work/rc.log"
  log=$(cd "$work/agent" && PATH=$work/rcbin:$PATH RC_LOG=$work/rc.log RC_RELEASE=$work/release \
    GH_TOKEN=x GITHUB_REPOSITORY=o/r GITHUB_SHA=abc GITHUB_RUN_NUMBER=7 NAME=2.0.0-rc.1 \
    $step_shell "$work/rc_publish.sh" 2>&1); code=$?
}

# The Mac artifact, as the mac job leaves it.
mkdir -p "$work/agent/dist/mac"
echo app > "$work/agent/dist/mac/Wren-RC-2.0.0-rc.1-macos.zip"
(cd "$work/agent/dist/mac" && shasum -a 256 Wren-RC-2.0.0-rc.1-macos.zip > Wren-RC-2.0.0-rc.1-macos.zip.sha256)

rm -rf "$work/release"; rc_publish
made_ver=$(grep '^gh release create v2\.0\.0-rc\.1 ' "$work/rc.log")
made_feed=$(grep '^gh release create v2-rc-latest ' "$work/rc.log")
case $made_ver in
  "gh release create v2.0.0-rc.1 --repo o/r --target abc --prerelease --latest=false "*) ok_ver=1 ;;
  *) ok_ver= ;;
esac
case $made_feed in
  "gh release create v2-rc-latest --repo o/r --target abc --prerelease --latest=false "*) ok_feed=1 ;;
  *) ok_feed= ;;
esac
feed_file="$work/release/v2-rc-latest/rc-latest.json"
if [ $code -eq 0 ] && [ -n "$ok_ver" ] && [ -n "$ok_feed" ] &&
   [ "$(ls "$work/release/v2.0.0-rc.1" | wc -l | tr -d ' ')" = 10 ] &&
   [ -f "$work/release/v2.0.0-rc.1/THIRD_PARTY_NOTICES.md" ] &&
   cmp -s "$work/agent/dist/mac/Wren-RC-2.0.0-rc.1-macos.zip" "$work/release/v2.0.0-rc.1/Wren-RC-2.0.0-rc.1-macos.zip" &&
   [ -f "$work/release/v2.0.0-rc.1/Wren-RC-2.0.0-rc.1-macos.zip.sha256" ] &&
   [ -f "$feed_file" ] &&
   [ "$(jq -r .version "$feed_file")" = "2.0.0-rc.1" ] &&
   [ "$(jq -r .build "$feed_file")" = "7" ] &&
   [ "$(jq -r .platforms.macos.path "$feed_file")" = "v2.0.0-rc.1/Wren-RC-2.0.0-rc.1-macos.zip" ]; then
  pass "the tag and v2-rc-latest get prereleases that are never latest, with the helpers, Mac zip, and rc-latest.json"
else
  fail "the tag and v2-rc-latest get prereleases that are never latest, with the helpers, Mac zip, and rc-latest.json" "exit $code: $made_ver / $made_feed $(tail -n 2 <<< "$log")"
fi
rc_publish
if [ $code -eq 0 ] && ! grep -q '^gh release create' "$work/rc.log"; then
  pass "a publish run again keeps the releases it made"
else
  fail "a publish run again keeps the releases it made" "exit $code: $(tail -n 2 <<< "$log")"
fi
for damaged in jeansh-agent-linux-arm64 jeansh-agent.SHA256SUMS Wren-RC-2.0.0-rc.1-macos.zip Wren-RC-2.0.0-rc.1-macos.zip.sha256 rc-latest.json; do
  rm -rf "$work/release"; RC_CORRUPT=$damaged; export RC_CORRUPT; rc_publish; unset RC_CORRUPT
  if [ $code -ne 0 ]; then pass "a damaged $damaged on the release fails the run"
  else fail "a damaged $damaged on the release fails the run" "exit 0"; fi
done
mv "$work/agent/dist/mac" "$work/agent/mac.aside"; rm -rf "$work/release"; rc_publish
mv "$work/agent/mac.aside" "$work/agent/dist/mac"
if [ $code -ne 0 ]; then pass "a run without the Mac zip fails"
else fail "a run without the Mac zip fails" "exit 0"; fi

[ $fails -eq 0 ] && echo "all passed" || echo "$fails failed"
exit $fails
