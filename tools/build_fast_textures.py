"""Prepare lossless, quick-to-import copies of the shipped PNG textures."""
from pathlib import Path
import struct
import sys
from uuid import uuid4

from PIL import Image


def png_version(source):
    # Match fastTexturePath in main.lua. PNG stores a CRC for each chunk, so
    # the game can select the matching copy without decoding the source.
    with source.open("rb") as file:
        if file.read(8) != b"\x89PNG\r\n\x1a\n":
            raise ValueError(f"Invalid PNG signature: {source}")
        version = 0xcbf29ce484222325
        while True:
            size, kind = struct.unpack(">I4s", file.read(8))
            file.seek(size, 1)
            crc, = struct.unpack(">I", file.read(4))
            version = ((version ^ crc) * 0x100000001b3) & 0xffffffffffffffff
            if kind == b"IEND":
                return f"{version:016x}"


def build(source, destination):
    destination.mkdir(parents=True, exist_ok=True)
    count = 0
    size = 0
    for path in sorted(source.glob("*.png")):
        output = destination / f"{path.stem}.{png_version(path)}.tga"
        if not output.exists():
            staged = output.with_suffix(f".{uuid4().hex}.stage")
            with Image.open(path) as image, staged.open("xb") as file:
                pixels = image.convert("RGBA")
                pixels.save(file, "TGA", compression="tga_rle")
            with Image.open(staged) as decoded:
                if decoded.size != pixels.size or decoded.convert("RGBA").tobytes() != pixels.tobytes():
                    raise ValueError(f"TGA pixels differ: {path}")
            staged.rename(output)
        count += 1
        size += output.stat().st_size
    marker = destination / "prepared"
    if count and not marker.exists():
        marker.touch(exist_ok=False)
    print(f"{source.parent.name}: {count} fast textures, {size / 1024**2:.1f} MiB")


if __name__ == "__main__":
    build(Path(sys.argv[1]), Path(sys.argv[2]))
