# Local build caching

How to make rebuilds of this tree fast on the hosts this fork builds on:
Apple Silicon Macs (arm64 target) and the linux-x64 Thinkpad (x64 target).
Two independent caches are involved:

* **ccache** caches C/C++ compiles across build directories, products and
  checkouts on the same machine.
* The **Bazel disk cache** caches Bazel-built outputs (IDK generation and
  other Bazel steps).

Rust compiles are not cached locally — sccache is not wired into this tree
(issue #4).

## ccache

Enable per build directory:

```sh
fx set <product>.<board> --release --ccache
```

(or `--no-ccache` to disable). `--ccache` sets `use_ccache = true`, which
prefixes every C/C++ compile with `ccache` in both the Fuchsia and Zircon
toolchains (`build/toolchain/ccache.gni`,
`build/toolchain/clang_toolchain.gni`). The flag can be added or removed
at any time by re-running `fx set`.

One cache serves every target: cache keys include the preprocessed source
and the compiler content, so x64 and arm64 build entries coexist in the
same cache without collisions.

### Configure the platform-default cache

Configure ccache's platform-default cache directory rather than
`CCACHE_DIR`: every shell, build directory and checkout then shares one
cache without depending on environment variables reaching the build
actions.

| Host | Default cache dir | Config file |
| --- | --- | --- |
| macOS | `~/Library/Caches/ccache` | `~/Library/Preferences/ccache/ccache.conf` |
| Linux | `~/.cache/ccache` | `~/.config/ccache/ccache.conf` |

On Linux:

```sh
mkdir -p ~/.config/ccache
cat > ~/.config/ccache/ccache.conf <<'EOF'
# The prebuilt clang's mtime is not a reliable version signal; hash the
# compiler binary content so cache entries are never reused across
# toolchain updates.
compiler_check = content
max_size = 20G
EOF
```

On macOS this is done by
[`scripts/bootstrap-macos-arm64.sh`](/scripts/bootstrap-macos-arm64.sh)
(10 GB cache); on Linux,
[`scripts/bootstrap.sh`](/scripts/bootstrap.sh) applies the same
`compiler_check` and a 20 GB cap whenever ccache is present.

### Installing ccache

* macOS: `brew install ccache` (done by the mac bootstrap).
* Linux, with root: `sudo dnf install ccache` (Fedora) or
  `sudo apt install ccache` (Debian/Ubuntu).
* Linux, without root: the distro RPM also works user-locally — its
  shared-library dependencies (libfmt, libhiredis, libzstd, libxxhash)
  are part of a stock Fedora Workstation install:

  ```sh
  dnf download ccache
  rpm2cpio ccache-*.rpm | cpio -idm
  install -m 755 usr/bin/ccache ~/.local/bin/ccache   # ~/.local/bin on PATH
  ```

### Caveats

* The build drops `-Werror` while ccache is enabled
  (`build/config/BUILD.gn`), so cached builds are less strict — leave the
  flag off when hunting for portability warnings.
* Set `CCACHE_BASEDIR` to the checkout root (and `CCACHE_NOHASHDIR=true`)
  if you move build directories between checkouts, so absolute paths
  don't defeat cache hits.
* Enabling `--ccache` on an existing build directory changes every
  compile command, so ninja rebuilds all C/C++ objects once (through
  ccache); that rebuild populates the cache.

## Bazel disk cache

Export in your shell profile (`~/.bashrc`):

```sh
export FUCHSIA_BAZEL_DISK_CACHE=$HOME/.fuchsia-bazel-disk-cache
export FUCHSIA_BAZEL_DISK_CACHE_SIZE=5G
```

[`build/bazel/wrapper.bazel.sh`](/build/bazel/wrapper.bazel.sh) passes
these to Bazel as `--disk_cache` plus background garbage collection at
the given size. The cache is shared by all Fuchsia checkouts on the
machine; the path must be absolute.

## Validation (linux-x64 Thinkpad, 12 cores, Fedora 44)

Measured with ccache 4.12.3, `compiler_check = content`,
`max_size = 20G`, cache dir `~/.cache/ccache`, Bazel disk cache 5G:

(fill in after builds)
