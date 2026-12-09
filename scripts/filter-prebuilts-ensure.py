#!/usr/bin/env python3
# Copyright 2026 The Fuchsia Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Filter a CIPD ensure file down to the packages a build-and-boot CI run
needs, dropping developer-only tools.

Drops whole @Subdir blocks (a @Subdir line plus the package lines that
follow it) whose install path is in the exclusion list. The exclusions are
packages with no references anywhere in the build graph of a
bringup.qemu-arm64 build (verified against the ninja files of a complete
build): they are debugging, IDE, or code-health tools used at development
time, not build or boot dependencies.
"""

import argparse
import sys

# Install-path prefixes to drop in the minimal profile.
MINIMAL_EXCLUSIONS = [
    "prebuilt/third_party/reclient",  # RBE client; the build runs with rbe off.
    "prebuilt/third_party/dart",  # no references in the build graph.
    "prebuilt/third_party/lldb",  # debugger; used by fx debug at run time.
    "prebuilt/third_party/cmake",
    "prebuilt/third_party/bloaty",
    "prebuilt/third_party/rust-analyzer",  # IDE support.
    "prebuilt/third_party/ruff",  # python linting.
    "prebuilt/third_party/rust_cargo_outdated",
    "prebuilt/third_party/gum",
    "prebuilt/third_party/keep-sorted",
    "prebuilt/third_party/pigz",
    # Emulator and analysis tools that the boot smoke test does not use:
    "prebuilt/tools/artifacts",
    "prebuilt/tools/buildbucket",
    "prebuilt/tools/cas",
    "prebuilt/tools/gsutil",
    "prebuilt/tools/lkg",
    "prebuilt/tools/logdog",
    "prebuilt/tools/resultdb",
    "prebuilt/tools/shac",
    "prebuilt/third_party/vpython",
    "prebuilt/third_party/grpcwebproxy",
]
# NOTE: black, rust_bindgen, qemu, edk2, trace_processor_shell and the
# sysroots are build or boot inputs and must stay even in the minimal
# profile (black formats generated FIDL python bindings during the build;
# rust_bindgen generates FFI bindings; trace_processor_shell is packaged
# into trace-processing python binaries). dtc must stay too: the Bazel
# workspace's //:license target globs prebuilt/third_party/dtc/**.


def filter_ensure(
    content: str, drop_internal: bool = False, minimal: bool = False
) -> str:
    out = []
    dropping = False
    for line in content.splitlines():
        if line.startswith("@Subdir "):
            path = line[len("@Subdir ") :].strip()
            dropping = minimal and any(
                path == excl or path.startswith(excl + "/")
                for excl in MINIMAL_EXCLUSIONS
            )
            if dropping:
                continue
        elif dropping:
            # Package lines inside a dropped block; the header comment lines
            # ($VerifiedPlatform) are never inside a block.
            if line.strip() and not line.startswith("#"):
                continue
        elif drop_internal and line.startswith("fuchsia_internal/"):
            # Auth-only package (driver firmware, internal test data). A
            # public checkout cannot fetch these; the products they serve
            # are not built from a bare clone.
            continue
        out.append(line)
    return "\n".join(out) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", help="ensure file to filter")
    parser.add_argument("-o", "--output", help="write to this file")
    parser.add_argument(
        "--drop-internal",
        action="store_true",
        help="drop fuchsia_internal/* packages (auth-only; public checkouts)",
    )
    parser.add_argument(
        "--minimal",
        action="store_true",
        help="drop developer-only tools too (the PREBUILTS_MINIMAL profile)",
    )
    args = parser.parse_args()

    content = open(args.input).read()
    filtered = filter_ensure(
        content, drop_internal=args.drop_internal, minimal=args.minimal
    )
    if args.output:
        open(args.output, "w").write(filtered)
        print(f"wrote {args.output}", file=sys.stderr)
    else:
        sys.stdout.write(filtered)
    return 0


if __name__ == "__main__":
    sys.exit(main())
