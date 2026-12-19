import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
RELEASE_SCRIPT = REPO_ROOT / "scripts/release.sh"


class ReleaseChecksumsTests(unittest.TestCase):
    def test_release_script_has_valid_bash_syntax(self):
        result = subprocess.run(
            ["bash", "-n", str(RELEASE_SCRIPT)],
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_release_script_generates_verifies_prints_and_uploads_sha256sums(self):
        script = RELEASE_SCRIPT.read_text(encoding="utf-8")
        self.assertIn('CHECKSUMS="$OUT/SHA256SUMS.txt"', script)
        self.assertRegex(
            script,
            re.compile(
                r'shasum -a 256 "\$\(basename "\$DMG"\)" "\$\(basename "\$ZIP"\)" > SHA256SUMS\.txt'
            ),
        )
        self.assertIn("shasum -a 256 -c SHA256SUMS.txt", script)
        self.assertIn('cat "$CHECKSUMS"', script)
        self.assertRegex(
            script,
            re.compile(r'gh release create "\$TAG" "\$ZIP" "\$DMG" "\$CHECKSUMS"'),
        )

    @unittest.skipUnless(shutil.which("shasum"), "shasum is not available")
    def test_checksum_manifest_format_and_verification(self):
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp)
            dmg = out / "ArcanePortal-0.3.13.dmg"
            zip_file = out / "NXLibrary-0.3.13.zip"
            dmg.write_bytes(b"synthetic dmg payload\n")
            zip_file.write_bytes(b"synthetic zip payload\n")

            gen = subprocess.run(
                [
                    "bash",
                    "-euo",
                    "pipefail",
                    "-c",
                    'cd "$1" && shasum -a 256 "$(basename "$2")" "$(basename "$3")" > SHA256SUMS.txt && shasum -a 256 -c SHA256SUMS.txt',
                    "--",
                    str(out),
                    str(dmg),
                    str(zip_file),
                ],
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(gen.returncode, 0, gen.stderr)
            self.assertIn("ArcanePortal-0.3.13.dmg: OK", gen.stdout)
            self.assertIn("NXLibrary-0.3.13.zip: OK", gen.stdout)

            manifest = (out / "SHA256SUMS.txt").read_text(encoding="utf-8").splitlines()
            self.assertEqual(len(manifest), 2)
            for line, expected_name in zip(
                manifest, ["ArcanePortal-0.3.13.dmg", "NXLibrary-0.3.13.zip"]
            ):
                digest, filename = line.split("  ", 1)
                self.assertRegex(digest, r"^[0-9a-f]{64}$")
                self.assertEqual(filename, expected_name)
                self.assertNotIn("/", filename)

            # A corrupted artifact must fail verification.
            dmg.write_bytes(b"tampered dmg payload\n")
            bad = subprocess.run(
                ["shasum", "-a", "256", "-c", "SHA256SUMS.txt"],
                cwd=out,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertNotEqual(bad.returncode, 0)
            self.assertIn("ArcanePortal-0.3.13.dmg: FAILED", bad.stdout)


if __name__ == "__main__":
    unittest.main()
