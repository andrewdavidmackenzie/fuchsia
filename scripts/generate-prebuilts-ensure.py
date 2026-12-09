#!/usr/bin/env python3
# Copyright 2026 The Fuchsia Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

"""Generate a CIPD ensure file for this tree's prebuilts, per host platform.

The tree consumes its prebuilts from CIPD paths under prebuilt/. Upstream
installs them with jiri, which selects packages by the `platforms=` attribute
in the jiri manifests (integration/flower and the in-tree manifests/). This
script parses those manifests and emits the complete, pinned desired state
for a requested host platform, in the same shape as the hand-maintained
scripts/mac-arm64-prebuilts.ensure.

Platform notes:
  * jiri platform names ("linux-amd64") differ from CIPD's ("linux-x64");
    both package names and install paths are normalized to the Fuchsia
    host-platform spelling (mac-arm64, linux-x64, linux-arm64), which is
    what the build looks up under prebuilt/.
  * macOS hosts additionally need a few packages that jiri only installs on
    Linux (cross-compilation sysroots and emulator firmware); these are
    force-included from the same manifest pins, so pins stay single-sourced.

Usage:
  scripts/generate-prebuilts-ensure.py --platform mac-arm64|linux-x64|linux-arm64
"""

import argparse
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

FUCHSIA_DIR = Path(__file__).resolve().parent.parent

# jiri platform spelling -> in-tree (install-path) host platform spelling.
# NOTE: this is NOT the CIPD spelling: CIPD uses <os>-<arch> with
# amd64/arm64 (linux-amd64, mac-amd64), while the tree's prebuilt install
# directories use linux-x64 / mac-x64. FUCHSIA_TO_CIPD maps between them.
JIRI_TO_FUCHSIA = {
    "linux-amd64": "linux-x64",
    "linux-arm64": "linux-arm64",
    "mac-amd64": "mac-x64",
    "mac-arm64": "mac-arm64",
}

# In-tree (install-path) spelling -> CIPD package-name spelling.
FUCHSIA_TO_CIPD = {
    "linux-x64": "linux-amd64",
    "linux-arm64": "linux-arm64",
    "mac-x64": "mac-amd64",
    "mac-arm64": "mac-arm64",
}

# Packages a macOS host needs even though jiri only installs them on Linux
# (matched by package name against the manifest entries, so their versions
# come from the manifests).
MAC_CROSS_COMPILE_EXTRAS = [
    "fuchsia/third_party/sysroot/focal",
    "fuchsia/third_party/sysroot/linux",
    "fuchsia/third_party/edk2",
    "fuchsia/firmware/arm-trusted-firmware-qemu-bios",
]

# Debug symbol packages are large and not needed to build or boot a product;
# the build only consumes the symbols of the prebuilt binaries it actually
# packages (the Bluetooth ones). Skip the rest unless --all is given.
DEBUG_SYMBOL_PREFIX = "prebuilt/.build-id"
KEPT_DEBUG_SYMBOL_PREFIXES = ("fuchsia/prebuilt/bt-",)


def _walk_manifest(path: Path, seen: set, packages: dict) -> None:
    """Recursively parse a jiri manifest, collecting <package> entries."""
    path = path.resolve()
    if path in seen or not path.exists() or path.suffix in {".md", ".sh", ".lock"}:
        return
    seen.add(path)
    try:
        root = ET.parse(path).getroot()
    except ET.ParseError:
        # Not an XML manifest (OWNERS and friends live in the same dirs).
        return
    for imp in root.findall("./imports/localimport"):
        _walk_manifest(path.parent / imp.get("file"), seen, packages)
    for pkg in root.findall("./packages/package"):
        name = pkg.get("name")
        version = pkg.get("version")
        install_path = pkg.get("path", "")
        platforms = pkg.get("platforms")
        if not name or not version:
            continue
        key = (name, install_path)
        entry = packages.setdefault(
            key, {"version": version, "platforms": set(), "path": install_path}
        )
        if platforms:
            entry["platforms"].update(p.strip() for p in platforms.split(","))


def collect_packages() -> dict:
    """Collect all package entries reachable from the manifest set."""
    packages: dict = {}
    seen: set = set()
    # The integration entry point (imports stem/minimal, which reach the
    # in-tree platform manifests).
    _walk_manifest(FUCHSIA_DIR / "integration" / "flower", seen, packages)
    # The in-tree platform manifest family, parsed directly so the generator
    # stays correct even if the import chain is restructured.
    for manifest in sorted((FUCHSIA_DIR / "manifests").iterdir()):
        if manifest.is_file():
            _walk_manifest(manifest, seen, packages)
    return packages


def render(platform: str, include_all: bool = False) -> str:
    if platform not in JIRI_TO_FUCHSIA.values():
        raise SystemExit(
            f"unsupported platform {platform!r}; expected one of "
            + ", ".join(sorted(JIRI_TO_FUCHSIA.values()))
        )
    jiri_platform = {v: k for k, v in JIRI_TO_FUCHSIA.items()}[platform]
    cipd_platform = FUCHSIA_TO_CIPD[platform]

    entries = []
    for (name, _), entry in collect_packages().items():
        if (
            not include_all
            and entry["path"].startswith(DEBUG_SYMBOL_PREFIX)
            and not name.startswith(KEPT_DEBUG_SYMBOL_PREFIXES)
        ):
            continue
        # Selection: universal packages (no platforms attribute) are always
        # installed; otherwise the jiri platform list must contain ours.
        force = platform == "mac-arm64" and name in MAC_CROSS_COMPILE_EXTRAS
        if not force and entry["platforms"] and jiri_platform not in entry["platforms"]:
            continue
        # Package names use the CIPD spelling; install paths use the
        # in-tree spelling. Both placeholders can appear in either.
        pkg_name = name.replace("${platform}", cipd_platform)
        pkg_name = pkg_name.replace("{{.OS}}-{{.Arch}}", cipd_platform)
        install_path = entry["path"].replace("${platform}", platform)
        install_path = install_path.replace("{{.OS}}-{{.Arch}}", platform)
        if not install_path:
            install_path = "."
        entries.append((install_path, pkg_name, entry["version"]))

    lines = [f"$VerifiedPlatform {cipd_platform}", ""]
    last_path = None
    for install_path, pkg_name, version in sorted(set(entries)):
        if install_path != last_path:
            lines.append(f"@Subdir {install_path}")
            last_path = install_path
        lines.append(f"{pkg_name} {version}")
    return "\n".join(lines) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--platform",
        required=True,
        help="host platform: mac-arm64, linux-x64 or linux-arm64",
    )
    parser.add_argument(
        "-o", "--output", help="write to this file instead of stdout"
    )
    parser.add_argument(
        "--all",
        action="store_true",
        help="include every debug-symbols package (large; not needed to build)",
    )
    args = parser.parse_args()

    content = render(args.platform, include_all=args.all)
    if args.output:
        Path(args.output).write_text(content)
        print(f"wrote {args.output}", file=sys.stderr)
    else:
        sys.stdout.write(content)
    return 0


if __name__ == "__main__":
    sys.exit(main())
