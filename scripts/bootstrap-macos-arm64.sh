#!/usr/bin/env bash
# Copyright 2026 The Fuchsia Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

# Bootstrap a macOS aarch64 host to build this fork.
#
# Upstream dropped macOS host support in 2025 (bug 419872734 / 408241554);
# this fork restores it. This script provisions everything a bare git
# clone of this repository needs to run `fx set <product>.<board>` and
# `fx build` on an Apple Silicon Mac:
#
#   1. Homebrew bridges for tools with no mac CIPD packages (jq, fastboot).
#   2. CIPD prebuilts at this tree's pinned versions (see
#      scripts/mac-arm64-prebuilts.ensure, including packages the jiri
#      manifests stopped listing for mac but which are still published).
#   3. Git submodules (third_party/ content).
#   4. The `integration` repository at the pinned revision, plus the
#      `.jiri_manifest` and jiri snapshot stubs that build files expect
#      from a jiri checkout.
#   5. The jiri-generated build-info files and python wheels.
#
# Notes:
#   - macOS /bin/bash is 3.2; run `fx build` with a newer bash first in
#     PATH (e.g. `brew install bash` then PATH=/opt/homebrew/bin:$PATH).
#   - The build pins Bazel via USE_BAZEL_VERSION=8.5.1.
#   - `cipd ensure` defines the complete desired state: always run it
#     with the full scripts/mac-arm64-prebuilts.ensure file, never a
#     subset, or other packages will be cleaned up.

set -euo pipefail

FUCHSIA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "${FUCHSIA_DIR}"

INTEGRATION_REVISION=3dd6fa29fdb878c4e0a566179533f66e4ac63b7a

log() { echo "[bootstrap-macos] $*"; }

# 1. Homebrew bridges for tools without mac CIPD packages.
for tool in jq fastboot; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    log "ERROR: '${tool}' not found. Install it with Homebrew:"
    log "  brew install jq android-platform-tools"
    exit 1
  fi
done

# fx build's wrapper scripts are executed through `#!/usr/bin/env bash` and
# use bash 4+ features (empty array expansion under `set -u`); the system
# /bin/bash is 3.2, so a newer bash must be first on PATH.
if [ ! -x /opt/homebrew/bin/bash ]; then
  log "ERROR: Homebrew bash not found at /opt/homebrew/bin/bash. Install it:"
  log "  brew install bash"
  exit 1
fi

# ccache is optional (a local build cache); install it if missing and
# configure safe defaults for the prebuilt toolchain. Skipped silently on
# machines without Homebrew packages.
if command -v ccache >/dev/null 2>&1; then
  # The prebuilt clang's mtime is not a reliable version signal; hash the
  # compiler binary instead so cache entries are never reused across
  # toolchain updates.
  ccache --set-config compiler_check=content >/dev/null 2>&1 || true
  ccache --set-config max_size=10G >/dev/null 2>&1 || true
elif brew install ccache >/dev/null 2>&1; then
  ccache --set-config compiler_check=content >/dev/null 2>&1 || true
  ccache --set-config max_size=10G >/dev/null 2>&1 || true
  log "Installed ccache (use 'fx set ... --ccache' to enable the build cache)."
else
  log "NOTE: ccache not installed; builds will not be cached."
  log "      brew install ccache && fx set ... --ccache to enable."
fi
mkdir -p prebuilt/third_party/jq/mac-arm64/bin
ln -sf "$(command -v jq)" prebuilt/third_party/jq/mac-arm64/bin/jq
mkdir -p prebuilt/third_party/fastboot
ln -sf "$(command -v fastboot)" prebuilt/third_party/fastboot/fastboot

# 2. CIPD prebuilts.
CIPD="${FUCHSIA_DIR}/.cipd-client"
if [ ! -x "${CIPD}" ]; then
  log "Downloading CIPD client..."
  curl -sSL "https://chrome-infra-packages.appspot.com/client?platform=mac-arm64&version=latest" \
    -o "${CIPD}"
  chmod +x "${CIPD}"
fi
log "Ensuring prebuilts (this downloads several GB the first time)..."
ENSURE="${FUCHSIA_DIR}/scripts/mac-arm64-prebuilts.ensure"
if [ "${PREBUILTS_MINIMAL:-0}" = "1" ]; then
  # CI profile: drop developer-only tools with no references in the build
  # graph (see scripts/filter-prebuilts-ensure.py) to shrink the download.
  ENSURE="$(mktemp /tmp/prebuilts.XXXXXX.ensure)"
  "${FUCHSIA_DIR}/scripts/filter-prebuilts-ensure.py" \
    "${FUCHSIA_DIR}/scripts/mac-arm64-prebuilts.ensure" -o "${ENSURE}"
fi
"${CIPD}" ensure -root "${FUCHSIA_DIR}" -ensure-file "${ENSURE}"

# 3. Git submodules.
log "Updating submodules..."
git submodule update --init --depth 1 --jobs 8

# Apply local patches to submodules (idempotent: skipped when already
# present, e.g. in trees that carry the change in a submodule fork).
for patch in "${FUCHSIA_DIR}"/scripts/patches/*.patch; do
  [ -e "$patch" ] || continue
  case "$(basename "$patch")" in
    perfetto-*) sub_dir="third_party/perfetto" ;;
    *) log "ERROR: no submodule mapping for $(basename "$patch")"; exit 1 ;;
  esac
  if git -C "${FUCHSIA_DIR}/${sub_dir}" apply --check "$patch" 2>/dev/null; then
    log "Applying $(basename "$patch") to ${sub_dir}..."
    git -C "${FUCHSIA_DIR}/${sub_dir}" apply "$patch"
  else
    log "$(basename "$patch") already present; skipping."
  fi
done

# Resolve case-insensitive filename collisions inside submodules (macOS;
# the resolver is a no-op on case-sensitive filesystems). Bionic's uapi
# headers contain e.g. xt_CONNMARK.h and xt_connmark.h, which collapse
# into one physical file here and leave one of the two names with the
# wrong content.
log "Resolving submodule filename case collisions..."
python3 "${FUCHSIA_DIR}/scripts/fix-submodule-case-collisions.py" \
  "${FUCHSIA_DIR}/third_party/android/platform/bionic"

# 4. integration repo and jiri stubs.
if [ ! -d integration/.git ]; then
  log "Cloning integration repository..."
  git clone https://fuchsia.googlesource.com/integration integration
  git -C integration checkout --quiet "${INTEGRATION_REVISION}"
fi
git -C integration update-ref JIRI_HEAD "${INTEGRATION_REVISION}"

if [ ! -f .jiri_manifest ]; then
  cat > .jiri_manifest <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<manifest>
  <imports>
    <import name="integration"
            manifest="flower"
            remote="https://fuchsia.googlesource.com/integration"
            revision="${INTEGRATION_REVISION}"/>
  </imports>
</manifest>
EOF
fi

FUCHSIA_SHA="$(git rev-parse HEAD)"
mkdir -p .jiri_root/update_history
cat > .jiri_root/update_history/latest <<EOF
<snapshot>
  <projects>
    <project name="fuchsia"
             path="."
             remote="https://fuchsia.googlesource.com/fuchsia"
             revision="${FUCHSIA_SHA}"/>
    <project name="integration"
             path="integration"
             remote="https://fuchsia.googlesource.com/integration"
             revision="${INTEGRATION_REVISION}"/>
  </projects>
  <packages>
  </packages>
</snapshot>
EOF

# 5. Jiri-generated files (hooks that normally run after `jiri update`).
# BSD readlink lacks -f; provide a shim for the hooks that use it.
SHIM="$(mktemp -d)"
printf '#!/bin/bash\nif [ "$1" = "-f" ]; then shift; exec realpath "$@"; fi\nexec /usr/bin/readlink "$@"\n' \
  > "${SHIM}/readlink"
chmod +x "${SHIM}/readlink"
trap 'rm -rf "${SHIM}"' EXIT

log "Generating build-info files..."
PATH="${SHIM}:$PATH" bash build/info/create_jiri_hook_files.sh

# Jiri normally writes build/cipd.gni from the manifests' internal-package
# `flag` attributes; a public checkout gets `internal_access = false`.
cat > build/cipd.gni <<'EOF'
# Copyright 2026 The Fuchsia Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

# Jiri writes //.jiri_root/prebuilt.json to record whether internal packages
# were fetched.
if (path_exists("//.jiri_root/prebuilt.json")) {
  _prebuilt_json = read_file("//.jiri_root/prebuilt.json", "json")
  internal_access = _prebuilt_json.internal_access
} else {
  internal_access = false
}
EOF

log "Extracting python wheels..."
if ls prebuilt/third_party/pydantic-core-wheel/*.whl >/dev/null 2>&1; then
  PATH="${SHIM}:$PATH" bash tools/build/scripts/extract_pydantic_core_wheel.sh
fi
if ls prebuilt/third_party/protobuf-py3-wheel/*.whl >/dev/null 2>&1; then
  PATH="${SHIM}:$PATH" bash tools/build/scripts/extract_protobuf_py3_wheel.sh
fi

log "Done. Next:"
log "  PATH=/opt/homebrew/bin:\$PATH USE_BAZEL_VERSION=8.5.1 \\"
log "    ./scripts/fx set bringup.qemu-arm64 --ccache"
log "  PATH=/opt/homebrew/bin:\$PATH USE_BAZEL_VERSION=8.5.1 ./scripts/fx build"
