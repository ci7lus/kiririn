#!/usr/bin/env python3
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class GitBuildInfoTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="kiririn-git-info-")
        self.addCleanup(self.temporary.cleanup)
        self.work = Path(self.temporary.name)
        self.bundle = self.work / "Fixture.app"
        contents = self.bundle / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        self.info = contents / "Info.plist"
        self.info.write_bytes(plistlib.dumps({
            "CFBundleIdentifier": "jp.pronama.kiririn.git-info-test",
            "CFBundleName": "Fixture",
            "CFBundleExecutable": "Fixture",
            "CFBundlePackageType": "APPL",
            "CFBundleVersion": "1",
            "KiririnGitCommitHash": "previous-build",
        }))
        subprocess.run(
            ["xcrun", "clang", "-x", "c", "-o", str(contents / "MacOS/Fixture"), "-"],
            input="int main(void) { return 0; }\n", text=True, check=True, capture_output=True,
        )
        subprocess.run(
            ["codesign", "--sign", "-", str(self.bundle)], check=True, capture_output=True,
        )
        self.header = self.work / "Derived/KiririnGitCommitHash.h"
        self.header.parent.mkdir()
        self.environment = dict(
            os.environ,
            SRCROOT=str(ROOT),
            TARGET_BUILD_DIR=str(self.work),
            INFOPLIST_PATH="Fixture.app/Contents/Info.plist",
            DERIVED_FILE_DIR=str(self.header.parent),
            SCRIPT_OUTPUT_FILE_0=str(self.header),
        )
        project = json.loads(subprocess.check_output([
            "plutil", "-convert", "json", "-o", "-", str(ROOT / "kiririn.xcodeproj/project.pbxproj"),
        ]))
        self.phase = project["objects"]["CE7AFB8D3004E4C600D07C44"]["shellScript"]

    def run_phase(self):
        subprocess.run(
            ["/bin/sh", "-c", self.phase], env=self.environment, check=True, capture_output=True,
        )

    def test_git_metadata_generation_preserves_a_signed_application(self):
        self.run_phase()
        result = subprocess.run(
            ["codesign", "--verify", "--strict", str(self.bundle)], capture_output=True, text=True,
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_preprocessed_info_contains_the_current_commit(self):
        self.run_phase()
        self.assertTrue(self.header.is_file(), "Build phase must generate an Info.plist prefix header")
        result = subprocess.run([
            "xcrun", "clang", "-E", "-P", "-x", "c", "-traditional",
            "-include", str(self.header), str(ROOT / "kiririn/Info.plist"),
        ], capture_output=True, check=True)
        info = plistlib.loads(result.stdout)
        expected = subprocess.check_output(
            ["git", "-C", str(ROOT), "rev-parse", "--short=7", "HEAD"], text=True,
        ).strip()
        self.assertEqual(info["KiririnGitCommitHash"], expected)

    def test_an_unchanged_commit_does_not_rewrite_the_prefix_header(self):
        self.run_phase()
        self.assertTrue(self.header.is_file(), "Build phase must generate an Info.plist prefix header")
        before = self.header.stat()
        self.run_phase()
        after = self.header.stat()
        self.assertEqual((after.st_ino, after.st_mtime_ns), (before.st_ino, before.st_mtime_ns))


if __name__ == "__main__":
    unittest.main()
