"""Check the deployment metadata of an iOS device build before packaging it."""

import argparse
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import zipfile


SUPPORTED_VERSION = (15, 2, 1)


def check_minimum(value, location):
    if not isinstance(value, str) or not re.fullmatch(r"\d+(\.\d+){0,2}", value):
        raise ValueError(f"{location} has no valid minimum iOS version")
    parts = tuple(map(int, value.split(".")))
    if (parts + (0, 0, 0))[:3] > SUPPORTED_VERSION:
        raise ValueError(f"{location} requires iOS {value}")


def bundle_executable(bundle, *, is_main=False):
    info_path = bundle / "Info.plist"
    with info_path.open("rb") as handle:
        info = plistlib.load(handle)
    if is_main or "MinimumOSVersion" in info:
        check_minimum(info.get("MinimumOSVersion"), info_path)
    if is_main and info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]:
        raise ValueError(f"{bundle} does not declare the iPhoneOS platform")
    executable = info.get("CFBundleExecutable")
    if (
        not isinstance(executable, str)
        or executable in {"", ".", ".."}
        or Path(executable).name != executable
    ):
        raise ValueError(f"{info_path} has no valid CFBundleExecutable")
    return bundle / executable


def check_mach_o(binary):
    archs = subprocess.check_output(["xcrun", "lipo", "-archs", binary], text=True)
    if archs.split() != ["arm64"]:
        raise ValueError(f"{binary} is not an arm64 device binary: {archs.strip()}")

    metadata = subprocess.check_output(["xcrun", "vtool", "-show-build", binary], text=True)
    if "LC_BUILD_VERSION" in metadata:
        platforms = re.findall(r"(?m)^\s*platform\s+(\S+)\s*$", metadata)
        if len(platforms) != 1 or platforms[0].upper() not in {"IOS", "2"}:
            raise ValueError(f"{binary} does not target the iPhoneOS platform")
        version = re.search(r"(?m)^\s*minos\s+([0-9.]+)\s*$", metadata)
    else:
        if "LC_VERSION_MIN_IPHONEOS" not in metadata:
            raise ValueError(f"{binary} has no iPhoneOS deployment metadata")
        version = re.search(r"(?m)^\s*version\s+([0-9.]+)\s*$", metadata)
    check_minimum(version.group(1) if version else None, binary)


def package(app, ipa):
    if not app.is_dir() or app.suffix != ".app":
        raise ValueError(f"Expected a built .app bundle at {app}")
    executable = bundle_executable(app, is_main=True)
    binaries = {executable, *app.rglob("*.dylib")}
    for path in app.rglob("*"):
        if path.is_dir() and path.suffix in {".app", ".appex", ".framework"}:
            binaries.add(bundle_executable(path))

    for relative in (
        "Frameworks/DshRoot.framework/DshRoot",
        "Frameworks/NodeMobile.framework/NodeMobile",
        "Frameworks/Python.framework/Python",
        "Frameworks/FFmpeg.framework/FFmpeg",
        "python/lib/python3.15/os.py",
        "LegacyShareComposer.js",
        "nodejs-project/main.mjs",
        "nodejs-project/ios15-web-compat.js",
    ):
        if not (app / relative).is_file():
            raise ValueError(f"App bundle is missing {relative}")
    for binary in sorted(binaries):
        check_mach_o(binary)

    ipa.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=ipa.parent) as directory:
        root = Path(directory)
        payload = root / "Payload"
        payload.mkdir()
        subprocess.run(["ditto", app, payload / app.name], check=True)
        archive = root / ipa.name
        subprocess.run(
            ["ditto", "-c", "-k", "--norsrc", "--keepParent", payload, archive],
            check=True,
        )
        with zipfile.ZipFile(archive) as zipped:
            zipped.getinfo(f"Payload/{app.name}/Info.plist")
            zipped.getinfo(f"Payload/{app.name}/{executable.name}")
        archive.replace(ipa)
    print(ipa)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("ipa", type=Path)
    args = parser.parse_args()
    try:
        package(args.app.resolve(), args.ipa.resolve())
    except (OSError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile, KeyError) as error:
        parser.exit(1, f"{error}\n")
