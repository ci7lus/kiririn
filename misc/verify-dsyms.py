#!/usr/bin/env python3
"""xcarchive内のバイナリに対応するdSYMがそろっているかをUUIDで検査する。"""

import re
import subprocess
import sys
from pathlib import Path

# 配布元がdSYMを提供していないもの。Sentryの本体はアプリに静的リンクされる。
ALLOWED_MISSING = {"Sentry"}
MACH_O_MAGICS = {
    bytes.fromhex(magic)
    for magic in ("cafebabe", "cafebabf", "cffaedfe", "cefaedfe", "feedfacf", "feedface")
}
UUID_LINE = re.compile(r"^UUID: ([0-9A-F-]{36}) \(([^)]+)\)", re.MULTILINE)


def uuids(path: Path) -> dict[str, str]:
    output = subprocess.run(
        ["xcrun", "dwarfdump", "--uuid", str(path)],
        check=True, capture_output=True, text=True,
    ).stdout
    return dict(UUID_LINE.findall(output))


def is_mach_o(path: Path) -> bool:
    if path.is_symlink() or not path.is_file():
        return False
    with path.open("rb") as file:
        return file.read(4) in MACH_O_MAGICS


def missing_symbols(
    binaries: dict[str, dict[str, str]], symbols: set[str]
) -> list[str]:
    return [
        f"{name} ({arch}) {uuid}"
        for name, identifiers in sorted(binaries.items())
        if Path(name).name not in ALLOWED_MISSING
        for uuid, arch in identifiers.items()
        if uuid not in symbols
    ]


def main() -> int:
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} /path/to/kiririn.xcarchive", file=sys.stderr)
        return 64
    archive = Path(sys.argv[1])
    applications = archive / "Products/Applications"
    binaries = {
        str(path.relative_to(applications)): uuids(path)
        for path in applications.rglob("*")
        if is_mach_o(path)
    }
    if not binaries:
        print(f"::error::No Mach-O binaries found in {applications}", file=sys.stderr)
        return 1
    symbols = {
        uuid
        for path in (archive / "dSYMs").glob("*.dSYM/Contents/Resources/DWARF/*")
        for uuid in uuids(path)
    }
    missing = missing_symbols(binaries, symbols)
    for item in missing:
        print(f"::error::dSYM not found: {item}", file=sys.stderr)
    if missing:
        return 1
    print(f"Verified dSYMs for {len(binaries)} binaries")
    return 0


if __name__ == "__main__":
    sys.exit(main())
