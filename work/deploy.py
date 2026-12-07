#!/usr/bin/env python3
"""Build a self-contained, locally signed macOS app from a clean source checkout."""

import argparse
import ctypes
import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile

WORK = Path(__file__).resolve().parent
SRC = WORK / "src"
NAME = "Agent用量.app"
VERSION = "1.13.1"
BUILD = "44"
MINIMUM = "14.0"
COMMON = ["Dashboard", "UsagePanel", "Model", "Balances", "AccountTiers", "Shares"]


def run(*args):
    subprocess.run([str(arg) for arg in args], check=True)


def write_plist(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(plistlib.dumps(data, sort_keys=False))


def bundle_info(executable, title, identifier, prefix, cloud):
    return {
        "CFBundleExecutable": executable,
        "CFBundleIdentifier": identifier,
        "CFBundleName": title,
        "CFBundleDisplayName": title,
        "CFBundlePackageType": "APPL",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleVersion": BUILD,
        "CFBundleShortVersionString": VERSION,
        "CFBundleDevelopmentRegion": "zh-Hans",
        "CFBundleSupportedPlatforms": ["MacOSX"],
        "LSMinimumSystemVersion": MINIMUM,
        "NSPrincipalClass": "NSApplication",
        "TokenAtlasBundlePrefix": prefix,
        "TokenAtlasCloudContainer": cloud,
        "NSPhotoLibraryAddUsageDescription": "将你选择的 Token 用量海报保存到照片图库。",
    }


def compile_swift(sources, destination, architecture, cache):
    destination.parent.mkdir(parents=True, exist_ok=True)
    run("xcrun", "--sdk", "macosx", "swiftc", "-O", "-target", f"{architecture}-apple-macos{MINIMUM}",
        "-module-cache-path", cache, *sources, "-o", destination)


def sign(path, entitlements=None):
    options = ["--entitlements", entitlements] if entitlements else []
    run("codesign", "--force", "--sign", "-", "--timestamp=none", *options, path)


def commit_app(app, destination):
    if not destination.exists():
        os.replace(app, destination)
        return
    # Both directories are on the same volume. A failed rebuild leaves the old app intact.
    lib = ctypes.CDLL(None, use_errno=True)
    swap = lib.renamex_np
    swap.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
    if swap(os.fsencode(app), os.fsencode(destination), 2) != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code), destination)


def build_app(build_dir, prefix, cloud):
    architecture = platform.machine()
    cache = build_dir / "ModuleCache"
    cache.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="assemble-", dir=build_dir) as temp:
        staging = Path(temp)
        app = staging / NAME
        contents = app / "Contents"
        helper = contents / "Helpers/UsageDesktop.app"
        helper_contents = helper / "Contents"

        info = bundle_info("TokenAtlas", "Agent 用量", prefix, prefix, cloud)
        info["CFBundleIconFile"] = "AgentUsage"
        info["CFBundleURLTypes"] = [{"CFBundleURLName": prefix, "CFBundleURLSchemes": ["tokenatlas"]}]
        write_plist(contents / "Info.plist", info)
        helper_info = bundle_info("UsageDesktop", "Agent 用量桌面卡片", prefix + ".DesktopCard", prefix, cloud)
        helper_info["LSUIElement"] = True
        write_plist(helper_contents / "Info.plist", helper_info)

        shared = [WORK / "phone" / (name + ".swift") for name in (
            "UsageInsights", "UsageRarity", "PhoneSync", "SharePosterData", "SharePosterRenderer", "SharePosterExport"
        )]
        host_sources = [SRC / (name + ".swift") for name in ["Host", *COMMON, "SourceSettings", "Leaderboard", "WidgetDelivery"]]
        compile_swift(host_sources + shared, contents / "MacOS/TokenAtlas", architecture, cache)
        helper_sources = [SRC / (name + ".swift") for name in ["Desktop", "CardPlacement", *COMMON]]
        compile_swift(helper_sources + shared, helper_contents / "MacOS/UsageDesktop", architecture, cache)

        # This same scanner path is used by the synthetic collector tests.
        scanner = build_dir / "token-scan"
        run(sys.executable, WORK / "build_scanner.py", "--output", scanner,
            "--frameworks", build_dir / "Frameworks")
        shutil.copyfile(scanner, contents / "MacOS/token-scan")
        (contents / "MacOS/token-scan").chmod(0o755)

        derived = build_dir / "WidgetBuild"
        run("xcodebuild", "-project", WORK / "Widget.xcodeproj", "-scheme", "AgentUsageWidget",
            "-configuration", "Release", "-destination", "generic/platform=macOS", "-derivedDataPath", derived,
            "CODE_SIGNING_ALLOWED=NO", "COMPILER_INDEX_STORE_ENABLE=NO", "ARCHS=" + architecture,
            "TOKENATLAS_BUNDLE_PREFIX=" + prefix, "TOKENATLAS_ICLOUD_CONTAINER=" + cloud,
            "CURRENT_PROJECT_VERSION=" + BUILD, "MARKETING_VERSION=" + VERSION, "build")
        widget = contents / "PlugIns/AgentUsageWidget.appex"
        shutil.copytree(derived / "Build/Products/Release" / widget.name, widget, symlinks=True)

        assets = staging / "assets"
        assets.mkdir()
        run("xcrun", "actool", "--compile", assets, "--platform", "macosx", "--target-device", "mac",
            "--minimum-deployment-target", MINIMUM, WORK / "phone/Resources/Marks.xcassets")
        for bundle in (app, helper, widget):
            resources = bundle / "Contents/Resources"
            resources.mkdir(exist_ok=True)
            shutil.copyfile(assets / "Assets.car", resources / "Assets.car")
            shutil.copyfile(SRC / "marks/LICENSE.txt", resources / "Provider-Icons-LICENSE.txt")
        resources = contents / "Resources"
        shutil.copyfile(WORK / "macos/AgentUsage.icns", resources / "AgentUsage.icns")
        for name in ["collect.py", "providers.py", "discovery.py", "local_usage.py", "codex_quota.py", "live_quota.py", "codex_activity.py", "codex_desktop_usage.py", "work_coverage.py", "quota_history.py", "session_ranks.py", "anti_models.py", "community.py", "Provider-API.md"]:
            shutil.copyfile(SRC / name, resources / name)
        shutil.copyfile(WORK / "third-party/Zstandard-LICENSE.txt", resources / "Zstandard-LICENSE.txt")
        dynamic_zstd = build_dir / "Frameworks/libzstd.1.dylib"
        if dynamic_zstd.exists():
            bundled_zstd = contents / "Frameworks" / dynamic_zstd.name
            bundled_zstd.parent.mkdir()
            shutil.copy2(dynamic_zstd, bundled_zstd)
            sign(bundled_zstd)

        entitlements = staging / "Widget.entitlements"
        state = "/Library/Application Support/" + prefix
        write_plist(entitlements, {
            "com.apple.security.app-sandbox": True,
            "com.apple.security.temporary-exception.files.home-relative-path.read-only": [
                state + "/summary.json", state + "/quota-appearance.json", state + "/quota-order.json"],
        })
        sign(contents / "MacOS/token-scan")
        sign(helper)
        sign(widget, entitlements)
        sign(app)
        run("codesign", "--verify", "--strict", "--deep", app)
        destination = build_dir / NAME
        commit_app(app, destination)
    return destination


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-dir", type=Path, default=WORK / "build",
                        help="Output and compiler caches (default: work/build)")
    args = parser.parse_args()
    if platform.system() != "Darwin":
        parser.error("The Mac build requires macOS and Xcode.")
    prefix = os.environ.get("TOKENATLAS_BUNDLE_PREFIX", "org.example.TokenAtlas")
    cloud = os.environ.get("TOKENATLAS_ICLOUD_CONTAINER", "iCloud." + prefix)
    build_dir = args.build_dir.resolve()
    build_dir.mkdir(parents=True, exist_ok=True)
    print(build_app(build_dir, prefix, cloud))


if __name__ == "__main__":
    main()
