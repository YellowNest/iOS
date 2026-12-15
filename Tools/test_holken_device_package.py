#!/usr/bin/env python3
"""Exercise the bundle validation without requiring Xcode or a signing identity."""
import plistlib
import tempfile
import unittest
from pathlib import Path
from holken_device_package import inspect_pair, stage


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
        (path / "App").write_bytes(b"fixture")

    def test_valid_pair(self):
        phone, manifest = inspect_pair(self.products)
        self.assertEqual(phone, self.phone)
        self.assertEqual(manifest["watch"]["platform"], "WatchOS")
        self.assertFalse(manifest["signed"])
        self.assertFalse(manifest["installable"])
        self.assertEqual(len(manifest["watch"]["executable_sha256"]), 64)

    def test_stage(self):
        dest = self.root / "stage"
        stage(self.products, dest, "test-commit")
        self.assertTrue((dest / "Payload" / self.phone.name / "Watch" / self.watch.name / "App").is_file())
        self.assertTrue((dest / "manifest.json").is_file())
        with self.assertRaises(ValueError):
            stage(self.products, dest, "test-commit")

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

    def test_reject_duplicate_watch(self):
        self.write_bundle(self.phone / "Watch" / "Extra.app", "io.example.Holken.extra",
                          "WatchOS", "io.example.Holken")
        with self.assertRaisesRegex(ValueError, "exactly one embedded"):
            inspect_pair(self.products)


if __name__ == "__main__":
    unittest.main()
