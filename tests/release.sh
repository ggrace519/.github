#!/usr/bin/env bash
# Tests for what release.yml and promote.yml write. Their `run:` scripts are cut out and run
# against throwaway git repositories, with tests/bin/gh in place of GitHub. The changelog
# rules of release.yml are covered by tests/version.sh.
# Usage: bash tests/release.sh
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$(mktemp -d)
trap 'rm -rf "$S"' EXIT
for wf in release promote; do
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
has() { case $2 in *"$3"*) ok "$1";; *) no "$1: [$3] is not in [$2]";; esac; }

# mkrepo: main with the changelog of an untagged 1.2.0, develop = main, and $rogue, an unmerged commit.
mkrepo() {
  R=$(mktemp -d "$S/repo.XXXX"); export REMOTE="$R/remote.git"; W="$R/work"
  git init -q --bare "$REMOTE"; git clone -q "$REMOTE" "$W" 2>/dev/null
  printf '# Changelog\n\n## [1.2.0] - 2020-02-02\n\n### Added\n- x\n' > "$W/CHANGELOG.md"
  git -C "$W" add -A; git -C "$W" commit -qm init; git -C "$W" push -q origin main main:develop
  git -C "$W" switch -qc rogue; git -C "$W" commit -q --allow-empty -m rogue; git -C "$W" push -q origin rogue
  rogue=$(git -C "$W" rev-parse HEAD); git -C "$W" switch -q main; sha=$(git -C "$W" rev-parse HEAD)
}
# run <script> [VAR=val...]: run it on the work tree; sets $rc, $log and $released.
run() {
  local script=$1 o; shift; o=$(mktemp)
  ( cd "$W" && env GITHUB_OUTPUT="$o" GITHUB_STEP_SUMMARY=/dev/null GITHUB_REPOSITORY=o/r CHANGELOG=CHANGELOG.md \
      PREFIX=v MAJOR_TAG=true DRY_RUN=false BASE=main MERGE_NOTE= "$@" bash "$S/$script.sh" ) > "$R/log" 2>&1
  rc=$?; log=$(cat "$R/log"); released=$(sed -n 's/^released=//p' "$o")
}
tag_at() { git -C "$REMOTE" rev-parse -q --verify "refs/tags/$1^{commit}" || echo none; }

echo "a release tags the merged commit"; mkrepo; run release
eq rc "$rc" 0; eq released "$released" true; eq tag "$(tag_at v1.2.0)" "$sha"; eq "major tag" "$(tag_at v1)" "$sha"
run release; eq "re-run rc" "$rc" 0; eq "re-run releases nothing" "$released" false

echo "a tag pushed during the run does not become a release"; mkrepo; run release STUB_TAG_RACE="$rogue"
eq rc "$rc" 1; eq released "$released" ""; has "error names the tag" "$log" "Someone else created the tag v1.2.0"
if [ -e "$REMOTE/release" ]; then no "release still there"; else ok "release deleted"; fi
eq "major tag not moved" "$(tag_at v1)" none
run release; eq "re-run refuses the tag" "$rc" 1; has "re-run error" "$log" "v1.2.0 already tags"

echo "an annotated tag on the merged commit is accepted"; mkrepo
git -C "$W" tag -a v1.2.0 -m x; git -C "$W" push -q origin v1.2.0:refs/hidden/t; git -C "$W" tag -d v1.2.0 > /dev/null
run release STUB_TAG_RACE="$(git -C "$REMOTE" rev-parse refs/hidden/t)"; eq rc "$rc" 0; eq released "$released" true

echo "a tag that cannot be read back fails the run and keeps the release"; mkrepo; run release STUB_TAG_LOST=1
eq rc "$rc" 1; eq released "$released" ""; has error "$log" "could not read its tag back"
eq "waited" "$(cat "$REMOTE/slept")" 3; if [ -e "$REMOTE/release" ]; then ok kept; else no "release deleted"; fi

long=$(printf 'x%.0s' {1..70000})
echo "promotion pull request: a huge subject and many files fit"; mkrepo; git -C "$W" switch -q develop
mkdir "$W/d"; for i in {1..1500}; do echo "$i" > "$W/d/a-file-with-quite-a-long-name-to-fill-the-line-$i"; done
git -C "$W" add -A; git -C "$W" commit -qF - <<< "chore(deps): $long"; h=$(git -C "$W" rev-parse --short HEAD)
git -C "$W" commit -q --allow-empty -m "fix: short (again)"; git -C "$W" push -q origin develop
run promote; eq rc "$rc" 0; body=$(cat "$REMOTE/promotion")
has "hash kept" "$body" "x… ($h)"; has "short subject unchanged" "$body" "- fix: short (again) ("; has "file total" "$body" "1500 files changed"

echo; echo "passed $pass, failed $failed"; [ "$failed" -eq 0 ]
