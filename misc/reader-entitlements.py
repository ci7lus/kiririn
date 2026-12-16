#!/usr/bin/env python3
"""Prepare the format reader's entitlements and codesign requirement for distribution."""

import datetime
import hashlib
import plistlib
import sys
from pathlib import Path


def reader_entitlements(bundle_id, profile):
    if profile["ExpirationDate"] <= datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None):
        raise ValueError("Expired kiririn format reader profile")
    if not profile.get("ProvisionsAllDevices") or profile.get("ProvisionedDevices"):
        raise ValueError("Expected a Developer ID profile for the kiririn format reader")

    permitted = profile["Entitlements"]
    app_id = permitted["com.apple.application-identifier"]
    team = permitted["com.apple.developer.team-identifier"]
    if (app_id != f"{profile['ApplicationIdentifierPrefix'][0]}.{bundle_id}"
            or team not in profile["TeamIdentifier"]):
        raise ValueError(f"Profile does not match {bundle_id}")

    path = Path(__file__).resolve().parents[1] / "KiririnFormatReader/KiririnFormatReader.entitlements"
    entitlements = plistlib.loads(path.read_bytes())
    key = "com.apple.developer.mediaextension.formatreader"
    if permitted.get(key) is not True:
        raise ValueError(f"Profile does not authorize {key}")
    entitlements["com.apple.application-identifier"] = app_id
    entitlements["com.apple.developer.team-identifier"] = team
    return entitlements


def signing_requirement(profile):
    certificates = profile["DeveloperCertificates"]
    if not certificates:
        raise ValueError("No signing certificates in profile")
    # codesign identifies certificates in requirements by their SHA-1 fingerprints.
    return " or ".join(f'certificate leaf = H"{hashlib.sha1(cert).hexdigest()}"' for cert in certificates)


if __name__ == "__main__":
    info_path, output_path = map(Path, sys.argv[1:])
    info = plistlib.loads(info_path.read_bytes())
    try:
        profile = plistlib.loads(sys.stdin.buffer.read())
        entitlements = reader_entitlements(info["CFBundleIdentifier"], profile)
        requirement = signing_requirement(profile)
    except (plistlib.InvalidFileException, ValueError, KeyError, IndexError) as error:
        sys.exit(f"Invalid KIRIRIN_FORMAT_READER_PROFILE: {error}")
    output_path.write_bytes(plistlib.dumps(entitlements))
    print(requirement)
