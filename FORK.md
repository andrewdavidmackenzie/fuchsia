# Fork guide: syncing and rebasing on upstream

This repository is a GitHub mirror of
[fuchsia.googlesource.com/fuchsia](https://fuchsia.googlesource.com/fuchsia)
(`main`), carrying local work on `apple-t8122` (the default branch) and
`rest`. The goals of the fork are to build Fuchsia on a **macOS aarch64
host** and to **target aarch64 boards**.

For building and booting on a macOS host — bootstrap, `fx build`, `fx emu`,
and an explanation of every mac host fix — see
[`docs/macos-arm64-host.md`](/docs/macos-arm64-host.md).

This document explains the repository layout, why the mirror rewrites part
of upstream history, and the exact procedure for rebasing the work branches
on new upstream `main`.

## Layout

Branches:

| Branch | Contents |
| --- | --- |
| `main` | Mirror of upstream `main`; tip content is byte-identical to upstream. **Never receives direct work.** |
| `apple-t8122` | The fork's long-lived integration branch: the Apple T8122 (M2) bring-up series plus all macOS-host work. Periodically rebased or merged on new upstream `main` (see below). |
| `rest` | 8 further commits on top of the T8122 series (no README note). |

Remotes:

| Remote | Points at |
| --- | --- |
| `origin` | This fork on GitHub. |
| `googlesource` | Canonical upstream; fetches `main` only. |
| `integralpilot` | The GitHub repository this tree was originally cloned from (kept for reference). |

## How work lands (branches and PRs)

`main` stays a clean, byte-identical mirror of upstream so that rebases and
diffs against upstream are always trustworthy. All work — including the
macOS host support — lands on `apple-t8122` through pull requests:

1. Branch feature work off the current `apple-t8122`:

   ```sh
   git checkout apple-t8122 && git pull
   git checkout -b <topic>-<short-description>
   ```

2. Push the branch to `origin` and open a PR **targeting `apple-t8122`**
   (never `main`).

3. The `build` workflow (`.github/workflows/build.yml`) runs on every PR and
   builds `bringup.qemu-arm64` on the full host matrix — macOS arm64
   (including an emulator boot smoke test), Linux x64 and Linux arm64 — so
   a PR cannot regress a host platform silently.

4. After review, squash- or merge-commit the PR into `apple-t8122`.

Upstream changes flow the other way: `main` is refreshed from
`googlesource` (see *Updating the Mirror*), and `apple-t8122` is rebased or
merged onto it (see *Rebasing the work branches*).

## Why `main` is a rewrite, not a plain copy

GitHub rejects any push containing a blob larger than 100 MB. Upstream
history contains three ~117 MB historical versions of
`tools/check-licenses/util/testdata/example/project.json` (the file no
longer exists at tip), so upstream history cannot be hosted on GitHub
verbatim.

`main` is therefore produced by rewriting upstream history with every blob
over 100 MB replaced by a one-line note, using `git filter-repo`. This has
three consequences:

1. Commits below the rewrite boundary (`80340d06f4c7`, a real upstream
   SHA) keep their real upstream SHAs. Commits above it get new SHAs, but
   their trees are byte-identical to upstream — apart from the stubbed
   file in the window where it existed.
2. The rewrite is **deterministic**: re-running the exact same filter on
   newer upstream reproduces identical SHAs for existing history and
   appends the new commits on top. Mirror updates are therefore always
   fast-forwards and never invalidate the base of a work branch. Do not
   change the `STUB` constant or the blob callback below when updating
   the mirror.
3. Work branches must be based on `origin/main`, never on
   `googlesource/main`. A branch based on real upstream history cannot be
   pushed to this repository: the push would have to carry the ~83,000
   real upstream commits above the rewrite point, including the 117 MB
   blobs.

Because the trees match upstream, rebasing a work branch onto
`origin/main` behaves exactly like rebasing on a plain upstream fork:
only the branch's own commits are replayed (`git rev-list --count
origin/main..apple-t8122` is 12 today) and each patch applies with a
normal three-way merge.

## Updating the mirror

One-time requirement:
[git-filter-repo](https://github.com/newren/git-filter-repo) (a
single-file Python script; `brew install git-filter-repo` also works).

Run everything from the repository root:

```bash
curl -fsSL https://raw.githubusercontent.com/newren/git-filter-repo/main/git-filter-repo \
  -o /tmp/git-filter-repo

git fetch googlesource

# Real upstream SHA the rewrite starts above. Never change this.
STUB=80340d06f4c7d5e9d99a51415d8fdc32c8f89f8a

TMP=$(mktemp -d)
git clone --bare --quiet . "$TMP/mirror.git"
git -C "$TMP/mirror.git" fetch --quiet . +refs/remotes/googlesource/main:refs/heads/main

(cd "$TMP/mirror.git" && python3 /tmp/git-filter-repo --force \
  --refs "$STUB..refs/heads/main" \
  --blob-callback 'if len(blob.data) > 100000000: blob.data = b"[blob removed from mirror history: exceeded GitHub 100MB file size limit]\n"')

# Sanity checks — all must pass before pushing:
# 1. the rewritten tip must have upstream's exact tip tree
[ "$(git -C "$TMP/mirror.git" rev-parse "refs/heads/main^{tree}")" \
    = "$(git rev-parse "googlesource/main^{tree}")" ] || { echo "tree mismatch"; exit 1; }
# 2. the rewrite must sit on top of the real history below STUB
git -C "$TMP/mirror.git" merge-base --is-ancestor "$STUB" refs/heads/main \
  || { echo "not fast-forwardable"; exit 1; }
# 3. no oversized blobs may remain reachable from main
[ "$(git -C "$TMP/mirror.git" rev-list --objects refs/heads/main \
    | git -C "$TMP/mirror.git" cat-file --batch-check='%(objecttype) %(objectsize)' \
    | awk '$1=="blob" && $2>100000000' | wc -l | tr -d ' ')" = "0" ] \
  || { echo "oversized blobs remain"; exit 1; }

git -C "$TMP/mirror.git" push --no-progress \
  https://github.com/andrewdavidmackenzie/fuchsia.git refs/heads/main:refs/heads/main
rm -rf "$TMP"
```

## Rebasing the work branches on upstream

After the mirror has been updated:

```bash
git fetch origin

git checkout apple-t8122
git rebase origin/main         # replays only this branch's own commits
# Resolve conflicts, then: git add -A && git rebase --continue
git push --force-with-lease origin apple-t8122
```

`rest` sits on the T8122 series tip below the README-note commit (it does
not include the README note). Capture its base before rebasing
`apple-t8122`, then replay it afterwards:

```bash
REST_BASE=$(git rev-parse apple-t8122~1)     # before rebasing apple-t8122
# ...rebase and push apple-t8122 as above...
git checkout rest
git rebase --onto apple-t8122~1 "$REST_BASE" rest
git push --force-with-lease origin rest
```

If `git rebase origin/main` ever wants to replay far more than the
branch's own commits (for example after a history reset), use the
explicit form instead: `git rebase --onto origin/main <current-base>
apple-t8122`.

Merging (`git merge origin/main`) is a valid alternative to rebasing when
you prefer to avoid force-pushes.

## What to expect when rebasing

The T8122 series was authored against upstream of 2026-09-20
(`1aaa12ae3b3f`). Between then and 2026-11-28 upstream landed about
13,000 commits, including the `[kernel][arm64] Port arch to Rust` series,
which deleted `zircon/kernel/arch/arm64/mmu.cc` and
`zircon/kernel/arch/arm64/handoff.cc` — the files modified by
`[arm64][mmu] Preserve the physical address width selected by physboot`,
the first commit of the series. The first rebase onto current upstream
therefore hits modify/delete conflicts, and that patch has to be re-homed
onto the Rust port of the arm64 arch.

That friction comes from the age of the series' base, not from this
repository being a mirror — the trees involved are identical either way,
so a plain upstream fork would hit exactly the same conflicts. Sync early
and often: small upstream gaps produce small and rare conflicts.
