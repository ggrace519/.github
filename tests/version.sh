#!/usr/bin/env bash
# Tests for the `run:` scripts of version.yml and release.yml. The scripts are cut
# out of the workflow files and run against throwaway git repositories; `gh` is
# replaced by tests/bin/gh, which turns the roll-up commit, its branch and its pull
# request into real local state.
# Usage: bash tests/version.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$(mktemp -d)
trap 'rm -rf "$S"' EXIT
# Both workflows end with their `run: |` step, indented ten spaces.
for wf in version release; do
  awk 'found { sub(/^          /, ""); print } /^        run: \|$/ { found = 1 }' \
    "$ROOT/.github/workflows/$wf.yml" > "$S/$wf.sh"
  [ -s "$S/$wf.sh" ] || { echo "could not extract the run script of $wf.yml" >&2; exit 2; }
done
export PATH="$ROOT/tests/bin:$PATH" GIT_CONFIG_COUNT=3 \
  GIT_CONFIG_KEY_0=commit.gpgsign GIT_CONFIG_VALUE_0=false \
  GIT_CONFIG_KEY_1=tag.gpgsign GIT_CONFIG_VALUE_1=false \
  GIT_CONFIG_KEY_2=init.defaultBranch GIT_CONFIG_VALUE_2=main
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
pass=0; failed=0
ok() { pass=$((pass+1)); echo "  ok   $1"; }
no() { failed=$((failed+1)); echo "  FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1: want [$3] got [$2]"; fi; }

# mkrepo <tags...>: main with a released changelog ($RELEASED), tags, integration branch = main.
mkrepo() {
  R=$(mktemp -d "$S/repo.XXXX"); export REMOTE="$R/remote.git"; W="$R/work"
  git init -q --bare "$REMOTE"; git clone -q "$REMOTE" "$W" 2>/dev/null
  printf '%s\n' "$RELEASED" > "$W/CHANGELOG.md"
  git -C "$W" add -A; git -C "$W" commit -qm init
  for t in "$@"; do git -C "$W" tag "$t"; done
  git -C "$W" push -q origin main --tags; git -C "$W" switch -qc develop; git -C "$W" push -q origin develop
}
# new_changelog <text>: record a new changelog on the fixture's integration branch and push.
new_changelog() { printf '%s\n' "$1" > "$W/CHANGELOG.md"; git -C "$W" commit -qam change; git -C "$W" push -q origin develop; }
# roll [VAR=val...]: run the script on the work tree; sets $out_* from GITHUB_OUTPUT.
roll() {
  local o s; o=$(mktemp); s=$(mktemp)
  ( cd "$W" && env GITHUB_OUTPUT="$o" GITHUB_STEP_SUMMARY="$s" GITHUB_REPOSITORY=o/r CHANGELOG=CHANGELOG.md \
      PREFIX=v TARGET_BRANCH=develop BASE_BRANCH=main BUMP=auto DRY_RUN=false TOKEN_SOURCE=GITHUB_TOKEN VERSION_FILES= DEPENDENCY_IGNORE= DEPENDENCY_AUTHORS= \
      "$@" bash "$S/version.sh" ) > "$R/log" 2>&1
  rc=$?
  out_version=$(sed -n 's/^version=//p' "$o"); out_sha=$(sed -n 's/^sha=//p' "$o"); out_pr=$(sed -n 's/^pull-request=//p' "$o"); out_promote=$(sed -n 's/^promote=//p' "$o")
  summary=$(cat "$s")
  git -C "$W" fetch -q --prune origin; git -C "$W" pull -q --ff-only origin develop 2>/dev/null
}
ROLL=chore/roll-changelog
has_ref() { git -C "$REMOTE" rev-parse -q --verify "refs/heads/$1" > /dev/null; }
# cl: the changelog on the roll-up branch.
cl() { git -C "$REMOTE" show "$ROLL:CHANGELOG.md"; }
# pr <jq>: query the stub's pull requests.
pr() { if [ -f "$REMOTE/prs.json" ]; then jq -r "$1" "$REMOTE/prs.json"; else jq -nr "[] | $1"; fi; }
# merge_roll: merge the roll-up pull request into develop with a merge commit, as a person would.
merge_roll() {
  git -C "$W" merge -q --no-ff -m "Merge roll-up" "origin/$ROLL"; git -C "$W" push -q origin develop
  jq --arg h "$ROLL" 'map(if .head == $h and .state == "open" then .state = "merged" else . end)' "$REMOTE/prs.json" > "$R/prs" && mv "$R/prs" "$REMOTE/prs.json"
}
# release_check: release.yml's own validation (dry run) must accept the rolled changelog.
release_check() {
  git -C "$W" checkout -q --detach "origin/$ROLL"
  ( cd "$W" && env GITHUB_OUTPUT=/dev/null GITHUB_STEP_SUMMARY=/dev/null GITHUB_REPOSITORY=o/r CHANGELOG=CHANGELOG.md \
      PREFIX=v MAJOR_TAG=false DRY_RUN=true bash "$S/release.sh" ) > "$R/rlog" 2>&1
  eq "$1: release.yml dry-run accepts it" "$?" 0
  git -C "$W" switch -q develop
}
# A fixed day, for the scripts too: a run that crosses midnight must not change the expected heading.
export today=2020-02-02
date() { echo "$today"; }
export -f date
RELEASED='# Changelog

## [Unreleased]

## [1.1.0] - 2026-11-07

### Added
- old feature'
unrel() { printf '# Changelog\n\n## [Unreleased]\n\n%s\n\n## [1.1.0] - 2026-11-07\n\n### Added\n- old feature\n' "$1"; }

echo "patch roll opens a pull request and leaves develop alone"; mkrepo v1.0.0 v1.1.0
new_changelog "$(unrel $'### Fixed\n- a fix')"; before=$(git -C "$W" rev-parse HEAD)
roll; eq rc "$rc" 0; eq version "$out_version" 1.1.1; eq pull-request "$out_pr" 1; eq promote "$out_promote" false; eq "sha is ref" "$out_sha" "$before"
eq "develop unchanged" "$(git -C "$REMOTE" rev-parse develop)" "$before"
eq "roll-up branch is develop plus one commit" "$(git -C "$REMOTE" rev-parse "$ROLL^")" "$before"
if has_ref "$ROLL-staging"; then no "staging branch deleted"; else ok "staging branch deleted"; fi
eq "file" "$(cl)" "# Changelog

## [Unreleased]

## [1.1.1] - $today

### Fixed
- a fix

## [1.1.0] - 2026-11-07

### Added
- old feature"
eq "commit subject" "$(git -C "$REMOTE" log -1 --format=%s "$ROLL")" "chore(release): roll changelog into 1.1.1"
eq "pull request" "$(pr '.[0] | "\(.head) -> \(.base) \(.state): \(.title)"')" "$ROLL -> develop open: chore(release): roll changelog into 1.1.1"
case $(pr '.[0].body') in *"into **v1.1.1**, a patch bump from v1.1.0."*"- a fix"*) ok "body has the section";; *) no "body: $(pr '.[0].body')";; esac
release_check patch

echo "a second run before the merge updates the same pull request"
roll; eq rc "$rc" 0; eq pull-request "$out_pr" 1; eq "one pull request" "$(pr length)" 1
eq "rebuilt on develop" "$(git -C "$REMOTE" rev-parse "$ROLL^")" "$before"

echo "after the merge there is nothing to roll and the branch is retired"
merge_roll; h=$(git -C "$W" rev-parse HEAD)
roll; eq rc "$rc" 0; eq pull-request "$out_pr" ""; eq promote "$out_promote" true; eq version "$out_version" 1.1.1; eq sha "$out_sha" "$h"
if has_ref "$ROLL"; then no "roll-up branch deleted"; else ok "roll-up branch deleted"; fi
eq "merged pull request not commented" "$(pr '.[0].state + " " + (.[0].comments | length | tostring)')" "merged 0"

echo "re-roll folds into the pending section and raises the version"
new_changelog "$(sed 's/^## \[Unreleased\]$/## [Unreleased]\n\n### Added\n- new thing\n\n### Fixed\n- second fix/' "$W/CHANGELOG.md")"
roll; eq rc "$rc" 0; eq version "$out_version" 1.2.0; eq pull-request "$out_pr" 2
eq "file" "$(cl)" "# Changelog

## [Unreleased]

## [1.2.0] - $today

### Fixed
- a fix
- second fix

### Added
- new thing

## [1.1.0] - 2026-11-07

### Added
- old feature"
release_check re-roll

echo "develop moving under an open roll-up rebuilds it and retitles the pull request"; mkrepo v1.1.0
new_changelog "$(unrel $'### Fixed\n- a fix')"; roll; eq pull-request "$out_pr" 1
new_changelog "$(unrel $'### Added\n- more\n\n### Fixed\n- a fix')"; h=$(git -C "$W" rev-parse HEAD)
roll; eq rc "$rc" 0; eq version "$out_version" 1.2.0; eq pull-request "$out_pr" 1; eq "one pull request" "$(pr length)" 1
eq "rebuilt on the new head" "$(git -C "$REMOTE" rev-parse "$ROLL^")" "$h"
eq title "$(pr '.[0].title')" "chore(release): roll changelog into 1.2.0"
release_check moved-under

echo "a roll made by hand retires the open roll-up"; mkrepo v1.1.0
new_changelog "$(unrel $'### Fixed\n- a fix')"; roll; eq pull-request "$out_pr" 1
new_changelog "$(cl)"; roll; eq rc "$rc" 0; eq pull-request "$out_pr" ""
eq "closed with a comment" "$(pr '.[0].state + " " + (.[0].comments | length | tostring)')" "closed 1"
if has_ref "$ROLL"; then no "roll-up branch deleted"; else ok "roll-up branch deleted"; fi

echo "a staging branch left by a cancelled run is cleaned up"; mkrepo v1.1.0
git -C "$REMOTE" update-ref "refs/heads/$ROLL-staging" "$(git -C "$REMOTE" rev-parse develop)"
roll; eq rc "$rc" 0; eq promote "$out_promote" false
if has_ref "$ROLL-staging"; then no "staging deleted"; else ok "staging deleted"; fi

echo "a branch that cannot be read is not taken for a missing one"; mkrepo v1.1.0
new_changelog "$(unrel $'### Fixed\n- a fix')"; roll; merge_roll; roll STUB_REF_502="$ROLL"; eq rc "$rc" 1
if grep -q "::error::Could not read the branch $ROLL" "$R/log"; then ok "fails loudly"; else no "error: $(cat "$R/log")"; fi
if has_ref "$ROLL"; then ok "branch kept"; else no "branch kept"; fi

echo "a branch write that gets an empty answer is retried once"; mkrepo v1.1.0
new_changelog "$(unrel $'### Fixed\n- a fix')"; roll STUB_WRITE_EMPTY=1; eq rc "$rc" 0; eq pull-request "$out_pr" 1
eq "one pause" "$(cat "$REMOTE/slept" 2> /dev/null)" 1

echo "a branch write that fails twice stops with what failed"; mkrepo v1.1.0
new_changelog "$(unrel $'### Fixed\n- a fix')"; roll STUB_WRITE_EMPTY=2; eq rc "$rc" 1
if grep -q "::error::Creating $ROLL-staging failed: unexpected end of JSON input" "$R/log"; then ok "fails loudly"; else no "error: $(cat "$R/log")"; fi

echo "develop moving during the run leaves the pull request alone"; mkrepo v1.1.0
new_changelog "$(unrel $'### Fixed\n- a fix')"; roll STUB_MOVE=1; eq rc "$rc" 0; eq pull-request "$out_pr" ""; eq promote "$out_promote" false
if has_ref "$ROLL" || has_ref "$ROLL-staging" || [ "$(pr length)" != 0 ]; then no "nothing written"; else ok "nothing written"; fi

echo "a pull request opened by another run in the meantime is adopted"; mkrepo v1.1.0
new_changelog "$(unrel $'### Fixed\n- a fix')"; roll STUB_PR_RACE=1; eq rc "$rc" 0; eq pull-request "$out_pr" 1; eq "one pull request" "$(pr length)" 1

echo "entry merged straight into the pending section re-derives the version"; mkrepo v1.1.0
new_changelog "$(unrel $'### Fixed\n- a fix')"; roll; eq version "$out_version" 1.1.1; merge_roll
new_changelog "$(sed 's/^- a fix$/- a fix\n\n### Added\n- sneaked in/' "$W/CHANGELOG.md")"
roll; eq version "$out_version" 1.2.0; eq pull-request "$out_pr" 2; release_check sneaked

echo "levels"
for c in '### Changed|- x|1.1.1' '### Added|- x|1.2.0' '### Breaking|- x|2.0.0' '### Changed|- BREAKING: x|2.0.0' '### Changed|- **BREAKING** x|2.0.0' '### Changed|- x, see BREAKING notes|1.1.1' '### Added||1.1.1'; do
  IFS='|' read -r h e want <<<"$c"
  [ -n "$e" ] || e=$'\n### Docs\n- x'
  mkrepo v1.1.0; new_changelog "$(unrel "$h"$'\n'"$e")"; roll; eq "$h / ${e//$'\n'/ }" "$out_version" "$want"; release_check "$h"
done
echo "bump override"; mkrepo v1.1.0; new_changelog "$(unrel $'### Fixed\n- x')"; roll BUMP=major; eq "major forced" "$out_version" 2.0.0
mkrepo v1.1.0; new_changelog "$(unrel $'### Fixed\n- x')"; roll BUMP=bogus; eq "bad bump fails" "$rc" 1

echo "never lower: hand-edited pending heading stands"; mkrepo v1.1.0
new_changelog "$(unrel $'### Fixed\n- new')"; new_changelog "$(sed 's/^## \[1.1.0\].*/## [3.0.0] - 2026-01-01\n\n### Changed\n- by hand\n\n&/' "$W/CHANGELOG.md")"
roll; eq version "$out_version" 3.0.0
if cl | grep -q '^- new$' && cl | grep -q '^- by hand$'; then ok "both entries kept"; else no "entries"; fi
release_check never-lower

echo "hand-made pre-release heading is kept"; mkrepo v1.1.0
new_changelog "$(unrel $'### Added\n- new')"; new_changelog "$(sed 's/^## \[1.1.0\].*/## [2.0.0-rc.1] - 2026-01-01\n\n### Changed\n- rc\n\n&/' "$W/CHANGELOG.md")"
roll; eq version "$out_version" 2.0.0-rc.1; release_check prerelease

echo "tagged pre-release is a floor"; mkrepo v1.1.0 v2.0.0-rc.1
new_changelog "$(unrel $'### Fixed\n- x')"; roll; eq version "$out_version" 2.0.0; release_check floor

echo "0.x demotes major; no tags"; RELEASED_SAVE=$RELEASED
RELEASED=$'# Changelog\n\n## [Unreleased]'; mkrepo
new_changelog $'# Changelog\n\n## [Unreleased]\n\n### Breaking\n- x'; roll; eq "no tags, breaking" "$out_version" 0.1.0; release_check notags
mkrepo; new_changelog $'# Changelog\n\n## [Unreleased]\n\n### Fixed\n- x\n\n[Unreleased]: https://example.com/compare'; roll; eq "no tags, fix" "$out_version" 0.0.1
eq "link definition moved to the end" "$(cl | tail -n 1)" "[Unreleased]: https://example.com/compare"; release_check links
RELEASED=$RELEASED_SAVE

echo "untagged section already on the base branch is released, not pending"; mkrepo
new_changelog "$(unrel $'### Fixed\n- x')"; roll; eq version "$out_version" 1.1.1
eq "1.1.0 section intact" "$(cl | grep -c '^## \[1.1.0\] - 2026-11-07$')" 1
eq "old entry stays in 1.1.0" "$(cl | sed -n '/^## \[1.1.0\]/,$p' | grep -c 'old feature')" 1

echo "nothing to roll and the top version released: no promotion"; mkrepo v1.1.0; h=$(git -C "$W" rev-parse HEAD); roll; eq rc "$rc" 0; eq pull-request "$out_pr" ""; eq promote "$out_promote" false; eq sha "$out_sha" "$h"; eq version "$out_version" 1.1.0
roll DRY_RUN=true; eq "dry run never promotes" "$out_promote" false
if has_ref "$ROLL"; then no "no roll-up branch"; else ok "no roll-up branch"; fi
echo "a change with no changelog entry after a release is not promoted"; mkrepo v1.1.0
echo docs > "$W/NOTES.md"; git -C "$W" add NOTES.md; git -C "$W" commit -qm docs; git -C "$W" push -q origin develop
roll; eq rc "$rc" 0; eq promote "$out_promote" false; eq pull-request "$out_pr" ""
if grep -q '::notice::develop has no changelog entries after v1.1.0, so there is nothing to promote' "$R/log"; then ok notice; else no "notice: $(cat "$R/log")"; fi
echo "empty category headings only"; mkrepo v1.1.0; new_changelog "$(unrel $'### Added\n\n### Fixed')"; roll; eq pull-request "$out_pr" ""

echo "dry run"; mkrepo v1.1.0; new_changelog "$(unrel $'### Added\n- x')"; h=$(git -C "$W" rev-parse HEAD)
roll DRY_RUN=true; eq version "$out_version" 1.2.0; eq pull-request "$out_pr" ""; eq "no commit" "$(git -C "$REMOTE" rev-parse develop)" "$h"
if has_ref "$ROLL" || has_ref "$ROLL-staging" || [ "$(pr length)" != 0 ]; then no "no branch, no pull request"; else ok "no branch, no pull request"; fi
case $summary in *"Next release: v1.2.0"*"A minor bump from v1.1.0."*"- x"*) ok summary;; *) no "summary: $summary";; esac

echo "branch moved"; mkrepo v1.1.0; new_changelog "$(unrel $'### Added\n- x')"
git clone -q -b develop "$REMOTE" "$R/other"; git -C "$R/other" commit -q --allow-empty -m later; git -C "$R/other" push -q origin develop
h=$(git -C "$W" rev-parse HEAD); roll; eq rc "$rc" 0; eq pull-request "$out_pr" ""; eq "superseded run does not promote" "$out_promote" false; eq sha "$out_sha" "$h"
if grep -q 'moved on' "$R/log"; then ok notice; else no notice; fi
echo "superseded run with nothing to roll does not promote either"; mkrepo v1.1.0
git clone -q -b develop "$REMOTE" "$R/other"; git -C "$R/other" commit -q --allow-empty -m later; git -C "$R/other" push -q origin develop
roll; eq rc "$rc" 0; eq promote "$out_promote" false
if has_ref "$ROLL"; then no "no roll-up branch"; else ok "no roll-up branch"; fi

echo "refused commit"; mkrepo v1.1.0; new_changelog "$(unrel $'### Added\n- x')"; roll STUB_REFUSE=1; eq rc "$rc" 1
if grep -q '::error::Committing the roll-up' "$R/log"; then ok "error names the fix"; else no "error: $(cat "$R/log")"; fi
if has_ref "$ROLL-staging" || has_ref "$ROLL" || [ "$(pr length)" != 0 ]; then no "nothing left behind"; else ok "nothing left behind"; fi

echo "multi-line entries and loose text"; mkrepo v1.1.0
new_changelog "$(unrel $'Intro line.\n\n### Fixed\n- one\n  continued\n\n  ```sh\n  code\n  ```\n- two')"; roll; eq version "$out_version" 1.1.1
eq "section" "$(cl | sed -n '/^## \[1.1.1\]/,/^## \[1.1.0\]/p' | sed '1d;$d')" $'\nIntro line.\n\n### Fixed\n- one\n  continued\n\n  ```sh\n  code\n  ```\n- two'
release_check multiline

echo "fenced code holding headings stays one entry"; mkrepo v1.1.0
new_changelog "$(unrel $'### Fixed\n- one\n\n```md\n## [9.9.9] - 2020-01-01\n### Added\n[x]: y\n```\n- two')"; roll; eq rc "$rc" 0; eq version "$out_version" 1.1.1
eq "section" "$(cl | sed -n '/^## \[1.1.1\]/,/^## \[1.1.0\]/p' | sed '1d;$d')" $'\n### Fixed\n- one\n\n```md\n## [9.9.9] - 2020-01-01\n### Added\n[x]: y\n```\n- two'
release_check fenced
git -C "$W" checkout -q --detach "origin/$ROLL"
( cd "$W" && env GITHUB_OUTPUT=/dev/null GITHUB_STEP_SUMMARY="$R/notes" GITHUB_REPOSITORY=o/r CHANGELOG=CHANGELOG.md PREFIX=v MAJOR_TAG=false DRY_RUN=true bash "$S/release.sh" ) > /dev/null 2>&1
git -C "$W" switch -q develop
if grep -q '^- two$' "$R/notes" && grep -qF '## [9.9.9]' "$R/notes"; then ok "release notes keep the whole fenced entry"; else no "release notes: $(cat "$R/notes")"; fi

echo "unbracketed version heading is refused"; mkrepo v1.1.0
new_changelog $'# Changelog\n\n## [Unreleased]\n\n### Fixed\n- x\n\n## 1.1.0 - 2026-11-07\n\n- old'; h=$(git -C "$REMOTE" rev-parse develop)
roll; eq rc "$rc" 1; eq "no commit" "$(git -C "$REMOTE" rev-parse develop)" "$h"
if has_ref "$ROLL"; then no "no roll-up branch"; else ok "no roll-up branch"; fi
if grep -q '::error::.*is not a `## \[X.Y.Z\]' "$R/log"; then ok "error names the heading"; else no "error: $(cat "$R/log")"; fi

echo "CRLF changelog keeps CRLF"; mkrepo v1.1.0
printf '%s\n' "$(unrel $'### Fixed\n- x')" | sed 's/$/\r/' > "$W/CHANGELOG.md"; git -C "$W" commit -qam crlf; git -C "$W" push -q origin develop
roll; eq version "$out_version" 1.1.1
eq "every line ends in CRLF" "$(cl | grep -vc $'\r$')" 0
eq "no stray blank lines" "$(cl | tr -d '\r' | sed -n '3,7p')" $'## [Unreleased]\n\n## [1.1.1] - '"$today"$'\n\n### Fixed'

echo "branch head cannot be read"; mkrepo v1.1.0; new_changelog "$(unrel $'### Added\n- x')"; roll STUB_REF_FAIL=1; eq rc "$rc" 1
if grep -q '::error::Could not read the head of develop' "$R/log"; then ok "fails loudly"; else no "error: $(cat "$R/log")"; fi

echo "ref that is not on the branch"; mkrepo v1.1.0; new_changelog "$(unrel $'### Added\n- x')"
git -C "$W" switch -qc side; git -C "$W" commit -q --allow-empty -m side
( cd "$W" && env GITHUB_OUTPUT=/dev/null GITHUB_STEP_SUMMARY=/dev/null GITHUB_REPOSITORY=o/r CHANGELOG=CHANGELOG.md PREFIX=v TARGET_BRANCH=develop BASE_BRANCH=main BUMP=auto DRY_RUN=false TOKEN_SOURCE=GITHUB_TOKEN VERSION_FILES= DEPENDENCY_IGNORE= DEPENDENCY_AUTHORS= bash "$S/version.sh" ) > "$R/log" 2>&1
eq rc "$?" 1
if grep -q '::error::.*is not on develop' "$R/log"; then ok "error names the branch"; else no "error: $(cat "$R/log")"; fi

echo "link definitions: one blank line ahead of them"; RELEASED=$'# Changelog\n\n## [Unreleased]'; mkrepo
new_changelog $'# Changelog\n\n## [Unreleased]\n\n### Fixed\n- x\n\n[Unreleased]: https://example.com/compare'; roll
eq "tail" "$(cl | tail -n 3)" $'- x\n\n[Unreleased]: https://example.com/compare'

# version-files fixtures: TOML with no final newline, YAML with CRLF and single quotes, JSON
# with a nested `version` further down, which is not the one to set, and a uv.lock whose first
# `version` is its format and whose project entry (source ".") comes after a dependency.
VF=$'pyproject.toml\nplugin.yaml manifest.json py/uv.lock'
VF_FILES="pyproject.toml plugin.yaml manifest.json py/uv.lock"
files_note="It also sets the version in \`pyproject.toml\` \`plugin.yaml\` \`manifest.json\` \`py/uv.lock\`."
write_uv_lock() {
  printf 'version = 1\nrevision = 3\n\n[[package]]\nname = "y"\nversion = "9.9.9"\nsource = { registry = "https://pypi.org/simple" }\n\n[[package]]\nname = "x"\nversion = "%s"\nsource = { %s = "." }\ndependencies = [\n    { name = "y" },\n]\n' "$2" "${3:-editable}" > "$1"
}
write_vf() {
  printf '[project]\nname = "x"\nversion = "%s"\ndependencies = ["y"]' "$2" > "$1/pyproject.toml"
  printf "name: x\r\nmanifest_version: 2\r\nversion: '%s'\r\n" "$2" > "$1/plugin.yaml"
  printf '{\n  "name": "x",\n  "version": "%s",\n  "dep": {\n    "version": "9.9.9"\n  }\n}\n' "$2" > "$1/manifest.json"
  mkdir -p "$1/py"; write_uv_lock "$1/py/uv.lock" "$2"
}
# version_files <version>: put the fixture files at <version> on develop.
version_files() { write_vf "$W" "$1"; git -C "$W" add -A; git -C "$W" commit -qm files; git -C "$W" push -q origin develop; }
# same_files <label> <rev> <version>: the files at <rev> are the fixtures at <version>, byte for byte.
same_files() {
  local d f bad=""; d=$(mktemp -d "$R/want.XXXX"); write_vf "$d" "$3"
  for f in $VF_FILES; do
    cmp -s <(git -C "$REMOTE" cat-file blob "$2:$f") "$d/$f" || bad+=" $f"
  done
  eq "$1" "${bad:-none differ}" "none differ"
}

echo "version files are set in the roll-up commit"; mkrepo v1.1.0; version_files 1.1.0
new_changelog "$(unrel $'### Fixed\n- a fix')"; before=$(git -C "$W" rev-parse HEAD)
roll VERSION_FILES="$VF" DRY_RUN=true; eq "dry run rc" "$rc" 0
if has_ref "$ROLL" || [ "$(pr length)" != 0 ]; then no "dry run writes nothing"; else ok "dry run writes nothing"; fi
case $summary in *"$files_note"*) ok "summary names the files";; *) no "summary: $summary";; esac
roll VERSION_FILES="$VF"; eq rc "$rc" 0; eq version "$out_version" 1.1.1
eq "one commit on develop" "$(git -C "$REMOTE" rev-parse "$ROLL^")" "$before"
same_files "files set to 1.1.1, shape kept" "$ROLL" 1.1.1
case $(pr '.[0].body') in *"$files_note"*) ok "body names the files";; *) no "body: $(pr '.[0].body')";; esac
release_check version-files
echo "after the merge the files match and the run promotes"
merge_roll; roll VERSION_FILES="$VF"; eq rc "$rc" 0; eq promote "$out_promote" true
echo "a re-roll moves the files from the pending version"
new_changelog "$(sed 's/^## \[Unreleased\]$/## [Unreleased]\n\n### Added\n- new/' "$W/CHANGELOG.md")"
roll VERSION_FILES="$VF"; eq rc "$rc" 0; eq version "$out_version" 1.2.0; same_files "files set to 1.2.0" "$ROLL" 1.2.0

echo "a virtual project's uv.lock is set too"; mkrepo v1.1.0; version_files 1.1.0
write_uv_lock "$W/uv.lock" 1.1.0 virtual; git -C "$W" add -A; git -C "$W" commit -qm lock; git -C "$W" push -q origin develop
new_changelog "$(unrel $'### Fixed\n- x')"; roll VERSION_FILES=uv.lock; eq rc "$rc" 0
d=$(mktemp -d "$R/want.XXXX"); write_uv_lock "$d/uv.lock" 1.1.1 virtual
if cmp -s <(git -C "$REMOTE" cat-file blob "$ROLL:uv.lock") "$d/uv.lock"; then ok "virtual lock set"; else no "virtual lock: $(git -C "$REMOTE" cat-file blob "$ROLL:uv.lock")"; fi

echo "a file already at the version is left out of the commit"; mkrepo v1.1.0; version_files 1.1.0
sed -i 's/1\.1\.0/1.1.1/' "$W/pyproject.toml"; git -C "$W" commit -qam bump; git -C "$W" push -q origin develop
new_changelog "$(unrel $'### Fixed\n- x')"; roll VERSION_FILES="$VF"; eq rc "$rc" 0
eq "files in the commit" "$(git -C "$REMOTE" diff --name-only "$ROLL^" "$ROLL" | sort | tr '\n' ' ')" "CHANGELOG.md manifest.json plugin.yaml py/uv.lock "

echo "a listed file that is missing or sets no version fails, dry run included"; mkrepo v1.1.0; version_files 1.1.0
new_changelog "$(unrel $'### Fixed\n- x')"
for run in true false; do
  roll VERSION_FILES="$VF nope.toml" DRY_RUN=$run; eq "missing file, dry run $run" "$rc" 1
  if grep -q '::error::nope.toml is listed in version-files but does not exist' "$R/log"; then ok "error names it"; else no "error: $(cat "$R/log")"; fi
  roll VERSION_FILES=CHANGELOG.md DRY_RUN=$run; eq "no version line, dry run $run" "$rc" 1
  if grep -q "::error::No line in CHANGELOG.md sets \`version\`" "$R/log"; then ok "error names it"; else no "error: $(cat "$R/log")"; fi
  # Its format line `version = 1` is not the project's version: a lock with no "." entry fails.
  sed -i '/source = { editable = "." }/d' "$W/py/uv.lock"
  roll VERSION_FILES=py/uv.lock DRY_RUN=$run; eq "uv.lock without its project, dry run $run" "$rc" 1
  if grep -q "::error::No line in py/uv.lock sets \`version\`" "$R/log"; then ok "error names it"; else no "error: $(cat "$R/log")"; fi
  git -C "$W" checkout -q -- py/uv.lock
done
if has_ref "$ROLL" || has_ref "$ROLL-staging" || [ "$(pr length)" != 0 ]; then no "nothing written"; else ok "nothing written"; fi

echo "a hand roll that left a version file behind is not promoted"; mkrepo v1.1.0; version_files 1.1.0
new_changelog "$(sed 's/^## \[Unreleased\]$/## [Unreleased]\n\n## [1.1.1] - 2026-12-01\n\n### Fixed\n- x/' "$W/CHANGELOG.md")"
for run in true false; do
  roll VERSION_FILES="$VF" DRY_RUN=$run; eq "stale file, dry run $run" "$rc" 1; eq "no promote" "$out_promote" ""
  if grep -q '::error::pyproject.toml sets version 1.1.0, but CHANGELOG.md is rolled into 1.1.1' "$R/log"; then ok "error names it"; else no "error: $(cat "$R/log")"; fi
done

# commit <subject> <file> [author] [body]: a commit on develop that touches <file>.
commit() {
  mkdir -p "$W/$(dirname "$2")"; echo "$RANDOM$RANDOM" >> "$W/$2"; git -C "$W" add -A
  git -C "$W" commit -q --author "${3:-t} <t@example.com>" -m "$1" -m "${4:-}"; git -C "$W" push -q origin develop
  H=$(git -C "$W" rev-parse HEAD); H=${H:0:7}
}
# section <version>: the body of a version section on the roll-up branch.
section() { cl | sed -n "/^## \\[$1\\]/,/^## \\[1.1.0\\]/p" | sed '1,2d;$d' | sed '$d'; }
BOT='dependabot[bot]'

RELEASED=$'# Changelog\n\n## [Unreleased]\n\n## [1.1.0] - 2026-11-07\n\n### Added\n- old feature'
echo "dependency updates with no changelog entry are rolled into a patch release"; mkrepo v1.1.0
commit 'chore(deps): bump next from 1.0 to 1.1' package.json "$BOT"; a=$H
commit 'chore(deps-dev): Bump @scope/a, @scope/b' package.json "$BOT" 'Bumps [x](https://example.com) from 2.0.0 to 2.1.0.'; b=$H
commit 'chore(deps): bump idna (lockfile-only)' uv.lock; c=$H
commit 'Bump left-pad from 1 to 2' package.json "$BOT"; d=$H
commit 'chore(deps): Bump one (@who)' package.json "$BOT" $'Bumps the group with 1 update: one.\n\nUpdates `one` from 7.1.0 to 8.0.0'; f=$H
commit 'chore(deps): Bump the group with 2 updates' package.json "$BOT" $'Updates `a` from 1 to 2\n\nUpdates `b` from 3 to 4'; g=$H
commit 'ci(deps): bump actions/checkout from 6 to 7' .github/workflows/ci.yml "$BOT"
commit 'fix: not a dependency' src.txt
commit 'chore(deps): bump noted from 1 to 2' noted.lock
roll; eq rc "$rc" 0; eq version "$out_version" 1.1.1; eq pull-request "$out_pr" 1; eq promote "$out_promote" false
eq section "$(section 1.1.1)" "### Dependencies
- Bump next from 1.0 to 1.1 ($a)
- Bump \`@scope/a\`, \`@scope/b\` from 2.0.0 to 2.1.0 ($b)
- Bump idna (lockfile-only) ($c)
- Bump left-pad from 1 to 2 ($d)
- Bump one (\`@who\`) from 7.1.0 to 8.0.0 ($f)
- Bump the group with 2 updates ($g)
- Bump noted from 1 to 2 ($H)"
release_check dependencies
echo "merging that roll-up promotes, and the same commits are not rolled again"
commit 'chore(deps): bump raced from 1 to 2' package.json "$BOT"; e=$H
git -C "$W" fetch -q; merge_roll
roll; eq "bump merged ahead of the roll-up is picked up" "$out_pr" 2; eq version "$out_version" 1.1.1
eq "each commit once" "$(cl | grep -oE '\([0-9a-f]{7}\)$' | sort | uniq -d)" ""; eq "raced is in" "$(cl | grep -c "($e)")" 1
release_check re-roll
merge_roll; roll; eq rc "$rc" 0; eq pull-request "$out_pr" ""; eq promote "$out_promote" true
echo "after the release only newer updates count"
git -C "$W" tag v1.1.1; git -C "$W" push -q origin develop:main --tags
roll; eq pull-request "$out_pr" ""; eq promote "$out_promote" false
commit 'build(deps): bump later from 1 to 2' package.json "$BOT"; roll; eq version "$out_version" 1.1.2
eq section "$(cl | sed -n '/^## \[1.1.2\]/,/^## \[1.1.1\]/p' | grep '^-')" "- Bump later from 1 to 2 ($H)"

echo "an update that shipped without an entry is not listed later"; mkrepo v1.1.0
commit 'chore(deps): bump x from 1 to 2' package.json "$BOT"; roll; merge_roll
commit 'chore(deps): bump late from 1 to 2' package.json "$BOT"; git -C "$W" tag v1.1.1; git -C "$W" push -q origin develop:main --tags
roll; eq rc "$rc" 0; eq pull-request "$out_pr" ""; eq promote "$out_promote" false

echo "a squashed promotion does not bring back released updates"; mkrepo v1.1.0
# Rolled by hand, so no hash in the changelog covers the commit: only the range does.
commit 'chore(deps): bump x from 1 to 2' package.json "$BOT"
new_changelog "$(sed 's/^## \[1.1.0\].*/## [1.1.1] - 2026-12-01\n\n### Changed\n- updates\n\n&/' "$W/CHANGELOG.md")"
git -C "$W" switch -q main; git -C "$W" merge -q --squash develop > /dev/null; git -C "$W" commit -qm squashed; git -C "$W" tag v1.1.1
git -C "$W" push -q origin main --tags; git -C "$W" switch -q develop
roll; eq rc "$rc" 0; eq pull-request "$out_pr" ""; eq promote "$out_promote" false

echo "dependency updates join written entries and do not lower the level"; mkrepo v1.1.0
commit 'chore(deps): bump x from 1 to 2' package.json "$BOT"; a=$H
new_changelog "$(unrel $'### Added\n- thing\n\n### Dependencies\n- by hand')"; roll; eq version "$out_version" 1.2.0
eq section "$(section 1.2.0)" $'### Added\n- thing\n\n### Dependencies\n- by hand\n- Bump x from 1 to 2 ('"$a)"
release_check joined

echo "an update whose commit wrote its own entry is not listed twice"; mkrepo v1.1.0
printf '%s\n' "$(unrel $'### Changed\n- x 2')" > "$W/CHANGELOG.md"; commit 'chore(deps): bump x from 1 to 2' package.json "$BOT"
roll; eq section "$(section 1.1.1)" $'### Changed\n- x 2'

echo "updates that only touch .github/ are not released"; mkrepo v1.1.0
commit 'ci(deps): bump actions/checkout from 6 to 7' .github/workflows/ci.yml "$BOT"
roll; eq rc "$rc" 0; eq pull-request "$out_pr" ""; eq promote "$out_promote" false

echo "updates that only touch ignored paths are not released"; mkrepo v1.1.0
commit 'chore(deps): bump locked from 1 to 2' uv.lock "$BOT"
commit 'chore(deps): bump fixture from 1 to 2' tests/app/package-lock.json "$BOT"
commit 'ci(deps): bump actions/checkout from 6 to 7' .github/workflows/ci.yml "$BOT"
roll DEPENDENCY_IGNORE=$'uv.lock\ntests/app'; eq rc "$rc" 0; eq pull-request "$out_pr" ""; eq promote "$out_promote" false
roll DRY_RUN=true; eq "they count when not ignored" "$out_version" 1.1.1
roll DEPENDENCY_IGNORE=uv.lock DRY_RUN=true
case $summary in *locked*) no "only the listed path is ignored";; *fixture*) ok "only the listed path is ignored";; *) no "only the listed path is ignored";; esac
echo lock >> "$W/uv.lock"; commit 'chore(deps): bump both from 1 to 2' pyproject.toml "$BOT"
roll DEPENDENCY_IGNORE='uv.lock tests/app'; eq "an update that touches another file too counts" "$(section 1.1.1)" "### Dependencies
- Bump both from 1 to 2 ($H)"
roll DEPENDENCY_IGNORE=../x; eq "bad path fails" "$rc" 1
if grep -q '::error::dependency-ignore has a path' "$R/log"; then ok "error names the input"; else no "error: $(cat "$R/log")"; fi

echo "commits by dependency-authors are dependency updates and keep their scope"; mkrepo v1.1.0
DEPLOY='deploy-app[bot]'
commit 'chore(web): pin 1.2.0' stacks/web.yml "$DEPLOY"; a=$H
commit 'Pin worker 3.0.0' stacks/worker.yml "$DEPLOY"; b=$H
commit 'chore(deps): bump x from 1 to 2' package.json "$DEPLOY"; c=$H
commit 'chore(web): pin 9.9.9' stacks/web.yml 'deploy-app'
commit 'chore(web): pin 8.8.8' stacks/web.yml
commit 'chore(ui): bump y from 1 to 2' package.json "$BOT"; d=$H
commit 'chore(ci): pin 4.0.0' .github/workflows/ci.yml "$DEPLOY"
roll DRY_RUN=true
case $summary in *"pin 1.2.0"*) no "not listed without the input";; *"Bump x"*) ok "not listed without the input";; *) no "not listed without the input";; esac
roll DEPENDENCY_AUTHORS=$'other[bot]\n'"$DEPLOY"; eq rc "$rc" 0; eq version "$out_version" 1.1.1; eq pull-request "$out_pr" 1
eq section "$(section 1.1.1)" "### Dependencies
- \`web\`: pin 1.2.0 ($a)
- Pin worker 3.0.0 ($b)
- Bump x from 1 to 2 ($c)
- Bump y from 1 to 2 ($d)"
release_check dependency-authors
merge_roll; roll DEPENDENCY_AUTHORS="$DEPLOY"; eq "merged roll-up promotes" "$out_promote" true

echo "a huge dependency subject is shortened and the pull request opens"; long=$(printf 'x%.0s' {1..70000}); mkrepo v1.1.0
git -C "$W" commit -q --allow-empty -m base; echo 1 > "$W/p.lock"; git -C "$W" add -A; git -C "$W" commit -qF - <<< "chore(deps): $long"; git -C "$W" push -q origin develop
roll; eq rc "$rc" 0; eq pull-request "$out_pr" 1; eq "entry length" "$(section 1.1.1 | grep -c '^- Xx\{249\}… ([0-9a-f]\{7\})$')" 1
echo "a long changelog is cut in the pull request, not in the commit"; mkrepo v1.1.0
new_changelog "$(unrel "### Fixed"$'\n'"$(printf -- '- a fix that takes a whole line of the changelog %s\n' {1..2000})")"; roll; eq rc "$rc" 0; eq pull-request "$out_pr" 1
eq "commit has all" "$(cl | grep -c '^- a fix that')" 2000; eq "body says so" "$(pr '.[0].body' | grep -c '^The rest is in the changelog')" 1
echo "a repository with no version yet gets no dependency entries"; RELEASED_SAVE=$RELEASED
RELEASED=$'# Changelog\n\n## [Unreleased]'; mkrepo; commit 'chore(deps): bump x from 1 to 2' package.json "$BOT"
roll; eq rc "$rc" 0; eq pull-request "$out_pr" ""; RELEASED=$RELEASED_SAVE

# promotion <Bot|User>: an open promotion pull request that this account opened.
promotion() { jq -n --arg t "$1" '[{number: 1, state: "open", base: "main", head: "develop", user: {type: $t}, comments: []}]' > "$REMOTE/prs.json"; }
state() { pr '.[0] | "\(.state) \(.comments | length)"'; }
echo "a promotion pull request with nothing to release is closed"; mkrepo v1.1.0; commit docs NOTES.md
promotion Bot; roll DRY_RUN=true; eq "dry run leaves it open" "$(state)" "open 0"
roll; eq rc "$rc" 0; eq closed "$(state)" "closed 1"
promotion User; roll; eq rc "$rc" 0; eq "one a person opened is kept" "$(state)" "open 0"
echo "a promotion pull request with something to release is kept"; promotion Bot
new_changelog "$(unrel $'### Fixed\n- x')"; roll; eq "roll-up waiting" "$(state)" "open 0"
merge_roll; roll; eq promote "$out_promote" true; eq "version rolled" "$(state)" "open 0"
echo "a superseded run leaves the promotion pull request alone"; mkrepo v1.1.0; promotion Bot
git clone -q -b develop "$REMOTE" "$R/other"; git -C "$R/other" commit -q --allow-empty -m later; git -C "$R/other" push -q origin develop
roll; eq rc "$rc" 0; eq "kept" "$(state)" "open 0"

echo "this repository's changelog"; mkrepo
while read -r v; do git -C "$W" tag "v$v"; done < <(sed -n 's/^## \[\([0-9][^]]*\)\].*/\1/p' "$ROOT/CHANGELOG.md")
git -C "$W" push -q origin --tags
new_changelog "$(cat "$ROOT/CHANGELOG.md")"; roll DRY_RUN=true; eq rc "$rc" 0
if [ -n "${WANT_VERSION:-}" ]; then eq version "$out_version" "$WANT_VERSION"; fi
echo "  next version here: ${out_version:-none}"

echo; echo "passed $pass, failed $failed"; [ "$failed" -eq 0 ]
