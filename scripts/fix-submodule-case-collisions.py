#!/usr/bin/env python3
# Copyright 2026 The Fuchsia Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Resolve case-insensitive filename collisions in a git checkout.

Some submodules (notably Android's bionic) contain files whose names
differ only in case, e.g. libc/kernel/uapi/linux/netfilter/xt_CONNMARK.h
(a compat wrapper) and xt_connmark.h (the real definitions). On
case-sensitive filesystems both exist; on macOS they collide into a
single physical file, and git's checkout leaves whichever variant it
wrote last, so one of the two names resolves to the wrong content and
compiles that use it fail.

For every colliding group this script writes the content of the
all-lowercase variant (the real definitions, per bionic's uapi
convention where UPPER-case names are wrappers around lower-case ones)
into the physical file, so both names resolve to the real content. On
case-sensitive filesystems the files are distinct (different inodes)
and the script is a no-op.

Usage: fix-submodule-case-collisions.py <repo>
"""

import os
import subprocess
import sys
from collections import defaultdict


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__, file=sys.stderr)
        return 2
    repo = sys.argv[1]

    files = subprocess.run(
        ["git", "-C", repo, "ls-files", "-z"],
        capture_output=True,
        check=True,
    ).stdout.decode().split("\0")
    files = [f for f in files if f]

    groups = defaultdict(list)
    for f in files:
        groups[f.lower()].append(f)

    fixed = 0
    for _, variants in sorted(groups.items()):
        if len(variants) < 2:
            continue
        # All variants map to the same physical file only on
        # case-insensitive filesystems; verify by inode.
        first = os.path.join(repo, variants[0])
        if not all(
            os.path.exists(os.path.join(repo, v))
            and os.stat(os.path.join(repo, v)).st_ino == os.stat(first).st_ino
            for v in variants[1:]
        ):
            # Distinct files (case-sensitive filesystem): nothing to do.
            continue

        # Prefer the all-lowercase variant (bionic uapi convention: the
        # real definitions live in the lower-case file).
        chosen = next((v for v in variants if v == v.lower()), sorted(variants)[0])
        content = subprocess.run(
            ["git", "-C", repo, "show", f"HEAD:{chosen}"],
            capture_output=True,
            check=True,
        ).stdout
        with open(first, "wb") as f:
            f.write(content)
        print(f"resolved collision: {variants} -> content of {chosen}")
        fixed += 1

    print(f"{fixed} collision(s) resolved" if fixed else "no collisions found")
    return 0


if __name__ == "__main__":
    sys.exit(main())
