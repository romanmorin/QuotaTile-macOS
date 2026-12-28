"""Account-free publication boundary tests; no app, network or signing operations."""

import gzip
import hashlib
import importlib.util
import io
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import sys
import unittest
from unittest.mock import patch


SPEC = importlib.util.spec_from_file_location("source_release", Path(__file__).resolve().parents[2] / "Tools/make-source-release.py")
EXPORT = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(EXPORT)


class SourceReleaseTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="source-export-tests-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.repo = self.root / "repo"
        self.repo.mkdir()
        self.git("init", "-q")
        for name in EXPORT.REQUIRED:
            target = self.repo / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text("synthetic fixture\n")
        self.git("add", ".")
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "Fixture")

    def git(self, *args):
        env = {key: value for key, value in os.environ.items() if not key.startswith("GIT_")}
        env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)
        return subprocess.check_output([
            "git", "-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false",
            "-c", "core.excludesFile=/dev/null", "-c", "core.attributesFile=/dev/null",
            "-c", "commit.gpgSign=false", "-C", str(self.repo), *args,
        ], env=env, stderr=subprocess.DEVNULL)

    def candidate(self):
        return EXPORT.snapshot(self.repo, "HEAD", False)

    def archive(self):
        files, source = self.candidate()
        path = self.root / "source.tar.gz"
        EXPORT.create(path, files, source, "source")
        return path

    def mutate_archive(self, transform):
        original = self.archive()
        result = io.BytesIO()
        with tarfile.open(original, "r:gz") as src, tarfile.open(fileobj=result, mode="w") as dst:
            for member in src:
                data = src.extractfile(member).read()
                transform(dst, member, data)
        original.write_bytes(self.compress(result.getvalue()))
        return original

    def compress(self, data):
        output = io.BytesIO()
        with gzip.GzipFile(fileobj=output, mode="wb", filename="", mtime=0, compresslevel=9) as stream:
            stream.write(data)
        return output.getvalue()

    def test_deterministic_committed_source_excludes_private_untracked_and_edits(self):
        (self.repo / "dist").mkdir()
        (self.repo / "dist/private.txt").write_text("never export")
        (self.repo / "README.md").write_text("uncommitted edit")
        with patch.dict(os.environ, {"GIT_DIR": str(self.root / "absent"), "GIT_WORK_TREE": "/"}):
            files, source = self.candidate()
        first = EXPORT.archive_bytes(files, source, "source")
        second = EXPORT.archive_bytes(*self.candidate(), "source")
        self.assertEqual(first, second)
        self.assertEqual(files["README.md"][1], b"synthetic fixture\n")
        path = self.root / "source.tar.gz"
        path.write_bytes(first)
        destination = self.root / "extracted"
        EXPORT.extract(path, destination)
        self.assertFalse((destination / "dist").exists())
        self.assertFalse((destination / ".git").exists())
        self.assertEqual(EXPORT.verify(path)[1]["source"]["kind"], "commit")

    def test_cli_default_archive_identity_is_quotatile(self):
        archive = self.root / "QuotaTile-source.tar.gz"
        with patch.object(sys, "argv", ["source-release", "create", "--repository", str(self.repo), "--output", str(archive)]), patch("builtins.print"):
            self.assertEqual(EXPORT.main(), 0)
        with tarfile.open(archive, "r:gz") as source:
            self.assertTrue(all(name.startswith("QuotaTile-source/") for name in source.getnames()))
        files, _ = EXPORT.verify(archive)
        self.assertEqual(files["LICENSE"][1], (self.repo / "LICENSE").read_bytes())

    def test_worktree_is_explicit_and_uses_only_tracked_files(self):
        (self.repo / "README.md").write_text("edited")
        (self.repo / "Tools").mkdir(exist_ok=True)
        (self.repo / "Tools/new.py").write_text("not yet tracked")
        files, source = EXPORT.snapshot(self.repo, "HEAD", True)
        self.assertEqual(files["README.md"][1], b"edited")
        self.assertNotIn("Tools/new.py", files)
        self.assertEqual(source["kind"], "tracked-worktree")

    def test_extracted_receipt_stays_out_of_a_new_baseline(self):
        project_ignore = Path(__file__).resolve().parents[2] / ".gitignore"
        (self.repo / ".gitignore").write_bytes(project_ignore.read_bytes())
        self.git("add", ".gitignore")
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "Ignore receipt")
        path = self.archive()
        destination = self.root / "baseline"
        EXPORT.extract(path, destination)
        with patch.object(self, "repo", destination):
            self.git("init", "-q")
            self.git("add", ".")
            self.assertNotIn(b"SOURCE-MANIFEST.json", self.git("ls-files"))
            self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "Synthetic baseline")
            files, source = EXPORT.snapshot(destination, "HEAD", False)
            second = self.root / "baseline.tar.gz"
            EXPORT.create(second, files, source, "baseline")
            self.assertEqual(set(EXPORT.verify(second)[0]), set(files))

    def test_exact_approved_four_icon_family_is_exportable_without_extra_artwork(self):
        actual = {str(p.relative_to(Path(__file__).resolve().parents[2]))
                  for p in (Path(__file__).resolve().parents[2] / "Resources/AppIcons").iterdir()
                  if p.suffix in {".png", ".icns"}}
        self.assertEqual(EXPORT.ARTWORK, actual)
        self.assertEqual(len(actual), 9)
        for path in actual:
            EXPORT.check_path(path)
        for path in ["Resources/AppIcons/TwinHorizonOther.png", "Resources/AppIcons/candidate-a.png"]:
            with self.assertRaises(EXPORT.ExportError):
                EXPORT.check_path(path)

    def test_documentation_image_requires_exact_reviewed_bytes(self):
        for name in EXPORT.DOCUMENTATION_IMAGES.keys() - EXPORT.PUBLIC_TREE_OMISSIONS:
            with self.subTest(name=name):
                data = (Path(__file__).resolve().parents[2] / name).read_bytes()
                EXPORT.check_path(name)
                EXPORT.check_content(name, data)
                with self.assertRaises(EXPORT.ExportError):
                    EXPORT.check_content(name, data + b"unreviewed metadata")
        with self.assertRaises(EXPORT.ExportError):
            EXPORT.check_path("docs/images/other-capture.png")

    def test_public_tree_omits_only_workflow_and_superseded_images(self):
        workflow = ".github/workflows/ci.yml"
        retired = {"docs/images/settings-light.png", "docs/images/settings-fixed-en.png",
                   "docs/images/usage-dark.png", "docs/images/usage-light.png",
                   "docs/images/settings-fixed-en-1.5.7.png", "docs/images/usage-dark-1.5.7.png",
                   "docs/images/usage-light-1.5.7.png",
                   "docs/images/settings-fixed-en-1.5.8.png", "docs/images/usage-dark-1.5.8.png",
                   "docs/images/usage-light-1.5.8.png"}
        current = {"docs/images/settings-fixed-en-1.5.9.png", "docs/images/usage-dark-1.5.9.png",
                   "docs/images/usage-light-1.5.9.png"}
        self.assertEqual(EXPORT.DOCUMENTATION_IMAGES.keys() - EXPORT.PUBLIC_TREE_OMISSIONS, current)
        image = b"\x89PNG\r\n\x1a\nsynthetic image"
        inputs = {workflow: b"name: Synthetic\n", "docs/PUBLICATION.md": b"# Packaging\n",
                  **dict.fromkeys(retired | current, image)}
        for name, data in inputs.items():
            path = self.repo / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        self.git("add", ".")
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid",
                 "commit", "-qm", "Synthetic archived source")
        image_hash = hashlib.sha256(image).hexdigest()
        with patch.dict(EXPORT.DOCUMENTATION_IMAGES, dict.fromkeys(retired | current, image_hash)):
            private_files, _ = self.candidate()
            self.assertEqual(private_files[workflow][1], inputs[workflow])
            self.assertTrue(retired.issubset(EXPORT.verify(self.archive())[0]))
            output = self.root / "public-tree.tar.gz"
            with patch.object(sys, "argv", ["source-release", "create", "--repository", str(self.repo),
                                            "--public-tree", "--output", str(output)]), patch("builtins.print"):
                self.assertEqual(EXPORT.main(), 0)
            public_files, _ = EXPORT.verify(output)
            self.assertEqual(public_files, {name: data for name, data in private_files.items()
                                            if name not in retired | {workflow}})
            for name in current:
                self.assertEqual(public_files[name][1], image)

    def test_tracked_private_file_is_a_refusal_not_silent_omission(self):
        for name in ["artifacts/qa/data.json", "Sources/credentials.json", "Resources/private/key.pem", "Resources/capture.png",
                     "Tools/OtherProbe/main.swift", "Tools/scratch-check.py"]:
            with self.subTest(name=name):
                target = self.repo / name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text("private")
                self.git("add", name)
                with self.assertRaises(EXPORT.ExportError):
                    EXPORT.snapshot(self.repo, "HEAD", True)
                self.git("reset", "-q", "HEAD", "--", name)
                target.unlink()

    def test_unrelated_provider_and_catalog_sources_are_excluded(self):
        for name in ['Sources/QuotaTile/main.swift', 'Sources/ProviderSupport/UsageProvider.swift',
                     'Tests/ProviderSupportTests/UsageProviderTests.swift',
                     'Tools/ClaudeUsageBridge/main.swift', 'Tools/build-icon-catalog.sh',
                     'Resources/AppIcons/ModernIcon.json']:
            with self.subTest(name=name), self.assertRaises(EXPORT.ExportError):
                EXPORT.check_path(name)

    def test_local_records_are_omitted_but_cannot_be_injected_into_archive(self):
        for name in EXPORT.LOCAL_ONLY:
            target = self.repo / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text("private local record")
        self.git("add", *sorted(EXPORT.LOCAL_ONLY))
        self.git("-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "-qm", "Local records")
        for worktree in (False, True):
            files, source = EXPORT.snapshot(self.repo, "HEAD", worktree)
            self.assertTrue(EXPORT.LOCAL_ONLY.isdisjoint(files))
            self.assertTrue(all((self.repo / name).is_file() for name in EXPORT.LOCAL_ONLY))
            for name in EXPORT.LOCAL_ONLY:
                with self.subTest(name=name), self.assertRaises(EXPORT.ExportError):
                    EXPORT.archive_bytes(dict(files, **{name: (0o644, b"private")}), source, "source")

    def test_private_guidance_is_refused_even_under_another_document_name(self):
        for data in (b"CODEX_PROJECT_" + b"PLAYBOOK_v2.20", b"CODEX_WORKING_" + b"AGREEMENTS",
                     b"Workflow: W2\n", b"Model: GPT-6\n"):
            (self.repo / "README.md").write_bytes(data)
            with self.subTest(data=data), self.assertRaisesRegex(EXPORT.ExportError, "Private workflow guidance"):
                EXPORT.snapshot(self.repo, "HEAD", True)
            files, source = self.candidate()
            files["README.md"] = (0o644, data)
            # Build a hash-consistent hostile archive; verification must enforce its own policy.
            with patch.object(EXPORT, "PRIVATE_GUIDANCE") as guidance:
                guidance.search.return_value = None
                raw = EXPORT.archive_bytes(files, source, "source")
            path = self.root / "private.tar.gz"
            path.write_bytes(raw)
            destination = self.root / "not-created"
            with self.assertRaisesRegex(EXPORT.ExportError, "Private workflow guidance"):
                EXPORT.extract(path, destination)
            self.assertFalse(destination.exists())
        for name in ("docs/AGENTS.md", "docs/CODEX_PROJECT_" + "PLAYBOOK_v2.20.md",
                     "docs/CODEX_WORKING_" + "AGREEMENTS.md"):
            with self.subTest(name=name), self.assertRaises(EXPORT.ExportError):
                EXPORT.check_path(name)
        EXPORT.check_content("README.md", b"Use bounded reads, cancellation and rollback. Never disclose an API key.")

    def test_symlink_parent_and_hardlink_worktree_files_are_rejected(self):
        readme = self.repo / "README.md"
        readme.unlink()
        readme.symlink_to(self.repo / "SECURITY.md")
        with self.assertRaises((OSError, EXPORT.ExportError)):
            EXPORT.snapshot(self.repo, "HEAD", True)
        self.git("add", "README.md")
        with self.assertRaises(EXPORT.ExportError):
            EXPORT.snapshot(self.repo, "HEAD", True)
        readme.unlink()
        os.link(self.repo / "SECURITY.md", readme)
        self.git("reset", "-q", "HEAD", "--", "README.md")
        with self.assertRaises(EXPORT.ExportError):
            EXPORT.snapshot(self.repo, "HEAD", True)

    def test_tracked_parent_symlink_and_gitlink_are_rejected(self):
        resources = self.repo / "Resources"
        resources.rename(self.root / "outside")
        resources.symlink_to(self.root / "outside", target_is_directory=True)
        with self.assertRaises((OSError, EXPORT.ExportError)):
            EXPORT.snapshot(self.repo, "HEAD", True)
        resources.unlink()
        (self.root / "outside").rename(resources)
        oid = self.git("rev-parse", "HEAD").decode().strip()
        self.git("update-index", "--add", "--cacheinfo", "160000," + oid + ",Sources/CodexUsage/submodule.swift")
        with self.assertRaises(EXPORT.ExportError):
            EXPORT.snapshot(self.repo, "HEAD", True)

    def test_credentials_personal_paths_and_binary_disguise_are_rejected(self):
        values = [("-" * 5 + "BEGIN PRIVATE KEY" + "-" * 5).encode(),
                  ("/" + "Users/real-person/Documents/").encode(), b"\0compiled"]
        for value in values:
            with self.subTest(value=value):
                (self.repo / "README.md").write_bytes(value)
                with self.assertRaises(EXPORT.ExportError):
                    EXPORT.snapshot(self.repo, "HEAD", True)

    def test_output_and_extraction_never_replace_existing_targets(self):
        path = self.archive()
        before = path.read_bytes()
        with self.assertRaises(FileExistsError):
            EXPORT.create(path, *self.candidate(), "source")
        self.assertEqual(path.read_bytes(), before)
        destination = self.root / "existing"
        destination.mkdir()
        with self.assertRaises(FileExistsError):
            EXPORT.extract(path, destination)
        alias = self.root / "alias.tar.gz"
        alias.symlink_to(path)
        with self.assertRaises(FileExistsError):
            EXPORT.create(alias, *self.candidate(), "source")
        with self.assertRaises(OSError):
            EXPORT.verify(alias)
        pipe = self.root / "pipe"
        os.mkfifo(pipe)
        with self.assertRaises(EXPORT.ExportError):
            EXPORT.verify(pipe)

    def test_hash_mismatch_fails_before_extraction(self):
        def alter(dst, member, data):
            if member.name.endswith("README.md"):
                data = b"tampered"
                member.size = len(data)
            dst.addfile(member, io.BytesIO(data))
        path = self.mutate_archive(alter)
        destination = self.root / "not-created"
        with self.assertRaises(EXPORT.ExportError):
            EXPORT.extract(path, destination)
        self.assertFalse(destination.exists())

    def test_traversal_links_and_duplicate_archive_entries_are_rejected(self):
        for kind in ["traversal", "link", "duplicate"]:
            with self.subTest(kind=kind):
                path = self.root / "source.tar.gz"
                if path.exists():
                    path.unlink()
                def alter(dst, member, data):
                    if member.name.endswith("README.md"):
                        if kind == "traversal":
                            member.name = "source/../README.md"
                        elif kind == "link":
                            member.type = tarfile.SYMTYPE
                            member.linkname = "../outside"
                        else:
                            dst.addfile(member, io.BytesIO(data))
                    dst.addfile(member, io.BytesIO(data))
                with self.assertRaises(EXPORT.ExportError):
                    EXPORT.verify(self.mutate_archive(alter))

    def test_case_collision_missing_files_and_size_limits(self):
        files, source = self.candidate()
        files["Sources/CodexUsage/File.swift"] = (0o644, b"one")
        files["Sources/CodexUsage/file.swift"] = (0o644, b"two")
        with self.assertRaisesRegex(EXPORT.ExportError, "Case-colliding"):
            EXPORT.archive_bytes(files, source, "source")
        files, source = self.candidate()
        files.pop("Package.swift")
        with self.assertRaises(EXPORT.ExportError):
            EXPORT.archive_bytes(files, source, "source")
        with patch.object(EXPORT, "MAX_ARCHIVE", 16):
            with self.assertRaises(EXPORT.ExportError):
                EXPORT.verify(self.archive())

    def test_expanded_size_is_bounded_before_tar_parsing(self):
        path = self.root / "compressed.tar.gz"
        path.write_bytes(self.compress(b"\0" * 512))
        with patch.object(EXPORT, "MAX_ARCHIVE", 64):
            with self.assertRaisesRegex(EXPORT.ExportError, "Expanded archive size"):
                EXPORT.verify(path)

    def test_sparse_and_special_members_are_rejected_before_body_reads(self):
        path = self.root / "unsupported.tar.gz"
        destination = self.root / "not-created"
        for kind in (tarfile.GNUTYPE_SPARSE, tarfile.SYMTYPE, tarfile.LNKTYPE,
                     tarfile.CHRTYPE, tarfile.BLKTYPE, tarfile.DIRTYPE,
                     tarfile.FIFOTYPE, tarfile.CONTTYPE):
            with self.subTest(kind=kind):
                member = tarfile.TarInfo("source/docs/member.md")
                member.mode, member.type = 0o644, kind
                block = bytearray(member.tobuf(format=tarfile.GNU_FORMAT))
                if kind == tarfile.GNUTYPE_SPARSE:
                    # A tiny stored body represents 4 KiB of logical zeroes.
                    block[483:495] = tarfile.itn(4096, 12, tarfile.GNU_FORMAT)
                    block[148:156] = b"        "
                    block[148:156] = ("%06o\0 " % sum(block)).encode()
                path.write_bytes(self.compress(bytes(block) + b"\0" * 1024))
                with patch.object(tarfile.TarFile, "extractfile", side_effect=AssertionError("Unsafe body read")) as read:
                    with self.assertRaisesRegex(EXPORT.ExportError, "archive entry"):
                        EXPORT.extract(path, destination)
                    read.assert_not_called()
                    with patch.object(sys, "argv", ["source-release", "verify", str(path)]), patch("builtins.print") as output:
                        self.assertEqual(EXPORT.main(), 1)
                        self.assertIn("Source export refused:", output.call_args.args[0])
                self.assertFalse(destination.exists())

    def test_cumulative_size_is_bounded_before_overflowing_body_read(self):
        raw = io.BytesIO()
        with tarfile.open(fileobj=raw, mode="w", format=tarfile.USTAR_FORMAT) as archive:
            for name, data in (("first", b"1234"), ("second", b"5678"), ("overflow", b"9")):
                member = tarfile.TarInfo(f"source/docs/{name}.md")
                member.mode, member.size = 0o644, len(data)
                archive.addfile(member, io.BytesIO(data))
        path = self.root / "over-budget.tar.gz"
        path.write_bytes(self.compress(raw.getvalue()))
        destination = self.root / "not-created"
        original_read = tarfile.TarFile.extractfile
        reads = []
        def read(archive, member):
            self.assertNotIn("overflow", member.name, "Over-budget body read")
            reads.append(member.name)
            return original_read(archive, member)
        with patch.object(EXPORT, "MAX_TOTAL", 8), patch.object(tarfile.TarFile, "extractfile", read):
            with self.assertRaisesRegex(EXPORT.ExportError, "Source size limit exceeded"):
                EXPORT.extract(path, destination)
        self.assertEqual(reads, ["source/docs/first.md", "source/docs/second.md"])
        self.assertFalse(destination.exists())

    def test_member_budget_is_checked_before_body_read(self):
        raw = io.BytesIO()
        with tarfile.open(fileobj=raw, mode='w', format=tarfile.USTAR_FORMAT) as archive:
            member = tarfile.TarInfo('source/docs/large.md')
            member.mode, member.size = 0o644, 9
            archive.addfile(member, io.BytesIO(b'123456789'))
        path = self.root / 'member-budget.tar.gz'
        path.write_bytes(self.compress(raw.getvalue()))
        with patch.object(EXPORT, 'MAX_FILE', 8), patch.object(tarfile.TarFile, 'extractfile', side_effect=AssertionError('Oversized body read')) as read:
            with self.assertRaisesRegex(EXPORT.ExportError, 'archive entry'):
                EXPORT.verify(path)
            read.assert_not_called()

    def test_exact_source_budget_allows_separate_manifest(self):
        files, source = self.candidate()
        path = self.root / "at-budget.tar.gz"
        path.write_bytes(EXPORT.archive_bytes(files, source, "source"))
        total = sum(len(data) for _, data in files.values())
        with patch.object(EXPORT, "MAX_TOTAL", total):
            self.assertEqual(EXPORT.verify(path)[0], files)

    def test_hidden_archive_metadata_and_trailing_bytes_are_rejected(self):
        path = self.archive()
        original = path.read_bytes()
        for data in [original + b"hidden", original + self.compress(b""),
                     self.compress(gzip.decompress(original) + b"hidden")]:
            path.write_bytes(data)
            with self.assertRaises(EXPORT.ExportError):
                EXPORT.verify(path)
        path.unlink()
        def alter(dst, member, data):
            member.uname = "private-hostname"
            dst.addfile(member, io.BytesIO(data))
        with self.assertRaisesRegex(EXPORT.ExportError, "tar metadata"):
            EXPORT.verify(self.mutate_archive(alter))


if __name__ == "__main__":
    unittest.main()
