#!/usr/bin/env python3
"""Writes AppIcon.ico from the Mac app's icon. Runs on a Mac (needs sips): windows/Branding/make-icon.py"""

import pathlib
import struct
import subprocess

HERE = pathlib.Path(__file__).resolve().parent
SOURCE = HERE.parents[1] / "apps/macos/Termio/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png"
# The Mac's icon keeps a margin around its shape; icons on Windows fill their square.
SHAPE = 824
WORK = HERE.parent / "artifacts/icon"  # Not in git.
SIZES = (16, 20, 24, 32, 40, 48, 64, 128, 256)


def sips(*arguments):
    subprocess.run(["sips", *map(str, arguments)], check=True, stdout=subprocess.DEVNULL)


WORK.mkdir(parents=True, exist_ok=True)
shape = WORK / "shape.png"
sips("-c", SHAPE, SHAPE, SOURCE, "--out", shape)
images = []
for size in SIZES:
    image = WORK / f"{size}.png"
    sips("-z", size, size, shape, "--out", image)
    images.append(image.read_bytes())

entries, offset = b"", 6 + 16 * len(images)
for size, data in zip(SIZES, images):
    entries += struct.pack("<BBBBHHII", size % 256, size % 256, 0, 0, 1, 32, len(data), offset)
    offset += len(data)
(HERE / "AppIcon.ico").write_bytes(struct.pack("<HHH", 0, 1, len(images)) + entries + b"".join(images))
