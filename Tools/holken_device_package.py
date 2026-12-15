#!/usr/bin/env python3
"""Stage an unsigned device IPA only after verifying the iOS/watchOS bundle pair."""
import argparse
import hashlib
import json
import plistlib
import shutil
from pathlib import Path


def require(condition, message):
    if not condition:
        raise ValueError(message)


def read_bundle(bundle, platform):
    require(bundle.is_dir() and not bundle.is_symlink(), f"Not a regular app bundle: {bundle}")
    with (bundle / "Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    identifier = info.get("CFBundleIdentifier")
    require(isinstance(identifier, str) and identifier and "$" not in identifier,
            f"Unresolved bundle identifier: {bundle}")
    require(platform in info.get("CFBundleSupportedPlatforms", []),
            f"Incorrect target platform for {bundle.name}: {info.get('CFBundleSupportedPlatforms')}")
    executable = info.get("CFBundleExecutable")
    require(isinstance(executable, str) and executable and Path(executable).name == executable,
            f"Invalid executable name: {bundle}")
    binary = bundle / executable
    require(binary.is_file() and not binary.is_symlink() and binary.stat().st_size > 0,
            f"Missing executable: {binary}")
    with binary.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    return info, {
        "name": bundle.name,
        "identifier": identifier,
        "platform": platform,
        "executable_sha256": digest,
        "version": info.get("CFBundleShortVersionString"),
        "build": info.get("CFBundleVersion"),
    }


def inspect_pair(products):
    candidates = [
        app for app in products.glob("*.app")
        if app.is_dir() and (app / "Watch").is_dir()
    ]
    require(len(candidates) == 1, f"Expected exactly one iPhone app with Watch content, found {len(candidates)}")
    phone = candidates[0]
    watches = sorted((phone / "Watch").glob("*.app"))
    require(len(watches) == 1, f"Expected exactly one embedded Watch app, found {len(watches)}")
    watch = watches[0]
    phone_info, phone_manifest = read_bundle(phone, "iPhoneOS")
    watch_info, watch_manifest = read_bundle(watch, "WatchOS")
    require(watch_info.get("WKCompanionAppBundleIdentifier") == phone_info["CFBundleIdentifier"],
            "Watch companion identifier does not match the containing iPhone app")
    require(watch_info["CFBundleIdentifier"].startswith(phone_info["CFBundleIdentifier"] + "."),
            "Watch bundle identifier must be nested under the phone bundle identifier")
    return phone, {
        "format": 1,
        "signed": False,
        "installable": False,
        "phone": phone_manifest,
        "watch": watch_manifest,
    }


def stage(products, destination, commit):
    phone, manifest = inspect_pair(products)
    require(not destination.exists(), f"Refusing to overwrite {destination}")
    (destination / "Payload").mkdir(parents=True)
    shutil.copytree(phone, destination / "Payload" / phone.name, symlinks=True)
    manifest["commit"] = commit
    (destination / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(json.dumps(manifest, indent=2))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("products", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--commit", required=True)
    args = parser.parse_args()
    stage(args.products, args.destination, args.commit)
