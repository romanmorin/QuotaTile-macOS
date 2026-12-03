#!/usr/bin/env python3
"""Verify/ZIP the fixed arm64 app. Never sign, submit, staple, launch or install it."""

import argparse
import ctypes
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import zipfile


ROOT = Path(__file__).resolve().parents[1]
IDENTIFIER = "io.github.romanmorin.quotatile"
ICONS = {"TwinHorizonMidnight", "TwinHorizonLightFrosted", "TwinHorizonBoreal", "TwinHorizonGraphite"}
RESOURCE_BUNDLE = "Contents/Resources/CodexUsage_CodexUsage.bundle"
DEVELOPER_REQUIREMENT = (
    'anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists '
    'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
)


class PackageError(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise PackageError(message)


def run(*arguments):
    result = subprocess.run(arguments, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            env={**os.environ, "LC_ALL": "C", "LANG": "C"}, timeout=120)
    if result.returncode:
        raise PackageError(f"{Path(arguments[0]).name} failed ({result.returncode}): "
                           + result.stderr.decode("utf-8", errors="replace").strip())
    return result


def signing_policy(stage, identity):
    require(stage in {"local", "unnotarized", "submission", "final"}, "Unknown package stage")
    if stage in {"local", "unnotarized"}:
        require(identity is None, "Ad-hoc stages must not select a certificate")
    else:
        require(isinstance(identity, str) and re.fullmatch(r"[0-9a-fA-F]{40}", identity),
                "Supply the exact Developer ID Application certificate SHA-1 fingerprint")


def snapshot(app):
    """Only a small, owned, regular-file app tree; no links or transferable metadata."""
    require(app.name == "QuotaTile.app" and app.is_dir() and not app.is_symlink(),
            "Expected a regular QuotaTile.app directory")
    result = {}
    total = 0
    for path in [app] + sorted(app.rglob("*")):
        entry = path.lstat()
        mode = stat.S_IMODE(entry.st_mode)
        require(entry.st_uid == os.getuid() and not mode & 0o6022,
                "App entries must be owned and not writable by other users or set-ID")
        require(stat.S_ISDIR(entry.st_mode) or stat.S_ISREG(entry.st_mode),
                "App must not contain links or special files")
        name = path.relative_to(app).as_posix()
        if stat.S_ISREG(entry.st_mode):
            total += entry.st_size
            require(entry.st_size <= 64 * 1024 * 1024 and total <= 128 * 1024 * 1024,
                    "Fixed package exceeds its size boundary")
            digest = hashlib.sha256(path.read_bytes()).hexdigest()
        else:
            digest = None
        result[name] = {"mode": mode, "sha256": digest}
        require(len(result) <= 40, "Unexpected fixed package content")
    attributes = run("/usr/bin/xattr", "-r", str(app)).stdout.decode("utf-8").splitlines()
    # macOS can attach provenance even to newly created local files. It is not
    # part of the signed payload and must not enter the distribution archive.
    require(all(line.rsplit(": ", 1)[-1] == "com.apple.provenance" for line in attributes),
            "Unexpected app extended metadata; use fresh isolated build output, do not strip quarantine")
    return result


def check_layout(app, tree, stage):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(isinstance(info, dict), "Invalid app metadata")
    icon = info.get("CFBundleIconFile")
    require(isinstance(icon, str) and icon in ICONS, "Unapproved fixed icon")
    expected = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
    expected.update(CFBundleIdentifier=IDENTIFIER, QuotaTilePackageMode="fixed-icon", CFBundleIconFile=icon)
    require(info == expected, "App metadata differs from this source's fixed release metadata")
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    require(isinstance(version, str) and re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", version)
            and isinstance(build, str) and re.fullmatch(r"[0-9]+", build), "Invalid version/build")
    nested_resources = f"{RESOURCE_BUNDLE}/Contents/Resources/Translations.json" in tree
    translation = f"{RESOURCE_BUNDLE}/" + ("Contents/Resources/" if nested_resources else "") + "Translations.json"
    resource_info = f"{RESOURCE_BUNDLE}/" + ("Contents/" if nested_resources else "") + "Info.plist"
    source_resources = {
        f"Contents/Resources/{icon}.icns": f"Resources/AppIcons/{icon}.icns",
        "Contents/Resources/LICENSE": "LICENSE",
        "Contents/Resources/THIRD_PARTY_NOTICES.md": "THIRD_PARTY_NOTICES.md",
        translation: "Sources/CodexUsage/Resources/Translations.json",
    }
    required = set(source_resources) | {"Contents/Info.plist", "Contents/MacOS/CodexUsage",
                                        "Contents/_CodeSignature/CodeResources"}
    # SwiftPM's resource Info.plist and Apple's app staple are optional extra files.
    optional = {resource_info}
    if stage == "final":
        optional.add("Contents/CodeResources")
    files = {name for name, record in tree.items() if record["sha256"] is not None}
    require(required <= files <= required | optional, "Unexpected or missing fixed package files")
    directories = {"."}
    for name in files:
        directories.update(str(parent) for parent in Path(name).parents)
    require({name for name, record in tree.items() if record["sha256"] is None} == directories,
            "Unexpected package directories (helpers/variants/private data are not distributable)")
    for name, source in source_resources.items():
        require((app / name).read_bytes() == (ROOT / source).read_bytes(),
                f"Resource differs from source: {name}")
    generated_info = app / resource_info
    if generated_info.exists():
        generated = plistlib.loads(generated_info.read_bytes())
        if nested_resources:
            fixed = {"CFBundleDevelopmentRegion": "en-US", "CFBundleName": "CodexUsage_CodexUsage",
                     "CFBundlePackageType": "BNDL", "CFBundleInfoDictionaryVersion": "6.0",
                     "CFBundleSupportedPlatforms": ["MacOSX"], "DTPlatformName": "macosx",
                     "DTCompiler": "com.apple.compilers.llvm.clang.1_0"}
            toolchain = {"BuildMachineOSBuild", "DTPlatformBuild", "DTPlatformVersion", "DTSDKBuild",
                         "DTSDKName", "DTXcode", "DTXcodeBuild", "LSMinimumSystemVersion"}
            require(isinstance(generated, dict) and set(generated) == set(fixed) | toolchain | {"CFBundleIdentifier"}
                    and all(generated[key] == value for key, value in fixed.items())
                    and all(isinstance(generated[key], str) and re.fullmatch(r"[A-Za-z0-9._-]{1,80}", generated[key]) for key in toolchain)
                    and isinstance(generated["CFBundleIdentifier"], str)
                    and re.fullmatch(r"[A-Za-z0-9._-]+\.CodexUsage\.resources", generated["CFBundleIdentifier"]),
                    "Unexpected Xcode SwiftPM resource bundle metadata")
        else:
            require(generated == {"CFBundleDevelopmentRegion": "en-US"}, "Unexpected SwiftPM resource bundle metadata")
    require(not nested_resources or generated_info.is_file(), "Missing resource bundle metadata")
    require(tree["Contents/MacOS/CodexUsage"]["mode"] & 0o111, "Main executable is not executable")
    return info


def verify(app, stage, identity=None):
    signing_policy(stage, identity)
    before = snapshot(app)
    info = check_layout(app, before, stage)
    require(run("/usr/bin/lipo", "-archs", str(app / "Contents/MacOS/CodexUsage")).stdout.strip() == b"arm64",
            "Fixed release requires exactly arm64")
    requirement = f'identifier "{IDENTIFIER}"'
    if stage in {"submission", "final"}:
        requirement += f' and {DEVELOPER_REQUIREMENT} and certificate leaf = H"{identity}"'
    run("/usr/bin/codesign", "--verify", "--strict", "--deep", "--all-architectures",
        "--test-requirement", "=" + requirement, str(app))
    details = run("/usr/bin/codesign", "--display", "--verbose=4", str(app)).stderr.decode("utf-8")
    require(f"Identifier={IDENTIFIER}\n" in details, "Wrong signature identifier")
    flags = re.search(r"\bflags=0x([0-9a-fA-F]+)", details)
    require(flags and int(flags[1], 16) & 0x10000, "Hardened runtime is missing")
    entitlements = run("/usr/bin/codesign", "--display", "--entitlements", "-", "--xml", str(app)).stdout.strip()
    require(not entitlements or plistlib.loads(entitlements) == {}, "Unexpected entitlements")
    if stage in {"local", "unnotarized"}:
        require("Signature=adhoc\n" in details, "Ad-hoc stage requires an ad-hoc signature")
    else:
        require(re.search(r"^Timestamp=.+$", details, re.MULTILINE), "Secure timestamp is missing")
        require(re.search(r"^TeamIdentifier=[A-Z0-9]{10}$", details, re.MULTILINE), "Signing team is missing")
    if stage == "final":
        require("Notarization Ticket=stapled\n" in details, "Final download requires a stapled app")
        # Validation can contact Apple. No submission/stapling is performed here.
        run("/usr/bin/xcrun", "stapler", "validate", str(app))
        run("/usr/sbin/spctl", "--assess", "--type", "execute", str(app))
    require(snapshot(app) == before, "App changed during verification")
    return info, before


def check_zip(archive, tree):
    expected = {"QuotaTile.app" + ("/" + name if name != "." else ""): record for name, record in tree.items()}
    with zipfile.ZipFile(archive) as zipped:
        require(not zipped.comment, "Unexpected ZIP comment")
        seen = set()
        for item in zipped.infolist():
            name = item.filename.removesuffix("/")
            require(name in expected and name not in seen and not item.flag_bits & 1,
                    "Unexpected, duplicate or encrypted ZIP member")
            seen.add(name)
            entry = expected[name]
            require(not item.extra and not item.comment and item.date_time == (1980, 1, 1, 0, 0, 0),
                    "Unexpected ZIP metadata")
            mode = item.external_attr >> 16
            require(stat.S_ISDIR(mode) if item.is_dir() else stat.S_ISREG(mode), "Unsafe ZIP member type")
            require(stat.S_IMODE(mode) == entry["mode"], "ZIP permission mismatch")
            if not item.is_dir():
                require(item.file_size <= 64 * 1024 * 1024
                        and hashlib.sha256(zipped.read(item)).hexdigest() == entry["sha256"], "ZIP byte mismatch")
        require({name for name, entry in expected.items() if entry["sha256"] is not None} <= seen,
                "ZIP omits package files")


def write_zip(app, archive, tree):
    # This layout stores signatures/tickets in files and refuses other extended
    # metadata. Fixed headers also omit the UID/GID fields emitted by ditto.
    with zipfile.ZipFile(archive, "x", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zipped:
        for name, entry in sorted(tree.items()):
            directory = entry["sha256"] is None
            member = "QuotaTile.app" + ("/" + name if name != "." else "") + ("/" if directory else "")
            info = zipfile.ZipInfo(member, date_time=(1980, 1, 1, 0, 0, 0))
            info.create_system = 3
            info.external_attr = (entry["mode"] | (stat.S_IFDIR if directory else stat.S_IFREG)) << 16
            info.compress_type = zipfile.ZIP_DEFLATED
            zipped.writestr(info, b"" if directory else (app / name).read_bytes(), compresslevel=9)


def publish_directory(stage, output):
    # macOS atomic no-replace rename: an existing file, directory or link wins.
    libc = ctypes.CDLL(None, use_errno=True)
    rename = libc.renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    if rename(os.fsencode(stage), os.fsencode(output), 0x4) != 0:  # RENAME_EXCL
        number = ctypes.get_errno()
        raise OSError(number, os.strerror(number), str(output))


def package(app, output, stage, identity=None):
    require(not os.path.lexists(output), "Output already exists")
    parent = output.parent
    require(not parent.resolve().is_relative_to(app.resolve()), "Output must be outside the app")
    require(parent.is_dir() and not parent.is_symlink() and parent.stat().st_uid == os.getuid()
            and not parent.stat().st_mode & 0o022, "Output parent must be an owned, non-shared directory")
    info, before = verify(app, stage, identity)
    suffix = {"local": "-local", "unnotarized": "-unnotarized", "submission": "-submission", "final": ""}[stage]
    name = f"QuotaTile-{info['CFBundleShortVersionString']}-{info['CFBundleVersion']}-arm64{suffix}.zip"
    with tempfile.TemporaryDirectory(prefix=".quotatile-zip-", dir=parent) as temporary:
        root = Path(temporary)
        products = root / "products"
        products.mkdir(mode=0o700)
        archive = products / name
        # Unexpected metadata is refused, never removed from the source. Keep byte/mode
        # payloads only; no owner ACLs, Finder data, resource forks or home paths.
        write_zip(app, archive, before)
        check_zip(archive, before)
        extracted = root / "extracted"
        run("/usr/bin/ditto", "-x", "-k", str(archive), str(extracted))
        _, after = verify(extracted / "QuotaTile.app", stage, identity)
        require(after == before and snapshot(app) == before, "Extracted/source package correspondence failed")
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        (products / (name + ".sha256")).write_text(f"{digest}  {name}\n", encoding="ascii")
        publish_directory(products, output)
    return {"stage": stage, "archive": name, "sha256": digest,
            "bundle_identifier": IDENTIFIER, "version": info["CFBundleShortVersionString"],
            "build": info["CFBundleVersion"], "architecture": "arm64",
            "files": sum(entry["sha256"] is not None for entry in before.values()),
            "extracted_correspondence": True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["verify", "zip"])
    parser.add_argument("app", type=Path)
    parser.add_argument("--stage", required=True, choices=["local", "unnotarized", "submission", "final"])
    parser.add_argument("--developer-id", help="Exact 40-hex Developer ID Application certificate fingerprint")
    parser.add_argument("--output", type=Path, help="New output directory; never replaced")
    args = parser.parse_args()
    try:
        require((args.command == "zip") == (args.output is not None), "Only zip requires --output")
        # Resolve parent spelling without following the app/output itself.
        app = args.app.parent.resolve(strict=True) / args.app.name
        if args.command == "zip":
            output = args.output.parent.resolve(strict=True) / args.output.name
            print(json.dumps(package(app, output, args.stage, args.developer_id), sort_keys=True))
        else:
            verify(app, args.stage, args.developer_id)
            print(f"Verified fixed arm64 package ({args.stage})")
        return 0
    except (PackageError, OSError, ValueError, plistlib.InvalidFileException,
            zipfile.BadZipFile, subprocess.SubprocessError) as error:
        print(f"Fixed package refused: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
