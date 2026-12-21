import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


class AndroidReleaseSigningTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory(prefix="synthetic_promax_signing_")
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.tools = self.root / "sdk" / "build-tools" / "35.0.0"
        self.tools.mkdir(parents=True)
        (self.root / "pubspec.yaml").write_text("version: 0.0.0+4125\n")
        self.script = Path(__file__).resolve().parents[1] / ".github/scripts/verify-android-apks.sh"
        self.bash = shutil.which("bash") or r"C:\Program Files\Git\bin\bash.exe"
        self.env = {**os.environ, "ANDROID_HOME": (self.root / "sdk").as_posix()}

    def run_guard(
        self,
        certificate="e83be69ec2ea9cc8f418b533636c1a114824bfc05a940fca6060205f390d72b6",
        package="io.github.stillemptynow.promax",
        base_code=4125,
        valid=True,
        version="0.0.0",
        architectures="armeabi-v7a arm64-v8a x86_64",
        wrong_code=False,
        extra_signer=False,
        valid_badging=True,
    ):
        signer = self.tools / "apksigner"
        signer_body = (
            '#!/usr/bin/env bash\n'
            '[ "$1" = verify ] && [ "$2" = --print-certs ] || exit 2\n'
            f'certificate={certificate}\n'
        )
        signer_body += '[[ "$3" = */app-promax-release.apk ]] || exit 3\n'
        signer_body += 'printf "Signer #1 certificate DN: CN=Synthetic Test\\n"\n'
        signer_body += 'printf "Signer #1 certificate SHA-256 digest: %s\\n" "$certificate"\n'
        if extra_signer:
            signer_body += f"printf 'Signer #2 certificate SHA-256 digest: {'1' * 64}\\n'\n"
        signer_body += f"exit {0 if valid else 1}\n"
        signer.write_text(signer_body, newline="\n")
        signer.chmod(0o755)
        aapt = self.tools / "aapt"
        aapt_body = '#!/usr/bin/env bash\n[ "$1" = dump ] && [ "$2" = badging ] || exit 2\n'
        code = base_code + int(wrong_code)
        native = " ".join(f"'{abi}'" for abi in architectures.split())
        aapt_body += (
            f"echo \"package: name='{package}' versionCode='{code}' versionName='{version}'\"\n"
            f'echo "native-code: {native}"\n'
            f"exit {0 if valid_badging else 1}\n"
        )
        aapt.write_text(aapt_body, newline="\n")
        aapt.chmod(0o755)
        return subprocess.run([self.bash, self.script.as_posix()], cwd=self.root, env=self.env, capture_output=True, text=True)

    def test_accepts_the_permanent_certificate_and_expected_build(self):
        result = self.run_guard()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count("Verified "), 1)

    def test_rejects_a_debug_certificate(self):
        self.assertNotEqual(self.run_guard(certificate="0" * 64).returncode, 0)

    def test_rejects_another_package(self):
        self.assertNotEqual(self.run_guard(package="test.synthetic.other").returncode, 0)

    def test_rejects_a_wrong_universal_version_code(self):
        self.assertNotEqual(self.run_guard(wrong_code=True).returncode, 0)

    def test_rejects_a_wrong_version_name(self):
        self.assertNotEqual(self.run_guard(version="0.0.1").returncode, 0)

    def test_rejects_an_unverified_apk(self):
        self.assertNotEqual(self.run_guard(valid=False).returncode, 0)

    def test_rejects_an_additional_signer(self):
        self.assertNotEqual(self.run_guard(extra_signer=True).returncode, 0)

    def test_rejects_missing_architectures(self):
        for arches in ("arm64-v8a x86_64", "armeabi-v7a x86_64", "arm64-v8a armeabi-v7a"):
            with self.subTest(arches=arches):
                self.assertNotEqual(self.run_guard(architectures=arches).returncode, 0)

    def test_universal_can_replace_previous_split_apks(self):
        pubspec = Path(__file__).resolve().parents[1] / "pubspec.yaml"
        version = next(line for line in pubspec.read_text(encoding="utf-8").splitlines() if line.startswith("version:"))
        self.assertGreater(int(version.split("+")[1]), 4124)

    def test_rejects_unreadable_package_metadata(self):
        self.assertNotEqual(self.run_guard(valid_badging=False).returncode, 0)


if __name__ == "__main__":
    unittest.main()
