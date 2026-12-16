# Handover: produce the missing x64 Fuchsia prebuilts (Thinkpad / linux-x64)

Status: **not started**. This note exists because the current checkout can only
build **arm64 target** products; x86_64 target builds are blocked on missing
x64 prebuilts that must be fetched/generated from a linux-x64 host (the
Thinkpad, see #2).

## Why this is needed

zCore's Fuchsia work needs artifacts for both architectures. The local
`../fuchsia` checkout (`apple-t8122`) was provisioned on a mac-arm64 host for
the arm64 target:

- `prebuilt/third_party/web_engine_latest/arch/` contains only `arm64`
- `prebuilt/third_party/web_engine_tests_latest/arch/` contains only `arm64`
- `prebuilt/connectivity/bluetooth/bt-host/` contains only `arm64`

Resulting failures:

```
# fx set core.x64 --release --ccache
ERROR at //build/packages/prebuilt_test_manifest.gni:67:24: Could not read file.
I resolved this to
"prebuilt/third_party/web_engine_tests_latest/arch/x64/common_tests_manifest.json".
...
ERROR: error running ".../build/regenerator": exit status 1

# fx set bringup.x64 --release --ccache && fx build
ninja: error: '../../prebuilt/connectivity/bluetooth/bt-host/x64/bt-host',
  needed by 'obj/src/connectivity/bluetooth/core/bt-host/bt-host/package_manifest.json',
  missing and no known rule to make it
```

`bt-host` is simply the first missing x64 prebuilt that `bringup` reaches;
expect more once it is supplied.

## Goal

Populate the x64 variants of every target-specific prebuilt this tree
consumes, so that on both this mac-arm64 checkout (cross) and a linux-x64
host:

1. `fx set bringup.x64 --release && fx build` succeeds.
2. `fx set core.x64 --release && fx build` succeeds.
3. The resulting images boot under QEMU/emulator.
4. (Optional) the same process refreshes arm64 with recorded provenance.

## Key facts / constraints

- Fuchsia has **no `qemu-x86_64` board**; x86 QEMU uses the **`x64`** board.
  Use `fx set core.x64` / `bringup.x64`.
- The mac-arm64 host cannot produce x64 target prebuilts that are themselves
  host tools built for x64; the Thinkpad (`linux-x64`, issue #2) is the
  intended environment.
- Prebuilts are **host+target** specific. This checkout has mac-arm64 host
  tools and arm64 target packages; x64 target files are absent, not merely
  stale.
- Chromium CIPD version used for the earlier arm64 fetch: **155.0.8043.0**
  (latest CIPD client; installed outside the site root and rsynced with
  `-aL --exclude '.cipd'`). Use the same version for x64 unless the manifests
  pin otherwise.
- Some upstream packages need auth (`fuchsia_internal/*`); they must be
  skipped or supplied from an authorized host. Record which ones are skipped.
- Artifact size: do not commit large prebuilts to git. Use CIPD/ensure files
  or the fork's artifact mechanism, and record exact versions + sha256 in a
  provenance file.

## Suggested plan

1. **Inventory.** From a linux-x64 Thinkpad checkout of the same revision
   (`apple-t8122`), run the failing configurations and collect every missing
   `.../x64/...` path. Compare `prebuilt/**/{arm64,x64}` trees to find
   package families.
2. **Find the source of truth.** Locate the ensure files / generator inputs
   for each family (`prebuilt/...`, `manifests/`, `scripts/`), and the CIPD
   package names and versions. Prefer the tree's own generator over ad-hoc
   downloads.
3. **Fetch/generate x64 prebuilts** on the Thinkpad:
   - web_engine and web_engine_tests (`arch/x64/...`);
   - connectivity/bt-host (`x64/bt-host`);
   - any further missing families discovered in step 1.
   Keep a log of package version + sha256 for each.
4. **Install into the checkout** in the paths the GN files expect, without
   touching arm64. Validate each with a file list + sha256.
5. **Validate builds** (Thinkpad and, if possible, cross from mac-arm64):
   ```
   fx set bringup.x64 --release --ccache && fx build
   fx set core.x64 --release --ccache && fx build
   ```
   Then boot smoke (`fx emu` or the CI’s emulator step).
6. **Record provenance** in a doc next to the prebuilts/ensure inputs
   (source revision, CIPD package versions, sha256s, skipped internal
   packages).
7. **Hand back** the paths/versions and any generator changes so zCore’s
   artifact import (`make fuchsia-import`, `make fuchsia-import-core`) can
   produce/refresh x64 artifacts reproducibly.

## Deliverables

- x64 prebuilts present for every failing path above, plus provenance.
- Either: updated ensure/generator inputs + a short doc on how to refresh
  them, or a list of precise copy steps if the packages are fetched manually.
- Confirmation that `bringup.x64` and `core.x64` configure and build.

## Related

- Fuchsia fork issue #2 — re-enable the Linux CI legs (Thinkpad host)
- Fuchsia fork issue #3 — aarch64 prebuilt artifacts for zCore
- zCore issue #523 — Fuchsia user experience on zCore (both arches)
- Existing root `HANDOVER.md` — macOS arm64 CI bring-up (untracked, separate)

## Local build caching (arm64 now, x64 once prebuilts exist)

Caching is independent of the x86 prebuilt work: the arm64 build is already
primed and needs no x64 files.

### ccache

- Enable per build dir: `fx set <product>.<board> --release --ccache`
  (sets `use_ccache = true`).
- **`fx` does not propagate `CCACHE_DIR`** to build actions (observed: the
  build used the platform default cache even with `CCACHE_DIR` exported).
  Configure the default cache instead:
  - macOS: `~/Library/Caches/ccache` (`ccache --max-size=20G`, no env var)
  - linux-x64 (Thinkpad): set `CCACHE_DIR` in the shell *and* make sure it is
    visible to the build, or configure the default (`~/.cache/ccache`) with
    `ccache --max-size=20G`.
- Measured on this mac-arm64 checkout, arm64 `core`:
  - build green, 49,759 steps;
  - 20,588 ccache cacheable calls, 5.2 GB stored; first build was cold
    (~1 % hits), so expect high hit rates on rebuilds.
  - Cold build wall time is dominated by the first compile; subsequent
    rebuilds of either product reuse objects.

### Bazel disk cache

- `export FUCHSIA_BAZEL_DISK_CACHE=$HOME/.fuchsia-bazel-disk-cache`
- `export FUCHSIA_BAZEL_DISK_CACHE_SIZE=5G`
- The tree’s Bazel wrapper honours these; ~773 MB after the arm64 build.

### x64 cache (after the prebuilts land)

1. Install x64 prebuilts per this document.
2. `ccache --max-size=20G` (same cache serves both targets; keys include the
   target/compiler, so entries coexist).
3. `fx set bringup.x64 --release --ccache && fx build`
4. `fx set core.x64 --release --ccache && fx build`
5. Acceptance: both build green; `ccache -s` shows hits on a second run.

### Thinkpad checklist (linux-x64)

- [ ] `apple-t8122` checkout of this tree on the Thinkpad (issue #2 host).
- [ ] Inventory missing `prebuilt/**/x64/**` paths by running
      `fx set bringup.x64 --release` then `fx set core.x64 --release`.
- [ ] Fetch/generate x64 prebuilts (web_engine, web_engine_tests, bt-host,
      plus anything further discovered), recording package versions/sha256.
- [ ] Validate `bringup.x64` and `core.x64` builds and a boot smoke.
- [ ] Record provenance and how to refresh.
- [ ] Report back so zCore artifacts can be regenerated for x86.
