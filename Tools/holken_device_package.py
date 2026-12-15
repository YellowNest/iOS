#!/usr/bin/env python3
"""Stage an unsigned device IPA only after verifying the iOS/watchOS bundle pair."""
import argparse
import hashlib
import json
import plistlib
import shutil
import struct
import zipfile
from pathlib import Path


def require(condition, message):
    if not condition:
        raise ValueError(message)


# Apple's mach-o/loader.h and mach/machine.h: LC_BUILD_VERSION identifies
# the actual binary platform, independently of the generated Info.plist.
PLATFORMS = {"iPhoneOS": 2, "WatchOS": 4}
CPUS = {"iPhoneOS": {0x0100000C}, "WatchOS": {0x0100000C, 0x0200000C}}
CPU_NAMES = {0x0100000C: "arm64", 0x0200000C: "arm64_32"}


def version_string(value):
    return f"{value >> 16}.{(value >> 8) & 255}.{value & 255}"


def inspect_macho(binary, platform):
    """Validate all executable slices, including universal binaries.

    Builds from Xcode 27 must use LC_BUILD_VERSION. Do not infer platform
    from CPU architecture: arm64 is also used by Apple Silicon simulators.
    This checks headers, not signature validity or runtime compatibility.
    """
    size = binary.stat().st_size
    with binary.open("rb") as stream:
        def read_at(offset, count, limit=size):
            require(0 <= offset <= limit and 0 <= count <= limit - offset,
                    f"Truncated Mach-O: {binary}")
            stream.seek(offset)
            data = stream.read(count)
            require(len(data) == count, f"Truncated Mach-O: {binary}")
            return data

        magic = read_at(0, 4)
        fat_formats = {
            b"\xca\xfe\xba\xbe": (">", "IIIII"),
            b"\xbe\xba\xfe\xca": ("<", "IIIII"),
            b"\xca\xfe\xba\xbf": (">", "IIQQII"),
            b"\xbf\xba\xfe\xca": ("<", "IIQQII"),
        }
        slices = []
        if magic in fat_formats:
            endian, layout = fat_formats[magic]
            count, = struct.unpack(endian + "I", read_at(4, 4))
            require(1 <= count <= 32, f"Invalid universal slice count: {binary}")
            width = struct.calcsize(endian + layout)
            table_end = 8 + count * width
            read_at(0, table_end)
            for index in range(count):
                fields = struct.unpack(endian + layout, read_at(8 + index * width, width))
                cpu, subtype, offset, length = fields[:4]
                require(offset >= table_end and length >= 28 and offset <= size - length,
                        f"Invalid universal slice bounds: {binary}")
                require(all(offset + length <= old[0] or offset >= old[0] + old[1] for old in slices),
                        f"Overlapping universal slices: {binary}")
                slices.append((offset, length, cpu, subtype))
        else:
            slices = [(0, size, None, None)]

        result = []
        for offset, length, declared_cpu, declared_subtype in slices:
            limit = offset + length
            header_magic = read_at(offset, 4, limit)
            formats = {
                b"\xce\xfa\xed\xfe": ("<", 28),
                b"\xcf\xfa\xed\xfe": ("<", 32),
                b"\xfe\xed\xfa\xce": (">", 28),
                b"\xfe\xed\xfa\xcf": (">", 32),
            }
            require(header_magic in formats, f"Invalid Mach-O magic: {binary}")
            endian, header_size = formats[header_magic]
            header = read_at(offset, header_size, limit)
            cpu, subtype, filetype, ncmds, sizeofcmds = struct.unpack_from(endian + "IIIII", header, 4)
            require(cpu in CPUS[platform], f"Wrong device CPU {cpu:#x}: {binary}")
            require(declared_cpu is None or (cpu == declared_cpu and subtype == declared_subtype),
                    f"Universal CPU header mismatch: {binary}")
            require(filetype == 2, f"Not a Mach-O executable: {binary}")
            require(ncmds <= sizeofcmds // 8 and sizeofcmds <= length - header_size,
                    f"Invalid Mach-O load command table: {binary}")
            cursor = offset + header_size
            commands_end = cursor + sizeofcmds
            build_versions = []
            for _ in range(ncmds):
                cmd, cmdsize = struct.unpack(endian + "II", read_at(cursor, 8, commands_end))
                require(cmdsize >= 8 and cmdsize % 4 == 0 and cmdsize <= commands_end - cursor,
                        f"Invalid Mach-O load command length: {binary}")
                if cmd == 0x32:
                    require(cmdsize >= 24, f"Truncated LC_BUILD_VERSION: {binary}")
                    _, _, target, minimum, sdk, ntools = struct.unpack(
                        endian + "IIIIII", read_at(cursor, 24, commands_end))
                    require(ntools <= (cmdsize - 24) // 8, f"Invalid LC_BUILD_VERSION tools: {binary}")
                    build_versions.append((target, minimum, sdk))
                cursor += cmdsize
            require(cursor == commands_end, f"Mach-O command size mismatch: {binary}")
            require(len(build_versions) == 1, f"Expected exactly one LC_BUILD_VERSION: {binary}")
            target, minimum, sdk = build_versions[0]
            require(target == PLATFORMS[platform], f"Wrong Mach-O platform {target}: {binary}")
            require(minimum > 0 and sdk >= minimum, f"Invalid Mach-O deployment version: {binary}")
            result.append({
                "architecture": CPU_NAMES[cpu],
                "cpu_subtype": subtype,
                "platform": target,
                "minimum_os": version_string(minimum),
                "sdk": version_string(sdk),
            })
        return result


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
    slices = inspect_macho(binary, platform)
    with binary.open("rb") as stream:
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    return info, {
        "name": bundle.name,
        "identifier": identifier,
        "platform": platform,
        "executable_sha256": digest,
        "macho_slices": slices,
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
    require(all(isinstance(phone_info.get(key), str) and phone_info[key]
                and watch_info.get(key) == phone_info[key]
                for key in ("CFBundleShortVersionString", "CFBundleVersion")),
            "Watch app version/build does not match the containing iPhone app")
    extensions = []
    identifiers = {phone_info["CFBundleIdentifier"], watch_info["CFBundleIdentifier"]}
    for parent, parent_info, platform in (
        (phone, phone_info, "iPhoneOS"), (watch, watch_info, "WatchOS")
    ):
        for extension in sorted((parent / "PlugIns").glob("*.appex")):
            info, manifest = read_bundle(extension, platform)
            identifier = info["CFBundleIdentifier"]
            require(identifier.startswith(parent_info["CFBundleIdentifier"] + "."),
                    f"Extension identifier is not nested under its host: {extension.name}")
            require(all(info.get(key) == parent_info.get(key)
                        for key in ("CFBundleShortVersionString", "CFBundleVersion")),
                    f"Extension version/build does not match its host: {extension.name}")
            require(identifier not in identifiers, f"Duplicate bundle identifier: {identifier}")
            identifiers.add(identifier)
            manifest["host"] = parent_info["CFBundleIdentifier"]
            extensions.append(manifest)
    return phone, {
        "format": 2,
        "signed": False,
        "installable": False,
        "phone": phone_manifest,
        "watch": watch_manifest,
        "extensions": extensions,
    }


def stage(products, destination, commit):
    phone, manifest = inspect_pair(products)
    require(not destination.exists(), f"Refusing to overwrite {destination}")
    (destination / "Payload").mkdir(parents=True)
    shutil.copytree(phone, destination / "Payload" / phone.name, symlinks=True)
    manifest["commit"] = commit
    (destination / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    print(json.dumps(manifest, indent=2))


def pack_ipa(destination, output):
    """Emit a portable UTF-8 ZIP, with original names and executable modes.

    macOS ditto can store UTF-8 filename bytes without ZIP's UTF-8 flag.
    Python/Linux then decodes names as CP437, breaking CFBundleExecutable
    lookup (e.g. the Debug product "Home Assistant Δ.app").
    """
    payload = destination / "Payload"
    require(payload.is_dir() and not payload.is_symlink(), "Missing staged Payload")
    paths = sorted(payload.rglob("*"))
    require(all(not path.is_symlink() and (path.is_dir() or path.is_file()) for path in paths),
            "Unsupported symlink or special file in staged IPA")
    with zipfile.ZipFile(output, "x", zipfile.ZIP_DEFLATED, compresslevel=3, allowZip64=True) as archive:
        for path in paths:
            archive.write(path, path.relative_to(destination).as_posix())
    with zipfile.ZipFile(output) as archive:
        for entry in archive.infolist():
            if not entry.filename.isascii():
                require(bool(entry.flag_bits & 0x800), f"Missing UTF-8 ZIP flag: {entry.filename}")
        require(archive.testzip() is None, "Packed IPA failed ZIP/CRC validation")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("products", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--commit", required=True)
    parser.add_argument("--ipa", type=Path, help="Write a UTF-8-safe unsigned IPA")
    args = parser.parse_args()
    stage(args.products, args.destination, args.commit)
    if args.ipa is not None:
        pack_ipa(args.destination, args.ipa)
