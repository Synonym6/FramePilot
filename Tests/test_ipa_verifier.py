"""Portable regression for device-only binary validation."""
import importlib.util
import pathlib
import struct
import unittest

SPEC = importlib.util.spec_from_file_location("verify_ipa", pathlib.Path(__file__).parents[1] / "Scripts" / "verify-ipa.py")
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


def binary(cpu=0x0100000C, platform=2, size=24, commands=1):
    return struct.pack("<8I", 0xFEEDFACF, cpu, 0, 2, commands, size, 0, 0) + struct.pack("<6I", 0x32, size, platform, 0x110000, 0x1A0500, 0)


class NativeBinaryTest(unittest.TestCase):
    def test_device_arm64(self):
        MODULE.check_mach_o(binary())

    def test_arm64_simulator_rejected(self):
        with self.assertRaises(ValueError):
            MODULE.check_mach_o(binary(platform=7))

    def test_intel_rejected(self):
        with self.assertRaises(ValueError):
            MODULE.check_mach_o(binary(cpu=0x01000007))

    def test_truncated_load_command(self):
        for payload in (binary()[:31], binary()[:-1], binary(commands=1000), binary(size=0)):
            with self.subTest(payload=payload):
                with self.assertRaises(ValueError):
                    MODULE.check_mach_o(payload)


if __name__ == "__main__":
    unittest.main()
