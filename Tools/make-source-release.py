#!/usr/bin/env python3
"""Export tracked source, never an app. Hashes verify integrity, not publication rights."""

import argparse
import gzip
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys
import tarfile
import zlib


MAX_FILE = 32 * 1024 * 1024
MAX_TOTAL = 64 * 1024 * 1024
MAX_ARCHIVE = MAX_TOTAL + 2 * 1024 * 1024
MAX_FILES = 1000
MANIFEST = "SOURCE-MANIFEST.json"
ROOT_FILES = {
    ".gitignore", "ARCHITECTURE.md", "CHANGELOG.md", "PRIVACY.md",
    "Package.swift", "README.md", "SECURITY.md", "THIRD_PARTY_NOTICES.md",
    "LICENSE", "NOTICE", "build-app.sh",
}
SOURCE_ROOTS = {"Sources", "Tests", "Tools", "Resources", "docs"}
APP_MODULES = {"CodexCore", "CodexUsage", "IconSwitching", "TouchBarBridge", "TouchBarUI"}
TEST_MODULES = {"CodexCoreTests", "CodexUsageTests", "IconSwitchingTests", "ToolingTests"}
TOOL_FILES = {"Tools/BuildLease/main.swift", "Tools/IconSwitchHelper/main.swift",
              "Tools/PublishFixedPackage/main.swift", "Tools/make-source-release.py",
              "Tools/package-fixed-release.py"}
EXTENSIONS = {".swift", ".m", ".h", ".json", ".plist", ".md", ".sh", ".py", ".png", ".icns"}
ARTWORK = {f"Resources/AppIcons/TwinHorizon{choice}.{extension}"
           for choice in ("Midnight", "LightFrosted", "Boreal", "Graphite") for extension in ("png", "icns")}
ARTWORK.add("Resources/AppIcons/TwinHorizonOutline.png")
DOCUMENTATION_IMAGES = {
    "docs/images/settings-light.png": "d2354624428899755de28b105b433dc0a71849e7d4c8e37b3bf530bded3795f3",
    "docs/images/settings-fixed-en.png": "c4a8ed333d218c5f927512355d3e4aab63a62276b96b3f39b3a0dedef41f1288",
    "docs/images/usage-dark.png": "86895e0562971fef2671145071fa8909ef3b7f38864b0b7015c3c4c6e63c2993",
    "docs/images/usage-light.png": "6e66e475537b33cc452eb8f399969cb929ebc90093e9b3b11e601957e0a8559a",
    "docs/images/settings-fixed-en-1.5.7.png": "20208507488050f28405167ea83cf689e47da7a183e01830f0812e5215bf5655",
    "docs/images/usage-dark-1.5.7.png": "32a0196e82a27c1a56f408fb425bd8fe4df390af8ebe6220a5438666126e5f49",
    "docs/images/usage-light-1.5.7.png": "0d21e0a80dc7aa53fdfbce64214bfe07868c81992555e4ffbb68e388606cc207",
    "docs/images/settings-fixed-en-1.5.8.png": "78953ecfa073107952e7c405b4ba569e93ddf37c4d7b474dc905b43b1ee3525f",
    "docs/images/usage-dark-1.5.8.png": "993de0cad7fb7cf1a85c8df1f8aa01347d2760ca7dcfeeff8e41e046bbcbd014",
    "docs/images/usage-light-1.5.8.png": "828878bfa93c47975273bbabf66b13c6d4a2bb6b40faa83f13e3ee08554fd960",
    "docs/images/settings-fixed-en-1.5.9.png": "183b936fb09cbe74fc7de522a677441ae51c16a177ff57b9cdb47230500b50af",
    "docs/images/usage-dark-1.5.9.png": "ac6c236df18d3e3864ea90dec6f6d146dbf9dfe87030150fce5d4e27288595b5",
    "docs/images/usage-light-1.5.9.png": "697e9b1136ec6390101390defca3245d7fda659796304937db6b0383fe8c6b0f",
}
# Keep private instructions/evidence and feasibility sources local, without rewriting them.
LOCAL_ONLY = {"AGENTS.md", "docs/CODE_AUDIT.md", "docs/PORTFOLIO.md", "docs/VALIDATION.md",
              "Tools/TouchBarProbe/main.swift", "Tools/build-touchbar-probe.sh"}
# Previous private source archives remain verifiable with the same allowlist.
PUBLIC_TREE_OMISSIONS = {
    ".github/workflows/ci.yml", "docs/images/settings-light.png",
    "docs/images/settings-fixed-en.png", "docs/images/usage-dark.png", "docs/images/usage-light.png",
    "docs/images/settings-fixed-en-1.5.7.png", "docs/images/usage-dark-1.5.7.png",
    "docs/images/usage-light-1.5.7.png",
    "docs/images/settings-fixed-en-1.5.8.png", "docs/images/usage-dark-1.5.8.png",
    "docs/images/usage-light-1.5.8.png",
}
REQUIRED = {"Package.swift", "build-app.sh", "README.md", "SECURITY.md", "PRIVACY.md",
            "LICENSE", "THIRD_PARTY_NOTICES.md", "Resources/Info.plist", "Sources/CodexUsage/main.swift",
            "Sources/CodexUsage/Resources/Translations.json"}
PRIVATE_PART = re.compile(r"(?i)^(?:\..*|artifacts|dist|qa|rollback.*|private.*|scratch|preferences|__pycache__)$")
SECRET = re.compile(rb"-----BEGIN [A-Z ]*PRIVATE KEY-----|\b(?:sk-proj-|gh[pousr]_)[A-Za-z0-9_-]{20,}|\bBearer [A-Za-z0-9_.-]{24,}")
PERSONAL_HOME = re.compile(rb"/" rb"Users/([^/\s\"'<>]+)")
SYNTHETIC_USERS = {b"private-person"}  # Existing synthetic support-copy regression fixture.
PRIVATE_GUIDANCE = re.compile(rb"CODEX_PROJECT_" rb"PLAYBOOK|CODEX_WORKING_" rb"AGREEMENTS|"
                              rb"(?m:^[ \t]*(?:Workflow:[ \t]*W[12]\b|Model:[ \t]*GPT-))")


class ExportError(ValueError):
    pass


def check_path(name):
    parts = PurePosixPath(name).parts
    if (not name or not name.isascii() or name != "/".join(parts) or "\\" in name or
            any(ord(c) < 32 or ord(c) == 127 for c in name) or
            any(p in {"", ".", "..", "/"} for p in parts)):
        raise ExportError("Unsafe source path")
    if ((parts[0] == "Sources" and (len(parts) < 3 or parts[1] not in APP_MODULES)) or
            (parts[0] == "Tests" and (len(parts) < 3 or parts[1] not in TEST_MODULES)) or
            (parts[0] == "Tools" and name not in TOOL_FILES and name not in LOCAL_ONLY) or
            name == "Resources/AppIcons/ModernIcon.json"):
        raise ExportError(f"Outside the Codex-only source boundary: {name}")
    if (name in LOCAL_ONLY or parts[-1].casefold() == "agents.md" or
            re.match(r"(?i)^CODEX_(?:PROJECT_PLAYBOOK|WORKING_AGREEMENTS)", parts[-1]) or
            any(re.search(r"(?i)(probe|scratch)", p) for p in parts[1:])):
        raise ExportError(f"Local-only or scratch material is excluded: {name}")
    if name in ROOT_FILES or name == ".github/workflows/ci.yml":
        return
    if (len(parts) < 2 or parts[0] not in SOURCE_ROOTS or
            any(PRIVATE_PART.fullmatch(p) for p in parts[1:]) or
            PurePosixPath(name).suffix not in EXTENSIONS):
        raise ExportError(f"Not an approved source path: {name}")
    if any(re.search(r"(?i)\.(app|dSYM|xcresult|payload)$", p) for p in parts):
        raise ExportError(f"Packaged/generated material is excluded: {name}")
    if re.search(r"(?i)(^|/)(auth|credentials?|preferences|secrets?)(\.|/|$)", name):
        raise ExportError(f"Private material is excluded: {name}")
    if (PurePosixPath(name).suffix in {".png", ".icns"} and
            name not in ARTWORK and name not in DOCUMENTATION_IMAGES):
        raise ExportError(f"Unreviewed image asset is excluded: {name}")


def check_content(name, data):
    if len(data) > MAX_FILE:
        raise ExportError(f"Oversized source file: {name}")
    if name in DOCUMENTATION_IMAGES and hashlib.sha256(data).hexdigest() != DOCUMENTATION_IMAGES[name]:
        raise ExportError(f"Unreviewed documentation image: {name}")
    if name.endswith(".png") and data.startswith(b"\x89PNG\r\n\x1a\n"):
        return
    if name.endswith(".icns") and data.startswith(b"icns"):
        return
    try:
        data.decode("utf-8")
    except UnicodeDecodeError as error:
        raise ExportError(f"Unexpected binary file: {name}") from error
    if b"\0" in data or SECRET.search(data):
        raise ExportError(f"Unexpected binary/credential marker: {name}")
    if PRIVATE_GUIDANCE.search(data):
        raise ExportError(f"Private workflow guidance is excluded: {name}")
    if any(user not in SYNTHETIC_USERS for user in PERSONAL_HOME.findall(data)):
        raise ExportError(f"Personal home path needs review: {name}")


def check_files(files):
    if not REQUIRED.issubset(files) or len(files) > MAX_FILES:
        raise ExportError("Missing required project files or too many entries")
    folded = set()
    total = 0
    for name, (mode, data) in files.items():
        check_path(name)
        if name.casefold() in folded or mode not in (0o644, 0o755):
            raise ExportError("Case-colliding paths or unsupported file mode")
        folded.add(name.casefold())
        check_content(name, data)
        total += len(data)
    if total > MAX_TOTAL:
        raise ExportError("Source size limit exceeded")


def git(repo, *args):
    # Read objects/index without external filters, hooks, fsmonitor or caller Git overrides.
    env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
    env["GIT_CONFIG_NOSYSTEM"] = "1"
    env["GIT_CONFIG_GLOBAL"] = os.devnull
    result = subprocess.run(["git", "--no-replace-objects", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null",
                             "-C", str(repo), *args], env=env, capture_output=True, check=False)
    if result.returncode:
        raise ExportError("Git source read failed; check repository/ref/index")
    return result.stdout


def read_worktree(repo, name):
    # Directory-relative no-follow reads also reject a swapped/symlinked parent.
    descriptor = os.open(repo, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        parts = name.split("/")
        for part in parts[:-1]:
            next_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=descriptor)
            os.close(descriptor)
            descriptor = next_fd
        file_fd = os.open(parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=descriptor)
        with os.fdopen(file_fd, "rb") as stream:
            info = os.fstat(stream.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_size > MAX_FILE:
                raise ExportError(f"Non-regular, linked or oversized worktree file: {name}")
            return stream.read(MAX_FILE + 1)
    finally:
        os.close(descriptor)


def snapshot(repo, ref, worktree, *, public_tree=False):
    repo = repo.resolve(strict=True)
    if Path(git(repo, "rev-parse", "--show-toplevel").decode().strip()).resolve() != repo:
        raise ExportError("Repository must be its working-tree root")
    commit = git(repo, "rev-parse", "--verify", "--end-of-options", ref + "^{commit}").decode().strip()
    records = git(repo, "ls-files", "--stage", "-z") if worktree else git(repo, "ls-tree", "-rz", commit)
    files = {}
    for record in records.split(b"\0"):
        if not record:
            continue
        header, path = record.split(b"\t", 1)
        name = path.decode("utf-8")
        if name in LOCAL_ONLY or (public_tree and name in PUBLIC_TREE_OMISSIONS):
            continue
        check_path(name)
        fields = header.decode().split()
        mode, oid = (fields[0], fields[1]) if worktree else (fields[0], fields[2])
        if mode not in {"100644", "100755"} or (worktree and fields[2] != "0") or name in files:
            raise ExportError(f"Links, submodules and conflicted index entries are excluded: {name}")
        if worktree:
            data = read_worktree(repo, name)
        else:
            if int(git(repo, "cat-file", "-s", oid)) > MAX_FILE:
                raise ExportError(f"Oversized Git blob: {name}")
            data = git(repo, "cat-file", "blob", oid)
        files[name] = (int(mode, 8) & 0o777, data)
    check_files(files)
    source = {"kind": "tracked-worktree" if worktree else "commit", "baseCommit": commit}
    return files, source


def tar_bytes(files, source, prefix):
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}", prefix):
        raise ExportError("Use a short ASCII archive prefix")
    check_files(files)
    manifest = {"format": 1, "source": source, "files": [
        {"path": name, "mode": mode, "size": len(data), "sha256": hashlib.sha256(data).hexdigest()}
        for name, (mode, data) in sorted(files.items())]}
    entries = dict(files)
    entries[MANIFEST] = (0o644, (json.dumps(manifest, indent=2, sort_keys=True) + "\n").encode())
    result = io.BytesIO()
    with tarfile.open(fileobj=result, mode="w", format=tarfile.USTAR_FORMAT) as archive:
        for name, (mode, data) in sorted(entries.items()):
            info = tarfile.TarInfo(prefix + "/" + name)
            info.mode, info.size = mode, len(data)
            archive.addfile(info, io.BytesIO(data))
    return result.getvalue()


def archive_bytes(files, source, prefix):
    result = io.BytesIO()
    with gzip.GzipFile(fileobj=result, mode="wb", filename="", mtime=0, compresslevel=9) as compressed:
        compressed.write(tar_bytes(files, source, prefix))
    return result.getvalue()


def verify(path):
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(descriptor, "rb") as stream:
        info = os.fstat(stream.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_size > MAX_ARCHIVE:
            raise ExportError("Archive must be a bounded regular file")
        compressed = stream.read(MAX_ARCHIVE + 1)
    if len(compressed) > MAX_ARCHIVE:
        raise ExportError("Archive size limit exceeded")
    # One canonical gzip header/member: no private filename/comment or trailing hidden data.
    if compressed[:10] != b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x02\xff":
        raise ExportError("Noncanonical gzip metadata")
    decoder = zlib.decompressobj(16 + zlib.MAX_WBITS)
    raw = decoder.decompress(compressed, MAX_ARCHIVE + 1)
    if len(raw) > MAX_ARCHIVE or not decoder.eof or decoder.unused_data:
        raise ExportError("Expanded archive size limit, truncation or trailing data")
    entries, prefix, total = {}, None, 0
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:") as archive:
        for member in archive:
            parts = member.name.split("/", 1)
            if len(parts) != 2 or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,79}", parts[0]):
                raise ExportError("Invalid archive root")
            prefix = prefix or parts[0]
            name = parts[1]
            if (parts[0] != prefix or name in entries or member.type != tarfile.REGTYPE or
                    member.sparse is not None or
                    member.pax_headers or member.mode not in (0o644, 0o755) or
                    member.size > MAX_FILE or member.size < 0 or len(entries) >= MAX_FILES + 1):
                raise ExportError("Unsafe, duplicate or oversized archive entry")
            if name != MANIFEST:
                check_path(name)
                total += member.size
                if total > MAX_TOTAL:
                    raise ExportError("Source size limit exceeded")
            entries[name] = (member.mode, archive.extractfile(member).read())
    if MANIFEST not in entries:
        raise ExportError("Missing source manifest")
    manifest = json.loads(entries.pop(MANIFEST)[1])
    if (set(manifest) != {"format", "source", "files"} or
            set(manifest.get("source", {})) != {"kind", "baseCommit"} or
            manifest.get("format") != 1 or not isinstance(manifest.get("files"), list) or
            manifest.get("source", {}).get("kind") not in {"commit", "tracked-worktree"} or
            not re.fullmatch(r"[0-9a-f]{40,64}", manifest.get("source", {}).get("baseCommit", ""))):
        raise ExportError("Unsupported source manifest")
    expected = []
    for name, (mode, data) in sorted(entries.items()):
        expected.append({"path": name, "mode": mode, "size": len(data), "sha256": hashlib.sha256(data).hexdigest()})
    if manifest["files"] != expected:
        raise ExportError("Source manifest mismatch")
    check_files(entries)
    if raw != tar_bytes(entries, manifest["source"], prefix):
        raise ExportError("Noncanonical tar metadata, padding or trailing data")
    return entries, manifest


def create(output, files, source, prefix):
    data = archive_bytes(files, source, prefix)
    # Exclusive creation preserves any existing output, including a symlink target.
    descriptor = os.open(output, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
    with os.fdopen(descriptor, "wb") as stream:
        stream.write(data)
    return hashlib.sha256(data).hexdigest()


def extract(archive, destination):
    files, manifest = verify(archive)
    # No extractall: all names/types/hashes are checked before a fresh directory is created.
    destination.mkdir(mode=0o700, parents=False, exist_ok=False)
    for name, (mode, data) in files.items():
        target = destination / name
        target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with target.open("xb") as stream:
            stream.write(data)
        target.chmod(mode)
    (destination / MANIFEST).write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    build = commands.add_parser("create", help="Export an immutable commit, or explicitly tracked worktree bytes")
    build.add_argument("--repository", type=Path, default=Path(__file__).resolve().parent.parent)
    build.add_argument("--ref", default="HEAD")
    build.add_argument("--worktree", action="store_true", help="Include tracked edits; base commit is provenance only")
    build.add_argument("--public-tree", action="store_true",
                       help="Omit the private CI workflow and superseded screenshots; keep the archive receipt")
    build.add_argument("--prefix", default="QuotaTile-source")
    build.add_argument("--output", type=Path, required=True)
    for command in ("verify", "extract"):
        subparser = commands.add_parser(command)
        subparser.add_argument("archive", type=Path)
        if command == "extract":
            subparser.add_argument("--destination", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.command == "create":
            if args.worktree and args.ref != "HEAD":
                raise ExportError("--worktree requires the current HEAD base")
            files, source = snapshot(args.repository, args.ref, args.worktree, public_tree=args.public_tree)
            digest = create(args.output, files, source, args.prefix)
            print(f"Created {len(files)} source files; sha256 {digest}")
        else:
            manifest = extract(args.archive, args.destination) if args.command == "extract" else verify(args.archive)[1]
            print(f"Verified {len(manifest['files'])} source files ({manifest['source']['kind']})")
    except (ExportError, OSError, UnicodeError, tarfile.TarError, zlib.error, EOFError, ValueError, TypeError, AttributeError) as error:
        print(f"Source export refused: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
