#!/usr/bin/env bash
# Copyright 2026 The Fuchsia Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

# Bootstrap a host to build this fork.
#
# macOS (arm64): provisions everything a bare git clone of this repository
# needs; see scripts/bootstrap-macos-arm64.sh and
# docs/macos-arm64-host.md for details.
#
# Linux (x64 / arm64): the same recipe, but the prebuilts ensure file is
# generated from the tree's jiri manifests (Linux platforms are properly
# tagged there), and jq/fastboot come from CIPD instead of Homebrew.
#
# After this script, run:
#   PATH=/opt/homebrew/bin:$PATH USE_BAZEL_VERSION=8.5.1 fx set bringup.qemu-arm64
#   PATH=/opt/homebrew/bin:$PATH USE_BAZEL_VERSION=8.5.1 fx build

set -euo pipefail

FUCHSIA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "${FUCHSIA_DIR}"

if [[ "$(uname -s)" != "Linux" ]]; then
  exec "${FUCHSIA_DIR}/scripts/bootstrap-macos-arm64.sh" "$@"
fi

log() { echo "[bootstrap-linux] $*"; }

case "$(uname -m)" in
  x86_64) PLATFORM="linux-x64" ;;
  aarch64) PLATFORM="linux-arm64" ;;
  *) log "ERROR: unsupported machine $(uname -m)"; exit 1 ;;
esac

# ccache is optional (a local build cache); configure safe defaults for the
# prebuilt toolchain when it is present. Installing it needs root on Linux:
#   sudo dnf install ccache   # Fedora
#   sudo apt install ccache   # Debian/Ubuntu
if command -v ccache >/dev/null 2>&1; then
  # The prebuilt clang's mtime is not a reliable version signal; hash the
  # compiler binary instead so cache entries are never reused across
  # toolchain updates.
  ccache --set-config compiler_check=content >/dev/null 2>&1 || true
  ccache --set-config max_size=20G >/dev/null 2>&1 || true
else
  log "NOTE: ccache not installed; C/C++ builds will not be cached."
  log "      sudo dnf install ccache (or apt install ccache), then"
  log "      'fx set <product>.<board> --ccache' to enable the build cache."
fi

# 1. Prebuilts: generate the complete desired state from the manifests and
#    install it with CIPD. Always run `cipd ensure` with the full file,
#    never a subset, or other packages will be cleaned up.
CIPD="${FUCHSIA_DIR}/.cipd-client"
if [ ! -x "${CIPD}" ]; then
  log "Downloading CIPD client..."
  curl -sSL "https://chrome-infra-packages.appspot.com/client?platform=linux-amd64&version=latest" \
    -o "${CIPD}"
  chmod +x "${CIPD}"
fi

ENSURE_FILE="${FUCHSIA_DIR}/scripts/generated-prebuilts.ensure"
log "Generating prebuilts ensure file for ${PLATFORM}..."
"${FUCHSIA_DIR}/scripts/generate-prebuilts-ensure.py" --platform "${PLATFORM}" -o "${ENSURE_FILE}"
# A public fork cannot fetch fuchsia_internal/* (auth-only packages:
# driver firmware, audio/camera configs, internal test data). Drop them
# unless FUCHSIA_KEEP_INTERNAL=1 is set (logged-in internal builds).
if [ "${FUCHSIA_KEEP_INTERNAL:-0}" != "1" ]; then
  "${FUCHSIA_DIR}/scripts/filter-prebuilts-ensure.py" --drop-internal \
    "${ENSURE_FILE}" -o "${ENSURE_FILE}.public"
  mv "${ENSURE_FILE}.public" "${ENSURE_FILE}"
fi
if [ "${PREBUILTS_MINIMAL:-0}" = "1" ]; then
  # CI profile: drop developer-only tools with no references in the build
  # graph (see scripts/filter-prebuilts-ensure.py) to shrink the download.
  "${FUCHSIA_DIR}/scripts/filter-prebuilts-ensure.py" --minimal \
    "${ENSURE_FILE}" -o "${ENSURE_FILE}.min"
  mv "${ENSURE_FILE}.min" "${ENSURE_FILE}"
fi

log "Ensuring prebuilts (this downloads several GB the first time)..."
"${CIPD}" ensure -root "${FUCHSIA_DIR}" -ensure-file "${ENSURE_FILE}"

# 2. Git submodules.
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
# the resolver is a no-op on case-sensitive filesystems).
log "Resolving submodule filename case collisions..."
python3 "${FUCHSIA_DIR}/scripts/fix-submodule-case-collisions.py" \
  "${FUCHSIA_DIR}/third_party/android/platform/bionic"

# 3. integration repository and jiri stubs. The revision matches the one
#    scripts/bootstrap-macos-arm64.sh pins; update both together.
INTEGRATION_REVISION=3dd6fa29fdb878c4e0a566179533f66e4ac63b7a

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

# 4. Jiri-generated files (hooks that normally run after `jiri update`).
log "Generating build-info files..."
bash build/info/create_jiri_hook_files.sh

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
  bash tools/build/scripts/extract_pydantic_core_wheel.sh
fi
if ls prebuilt/third_party/protobuf-py3-wheel/*.whl >/dev/null 2>&1; then
  bash tools/build/scripts/extract_protobuf_py3_wheel.sh
fi

log "Done. Next:"
log "  fx set bringup.qemu-arm64 --ccache"
log "  fx build"
