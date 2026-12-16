# Building Fuchsia on a macOS aarch64 host

This fork restores macOS (Apple Silicon) as a *host* platform for building
Fuchsia and for running the resulting images under QEMU. Upstream dropped
macOS host support in 2025; everything described here is what it takes to
bring it back, and why each piece exists.

The companion script is [`scripts/bootstrap-macos-arm64.sh`](/scripts/bootstrap-macos-arm64.sh),
and the pinned prebuilts it installs are listed in
[`scripts/mac-arm64-prebuilts.ensure`](/scripts/mac-arm64-prebuilts.ensure).

## Quick start

On an Apple Silicon Mac with Xcode installed:

```sh
brew install bash jq android-platform-tools   # bash ≥ 5 for fx, jq + fastboot bridges
git submodule update --init --depth 1 --jobs 8

scripts/bootstrap-macos-arm64.sh              # provisions prebuilts + build-info files

export PATH=/opt/homebrew/bin:$PATH USE_BAZEL_VERSION=8.5.1
fx set bringup.qemu-arm64 --ccache
fx build

fx emu --headless --console                   # boots via UEFI + HVF; serial on console
```

`fx emu stop` shuts the emulator down. A successful boot ends with
`[driver_manager.cm] INFO: Bootup completed.` on the serial console.

### Local build caching

See [`docs/local-build-caching.md`](/docs/local-build-caching.md) for the
full picture (both hosts, the Bazel disk cache, and validation numbers).

`--ccache` routes C/C++ compiles through [ccache](https://ccache.dev),
which the bootstrap installs and configures (content-based compiler
checking, since the prebuilt clang's mtime is not a reliable version
signal; 10 GB cache). It can be added or removed by re-running
`fx set` with/without the flag. Two caveats:

* the build drops `-Werror` while ccache is enabled
  (`build/config/BUILD.gn`), so cached builds are less strict — leave the
  flag off when hunting for portability warnings;
* set `CCACHE_BASEDIR` to the checkout root (and `CCACHE_NOHASHDIR=true`)
  if you move build directories around, so absolute paths don't defeat
  cache hits.

Rust compiles are not cached locally — sccache is not wired into this
tree (see issue #4).

## How the pieces fit

### 1. Prebuilt provisioning (`scripts/mac-arm64-prebuilts.ensure`)

The tree consumes its toolchain and data prebuilts from CIPD paths under
`prebuilt/`. Upstream installs these with jiri, which selects packages by
the `platforms=` attributes in `manifests/toolchain` and `manifests/prebuilts`.
That mechanism is Linux-only in practice: many packages dropped their mac
platform tags when macOS support was removed, and jiri itself is not
distributed for mac-arm64 here.

The `.ensure` file is therefore maintained as the *complete, pinned* desired
state and installed with `cipd ensure` (never a subset — `cipd ensure`
prunes anything not listed). It is derived from the manifests at the tree's
pinned `integration` revision, plus a few packages that are *not* tagged for
mac but are still published and required when a mac host cross-builds:

| Extra package | Why a mac host needs it |
| --- | --- |
| `fuchsia/third_party/sysroot/focal` | the `linux_arm64` starnix cross-toolchain compiles against the Ubuntu 20.04 sysroot regardless of host OS |
| `fuchsia/third_party/edk2` | arm64 emulator boots via UEFI; `ffx emu` loads `QEMU_EFI.fd` from this package |
| `fuchsia/firmware/arm-trusted-firmware-qemu-bios` | arm64 TCG/secure-world firmware for the emulator |
| `fuchsia/tools/buildidtool/mac-arm64` | the GN build references the prebuilt buildidtool by default (`use_prebuilt_buildidtool = true`) |

`jq` and `fastboot` have no mac CIPD packages at these pins; the bootstrap
script symlinks Homebrew binaries into `prebuilt/third_party/...` as bridges.

For **Linux** hosts, `scripts/bootstrap.sh` generates the equivalent ensure
file from the tree's jiri manifests with
`scripts/generate-prebuilts-ensure.py` (Linux platforms are properly tagged
in the manifests, so no hand maintenance is needed there; jq and fastboot
come from CIPD). The generated file skips the large debug-symbol packages
that a product build does not consume. The macOS file cannot be generated
the same way because it also carries the packages that are still published
for mac-arm64 but no longer tagged for it in the manifests.

Continuous integration (`.github/workflows/build.yml`) runs the full
bootstrap + `fx set bringup.qemu-arm64` + `fx build` on macOS arm64, Linux
x64 and Linux arm64 hosts on every PR to `apple-t8122`, plus an emulator
boot smoke test (`scripts/ci/emulator-smoke.sh`) on macOS.

### 2. The Bazel workspace runs on the mac execution platform

Host tools are built by Bazel on a platform declared in
`//build/bazel/platforms` (`mac_arm64`, constraints `@platforms//os:macos` +
`@platforms//cpu:arm64`). A number of rules assumed `linux-x64`:

* The clang C++ toolchain now links the toolchain's static `libc++.a`
  (the macOS SDK's system libc++ is too old for this tree) — the path must
  be spelled relative to the Bazel execroot (`external/<repo>/lib/libc++.a`)
  and the file must be in `libcxx_runtime_libs` so it appears in action
  sandboxes. Bazel's `CcStrip` invokes `llvm-strip -S -p`, which rejects
  `-p` on Mach-O, so toolchains targeting mac enable the built-in
  `no_stripping` feature; the GN side keeps doing its own stripping.
* `can_host_build_fuchsia` (which gates everything carrying
  `check_host_compatibility`, including product assembly) accepted Linux
  hosts only; it now accepts `@platforms//os:osx` as well.
* The emulator SDK tools: the IDK does not ship the Android emulator, so the
  generated SDK declares *placeholder* `aemu_internal_<arch>` filegroups.
  The placeholder is now injected per architecture, since
  `fuchsia_toolchain_info` references `aemu_internal_<host arch>`.

### 3. Vendored Rust crates: platform conditions

`third_party/rust_crates` is generated by cargo-bazel/gnaw tooling that only
understands the platforms upstream builds for. Three systematic gaps were
closed by hand (see *caveats* below):

1. `target_compatible_with` selects listed only fuchsia/linux triples, which
   marked every vendored crate incompatible when Bazel built Rust host tools
   on mac. The darwin triples (`aarch64/x86_64-apple-darwin`) were added to
   all 651 selects.
2. cfg(unix)-scoped dependencies (libc for `getrandom`, `mio`, `socket2`, …)
   were rendered as linux-triple-only selects; the darwin triples were added
   with the same labels. `iana-time-zone` gained its `core-foundation-sys`
   dependency on darwin, and `syn`/`tokio` gained the feature-unified
   entries (fold/visit, fs/process/signal + tokio-macros) they receive on
   linux.
3. `ring`'s pregenerated arm64 assembly comes in ELF (`linux64`) and Mach-O
   (`ios64`) flavors; the compat build selected `linux64` unconditionally,
   which assembles to *empty objects* on mac. The `is_macos_arm64` config
   setting (a strict specialization of `@platforms//cpu:arm64`, so Bazel
   resolves it unambiguously) selects the `ios64` files.

The gnaw-generated `third_party/rust_crates/BUILD.gn` additionally had
platform conditions baked to literal `false` for every non-Linux OS; these
were restored to real `current_os` comparisons so e.g. `iana-time-zone`
links `core-foundation-sys` on mac hosts.

### 4. Source-level portability fixes

All of these are `#if defined(__APPLE__)` / cfg-gated and no-ops on Linux:

* `size_t` vs `uint64_t` are distinct types on Darwin (`unsigned long` vs
  `unsigned long long`) — fixed `std::min` deduction and printf formats
  (`PRIx64`) in minfs and the unwinder.
* No `<elf.h>` on mac: the unwinder and the ffx profiler include musl's
  self-contained definitions from `src/lib/unwinder/compat/macos/elf.h`.
* `dl_iterate_phdr` / local ELF unwinding does not exist on mac:
  `UnwindLocal` reports no frames there.
* Linux-only functionality that cannot work on mac is stubbed rather than
  excluded, so dependents keep compiling unchanged:
  * `usb_rs` (Linux usbdevfs backend) — a `usb_darwin` backend that reports
    no devices and errors on interface operations.
  * ffx `vsock_connector` (AF_VSOCK is Linux-only) — a connector that
    resolves CIDs but fails at connect time.
  * `net-cli` pcap filter compilation (binds C libpcap, only built for
    Fuchsia/Linux hosts).
* `escher` resolves its executable-relative paths via `_NSGetExecutablePath`;
  curl uses its own `Curl_memrchr` (glibc's `memrchr` does not exist on mac)
  and links `SystemConfiguration` for proxy detection.
* ffx embeds its version metadata in `__FFX_*` Mach-O segments on mac; the
  post-link `llvm-objcopy --update-section` step uses the matching
  `<segment>,<section>` names.

### 5. The emulator launch chain

`fx emu` on mac needed four fixes beyond the prebuilts:

1. **Tool paths**: the generated `ffx-config.json` overrode
   `sdk.overrides.*` with linux-x64 binaries. On mac the overrides point at
   the mac QEMU package (`qemu-system-aarch64`, the only system emulator it
   ships) and the default engine is `qemu` (aemu/crosvm are not published
   for mac).
2. **dyld stripping**: the prebuilt QEMU links `@rpath/libz.1.dylib` without
   embedding an rpath and relies on dyld's *fallback* search paths. Apple's
   system binaries (`/bin/bash`, `/usr/bin/env`) strip `DYLD_*` variables
   from the environment when they load, and `fx` launches ffx through
   several shell scripts — so the variable cannot simply be exported in the
   user's shell. `fx` re-establishes `DYLD_FALLBACK_LIBRARY_PATH` (helping
   single-hop launches), and ffx itself sets it on the emulator child
   process on macOS, which is robust regardless of the shells in between.
3. **Flag dialect**: the flag templates emitted the FEMU-style
   `-enable-hvf,highmem=off`. Vanilla QEMU 11 rejects that option; the
   templates now use `-accel hvf` (the default `highmem` setting works on
   Apple Silicon with the 8 GiB default device memory).
4. **Virtual devices**: only the `_with_tests` product bundles listed the
   arm64 emulator devices, so `ffx emu start` refused the plain
   `bringup.qemu-arm64` bundle; the bundle now carries the standard arm64
   emu devices.

### 6. Build-time self-tests

The `//build/api` python tests run during `fx build`. Their mac failures
were environment assumptions: unresolved `/var` → `/private/var` symlinks
(macOS TMPDIR), the `darwin-<arch>` host tag (should be `mac-<arch>`), and
the Linux-only `os.sched_getaffinity` (falls back to `os.cpu_count()`).

## Caveats

* **Regenerating vendored files reverts hand-edits.** `fx
  update-rustc-third-party` (cargo-bazel/gnaw) and `fx bazel2gn` regenerate
  the files described in §3 from tooling that does not know about darwin.
  The darwin entries and restored `current_os` conditions must be re-applied
  after such a regeneration — or the generators must be taught about the
  mac platform first.
* **Cross-CPU emulation is not available.** The mac QEMU package ships only
  `qemu-system-aarch64`; x64 images built on a mac cannot be booted locally
  (build-only). Linux x64 hosts keep `qemu-system-x86_64` and aemu.
* **Linux is unchanged.** Every mac fix is guarded (`is_mac`, `current_os ==
  "mac"`, `#[cfg(target_os)]`, `host_os == "mac"`); the Linux x64 flow —
  jiri checkout, `fx set`, `fx build` — does not execute any of the mac
  branches. The ffx config overrides and flag templates keep their exact
  historical values on Linux.
