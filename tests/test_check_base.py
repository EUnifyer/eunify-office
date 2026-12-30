"""Tests for scripts/check-base.sh, the guard against mislabelled releases.

EUnifyer Office 26.8.0.1 was built from a LibreOffice development snapshot that
predates 26.8.0, so its version promised security fixes it did not contain.
"""

import os
import subprocess
import tempfile
import unittest

REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCRIPT = os.path.join(REPO_ROOT, "scripts", "check-base.sh")
REF = "a" * 40


class CheckBaseTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self._tmp.cleanup)
        self.env_file = os.path.join(self._tmp.name, "libreoffice.env")
        with open(self.env_file, "w") as handle:
            handle.write(f"LO_VERSION=26.8.4.1\nLO_REF={REF}\n")
        self.instdir = os.path.join(self._tmp.name, "instdir")
        os.makedirs(os.path.join(self.instdir, "program"))

    def run_check(self, version, buildid=REF, name="versionrc", eol="\n"):
        if buildid is not None:
            path = os.path.join(self.instdir, "program", name)
            with open(path, "w", newline="") as handle:
                handle.write(f"[Version]{eol}buildid={buildid}{eol}")
        return subprocess.run(
            [SCRIPT, version, self.instdir],
            env={**os.environ, "LO_ENV_FILE": self.env_file},
            capture_output=True,
            text=True,
        )

    def test_accepts_matching_build(self):
        self.assertEqual(self.run_check("26.8.4.1").returncode, 0)

    def test_accepts_our_own_rebuild_number(self):
        self.assertEqual(self.run_check("26.8.4.2").returncode, 0)

    def test_accepts_windows_version_ini(self):
        result = self.run_check("26.8.4.1", name="version.ini", eol="\r\n")
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_rejects_other_release_number(self):
        for version in ("26.8.0.1", "26.8.40.1", "26.8.4", "26.8.4.", "26.8.4.rc1", "main"):
            with self.subTest(version=version):
                self.assertNotEqual(self.run_check(version).returncode, 0)

    def test_rejects_binaries_from_other_source(self):
        result = self.run_check("26.8.4.1", buildid="b" * 40)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("was built from", result.stderr)

    def test_rejects_one_stale_bundle_among_several(self):
        stale = os.path.join(self.instdir, "EUnifyer Slides.app", "versionrc")
        os.makedirs(os.path.dirname(stale))
        with open(stale, "w") as handle:
            handle.write(f"buildid={'b' * 40}\n")
        result = self.run_check("26.8.4.1")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("EUnifyer Slides.app", result.stderr)

    def test_explains_missing_instdir(self):
        os.rmdir(os.path.join(self.instdir, "program"))
        os.rmdir(self.instdir)
        result = self.run_check("26.8.4.1", buildid=None)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("does not exist", result.stderr)

    def test_rejects_missing_build_id(self):
        self.assertNotEqual(self.run_check("26.8.4.1", buildid=None).returncode, 0)


if __name__ == "__main__":
    unittest.main()
