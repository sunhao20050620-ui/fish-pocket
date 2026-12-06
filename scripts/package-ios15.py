"""Validate an iOS 15 device build and package it with ad-hoc signatures."""

import argparse
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import zipfile


SUPPORTED_VERSION = (15, 2, 1)
APP_IDENTIFIER = "com.wsw.dsh-ios.legacy15"
APP_GROUP = f"group.{APP_IDENTIFIER}"
SHARE_PATH = Path("PlugIns/DshIOS15Share.appex")


def check_minimum(value, location):
    if not isinstance(value, str) or not re.fullmatch(r"\d+(\.\d+){0,2}", value):
        raise ValueError(f"{location} has no valid minimum iOS version")
    parts = tuple(map(int, value.split(".")))
    if (parts + (0, 0, 0))[:3] > SUPPORTED_VERSION:
        raise ValueError(f"{location} requires iOS {value}")


def bundle_info(bundle):
    with (bundle / "Info.plist").open("rb") as handle:
        return plistlib.load(handle)


def bundle_executable(bundle, *, is_main=False):
    info = bundle_info(bundle)
    if is_main or "MinimumOSVersion" in info:
        check_minimum(info.get("MinimumOSVersion"), bundle / "Info.plist")
    if is_main and info.get("CFBundleSupportedPlatforms") != ["iPhoneOS"]:
        raise ValueError(f"{bundle} does not declare the iPhoneOS platform")
    executable = info.get("CFBundleExecutable")
    if (
        not isinstance(executable, str)
        or executable in {"", ".", ".."}
        or Path(executable).name != executable
    ):
        raise ValueError(f"{bundle}/Info.plist has no valid CFBundleExecutable")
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


def check_app_and_extension(app):
    host = bundle_info(app)
    share = bundle_info(app / SHARE_PATH)
    if host.get("CFBundleIdentifier") != APP_IDENTIFIER or share.get("CFBundleIdentifier") != f"{APP_IDENTIFIER}.Share":
        raise ValueError("Host or share extension has an unexpected bundle identifier")
    for key in ("CFBundleVersion", "CFBundleShortVersionString"):
        if not host.get(key) or host[key] != share.get(key):
            raise ValueError(f"Host and share extension must have the same {key}")
    if any(info.get("DshAppGroup") != APP_GROUP for info in (host, share)):
        raise ValueError("Host and share extension must use the same Fish Pocket App Group")
    if share.get("NSExtension", {}).get("NSExtensionPointIdentifier") != "com.apple.share-services":
        raise ValueError("Embedded extension is not a system Share extension")
    if "audio" not in host.get("UIBackgroundModes", []):
        raise ValueError("Host is missing the background audio mode")
    scene_manifest = host.get("UIApplicationSceneManifest", {})
    if scene_manifest.get("UIApplicationSupportsMultipleScenes") is not True:
        raise ValueError("Host is missing multi-window support")
    window_scenes = scene_manifest.get("UISceneConfigurations", {}).get("UIWindowSceneSessionRoleApplication", [])
    if not any(scene.get("UISceneDelegateClassName") == "DshIOS15.LegacySceneDelegate" for scene in window_scenes):
        raise ValueError("Host is missing the legacy window scene delegate")
    if host.get("DshURLScheme") != "fishpocket" or not any(
        "fishpocket" in entry.get("CFBundleURLSchemes", []) for entry in host.get("CFBundleURLTypes", [])
    ):
        raise ValueError("Host is missing the fishpocket URL scheme")


def sign_app(app, entitlements_path):
    entitlements = {"com.apple.security.application-groups": [APP_GROUP]}
    with entitlements_path.open("wb") as handle:
        plistlib.dump(entitlements, handle)

    children = [
        path for path in app.rglob("*")
        if not path.is_symlink()
        and (
            (path.is_dir() and path.suffix in {".app", ".appex", ".framework"})
            or (path.is_file() and path.suffix == ".dylib")
        )
    ]
    share = app / SHARE_PATH
    for path in [*sorted(children, key=lambda item: (-len(item.parts), item)), app]:
        cmd = ["codesign", "--force", "--sign", "-", "--timestamp=none"]
        if path in (app, share):
            cmd += ["--entitlements", entitlements_path, "--generate-entitlement-der"]
        subprocess.run([*cmd, path], check=True)

    for target in (app, share):
        actual = subprocess.check_output(["codesign", "-d", "--entitlements", ":-", target])
        if plistlib.loads(actual) != entitlements:
            raise ValueError(f"{target} was not signed with the expected App Group")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)


def package(app, ipa):
    if not app.is_dir() or app.suffix != ".app":
        raise ValueError(f"Expected a built .app bundle at {app}")
    executable = bundle_executable(app, is_main=True)
    check_app_and_extension(app)
    share_executable = bundle_executable(app / SHARE_PATH, is_main=True)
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
        "PageControllerLegacy.js",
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
        staged_app = payload / app.name
        subprocess.run(["ditto", app, staged_app], check=True)
        sign_app(staged_app, root / "app-group.plist")
        archive = root / ipa.name
        subprocess.run(
            ["ditto", "-c", "-k", "--norsrc", "--keepParent", payload, archive],
            check=True,
        )
        with zipfile.ZipFile(archive) as zipped:
            zipped.getinfo(f"Payload/{app.name}/Info.plist")
            zipped.getinfo(f"Payload/{app.name}/{executable.name}")
            zipped.getinfo(f"Payload/{app.name}/{SHARE_PATH}/Info.plist")
            zipped.getinfo(f"Payload/{app.name}/{share_executable.relative_to(app)}")
        archive.replace(ipa)
    print(ipa)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("ipa", type=Path)
    args = parser.parse_args()
    try:
        package(args.app.resolve(), args.ipa.resolve())
    except (OSError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile, plistlib.InvalidFileException, KeyError) as error:
        parser.exit(1, f"{error}\n")
