#!/usr/bin/env python3
"""Verify the installable-package structure, not the code signature or hardware."""
import argparse
import hashlib
import pathlib
import plistlib
import struct
import zipfile


def check_mach_o(raw: bytes) -> None:
    if len(raw) < 32:
        raise ValueError("truncated executable")
    magic, cpu, _, kind, commands, command_bytes, _, _ = struct.unpack_from("<8I", raw)
    if magic != 0xFEEDFACF or cpu != 0x0100000C or kind != 2:
        raise ValueError("expected a 64-bit ARM64 device executable")
    end = 32 + command_bytes
    if end > len(raw) or commands > command_bytes // 8:
        raise ValueError("invalid load-command bounds")
    offset = 32
    platforms = []
    for _ in range(commands):
        if offset + 8 > end:
            raise ValueError("truncated load command")
        command, size = struct.unpack_from("<2I", raw, offset)
        if size < 8 or size % 8 or offset + size > end:
            raise ValueError("invalid load command")
        if command == 0x32:  # LC_BUILD_VERSION
            if size < 24:
                raise ValueError("truncated build version")
            platforms.append(struct.unpack_from("<I", raw, offset + 8)[0])
        offset += size
    if offset != end or platforms != [2]:  # PLATFORM_IOS, not IOSSIMULATOR.
        raise ValueError("expected LC_BUILD_VERSION for physical iOS")


def verify(path: pathlib.Path, version: str | None = None) -> dict:
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        if len(set(names)) != len(names):
            raise ValueError("duplicate IPA entry")
        if archive.testzip() is not None:
            raise ValueError("failed IPA ZIP CRC")
        if any(name.startswith("/") or ".." in pathlib.PurePosixPath(name).parts for name in names):
            raise ValueError("unsafe IPA entry")
        prefix = "Payload/FramePilot.app/"
        info = plistlib.loads(archive.read(prefix + "Info.plist"))
        if info.get("CFBundleIdentifier") != "org.framepilot.monitor":
            raise ValueError("unexpected bundle identifier")
        if version and info.get("CFBundleShortVersionString") != version:
            raise ValueError("unexpected app version")
        if info.get("CFBundleExecutable") != "FramePilot" or info.get("DTPlatformName") != "iphoneos":
            raise ValueError("not a native iPhoneOS application")
        check_mach_o(archive.read(prefix + "FramePilot"))
        if not info.get("MinimumOSVersion") or int(info["MinimumOSVersion"].split(".")[0]) < 17:
            raise ValueError("missing minimum supported iOS version")
        return {
            "version": info["CFBundleShortVersionString"],
            "sdk": info.get("DTSDKName", "unknown"),
            "minimum": info["MinimumOSVersion"],
            "bytes": path.stat().st_size,
            "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("ipa", type=pathlib.Path)
    parser.add_argument("--version")
    args = parser.parse_args()
    for key, value in verify(args.ipa, args.version).items():
        print(f"{key}: {value}")
