#!/usr/bin/env python3
"""Exercise the bundle validation without requiring Xcode or a signing identity."""
import plistlib
import struct
import zipfile
import tempfile
import unittest
from pathlib import Path
from holken_device_package import inspect_pair, pack_ipa, stage


class DevicePackageTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.products = self.root / "products"
        self.phone = self.products / "Home Assistant.app"
        self.watch = self.phone / "Watch" / "HomeAssistant-WatchApp.app"
        self.write_bundle(self.phone, "io.example.Holken", "iPhoneOS")
        self.write_bundle(self.watch, "io.example.Holken.watchkitapp", "WatchOS", "io.example.Holken")

    @staticmethod
    def macho(platform, cpu=None):
        target = {"iPhoneOS": 2, "WatchOS": 4, "WatchSimulator": 9}[platform]
        if cpu is None:
            cpu = 0x0200000C if platform == "WatchOS" else 0x0100000C
        # A minimal structural test fixture, not a runnable Mach-O executable.
        header = struct.pack("<IIIIIIII", 0xFEEDFACF, cpu, 0, 2, 1, 24, 0, 0)
        command = struct.pack("<IIIIII", 0x32, 24, target, 0x001A0000, 0x001B0000, 0)
        return header + command

    @staticmethod
    def write_bundle(path, identifier, platform, companion=None):
        path.mkdir(parents=True, exist_ok=True)
        info = {
            "CFBundleIdentifier": identifier,
            "CFBundleExecutable": "App",
            "CFBundleSupportedPlatforms": [platform],
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1",
        }
        if companion is not None:
            info["WKCompanionAppBundleIdentifier"] = companion
        (path / "Info.plist").write_bytes(plistlib.dumps(info))
        (path / "App").write_bytes(DevicePackageTests.macho(platform))

    def test_valid_pair(self):
        phone, manifest = inspect_pair(self.products)
        self.assertEqual(phone, self.phone)
        self.assertEqual(manifest["watch"]["platform"], "WatchOS")
        self.assertFalse(manifest["signed"])
        self.assertFalse(manifest["installable"])
        self.assertEqual(len(manifest["watch"]["executable_sha256"]), 64)
        self.assertEqual(manifest["phone"]["macho_slices"][0]["architecture"], "arm64")
        self.assertEqual(manifest["watch"]["macho_slices"][0]["architecture"], "arm64_32")
        self.assertEqual(manifest["watch"]["macho_slices"][0]["platform"], 4)

    def test_stage(self):
        dest = self.root / "stage"
        stage(self.products, dest, "test-commit")
        self.assertTrue((dest / "Payload" / self.phone.name / "Watch" / self.watch.name / "App").is_file())
        self.assertTrue((dest / "manifest.json").is_file())
        with self.assertRaises(ValueError):
            stage(self.products, dest, "test-commit")

    def test_package_unicode_debug_name(self):
        new_phone = self.phone.with_name("Home Assistant Δ.app")
        self.phone.rename(new_phone)
        info = new_phone / "Info.plist"
        metadata = plistlib.loads(info.read_bytes())
        metadata["CFBundleExecutable"] = "Home Assistant Δ"
        info.write_bytes(plistlib.dumps(metadata))
        executable = new_phone / "Home Assistant Δ"
        (new_phone / "App").rename(executable)
        executable.chmod(0o755)
        dest = self.root / "stage"
        stage(self.products, dest, "test-commit")
        output = self.root / "Holken.ipa"
        pack_ipa(dest, output)
        with zipfile.ZipFile(output) as archive:
            path = "Payload/Home Assistant Δ.app/Home Assistant Δ"
            entry = archive.getinfo(path)
            self.assertTrue(entry.flag_bits & 0x800)
            self.assertEqual((entry.external_attr >> 16) & 0o777, 0o755)
            self.assertEqual(archive.read(path), executable.read_bytes())
            self.assertIsNone(archive.testzip())

    def test_package_refuses_symlink(self):
        dest = self.root / "stage"
        stage(self.products, dest, "test-commit")
        (dest / "Payload" / "link").symlink_to("/nonexistent")
        with self.assertRaisesRegex(ValueError, "symlink"):
            pack_ipa(dest, self.root / "Holken.ipa")

    def test_reject_simulator(self):
        self.write_bundle(self.watch, "io.example.Holken.watchkitapp", "WatchSimulator", "io.example.Holken")
        with self.assertRaisesRegex(ValueError, "Incorrect target platform"):
            inspect_pair(self.products)

    def test_reject_wrong_companion(self):
        self.write_bundle(self.watch, "io.example.Holken.watchkitapp", "WatchOS", "io.other")
        with self.assertRaisesRegex(ValueError, "companion identifier"):
            inspect_pair(self.products)

    def test_reject_wrong_identifier_prefix(self):
        self.write_bundle(self.watch, "io.other.watchkitapp", "WatchOS", "io.example.Holken")
        with self.assertRaisesRegex(ValueError, "nested under"):
            inspect_pair(self.products)

    def test_reject_missing_executable(self):
        (self.watch / "App").unlink()
        with self.assertRaisesRegex(ValueError, "Missing executable"):
            inspect_pair(self.products)

    def test_reject_simulator_disguised_by_plist(self):
        (self.watch / "App").write_bytes(self.macho("WatchSimulator"))
        with self.assertRaisesRegex(ValueError, "Wrong Mach-O platform"):
            inspect_pair(self.products)

    def test_reject_non_macho(self):
        (self.watch / "App").write_bytes(b"not an executable")
        with self.assertRaisesRegex(ValueError, "Invalid Mach-O magic"):
            inspect_pair(self.products)

    def test_reject_wrong_cpu(self):
        (self.phone / "App").write_bytes(self.macho("iPhoneOS", 0x01000007))
        with self.assertRaisesRegex(ValueError, "Wrong device CPU"):
            inspect_pair(self.products)

    def test_reject_truncated_load_command(self):
        (self.watch / "App").write_bytes(self.macho("WatchOS")[:-1])
        with self.assertRaisesRegex(ValueError, "Invalid Mach-O load command table"):
            inspect_pair(self.products)

    def test_universal_watch(self):
        first = self.macho("WatchOS", 0x0200000C)
        second = self.macho("WatchOS", 0x0100000C)
        table = struct.pack(">II", 0xCAFEBABE, 2)
        table += struct.pack(">IIIII", 0x0200000C, 0, 48, len(first), 0)
        table += struct.pack(">IIIII", 0x0100000C, 0, 48 + len(first), len(second), 0)
        (self.watch / "App").write_bytes(table + first + second)
        _, manifest = inspect_pair(self.products)
        self.assertEqual([x["architecture"] for x in manifest["watch"]["macho_slices"]],
                         ["arm64_32", "arm64"])

    def test_reject_overlapping_universal_slices(self):
        first = self.macho("WatchOS")
        table = struct.pack(">II", 0xCAFEBABE, 2)
        table += struct.pack(">IIIII", 0x0200000C, 0, 48, len(first), 0) * 2
        (self.watch / "App").write_bytes(table + first)
        with self.assertRaisesRegex(ValueError, "Overlapping universal slices"):
            inspect_pair(self.products)

    def test_watch_widget_extension(self):
        widget = self.watch / "PlugIns" / "Widgets.appex"
        self.write_bundle(widget, "io.example.Holken.watchkitapp.widgets", "WatchOS")
        _, manifest = inspect_pair(self.products)
        self.assertEqual(manifest["extensions"][0]["host"], "io.example.Holken.watchkitapp")
        self.assertEqual(manifest["extensions"][0]["platform"], "WatchOS")

    def test_reject_wrong_extension_host(self):
        widget = self.watch / "PlugIns" / "Widgets.appex"
        self.write_bundle(widget, "io.other.widgets", "WatchOS")
        with self.assertRaisesRegex(ValueError, "not nested"):
            inspect_pair(self.products)

    def test_reject_watch_version_or_build_mismatch(self):
        for key in ("CFBundleShortVersionString", "CFBundleVersion"):
            with self.subTest(key=key):
                self.write_bundle(self.watch, "io.example.Holken.watchkitapp",
                                  "WatchOS", "io.example.Holken")
                info = self.watch / "Info.plist"
                metadata = plistlib.loads(info.read_bytes())
                metadata[key] = "2"
                info.write_bytes(plistlib.dumps(metadata))
                with self.assertRaisesRegex(ValueError, "Watch app version/build"):
                    inspect_pair(self.products)

    def test_reject_extension_version_or_build_mismatch(self):
        for host, platform, identifier in (
            (self.phone, "iPhoneOS", "io.example.Holken"),
            (self.watch, "WatchOS", "io.example.Holken.watchkitapp"),
        ):
            widget = host / "PlugIns" / "Widgets.appex"
            for key in ("CFBundleShortVersionString", "CFBundleVersion"):
                with self.subTest(platform=platform, key=key):
                    self.write_bundle(widget, identifier + ".widgets", platform)
                    info = widget / "Info.plist"
                    metadata = plistlib.loads(info.read_bytes())
                    metadata[key] = "2"
                    info.write_bytes(plistlib.dumps(metadata))
                    with self.assertRaisesRegex(ValueError, "Extension version/build"):
                        inspect_pair(self.products)
                    self.write_bundle(widget, identifier + ".widgets", platform)

    def test_reject_duplicate_watch(self):
        self.write_bundle(self.phone / "Watch" / "Extra.app", "io.example.Holken.extra",
                          "WatchOS", "io.example.Holken")
        with self.assertRaisesRegex(ValueError, "exactly one embedded"):
            inspect_pair(self.products)


if __name__ == "__main__":
    unittest.main()
