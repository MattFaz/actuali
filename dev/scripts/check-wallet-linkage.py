#!/usr/bin/env python3
"""Reject required Wallet imports that can prevent an iOS app launching on Mac.

Usage: python3 dev/scripts/check-wallet-linkage.py path/to/Actuali.app
Run against a device build (Debug or Release), not a simulator build. This checks
both the executable and Debug's separate dylib, plus embedded app extensions.
"""

import argparse
from pathlib import Path
import plistlib
import subprocess
import sys


WALLET_FRAMEWORKS = ("FinanceKit", "FinanceKitUI")


def required_imports(output: str) -> tuple[list[str], int]:
    required = []
    checked = 0
    for line in output.splitlines():
        if "(undefined)" not in line:
            continue
        if not any(f"(from {name})" in line for name in WALLET_FRAMEWORKS):
            continue
        checked += 1
        if "weak external" not in line:
            required.append(line.strip())
    return required, checked


def required_loads(output: str) -> list[str]:
    """A strong framework load can abort launch even with all symbols weak."""
    required = []
    command = None
    for line in output.splitlines():
        words = line.split()
        if len(words) < 2:
            continue
        if words[0] == "cmd":
            command = words[1]
        elif words[0] == "name" and command in (
            "LC_LOAD_DYLIB", "LC_REEXPORT_DYLIB", "LC_LOAD_UPWARD_DYLIB"
        ):
            name = Path(words[1]).name
            if name in WALLET_FRAMEWORKS:
                required.append(f"{command} for {name}")
    return required


def check(app: Path) -> int:
    required = []
    checked = 0
    bundles = [app, *sorted(app.rglob("*.appex"))]
    for bundle in bundles:
        with (bundle / "Info.plist").open("rb") as info:
            executable = plistlib.load(info)["CFBundleExecutable"]
        for binary in [bundle / executable, *sorted(bundle.glob("*.debug.dylib"))]:
            output = subprocess.check_output(
                ["xcrun", "nm", "-m", str(binary)], text=True
            )
            imports, count = required_imports(output)
            checked += count
            commands = subprocess.check_output(
                ["xcrun", "otool", "-l", str(binary)], text=True
            )
            for issue in imports + required_loads(commands):
                required.append(f"{binary.relative_to(app)}: {issue}")

    if required:
        print("FAIL: required Wallet imports can abort iOS-on-Mac startup:")
        print("\n".join(required))
        return 1
    if not checked:
        print("FAIL: no Wallet imports found; check the supplied build artifact.")
        return 1
    print(f"PASS: all {checked} Wallet imports are weak.")
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    sys.exit(check(args.app.resolve()))
