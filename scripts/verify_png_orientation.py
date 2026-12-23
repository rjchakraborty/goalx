#!/usr/bin/env python3
"""Fail closed when a PNG's rendered orientation is not the expected one."""

from __future__ import annotations

import argparse
import struct
import zlib
from pathlib import Path


PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
SWAPPED_EXIF_ORIENTATIONS = {5, 6, 7, 8}


def _exif_orientation(data: bytes) -> int:
    if len(data) < 8:
        raise ValueError("truncated EXIF header")
    byte_order = data[:2]
    if byte_order == b"II":
        endian = "<"
    elif byte_order == b"MM":
        endian = ">"
    else:
        raise ValueError("invalid EXIF byte order")
    if struct.unpack(f"{endian}H", data[2:4])[0] != 42:
        raise ValueError("invalid EXIF TIFF marker")
    offset = struct.unpack(f"{endian}I", data[4:8])[0]
    if offset + 2 > len(data):
        raise ValueError("invalid EXIF IFD offset")
    entry_count = struct.unpack(f"{endian}H", data[offset : offset + 2])[0]
    cursor = offset + 2
    for _ in range(entry_count):
        entry = data[cursor : cursor + 12]
        if len(entry) < 12:
            raise ValueError("truncated EXIF IFD entry")
        tag, value_type, count = struct.unpack(f"{endian}HHI", entry[:8])
        if tag == 0x0112 and value_type == 3 and count == 1:
            orientation = struct.unpack(f"{endian}H", entry[8:10])[0]
            if orientation not in range(1, 9):
                raise ValueError("invalid EXIF orientation")
            return orientation
        cursor += 12
    return 1


def rendered_size(path: Path) -> tuple[int, int, int]:
    width = height = None
    orientation = 1
    saw_idat = False
    saw_iend = False
    with path.open("rb") as stream:
        if stream.read(8) != PNG_SIGNATURE:
            raise ValueError("not a PNG")
        chunk_index = 0
        while True:
            length_bytes = stream.read(4)
            if not length_bytes:
                break
            if len(length_bytes) != 4:
                raise ValueError("truncated PNG chunk length")
            length = struct.unpack(">I", length_bytes)[0]
            chunk_type = stream.read(4)
            chunk_data = stream.read(length)
            checksum = stream.read(4)
            if len(chunk_type) != 4 or len(chunk_data) != length or len(checksum) != 4:
                raise ValueError("truncated PNG chunk")
            expected_crc = struct.unpack(">I", checksum)[0]
            actual_crc = zlib.crc32(chunk_type + chunk_data) & 0xFFFFFFFF
            if actual_crc != expected_crc:
                raise ValueError(f"invalid {chunk_type!r} chunk CRC")
            if chunk_type == b"IHDR":
                if chunk_index != 0 or width is not None or len(chunk_data) != 13:
                    raise ValueError("invalid PNG header")
                width, height = struct.unpack(">II", chunk_data[:8])
                if width == 0 or height == 0:
                    raise ValueError("invalid PNG dimensions")
            elif chunk_type == b"eXIf":
                orientation = _exif_orientation(chunk_data)
            elif chunk_type == b"IDAT":
                saw_idat = True
            elif chunk_type == b"IEND":
                if length != 0:
                    raise ValueError("invalid PNG end chunk")
                saw_iend = True
                break
            chunk_index += 1
        if stream.read(1):
            raise ValueError("data follows PNG end chunk")
    if width is None or height is None:
        raise ValueError("PNG header is missing")
    if not saw_idat or not saw_iend:
        raise ValueError("PNG image data or end chunk is missing")
    if orientation in SWAPPED_EXIF_ORIENTATIONS:
        width, height = height, width
    return width, height, orientation


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--expected", choices=("portrait", "landscape"), required=True)
    parser.add_argument("images", nargs="+", type=Path)
    args = parser.parse_args()

    failures = 0
    for image in args.images:
        try:
            width, height, orientation = rendered_size(image)
            actual = "portrait" if height > width else "landscape" if width > height else "square"
            print(
                f"{image}: rendered={width}x{height} orientation={orientation} actual={actual}"
            )
            if actual != args.expected:
                failures += 1
        except (OSError, ValueError, struct.error) as error:
            print(f"{image}: invalid orientation evidence: {error}")
            failures += 1
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
