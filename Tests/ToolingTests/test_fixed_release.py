"""Account-free packaging policy tests. Certificate/notary results are simulated."""

import importlib.util
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest
import zipfile
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("fixed_release", ROOT / "Tools/package-fixed-release.py")
PACKAGE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(PACKAGE)
IDENTITY = "1A" * 20


class FixedReleaseTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="fixed-release-tests-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        self.app = self.root / "QuotaTile.app"
        self.output = self.root / "output"
        self.calls = []
        self.details = (f"Identifier={PACKAGE.IDENTIFIER}\nCodeDirectory flags=0x10000(runtime)\n"
                        "Signature=adhoc\n")
        self.entitlements = b""
        self.architecture = b"arm64\n"
        self.failure = None
        info = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
        info.update(CFBundleIdentifier=PACKAGE.IDENTIFIER, QuotaTilePackageMode="fixed-icon")
        icon = info["CFBundleIconFile"]
        files = {
            "Contents/Info.plist": plistlib.dumps(info),
            "Contents/MacOS/CodexUsage": b"synthetic executable; not launched",
            "Contents/_CodeSignature/CodeResources": b"synthetic seal",
            "Contents/Resources/LICENSE": (ROOT / "LICENSE").read_bytes(),
            "Contents/Resources/THIRD_PARTY_NOTICES.md": (ROOT / "THIRD_PARTY_NOTICES.md").read_bytes(),
            f"Contents/Resources/{icon}.icns": (ROOT / f"Resources/AppIcons/{icon}.icns").read_bytes(),
            f"{PACKAGE.RESOURCE_BUNDLE}/Translations.json": (ROOT / "Sources/CodexUsage/Resources/Translations.json").read_bytes(),
            f"{PACKAGE.RESOURCE_BUNDLE}/Info.plist": plistlib.dumps({"CFBundleDevelopmentRegion": "en-US"}),
        }
        for name, data in files.items():
            target = self.app / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(data)
        (self.app / "Contents/MacOS/CodexUsage").chmod(0o755)
        real_run = PACKAGE.run

        def commands(*args):
            self.calls.append(args)
            if self.failure and self.failure in args:
                raise PACKAGE.PackageError("simulated platform rejection")
            if args[0] == "/usr/bin/lipo":
                return subprocess.CompletedProcess(args, 0, self.architecture, b"")
            if args[0] == "/usr/bin/codesign":
                if "--entitlements" in args:
                    return subprocess.CompletedProcess(args, 0, self.entitlements, b"")
                return subprocess.CompletedProcess(args, 0, b"", self.details.encode())
            if args[0] in {"/usr/bin/xcrun", "/usr/sbin/spctl"}:
                return subprocess.CompletedProcess(args, 0, b"", b"")
            return real_run(*args)  # Actual local xattr inspection and ditto extraction.

        self.mock_run = patch.object(PACKAGE, "run", side_effect=commands).start()
        self.addCleanup(patch.stopall)

    def developer(self, stapled=False):
        self.details = (f"Identifier={PACKAGE.IDENTIFIER}\nCodeDirectory flags=0x10000(runtime)\n"
                        "Timestamp=synthetic secure timestamp\nTeamIdentifier=ABCDEFGHIJ\n")
        if stapled:
            self.details += "Notarization Ticket=stapled\n"
            (self.app / "Contents/CodeResources").write_bytes(b"synthetic ticket, not an Apple ticket")

    def test_exact_fingerprint_developer_requirement_and_no_entitlements(self):
        self.developer()
        PACKAGE.verify(self.app, "submission", IDENTITY)
        verify = next(args for args in self.calls if "--verify" in args)
        requirement = verify[verify.index("--test-requirement") + 1]
        self.assertTrue(requirement.startswith("="))
        compiled = subprocess.run(["/usr/bin/csreq", "-r", requirement, "-b", str(self.root / "requirement.bin")],
                                  capture_output=True, timeout=10)
        self.assertEqual(compiled.returncode, 0, compiled.stderr)
        for term in ("anchor apple generic", "1.2.840.113635.100.6.1.13", "1.2.840.113635.100.6.2.6",
                     f'certificate leaf = H"{IDENTITY}"', f'identifier "{PACKAGE.IDENTIFIER}"'):
            self.assertIn(term, requirement)
        for flag in ("--strict", "--deep", "--all-architectures"):
            self.assertIn(flag, verify)
        self.assertFalse(any(args[0] in {"/usr/bin/xcrun", "/usr/sbin/spctl"} for args in self.calls))

    def test_rejects_missing_signing_contracts_and_architecture(self):
        self.developer()
        original = self.details
        for old, new in (("flags=0x10000", "flags=0x0"), ("Timestamp=", "Signed Time="),
                         ("TeamIdentifier=ABCDEFGHIJ", "TeamIdentifier=not set"),
                         (PACKAGE.IDENTIFIER, "wrong.identifier")):
            with self.subTest(old=old), self.assertRaises(PACKAGE.PackageError):
                self.details = original.replace(old, new)
                PACKAGE.verify(self.app, "submission", IDENTITY)
        self.details = original
        self.architecture = b"arm64 x86_64\n"
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.verify(self.app, "submission", IDENTITY)
        self.architecture = b"arm64\n"
        for entitlement in ("com.apple.security.get-task-allow", "com.apple.security.cs.disable-library-validation"):
            self.entitlements = plistlib.dumps({entitlement: True})
            with self.subTest(entitlement=entitlement), self.assertRaises(PACKAGE.PackageError):
                PACKAGE.verify(self.app, "submission", IDENTITY)
        self.entitlements = b""
        self.failure = "--test-requirement"
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.verify(self.app, "submission", IDENTITY)

    def test_stage_cannot_silently_fall_back_to_local(self):
        for stage, identity in (("final", None), ("submission", "-"), ("local", IDENTITY),
                                ("unnotarized", IDENTITY), ("other", None)):
            with self.subTest(stage=stage), self.assertRaises(PACKAGE.PackageError):
                PACKAGE.package(self.app, self.output, stage, identity)
            self.assertFalse(self.output.exists())
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.verify(self.app, "submission", IDENTITY)  # Ad-hoc is not timestamped Developer ID.

    def test_unnotarized_rejects_non_ad_hoc_or_damaged_signatures(self):
        original = self.details
        self.developer()
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.package(self.app, self.output, "unnotarized")
        self.details = original
        self.failure = "--test-requirement"
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.package(self.app, self.output, "unnotarized")
        self.assertFalse(self.output.exists())
        self.assertFalse(any(args[0] in {"/usr/bin/xcrun", "/usr/sbin/spctl"} for args in self.calls))

    def test_layout_resource_and_metadata_boundaries(self):
        info_path = self.app / "Contents/Info.plist"
        original = info_path.read_bytes()
        for key, value in (("CFBundleIdentifier", "local.personal.CodexUsage"),
                           ("CFBundleDisplayName", "QuotaTile Local Test"),
                           ("QuotaTilePackageMode", "private"), ("CFBundleVersion", "../bad")):
            info = plistlib.loads(original)
            info[key] = value
            info_path.write_bytes(plistlib.dumps(info))
            with self.subTest(key=key), self.assertRaises(PACKAGE.PackageError):
                PACKAGE.verify(self.app, "local")
        info_path.write_bytes(original)
        for name in ("Contents/Helpers/helper", "Contents/Resources/extra.icns", "Contents/Resources/preferences.plist"):
            extra = self.app / name
            extra.parent.mkdir(exist_ok=True)
            extra.write_bytes(b"not distributable")
            with self.subTest(name=name), self.assertRaises(PACKAGE.PackageError):
                PACKAGE.verify(self.app, "local")
            extra.unlink()
        (self.app / "Contents/Helpers").rmdir()
        (self.app / "Contents/Resources/LICENSE").write_bytes(b"changed license")
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.verify(self.app, "local")

    def test_link_and_extended_metadata_refused_without_removal(self):
        linked = self.app / "Contents/Resources/extra"
        linked.symlink_to(ROOT / "LICENSE")
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.verify(self.app, "local")
        linked.unlink()
        subprocess.run(["/usr/bin/xattr", "-w", "test.quotatile.package", "synthetic metadata", str(self.app)], check=True)
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.package(self.app, self.output, "local")
        self.assertEqual(subprocess.check_output(["/usr/bin/xattr", "-p", "test.quotatile.package", str(self.app)]).strip(), b"synthetic metadata")
        self.assertFalse(self.output.exists())

    def test_xcode_resource_bundle_layout_and_metadata(self):
        bundle = self.app / PACKAGE.RESOURCE_BUNDLE
        nested = bundle / "Contents/Resources"
        nested.mkdir(parents=True)
        (bundle / "Translations.json").rename(nested / "Translations.json")
        (bundle / "Info.plist").unlink()
        info = {"CFBundleDevelopmentRegion": "en-US", "CFBundleName": "CodexUsage_CodexUsage",
                "CFBundlePackageType": "BNDL", "CFBundleInfoDictionaryVersion": "6.0",
                "CFBundleSupportedPlatforms": ["MacOSX"], "DTPlatformName": "macosx",
                "DTCompiler": "com.apple.compilers.llvm.clang.1_0",
                "CFBundleIdentifier": "source.CodexUsage.resources", "BuildMachineOSBuild": "26B131",
                "DTPlatformBuild": "26B118", "DTPlatformVersion": "27.2", "DTSDKBuild": "26B118",
                "DTSDKName": "macosx27.2", "DTXcode": "2720", "DTXcodeBuild": "27B52",
                "LSMinimumSystemVersion": "14.0"}
        path = bundle / "Contents/Info.plist"
        path.write_bytes(plistlib.dumps(info))
        PACKAGE.verify(self.app, "local")
        info["private-data"] = "not allowed"
        path.write_bytes(plistlib.dumps(info))
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.verify(self.app, "local")

    def test_actual_zip_checksum_and_extraction_with_simulated_signature(self):
        before = PACKAGE.snapshot(self.app)
        info = plistlib.loads((self.app / "Contents/Info.plist").read_bytes())
        for stage in ("local", "unnotarized"):
            with self.subTest(stage=stage):
                self.calls.clear()
                output = self.root / stage
                receipt = PACKAGE.package(self.app, output, stage)
                # Naming comes from verified metadata; the two ad-hoc purposes stay explicit.
                expected = f"QuotaTile-{info['CFBundleShortVersionString']}-{info['CFBundleVersion']}-arm64-{stage}.zip"
                self.assertEqual(receipt["stage"], stage)
                self.assertEqual(receipt["archive"], expected)
                self.assertTrue(receipt["extracted_correspondence"])
                archive = output / expected
                self.assertEqual((output / (expected + ".sha256")).read_text(),
                                 f"{PACKAGE.hashlib.sha256(archive.read_bytes()).hexdigest()}  {expected}\n")
                PACKAGE.check_zip(archive, before)
                self.assertEqual(PACKAGE.snapshot(self.app), before)
                self.assertEqual(set(p.name for p in output.iterdir()), {expected, expected + ".sha256"})
                with zipfile.ZipFile(archive) as zipped:
                    self.assertTrue(all(not item.extra and not item.comment for item in zipped.infolist()))
                    self.assertTrue(all(item.date_time == (1980, 1, 1, 0, 0, 0) for item in zipped.infolist()))
                verifies = [args for args in self.calls if "--verify" in args]
                self.assertEqual(len(verifies), 2)  # Input and actual extracted app.
                for args in verifies:
                    self.assertEqual(args[args.index("--test-requirement") + 1], f'=identifier "{PACKAGE.IDENTIFIER}"')
                    for flag in ("--strict", "--deep", "--all-architectures"):
                        self.assertIn(flag, args)
                self.assertFalse(any(args[0] in {"/usr/bin/xcrun", "/usr/sbin/spctl"} for args in self.calls))

    def test_final_checks_staple_and_gatekeeper_on_extracted_bytes(self):
        self.developer(stapled=True)
        receipt = PACKAGE.package(self.app, self.output, "final", IDENTITY)
        self.assertNotIn("-submission", receipt["archive"])
        for command in ("/usr/bin/xcrun", "/usr/sbin/spctl"):
            calls = [args for args in self.calls if args[0] == command]
            self.assertEqual(len(calls), 2)
            self.assertIn("/extracted/QuotaTile.app", calls[-1][-1])
        self.assertFalse(any("staple" in args or "submit" in args or "--sign" in args for args in self.calls))

    def test_zip_extra_member_and_changed_input_are_refused(self):
        before = PACKAGE.snapshot(self.app)
        receipt = PACKAGE.package(self.app, self.output, "local")
        archive = self.output / receipt["archive"]
        with zipfile.ZipFile(archive, "a") as zipped:
            zipped.writestr("QuotaTile.app/Contents/Resources/unexpected.txt", "not approved")
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.check_zip(archive, before)
        original_write = PACKAGE.write_zip

        def mutate_after_zip(*args):
            original_write(*args)
            (self.app / "Contents/Resources/LICENSE").write_bytes(b"changed during archive creation")

        with patch.object(PACKAGE, "write_zip", side_effect=mutate_after_zip), self.assertRaises(PACKAGE.PackageError):
            PACKAGE.package(self.app, self.root / "changed", "local")
        self.assertFalse((self.root / "changed").exists())

    def test_notary_failure_does_not_publish_or_reuse_submission_zip(self):
        self.developer()
        submission = PACKAGE.package(self.app, self.output, "submission", IDENTITY)
        self.assertIn("-submission.zip", submission["archive"])
        self.output = self.root / "final"
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.package(self.app, self.output, "final", IDENTITY)
        self.developer(stapled=True)
        self.failure = "validate"
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.package(self.app, self.output, "final", IDENTITY)
        self.assertFalse(self.output.exists())

    def test_output_collision_race_and_failed_extraction_leave_existing_data(self):
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.package(self.app, self.app / "Contents/output", "local")
        self.assertFalse((self.app / "Contents/output").exists())
        self.output.mkdir()
        sentinel = self.output / "sentinel"
        sentinel.write_text("keep")
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.package(self.app, self.output, "local")
        stage = self.root / "ready"
        stage.mkdir()
        with self.assertRaises(OSError):
            PACKAGE.publish_directory(stage, self.output)
        self.assertTrue(stage.is_dir())
        self.assertEqual(sentinel.read_text(), "keep")
        linked_output = self.root / "linked-output"
        linked_output.symlink_to(self.output)
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.package(self.app, linked_output, "local")
        self.failure = "-x"
        with self.assertRaises(PACKAGE.PackageError):
            PACKAGE.package(self.app, self.root / "new", "local")
        self.assertFalse((self.root / "new").exists())
        self.assertFalse(list(self.root.glob(".quotatile-zip-*")))

    def test_fixed_builder_explicit_signing_and_failure_without_fallback(self):
        # Exercise the real shell control flow in a disposable copy. Only its
        # external signing/build commands are replaced; no certificate is used.
        fixture = self.root / "builder"
        fixture.mkdir()
        for relative in ("Resources", "Tools/PublishFixedPackage"):
            shutil.copytree(ROOT / relative, fixture / relative)
        for relative in ("LICENSE", "THIRD_PARTY_NOTICES.md", "Tools/package-fixed-release.py"):
            shutil.copyfile(ROOT / relative, fixture / relative)
        build = fixture / "synthetic-build"
        build.mkdir()
        shutil.copytree(self.app / RESOURCE_PATH, build / "CodexUsage_CodexUsage.bundle")
        (build / "CodexUsage").write_text("synthetic executable")
        mock = fixture / "mock"
        mock.mkdir()
        log = fixture / "commands.jsonl"
        script = """#!/usr/bin/python3
import json, os, pathlib, sys
root = pathlib.Path(__file__).resolve().parents[1]
with (root/'commands.jsonl').open('a') as out: out.write(json.dumps([pathlib.Path(sys.argv[0]).name]+sys.argv[1:])+'\\n')
if pathlib.Path(sys.argv[0]).name == 'codesign' and os.environ.get('SIGN_FAIL') == '1': sys.exit(1)
if pathlib.Path(sys.argv[0]).name == 'python3' and os.environ.get('VERIFY_FAIL') == '1': sys.exit(1)
if '--show-bin-path' in sys.argv: print(root/'synthetic-build')
if pathlib.Path(sys.argv[0]).name == 'lipo': print('arm64')
"""
        for name in ("codesign", "swift", "python3", "lipo"):
            (mock / name).write_text(script)
            (mock / name).chmod(0o755)
        builder = (ROOT / "build-app.sh").read_text()
        for name in ("codesign", "swift", "lipo"):
            builder = builder.replace("/usr/bin/" + name, str(mock / name))
        (fixture / "build-app.sh").write_text(builder)
        environment = {**os.environ, "PATH": str(mock) + ":/usr/bin:/bin", "CODE_SIGN_IDENTITY": "-"}
        args = ["/bin/bash", str(fixture / "build-app.sh"), "--fixed-icon", "--developer-id", IDENTITY]
        result = subprocess.run(args, env=environment, capture_output=True, timeout=20)
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = [json.loads(line) for line in log.read_text().splitlines()]
        signing = next(call for call in calls if call[0] == "codesign")
        self.assertEqual(signing[signing.index("--sign") + 1], IDENTITY)
        self.assertLess(signing.index("--sign"), signing.index("--options"))
        self.assertIn("--timestamp", signing)
        self.assertNotIn("--deep", signing)
        verification = next(call for call in calls if call[0] == "python3")
        self.assertEqual(verification[-4:], ["--stage", "submission", "--developer-id", IDENTITY])
        log.unlink()
        result = subprocess.run(args, env={**environment, "SIGN_FAIL": "1"}, capture_output=True, timeout=20)
        self.assertNotEqual(result.returncode, 0)
        calls = [json.loads(line) for line in log.read_text().splitlines()]
        self.assertEqual(sum(call[0] == "codesign" for call in calls), 1)
        self.assertFalse(any(call[0] == "python3" for call in calls))
        self.assertFalse(any("Tools/PublishFixedPackage/main.swift" in call for call in calls))
        log.unlink()
        result = subprocess.run(args, env={**environment, "VERIFY_FAIL": "1"}, capture_output=True, timeout=20)
        self.assertNotEqual(result.returncode, 0)
        calls = [json.loads(line) for line in log.read_text().splitlines()]
        self.assertEqual(sum(call[0] == "codesign" for call in calls), 1)
        self.assertFalse(any("Tools/PublishFixedPackage/main.swift" in call for call in calls))
        for invalid in (["--developer-id", IDENTITY], ["--fixed-icon", "--local-test", "--developer-id", IDENTITY],
                        ["--fixed-icon", "--developer-id", "-"], ["--fixed-icon", "--developer-id"]):
            result = subprocess.run(args[:2] + invalid, env=environment, capture_output=True, timeout=20)
            self.assertEqual(result.returncode, 2)


RESOURCE_PATH = "Contents/Resources/CodexUsage_CodexUsage.bundle"


if __name__ == "__main__":
    unittest.main()
