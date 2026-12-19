# Changelog

## [Unreleased]

## [2.4.1] - 2026-12-19

### Security
- The README no longer suggests passing an admin's access token to `release` to get past a tag ruleset. Anyone who can push a branch to the repository could read that token and move or delete its protected release tags. Exclude the major tag from the ruleset instead, as the README describes. The error messages of `release` no longer suggest it either. A caller that passes an admin's token for this should remove the secret and revoke the token.
- The README now says who can use the release app's private key: anyone who can push a branch to a repository that holds it, on every repository where the app is installed. It asks for only Contents and Pull requests access, installation on the calling repositories only, and separate apps for repositories with different writers. Check that an existing app has no further permissions, Workflows write above all.
- `release` checks that the new tag names the released commit. GitHub keeps a tag that already exists, so a tag that someone pushed during the run put the release, and any build chained on it, on that person's commit instead of the one merged to `main`. The run now deletes such a release and fails.

### Fixed
- `version` and `promote` no longer fail on very long text. GitHub refuses a pull request description of more than 65536 characters, so one huge commit subject or a very long changelog section blocked every release after it. Subjects are now shortened in generated entries and in the promotion pull request, which also lists at most 300 files, and the roll-up pull request shows the first 60000 characters of a section. The changelog itself is always complete.

## [2.4.0] - 2026-12-15

### Added
- `version` takes a `dependency-authors` input: names of commit authors, besides Dependabot, whose commits are dependency updates. In a repository where a deploy bot pins image tags (`chore(web): pin 1.2.0`), those commits have no changelog entry and no `deps` scope, so merging only pins started no release and they never reached `main`. List the bot (`dependency-authors: my-deploy-app[bot]`) and its commits are rolled under `### Dependencies` with their scope kept. Leaving the input out changes nothing.

## [2.3.0] - 2026-12-14

### Added
- `version-files` can list a `uv.lock`. A uv project's lockfile records the project's own version, and a release that set only `pyproject.toml` left it behind. Every local `uv run` then rewrote the lockfile, and `uv lock --check` failed. A uv.lock can't be listed with the usual rule, because its first `version` line is the lockfile's format (`version = 1`), so for a file named `uv.lock` the roll sets the version of the package whose source is the project itself (`source = { editable = "." }` or `virtual`). Still `sed` only, with no uv on the runner. List it beside its `pyproject.toml`, for example `version-files: pyproject.toml uv.lock`.

## [2.2.1] - 2026-12-14

### Fixed
- `version`: a failed branch write (creating, moving or deleting the roll-up and staging branches) no
  longer stops the run with nothing but gh's error. An empty answer from GitHub once ended a run with only
  "unexpected end of JSON input", after the roll-up commit was made, and left the staging branch behind.
  Each write is now tried again once after a server error or an empty answer, and otherwise stops with an
  error that names the write.

## [2.2.0] - 2026-12-10

### Added
- `version` writes changelog entries for dependency updates. Dependabot does not add any, so after a release a repository that merged only dependency updates had nothing to roll, and its promotion pull request failed the `release` check until some other change was merged. The roll-up now lists each dependency commit since the last roll under `### Dependencies`, which makes a patch release. Updates that only touch `.github/`, such as action bumps, are left out and do not start a release. Callers get this with the pin bump and change nothing (#45).
- `version` takes a `dependency-ignore` input: paths that start no release when a dependency update touches nothing else. A package that is published without its lockfile lists it there (`dependency-ignore: uv.lock`), so that lockfile-only updates do not publish the same package again. Leave the lockfile out of the list when the build installs from it.

### Fixed
- `version` closes an open promotion pull request, with a comment, when nothing is left to release. It used to stay open and fail its `release` check on every push to `develop`. Only pull requests opened by a bot are closed (#45).

## [2.1.0] - 2026-12-04

### Added
- `version` takes a `version-files` input that lists other files carrying the version, such as `pyproject.toml`, `package.json` or a plugin manifest. In each file, the first line that sets `version` is changed to the rolled version in the same roll-up commit as the changelog. Callers whose release has to bump these files by hand can now use `version` without leaving them stale. A listed file that is missing or has no version line fails the run, dry runs included. A roll made by hand that left one of them behind is not promoted. Leaving the input out keeps the old behaviour.

## [2.0.1] - 2026-11-22

### Fixed
- `version` no longer reports `promote: 'true'` when `[Unreleased]` is empty and the top version is already released. A change merged into `develop` without a changelog entry, such as a docs edit, used to open a promotion pull request whose `release` check could never pass. The run now leaves a notice, and the change goes out with the next release.

## [2.0.0] - 2026-11-16

### Changed
- BREAKING: `version` no longer commits the rolled changelog straight to `develop`. It puts the roll-up on its own `chore/roll-changelog` branch and opens or updates a `chore(release): roll changelog into X.Y.Z` pull request into `develop`. Merging that pull request is the decision to release. The run that merge starts finds nothing left to roll, deletes the branch, and lets `promote` open the promotion pull request. Nothing reaches `develop` without a pull request any more. Callers have to change when they bump the pin. They must grant the `version` job `pull-requests: write`, dry-run callers included. They must run `promote` only when the new `promote` output is `'true'`; otherwise it promotes an unrolled `develop` and the `release` check fails. They must also replace the removed `rolled` output and `token` secret. The new `pull-request` output names the roll-up pull request, and `sha` is now always `ref`. See the README for the new caller block.

### Added
- `version` and `promote` take an optional GitHub App (`app-client-id` input, `app-private-key` secret) and open their pull requests as that app. Checks then run on the roll-up and promotion pull requests without the "Approve and run" click that `GITHUB_TOKEN` pull requests need (#20). Without the app they use `GITHUB_TOKEN` as before; with it configured but not mintable, the run fails instead of falling back. The README describes the app's setup.

## [1.2.0] - 2026-11-14

### Added
- Reusable `version` workflow. Before a promotion it works out the next semantic version from the entries under `[Unreleased]` (an entry that starts with `BREAKING` is a major bump, `### Added` a minor one, anything else a patch), rolls them into a dated version section and commits that to `develop`, so promotions no longer need a hand-edited changelog. Entries that land before the promotion is merged fold into the same version. The tag is still created on `main` by `release`. Existing callers are unaffected until they chain `version` ahead of `promote`.
- This repository promotes itself with `version` and `promote` (`self-promote.yml`), and every pull request into `develop` reports the release it would produce.
- Tests for the `version` and `release` scripts (`tests/version.sh`), run by the lint workflow.

### Fixed
- A manual `promote` run started from a branch other than `develop` no longer rewrites the promotion pull request from the wrong commits, or closes it when started from `main`. The run now fails and says to start it from `develop`.
- `release` no longer cuts the release notes short at a `## [...]` line inside a fenced code block.
- The `release` workflow's step summary and dry-run log named the previous release twice over, as `v1.0.21.0.2`. They now read `v1.0.2`. Release notes and tags were never affected.

## [1.1.0] - 2026-11-07

### Changed
- All workflows pin `actions/checkout` to v7.0.1 (Node 24) instead of v4.4.0. Every run on GitHub-hosted runners warned that Node 20 is deprecated and was forced onto Node 24; the pin now matches the runtime actually used.

### Added
- A `SECURITY.md` with the default security policy, so that reports have a documented path (#24).
- Reusable `release` workflow for repositories that keep a changelog and semantic versions. On every push to `main` it tags the changelog's top `## [X.Y.Z]` version and publishes a GitHub release with that section as the notes, so releases stop being cut by hand and the notes match the changelog. `dry-run` validates the changelog on the promotion pull request, and `major-tag` moves `vX`. Callers get `version`, `tag`, `released` and `url` outputs to chain tag-triggered builds, because tags made with `GITHUB_TOKEN` start no workflows.
- This repository releases itself with that workflow (`self-release.yml`).

### Fixed
- The README no longer claims that CI runs on a newly opened promotion pull request. GitHub holds the `pull_request` run fired by a pull request that `github-actions[bot]` opened until someone approves it; only later pushes to `develop` run on their own. The earlier evidence (tetris-c #14) was a run after a manual approval. The README now says to approve the first run, and explains the red zero-job run that graphLM shows afterwards (#20).
- The README's caller template no longer lets a skipped promote run cancel the real one. A develop merge also re-runs lint on the open promotion PR, and that run's promote job is skipped. In the shared concurrency group it cancelled the push-triggered run, so the promotion PR wasn't refreshed. Only push and manual runs share the group now. Existing callers have to copy the new block; nothing in `promote.yml` itself changed (#17).

### Docs
- The README now tells callers to pin a release's commit SHA instead of `@v1`, and describes the tag protection on release tags.

## [1.0.2] - 2026-10-27

### Changed
- `promote` and the lint workflow pin `actions/checkout` to a commit SHA (v4.4.0) instead of the mutable `v4` tag, so a moved upstream tag can no longer change what runs on callers' runners, including self-hosted ones.

## [1.0.1] - 2026-10-25

### Added
- `promote` takes an optional `base` input (default `main`) for repos whose promotion branch has another name, such as `master`. Existing callers are unaffected.
- `promote` takes an optional `runs-on` input (a label or a JSON array of labels, default `ubuntu-latest`) so private callers can run the job on their self-hosted runners instead of spending GitHub-hosted minutes. Existing callers are unaffected.

### Docs
- Corrected the README: CI does run on the promotion pull request. The earlier text wrongly said required checks on `main` would never report.

## [1.0.0] - 2026-10-17

### Added
- Reusable `promote` workflow. It opens and maintains one `develop` → `main` promotion pull request after CI passes on `develop`. It is extracted from homelab-swarm, and the deploy note is now an optional `merge-note` input.
- actionlint CI for the workflows in this repository.
