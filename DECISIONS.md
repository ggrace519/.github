# Decisions

## ADR-001: The changelog is rolled by a bot commit on develop; the tag stays on the merge

Date: 2026-11-14. Status: partly superseded by ADR-002 (the roll-up is now a pull request, not a direct commit).

### Context

`release.yml` tags the changelog's top `## [X.Y.Z]` section on every push to `main` and fails the promotion pull request while `[Unreleased]` still has entries. Rolling the entries and choosing the version was a hand edit before every promotion.

### Decision

`version.yml` does the roll after CI passes on `develop` and before `promote` opens or refreshes the promotion pull request. It commits the rolled changelog directly to `develop` through the GraphQL `createCommitOnBranch` mutation, as `github-actions[bot]`. `release.yml` is unchanged and still creates the tag on `main`'s merge commit.

- The commit goes on `develop` because nowhere else works in this branch model. A commit on `main`, or on a release branch that is merged to `main`, leaves `main` with history that `develop` lacks, and every later promotion then has to merge it back.
- The tag is not created before the merge. A release tag is protected and cannot be moved, the develop commit is not the commit `main` ends up on, and a promotion that is never merged would leave a release that never shipped.
- The API commit is signed by GitHub and guarded by `expectedHeadOid`, so the workflow needs no git identity or signing key and cannot overwrite a branch that moved.
- The version comes from the changelog categories, not from commit messages, because the changelog is what these repositories already keep for every observable change.
- A rolled section that is not tagged and not on `main` is pending and is re-derived on every run, so several develop pushes before one merge still make one release.

### Consequences

- The roll-up is the one commit that reaches `develop` without a pull request.
- A `GITHUB_TOKEN` commit starts no `push` workflow, and the `pull_request` run it causes on the promotion pull request waits for approval. Each roll-up costs one "Approve and run" click unless the caller passes a `token` secret.
- A branch ruleset on `develop` that requires pull requests blocks the roll-up for `GITHUB_TOKEN`; such a repository needs the `token` secret.
- The bump rule is mechanical. A release that needs another version takes the `bump` input or a hand-edited heading, which later runs keep.

## ADR-002: The roll-up is a pull request, opened as a GitHub App when one is configured

Date: 2026-11-16. Status: accepted. Supersedes the direct commit of ADR-001.

### Context

Under ADR-001, `version` committed the rolled changelog straight to `develop`. That was the one commit to reach `develop` without a pull request, which the branch model does not allow. It also meant the commit made with `GITHUB_TOKEN` started no `push` workflow, and the `pull_request` runs GitHub holds for bot pull requests needed an approval click on every promotion (#20).

### Decision

- `version` builds the roll-up on `chore/roll-changelog` and opens or updates one pull request from it into `develop`. Merging it is the decision to release. The branch is owned by the workflow: each run rebuilds it as the head of `develop` plus one commit, and deletes it once nothing is left to roll.
- The commit is built on a scratch branch (`chore/roll-changelog-staging`) and the roll-up branch is moved onto it in one step. GitHub closes a pull request whose branch points at its base commit, even for a moment, so the branch is never reset to `develop` first. The staging branch is fresh, so `expectedHeadOid` no longer guards `develop`; the head is read again before the roll-up branch moves, and a run that `develop` overtook writes nothing.
- The branch name is fixed rather than carrying the version. A re-roll that turns a patch into a minor would otherwise leave a stale branch and pull request behind.
- `promote` runs only when `version` reports `promote: 'true'`: nothing left to roll, and `ref` still the head of `develop`. An empty `pull-request` alone would also be true for a run that `develop` overtook, which would refresh the promotion pull request from a stale commit. Merging the roll-up is a push by a person, so lint runs on it, `version` finds the pending section with nothing to roll, and `promote` opens the promotion pull request with the rolled changelog. The existing pending-section logic needs no change. Amended 2026-11-22: `promote` is `'true'` only when that pending section exists. With an empty `[Unreleased]` and the top version already tagged, a promotion carries no new version and `release` must fail it, so `version` reports `'false'` and a change merged without a changelog entry waits for the next release.
- Both workflows take an optional GitHub App, a dedicated one with only Contents and Pull requests access. Its pull requests run checks without approval. Without it they fall back to `GITHUB_TOKEN`; a configured app that cannot mint a token fails the run, so a broken setup is not hidden by the fallback. This reverses the 2026-11-07 decision to keep the click: there are now two bot pull requests per release instead of one.
- The rest of ADR-001 stands: the roll lands on `develop`, the version comes from the changelog categories, and the tag is created on `main`'s merge commit.

### Consequences

- This is a breaking change for callers of `version`. They need `pull-requests: write`, even for a dry run, and a gate on the new `promote` output in place of `rolled`; the `token` secret is gone.
- A release takes two merges by a person: the roll-up into `develop`, then the promotion into `main`.
- Without the app, each roll-up pull request costs one "Approve and run" click, as promotion pull requests do.
- A branch ruleset on `develop` that requires pull requests no longer gets in the way. A ruleset that covers `chore/` branches would.

## ADR-003: Version files are rewritten by a first-line rule, not per-format parsers

Date: 2026-12-04. Status: accepted.

### Context

Some callers carry the version in files besides the changelog: `pyproject.toml`, a plugin's `plugin.yaml`, a dashboard `manifest.json`. `version` rolled only the changelog. It also owns the roll-up branch, so nobody can add the bump to the roll-up by hand. These callers therefore kept rolling and bumping by hand, and promoted without `version`. Every push to `develop` then opened a promotion pull request whose `release` check failed until someone did the roll.

### Decision

- `version` takes a `version-files` list. In each listed file it sets the first line that assigns `version` a value starting with a digit, and it sends those files in the same `createCommitOnBranch` call as the changelog. One roll-up commit carries the whole release.
- The rule works on lines with `sed`, not on parsed TOML, YAML or JSON. The runner needs no extra tools (no Python, `yq` or `tomlq`), and only the value changes: comments, key order, quoting, line endings and a missing final newline are all kept, which a parse-and-dump round trip would not keep. The cost is that the rule is about the first matching line, not about a key path. A file that has another `version` line ahead of the real one is set wrong, and the README says so.
- Mistakes fail loudly. A listed file that is missing or has no version line fails the run, dry runs included. Before it reports `promote: 'true'`, `version` checks that every listed file is at the top version, so a roll made by hand that missed a file is not promoted.

### Consequences

- This is an addition, so callers that leave the input out see no change.
- A caller whose version lives in a nested key or behind an earlier `version` line cannot use the input as it is. The fix for that is to reorder the file, or to extend the rule then.

**Amendment (2026-12-14): uv.lock.** A uv project's lockfile records the project's own version, and it fell behind at every release. A uv.lock can't be reordered (uv writes it), and its first `version` line is the lockfile format, so the rule was extended by file name rather than by a parser: in a file named `uv.lock`, the version set is the one on the line directly above `source = { editable = "." }` or `{ virtual = "." }`, the project's own entry. It is still a `sed` rule with no tools added. Running `uv lock` on the runner was rejected: it would bring uv and network resolution into every caller's roll.

## ADR-004: Dependency entries are generated at the roll, from the commits

Date: 2026-12-10. Status: accepted.

### Context

Dependabot does not write changelog entries. After a release, a `develop` that gained only dependency updates had nothing to roll. Since the amendment to ADR-002 no promotion is opened for it, but one that was already open stayed open and failed its `release` check on every push (#45).

### Decision

- `version` generates the entries while it rolls. Nothing is written to Dependabot's branches: parallel updates would conflict on the same changelog lines, and Dependabot stops rebasing a branch that someone else has pushed to.
- A dependency commit is one that Dependabot wrote or whose subject has a `deps` scope, so lockfile updates made by hand count too.
- The range starts at the commit that added the top version heading to the changelog, not at the tag or `main`. A repository that squashed a promotion never has those commits on `main` and would list them in every release. The short hash in each entry covers the other case: a re-roll that keeps the version keeps that starting commit, so a commit whose hash is already in the changelog is skipped. A commit already on the base branch has shipped and is skipped too.
- Commits that only touch `.github/` are left out, judged by their files because callers use the same subject prefix for both kinds. They do not change what is released, and would otherwise publish an identical package.
- When nothing is left to release, `version` closes the open promotion pull request. It closes only one that a bot opened, so a person can still promote on purpose.
- There is no input to turn this off, until a caller needs one.

### Consequences

- A caller gets a patch roll-up for dependency updates alone. Merging it remains a person's decision.
- Development dependencies count, since a grouped update cannot be split by its commit.
- Rolling by hand counts every earlier update as covered.
- An entry deleted by hand from a pending section returns if that version is rolled again and the commit is in range.

## ADR-005: A caller names the lockfiles that its releases do not contain

Date: 2026-12-10. Status: accepted. Extends ADR-004.

### Context

A lockfile-only update changes what a container image or a deployed app runs, but not what a library publishes: its users resolve versions from the manifest. Under ADR-004 both start a release, so a library would publish the same package again.

### Decision

`version` takes a `dependency-ignore` list of paths, empty by default, added to the built-in `.github/`. An update that touches only those paths is not listed. Lockfiles are not ignored by default or detected: whether a release contains one depends on how the caller builds it, and a wrong guess would silently hold back a security update.

### Consequences

A caller that lists a lockfile its build does install from no longer releases those updates on their own. They ride along, unlisted, with the next release.

## ADR-006: A caller names the other bots whose commits are dependency updates

Date: 2026-12-15. Status: accepted. Extends ADR-004.

### Context

ADR-004 recognizes a dependency update by Dependabot's name or a `deps` scope. A deployment repository can also get its updates from a deploy app that pins a newly published image, with a subject such as `chore(web): pin 1.2.0`. Neither rule matches it, so a `develop` that gained only pins had nothing to roll and was never promoted.

### Decision

- `version` takes a `dependency-authors` list of commit author names, empty by default. A commit by one of them is a dependency update whatever its subject, and the other rules of ADR-004 and ADR-005 apply to it.
- The match is on the author, not on a `pin` subject: a person's `pin` commit may need a written entry, and a subject rule would change the releases of every caller.
- The entry keeps the commit's scope, because in these commits it names what was updated. Dependabot's entries are unchanged.
- Having the deploy bot write a changelog entry was rejected for the reason in ADR-004: parallel pull requests would conflict on the same lines.

### Consequences

- Every pin is listed, also when a later one in the same release replaces it.
- A pin whose change is also described by hand in a separate commit appears twice.
- Any commit of a listed author counts, so list only bots that do nothing but update versions.
