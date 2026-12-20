#!/usr/bin/env python3
"""Writes an .icns from a square image: mkicns.py source.jpeg out.icns.

iconutil rejects every iconset on some macOS versions, so this packs PNGs
resized by sips directly into the icns container."""
import os, struct, subprocess, sys, tempfile

# No icp4/icp5 (16 and 32 px at 1x): macOS draws PNGs in those as noise for app
# bundles. Without them it scales down ic11/ic12 instead.
TYPES = [(b"ic07", 128), (b"ic08", 256), (b"ic09", 512),
         (b"ic10", 1024), (b"ic11", 32), (b"ic12", 64), (b"ic13", 256), (b"ic14", 512)]

# The artwork sits in a white margin with a beveled edge. This centered square, as a
# share of the image's width, is just inside both; macOS rounds the corners itself.
CROP = 1344 / 2048

source, out = sys.argv[1:3]
chunks = b""
with tempfile.TemporaryDirectory() as tmp:
    info = subprocess.run(["sips", "-g", "pixelWidth", source], check=True, capture_output=True, text=True).stdout
    side = str(round(int(info.split()[-1]) * CROP))
    cropped = os.path.join(tmp, "cropped.png")
    subprocess.run(["sips", "-s", "format", "png", "-c", side, side, source, "--out", cropped],
                   check=True, stdout=subprocess.DEVNULL)
    for kind, size in TYPES:
        png = os.path.join(tmp, f"{size}.png")
        if not os.path.exists(png):
            subprocess.run(["sips", "-s", "format", "png", "-z", str(size), str(size), cropped, "--out", png],
                           check=True, stdout=subprocess.DEVNULL)
        data = open(png, "rb").read()
        chunks += kind + struct.pack(">I", len(data) + 8) + data
with open(out, "wb") as f:
    f.write(b"icns" + struct.pack(">I", len(chunks) + 8) + chunks)
