#!/usr/bin/env bash
# Copyright 2026 The Fuchsia Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

# Boot the built image in the emulator and wait for boot completion.
# Used by CI; requires a completed `fx build` of bringup.qemu-arm64.

set -euo pipefail

FUCHSIA_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
cd "${FUCHSIA_DIR}"

run_emu() {
  local accel="$1" serial
  local OUT
  OUT=$(mktemp)
  if [ "${accel}" = "default" ]; then
    ./scripts/fx emu --headless >"${OUT}" 2>&1 &
  else
    ./scripts/fx emu --headless --accel "${accel}" >"${OUT}" 2>&1 &
  fi
  local FX_EMU_PID=$!

  # With the console detached, ffx prints `Logging to "<path>"` and the
  # serial output lands in "<path>.serial".
  SERIAL=""
  for _ in $(seq 1 60); do
    SERIAL=$(sed -n 's/^Logging to "\(.*\)"$/\1/p' "${OUT}" | head -1 || true)
    if [ -n "${SERIAL}" ]; then
      break
    fi
    if ! kill -0 "${FX_EMU_PID}" 2>/dev/null; then
      if [ "${accel}" = "default" ]; then
        echo "emulator exited early (accel=${accel}); output follows:"
        tail -20 "${OUT}"
      fi
      return 1
    fi
    sleep 2
  done
  if [ -z "${SERIAL}" ]; then
    echo "no emulator log path found (accel=${accel}):"
    tail -20 "${OUT}"
    return 1
  fi

  echo "Waiting for boot (accel=${accel}, serial log: ${SERIAL}.serial)..."
  # Hardware acceleration boots in well under a minute; software emulation
  # (TCG) can take several minutes.
  local deadline=150
  if [ "${accel}" != "default" ]; then
    deadline=450
  fi
  for _ in $(seq 1 "${deadline}"); do
    if grep -q "Bootup completed" "${SERIAL}.serial" 2>/dev/null; then
      echo "BOOT OK"
      grep "Bootup completed" "${SERIAL}.serial"
      return 0
    fi
    if ! pgrep -x qemu-system-aarch64 >/dev/null 2>&1; then
      echo "emulator exited before boot completed (accel=${accel}):"
      tail -50 "${OUT}"
      tail -50 "${SERIAL}.serial" 2>/dev/null || true
      return 1
    fi
    sleep 2
  done

  echo "timed out waiting for boot (accel=${accel}):"
  tail -50 "${SERIAL}.serial" 2>/dev/null || true
  return 1
}

cleanup() {
  ./scripts/fx emu stop >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Prefer hardware acceleration; fall back to software emulation on hosts
# where HVF is unavailable (e.g. nested-virtualization CI runners).
if ! run_emu default; then
  echo "retrying with software emulation (--accel none)..."
  run_emu none
fi
