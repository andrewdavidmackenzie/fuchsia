# `terminal_session` — the zCore `terminal` product's session component

This package is **ours** (product-owned), not an upstream Fuchsia component. It
exists so that the zCore `terminal` product can start a GUI session without
patching shared Fuchsia components.

## What it is

A small CML realm (plus a ~40 line launcher binary) composed of existing
Fuchsia components:

```
terminal_session (this package)
├── element_manager   (Fuchsia)  — launches elements from URLs
├── tiling_wm         (Fuchsia)  — owns the scene, presents element views
├── ptysvc            (Fuchsia)  — session-scoped PTY provider (package copy)
└── terminal_session  (ours)     — proposes the terminal app as the main element
```

`element_manager`, `tiling_wm` and `ptysvc` are shipped as **subpackages** of
this package (the same pattern as `products/workbench/workbench_session`), so
the product only needs one cache-package entry.

## Why not the stock `tiles-session`?

Three things the product needs are product-specific, and none of them can be
expressed without either patching shared components or owning the session:

1. **Launching the app.** The terminal product has no element CLI, and
   `tiles-session` takes its element URL from its own structured config, which
   assembly cannot override for a prebuilt package. Our launcher hard-codes the
   product's element URL (`src/main.rs`), which is legitimate here because this
   component *is* product code.
2. **Offering shell prerequisites to elements.** The `elements` collection is
   declared in *this* manifest, so this product can offer what the terminal app
   needs to spawn a shell — `bin` / `boot-bin` (the shell binary),
   `fuchsia.hardware.pty.Device` (the PTY) and `fuchsia.process.Launcher` (the
   launch itself) — the shared `tiles-session` manifest cannot be given
   product-specific offers.
3. **Tracking upstream.** Owning ~200 lines of CML means the product's session
   wiring rebases as one unit, and no upstream component carries a
   product-specific default.

## How the shell gets its PTY

`fuchsia.hardware.pty.Device` is served in the boot realm by the bootstrap
`ptysvc`, which a session **cannot reach**: `ptysvc` lives in `bootstrap`, not in
`core`, and a session component cannot resolve `fuchsia-boot://` package URLs
(`SchemeNotRegistered`). There is no capability route from the session's parent
to that instance either.

So this session runs its **own** instance, from the `ptysvc` package in the
system image, and offers `fuchsia.hardware.pty.Device` to `#elements`. Three
things were needed to make that work:

1. **`ptysvc` had to be packaged for Bazel-assembled products.** Its BUILD.gn
   now exports a `fuchsia_package_archive` + `bazel_input_file`, and
   BUILD.bazel declares a `fuchsia_prebuilt_package`, so the archive can be
   added to the product's cache packages (`products/terminal/BUILD.bazel`).
2. **`ptysvc` must tolerate a missing boot log.** It calls
   `stdout_to_debuglog::init()`, which needs `fuchsia.boot.WriteOnlyLog` — a
   capability that only exists in the boot realm. The failure is now logged and
   ignored rather than fatal (the CML forwards no stdio, so a boot-realm
   instance is unaffected).
3. **The element needs a working `fuchsia.process.Launcher`.** The terminal app
   spawns its shell with `fdio::spawn_etc`, which always goes through
   `fuchsia.process.Launcher`. Without an explicit offer from this session the
   spawn failed with `ZX_ERR_PEER_CLOSED` on the launch message (the channel
   validated but the provider was absent), and the terminal app then panicked in
   its PTY task, taking the whole window down.

With those in place the element draws a real `$` prompt: the PTY is served by
this session's `ptysvc`, and the shell is `/boot/bin/sh` from `boot-bin`.

## Keyboard input

The session's scene manager only installs **keyboard** input handlers when the product says the
device class is supported. `products/terminal/BUILD.bazel` used to list only
`[BUTTON, TOUCHSCREEN]` (the upstream value), so the keyboard device was discovered and then marked
`Unsupported device type` in the input pipeline and `fuchsia.ui.input3.Keyboard` listeners never
received an event — the terminal wrote nothing to its PTY no matter what was typed.

The product now lists `[BUTTON, KEYBOARD, MOUSE, TOUCHSCREEN]`. With that,
`scene_manager` reports

```
supported_input_devices = ConsumerControls, Keyboard, Mouse, Touch
```

and `carnelian`'s key path feeds the PTY, so `echo hello` typed into the window runs in the shell.

Input can be scripted without a human at the window: QEMU's HMP monitor socket
(`~/.config/Fuchsia/ffx/emu/instances/<name>/monitor`, or wherever `ffx emu` put the instance) accepts `sendkey`, and
`ffx target screenshot` (or QMP `screendump`) reads the guest framebuffer back.

## Notes / known gaps

* The terminal element is launched with no argv, so `TerminalViewAssistant`
  passes no spawn command and `pty::ServerPty::spawn` uses its default,
  `/boot/bin/sh` (the session supplies `boot-bin`). That works, but the shell is
  implicit; making it explicit (element argv or a product-shaped shell package
  at `/pkg/bin/sh`) is future work.
* `fuchsia.session.scene.Manager` is offered by session-manager with a dynamic
  availability (`same_as_target`), so this session must pass it through with
  the same availability; it reaches `tiling_wm` and `PresentRootView` is
  processed (verified: `Frame display-list contains 1 resolved layer`).
* On a machine with more than one display coordinator (e.g. a bochs
  framebuffer *and* a virtio-gpu), which one Scenic attaches to is a race, and
  a virtio-gpu coordinator can report `Display output is not active.` The
  session is display-agnostic; see issue #523 for the zCore status.
