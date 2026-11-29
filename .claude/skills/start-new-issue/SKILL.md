---
name: start-new-issue
description: Starts work on a new issue from the issue list in a project. Use when starting work on a new github issue. Requires git, gh.

---

When starting work on a new issue from GitHub for a project:

## New Branch named for the issue

Make sure that the local default branch (apple-t8122 in this fork) is up to date with origin by doing a git pull.

If the local code is not currently on the default branch then ask the user if they would like to continue the 
work on the current branch, or leave that branch for later and start a new one or how to proceed.
Never autonomously decide a path that will result in modified file changes being lost.

Then create a new local branch to start work on. The branch name should be a short two or three-word
summary of the issue title, plus the issue number.

Example:
issue url: https://github.com/andrewdavidmackenzie/fuchsia/issues/103
issue title: LSP analysis should be re-run when config changes
issue number: 103

Then a branch name could be `analyse_on_config_change_103`

## Understanding the issue
add
Read the issue body and all coments to understand what is to be done. Often later comments may add
scope or details or override the body or earlier comments. So, be sure to read the entire issue before
starting.

## Working on the branch

As we work on the branch, we will commit changes once pre-commit checks pass and then later
push the branch and create a PR from it.

Never force push to a branch, just commit and push.

### Things explicitly prohibited
- Merging a PR without my approval at the time, or an advanced approval for a specific number of merges
- changing the thresholds and goals for test coverage in CI configuration
- Ignoring or removing tests to make CI pass, or run quicker, without my explicit approval.

## Pre-commit checks

Before committing new work to a branch, the following checks should pass:

- `fx clippy` for Rust changes (always use `fx clippy`, not raw cargo)
- `fx format-code` either to check or directly to reformat code
- `fx test <target>` (always use the target-scoped form, see AGENTS.md for fx usage)
- Expect the tests you added or touched to pass locally before pushing

Expect the PR checks to check for:
- tests passing, with new or modified behavior covered by new or updated tests, to reduce the
  possibility of these checks failing after pushing
- Code review by a bot like code rabbit. Perform your own code review before pushing and fix issues, to attempt
  to avoid the PR check failing after push.

## When is a PR ready to be merged?

A PR can be considered ready to be merged when:
- There are no local uncommitted changes
- There are no local committed changes that have not been pushed
- All the points in the GH issue have been addressed via committed, pushed and reviewed changes
- There is no code review in progress since the last pushed change
- There are no unaddressed code review comments since the last change was pushed
- All the comments from code reviews have been addressed, even the Nit ones.

If code coverage checks or code review fails in the PR checks, then iterate with fixes until the PR
is green, all checks pass, and it is ready to be considered for merge.

You should iterate on a PR, working to get it green, addressing all the above points before suggesting to merge it.