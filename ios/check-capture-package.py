#!/usr/bin/env python3
"""Check the unsigned app before archiving on both build platforms."""
import pathlib
import plistlib
import struct
import sys

app = pathlib.Path(sys.argv[1])
info = plistlib.loads((app / "Info.plist").read_bytes())
assert info["MinimumOSVersion"].startswith("26."), "Expected iOS 26 launch compatibility"
assert "screen-capture" in info["UIBackgroundModes"]
assert info.get("NSScreenCaptureUsageDescription")
assert not list(app.rglob("*.appex")), "Unexpected embedded extension"
assert (app / "Frameworks/WebRTC.framework/WebRTC").is_file()
binary = (app / info["CFBundleExecutable"]).read_bytes()
# Both build paths package a thin arm64 Mach-O, not a universal binary.
magic, cpu, _, _, ncmds, sizeofcmds, _, _ = struct.unpack_from("<8I", binary)
assert magic == 0xFEEDFACF and cpu == 0x0100000C, "Expected thin arm64 Mach-O"
assert 32 + sizeofcmds <= len(binary)
off = 32
capture_commands = []
for _ in range(ncmds):
    command, size = struct.unpack_from("<2I", binary, off)
    assert size >= 8 and off + size <= 32 + sizeofcmds
    if command in (0xC, 0x80000018, 0x8000001F, 0x80000023, 0x20):
        name_off = struct.unpack_from("<I", binary, off + 8)[0]
        name = binary[off + name_off:off + size].split(b"\0", 1)[0]
        if b"/ScreenCaptureKit.framework/" in name:
            capture_commands.append(command)
    off += size
assert capture_commands == [0x80000018], f"ScreenCaptureKit must be weak-linked: {capture_commands}"
print("Verified: iOS 26 deployment, weak ScreenCaptureKit link, no app extensions, WebRTC retained.")
