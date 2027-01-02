# Patches zCore carries in this Fuchsia checkout

zCore boots Fuchsia product images (ZBI + fxfs system image) on its own kernel
(issue `andrewdavidmackenzie/zCore#523`). The Fuchsia tree in this repository is
therefore not pristine: it carries a small, deliberate set of patches. This file
is the authoritative list.

Rules for this list:

* Every entry is a **separate, reviewable change** with a stated reason, and
  either a way to verify it or a way to revert it.
* Anything that is only a debugging aid (verbose logging, coloured test
  backgrounds, temporary probes) must **not** be carried; revert it before
  adding an entry here.
* Environment-specific workarounds live at the *product* or *board* level, never
  in shared defaults, so that upstream behaviour is unchanged for other
  products.

Last updated: 2026-12-16 (D3: terminal session GUI, PTY, keyboard input).

---

## 1. `products/terminal/terminal_session/` — product-owned session (new)

A small package that is *ours*, used as the `terminal` product's session:

```
terminal_session (ours)      proposes the terminal element, ~40 lines of Rust
├── element_manager          launches the element by URL
├── tiling_wm                owns the scene, presents the element's view
└── ptysvc                   session-scoped PTY provider (see §2)
```

It exists because the product has no element CLI and the stock `tiles-session`
reads its element URL from structured config that assembly cannot override for a
prebuilt package. Owning the CML also lets the product offer what its element
needs (`bin`/`boot-bin`, `fuchsia.hardware.pty.Device`,
`fuchsia.process.Launcher`) without patching shared manifests.

**Verify:** boot the `terminal` product; the session logs
`Launching session …/terminal_session.cm`, `tiling_wm` presents the view
(`Frame display-list contains 1 resolved layer`), and a `$` prompt appears.

See `products/terminal/terminal_session/README.md` for the details.

## 2. `src/bringup/bin/ptysvc` — usable from a session

Three changes, all needed because a session **cannot** use the bootstrap
`ptysvc` (it lives in `bootstrap`, not `core`, and a session cannot resolve
`fuchsia-boot://` URLs):

* `BUILD.gn` + `BUILD.bazel`: export the package for Bazel-assembled products
  (`fuchsia_package_archive` + `bazel_input_file` + `fuchsia_prebuilt_package`),
  the same shape `products/workbench/workbench_session` uses.
* `meta/ptysvc.cml`: `fuchsia.boot.WriteOnlyLog` availability `optional` (the
  boot log only exists in the boot realm).
* `src/main.rs`: a failed `stdout_to_debuglog::init()` is logged and ignored
  instead of being fatal. Its CML forwards no stdio, so boot-realm instances are
  unaffected; a session instance simply has no log sink. Before this change a
  session instance exited with code 1 immediately.

**Verify:** `[ptysvc]` starts inside the session and the terminal element draws a
shell prompt instead of silently having no PTY.

## 3. `products/terminal/BUILD.bazel` — product wiring

* adds `//products/terminal/terminal_session` and `//src/bringup/bin/ptysvc` to
  the system image's package list;
* sets `ui.supported_input_devices` to
  `[button, keyboard, mouse, touchscreen]`. **This is a real gap**: with the
  upstream `[button, touchscreen]` the input pipeline discovers the keyboard,
  marks it `Unsupported device type`, and never installs keyboard handlers —
  so `fuchsia.ui.input3.Keyboard` clients (carnelian) never see a key and the
  terminal writes nothing to its PTY.
* keeps the D2-era serial-log forwarding for the UI subtrees and virtcon off the
  display (see `zCore#523`).

`products/terminal/BUILD.gn` registers the two Bazel inputs.

**Verify:** `ffx inspect show core/ui/scene_manager` reports
`supported_input_devices = ConsumerControls, Keyboard, Mouse, Touch` and
`devices_connected = 4`; typing reaches the shell.

## 4. `src/ui/bin/terminal/meta/terminal.cml` — FlatlandFactory

Grant `fuchsia.ui.composition.FlatlandFactory`. Carnelian's Flatland view
strategy creates its viewport through it; without the grant the element cannot
create a view on Flatland.

## 5. `src/ui/bin/terminal/src/ui/terminal_scene.rs` — redundant `.clone()`

Removes a `clippy::redundant_clone`. This build compiles the tree with
`-D warnings`, so the lint is a build error, not a style preference. (Also sent
as its own PR: fork PR #6.)

## 6. `src/ui/scenic/bin/main.cc` — startup completer guard

Nil-checks the startup completer before invoking it. On this product Scenic can
tear down the display/coordinator path before the (deferred) completer runs;
without the guard Scenic aborts instead of exiting cleanly.

## 7. `boards/emulation/virtio/BUILD.gn` — msd-virtio-gpu manifest name

`driver_components` for the `msd-virtio-gpu` package pointed at
`meta/msd_virtio.cm`, which the package does not install (it installs
`meta/msd-virtio-gpu.cm`). Driver-index therefore logged `ManifestNotFound` and
Magic/Magma never bound. This is simply a wrong name; note that Magma is *not*
usable on x64 anyway — `driver_host` rejects `msd-virtio.so` for referencing the
restricted symbol `pthread_create`, and x64 products use the goldfish (FEMU) or
lavapipe (software) ICDs instead.

## 8. `src/lib/assembly/platform_configuration/src/subsystems/driver_framework.rs`
   — driver-index idle stop (already merged upstream in this fork, PR #7)

`StopOnIdleTimeoutMillis` 10000 → -1. zCore's cold base-driver list resolution
takes ~11 s (Zircon: <1 s), so the index exited before indexing the base package
drivers and `network-device` never bound. Tracked in `zCore#956` with a revert
test; costs ~5 MB RSS.

---

## 9. qemu-arm64 board features + lavapipe defaults — aarch64 GUI

Three coordinated changes, all still required on Fuchsia main
`1e947dbc8f3d` (checked by rebasing onto `origin/main` in a separate worktree;
see also the local `aarch64-qemu-gpu-lavapipe` branch there):

* `boards/qemu-arm64/BUILD.bazel`: add `fuchsia::vulkan_gpu` and
  `fuchsia::input` to `provided_features` (the generic `boards/arm64` and
  `boards/x64` boards have them; `boards/qemu-arm64` does not).
* `src/lib/assembly/platform_configuration/src/subsystems/graphics.rs`:
  allow lavapipe by default on eng builds for non-x64 (the non-x64 default was
  magma-only).
* `src/lib/assembly/platform_configuration/src/subsystems/component.rs`:
  match it in `default_lavapipe` (`BuildType::Eng`, all arches) and drop the
  now-unused `Architecture` import. The two files are a `LINT.IfChange` pair.

Why: without the board features the graphics subsystem never runs, so
`vulkan_loader`/`libvulkan_lavapipe` are absent from the image. With them, the
only non-x64 ICD default is magma, and arm64 magma is `msd-virtio.so`, which
`driver_host` rejects for the restricted symbol `pthread_create` (see patch 7).
Scenic therefore logged `SCENIC IS WAITING FOR VULKAN TO BE AVAILABLE` and the
display stayed inactive. With these changes the image contains
`vulkan_loader` + `libvulkan_lavapipe` and Scenic initializes its Vulkan
renderer; the next aarch64 blocker is executor liveness under session load
(zCore #1048/#1049), not Vulkan packaging.

## 10. session-chain CML routing — console-tool capability set to the session shell

`src/session/bin/session_manager/meta/session_manager.core_shard.cml` and
the regenerated `session_manager.cml.golden` (fork commit aa34d9e58b2a +
golden update): route the boot-realm console-launcher capability set through
component_manager builtins → core realm → session-manager → session →
elements → terminal.cm (`availability: optional`, so an unrouted protocol
degrades to a clean per-tool error instead of blocking the app from
starting). Without the policy patch below this routing alone still yields
PEER_CLOSED; the two patches are one logical change.

## 11. `src/security/policy/component_manager_policy_{userdebug,eng}.json5` — allow the terminal session to request the console-tool capabilities

Patch 10's CML routing delivers the console-tool capability set
(fuchsia.kernel.RootJob/RootJobForInspect/DebugResource/InfoResource/
ProfileResource/TracingResource/Stats, fuchsia.boot.{ReadOnly,WriteOnly}Log)
through the session chain to `terminal.cm`, but every request is still denied
by component_manager's **capability security policy**: the root component
manager serves these builtins only to the monikers listed in
`src/security/policy/component_manager_policy_<build_type>.json5`, and the
terminal session is not among them. The denial happens at the builtin's serve
path and the client sees only `ZX_ERR_PEER_CLOSED` (zCore #1142's
`task-utils/walker: cannot obtain root job` failure) — the CML routing alone
is necessary but not sufficient.

Stock Fuchsia designates `/toolbox` (the sshd shell realm) as the shell
environment for these tools — every capability the console tools need lists
`/toolbox` in `target_monikers`. This product's shell realm is instead the
session-realm terminal (`core/session-manager/session:session/elements`):
its shell spawns the tools and they inherit `elements:main`'s namespace, so
`elements:main` is the policy requester. The patch adds
`/core/session-manager/session:session/elements:**` beside every existing
`/toolbox` entry in the `userdebug` and `eng` policies (the `user` policy is
untouched — locked-down production builds do not get an interactive shell).
Policy targets for capabilities the CML chain does not route are inert, so
the superset is safe. Verified: `ps` (RootJob), `dlog` (ReadOnlyLog, not
policy-gated) and the rest of the console-tool set run from the terminal
session shell after this patch plus the routing patch.

## Deliberately **not** carried

* **No Vulkan ICD override.** The platform default on x64 eng builds allows the
  goldfish (FEMU host GPU) and lavapipe (software) ICDs. An earlier
  `vulkan_icd { allow_goldfish: false, allow_lavapipe: true }` override made
  Scenic crash on FEMU. ICD choice is environment-specific and belongs to the
  board/product, not to this work. (Patch 9 changes the non-x64 *default* and
  board features for qemu-arm64; it does not override the ICD list.)
* **No changes to shared components** (`tiles-session`, `element_manager`,
  `session_manager`, `tiling_wm`, `terminal_view.rs`). All temporary debugging
  changes made while bringing the GUI up were reverted.
* **No kernel-side changes in this tree.** Kernel work happens in the zCore
  repository.

## Related harnesses (zCore repository, local)

* `tools/scripts/zcore-gui-boot.sh` — boot a product image on zCore headless,
  dump each display over QMP, poll the serial for a marker, inject keystrokes
  through QEMU's HMP monitor.
* `tools/scripts/fuchsia-d2-boot.sh`, `fuchsia-import-*` — already tracked
  there for the D2 milestones.
