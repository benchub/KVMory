#!/usr/bin/env python3
"""Writes an .icns from a square image: mkicns.py source.jpeg out.icns.

iconutil rejects every iconset on some macOS versions, so this packs PNGs
resized by sips directly into the icns container."""
import os, struct, subprocess, sys, tempfile

TYPES = [(b"icp4", 16), (b"icp5", 32), (b"ic07", 128), (b"ic08", 256), (b"ic09", 512),
         (b"ic10", 1024), (b"ic11", 32), (b"ic12", 64), (b"ic13", 256), (b"ic14", 512)]

source, out = sys.argv[1:3]
chunks = b""
with tempfile.TemporaryDirectory() as tmp:
    for kind, size in TYPES:
        png = os.path.join(tmp, f"{size}.png")
        if not os.path.exists(png):
            subprocess.run(["sips", "-s", "format", "png", "-z", str(size), str(size), source, "--out", png],
                           check=True, stdout=subprocess.DEVNULL)
        data = open(png, "rb").read()
        chunks += kind + struct.pack(">I", len(data) + 8) + data
with open(out, "wb") as f:
    f.write(b"icns" + struct.pack(">I", len(chunks) + 8) + chunks)
