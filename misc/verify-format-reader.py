#!/usr/bin/env python3
"""Check the platform and file types of the archived format reader before signing."""

import os
import plistlib
import sys
from pathlib import Path


def check(condition, message):
    if not condition:
        sys.exit(f"Invalid format reader: {message}")


def verify(platform, app):
    check(platform in ("ios", "macos") and app.is_dir(), "invalid platform or app path")
    readers = list(app.rglob("KiririnFormatReader.appex"))
    if platform == "ios":
        check(not readers, "macOS extension embedded in iOS app")
        return

    contents = app / "Contents"
    reader = contents / "Extensions/KiririnFormatReader.appex"
    check(readers == [reader], "expected one extension in Contents/Extensions")
    host = plistlib.loads((contents / "Info.plist").read_bytes())
    info = plistlib.loads((reader / "Contents/Info.plist").read_bytes())
    executable = reader / "Contents/MacOS" / info["CFBundleExecutable"]
    check(executable.is_file() and os.access(executable, os.X_OK), "missing reader executable")
    for key in ("CFBundleVersion", "CFBundleShortVersionString"):
        check(info[key] == host[key], f"{key} differs from host app")

    attrs = info["EXAppExtensionAttributes"]
    bundle_id = host["CFBundleIdentifier"] + ".formatreader"
    check(info["CFBundleIdentifier"] == attrs["ClassImplementationID"] == bundle_id,
          "bundle identifier mismatch")
    check(attrs["EXExtensionPointIdentifier"] == "com.apple.mediaextension.formatreader",
          "wrong extension point")
    check(attrs["EXPrincipalClass"] == "KiririnFormatReader", "wrong principal class")
    check(attrs["MTFileNameExtensionArray"] == ["mmts"], "unexpected filename extensions")
    check(attrs["MTUTTypeArray"] == ["jp.or.arib.mmts"], "unexpected content types")
    declarations = info["UTExportedTypeDeclarations"]
    check(len(declarations) == 1, "expected only the MMTS declaration")
    declaration = declarations[0]
    check(declaration["UTTypeIdentifier"] == "jp.or.arib.mmts"
          and declaration["UTTypeConformsTo"][0] == "com.apple.mediaextension-content"
          and declaration["UTTypeTagSpecification"]["public.filename-extension"] == ["mmts"],
          "unexpected exported type")


if __name__ == "__main__":
    verify(sys.argv[1], Path(sys.argv[2]))
