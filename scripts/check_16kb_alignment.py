#!/usr/bin/env python3
"""Verify that every native library in an Android artifact is 16 KB page aligned.

Google Play blocks new apps and updates whose native libraries are not aligned for
16 KB memory pages (Android 15+ devices can run with a 16 KB page size). The real
requirement lives in the ELF program headers: every PT_LOAD segment must declare an
alignment that is a multiple of 16384. Zip offsets only matter additionally for
libraries that are stored uncompressed, because those are mapped straight from the
archive by the linker.

App bundles keep their .so entries DEFLATE-compressed, so a zip-offset-only check
silently inspects nothing - which is exactly the failure mode this script avoids.

Usage: python3 scripts/check_16kb_alignment.py <artifact.aab|artifact.apk>
"""

import struct
import sys
import zipfile

PAGE_SIZE = 16 * 1024
PT_LOAD = 1


def load_segments(data: bytes):
    """Yield (p_type, p_align) for each program header of an ELF image."""
    if data[:4] != b"\x7fELF":
        return None  # not an ELF object (e.g. a placeholder file)
    ei_class, ei_data = data[4], data[5]
    if ei_class not in (1, 2) or ei_data not in (1, 2):
        return None
    endian = "<" if ei_data == 1 else ">"

    if ei_class == 2:  # ELF64
        e_phoff = struct.unpack_from(endian + "Q", data, 0x20)[0]
        e_phentsize, e_phnum = struct.unpack_from(endian + "HH", data, 0x36)
    else:  # ELF32
        e_phoff = struct.unpack_from(endian + "I", data, 0x1C)[0]
        e_phentsize, e_phnum = struct.unpack_from(endian + "HH", data, 0x2A)

    for index in range(e_phnum):
        base = e_phoff + index * e_phentsize
        if base + e_phentsize > len(data):
            return None  # truncated header table: treat as unreadable
        if ei_class == 2:
            p_type = struct.unpack_from(endian + "I", data, base)[0]
            p_align = struct.unpack_from(endian + "Q", data, base + 48)[0]
        else:
            p_type = struct.unpack_from(endian + "I", data, base)[0]
            # Elf32_Phdr: type/offset/vaddr/paddr/filesz/memsz/flags/align - p_flags sits
            # at 24 and p_align at 28 (reading 24 yields the 4/5 flag values instead).
            p_align = struct.unpack_from(endian + "I", data, base + 28)[0]
        yield p_type, p_align


def check_artifact(path: str) -> int:
    problems = []
    checked = 0

    with open(path, "rb") as raw, zipfile.ZipFile(path) as archive:
        for info in archive.infolist():
            if not info.filename.endswith(".so"):
                continue

            # Uncompressed entries are mapped directly: their offset in the zip
            # must also land on a page boundary.
            if info.compress_type == zipfile.ZIP_STORED:
                raw.seek(info.header_offset)
                header = raw.read(30)
                name_len, extra_len = struct.unpack("<HH", header[26:30])
                offset = info.header_offset + 30 + name_len + extra_len
                if offset % PAGE_SIZE:
                    problems.append(
                        f"{info.filename}: stored at zip offset {offset}, "
                        "not a 16 KB multiple"
                    )

            data = archive.read(info)
            segments = load_segments(data)
            if segments is None:
                print(f"skipping {info.filename} (not a parseable ELF object)")
                continue

            loads = [align for p_type, align in segments if p_type == PT_LOAD]
            if not loads:
                problems.append(f"{info.filename}: no PT_LOAD segment found")
                continue
            checked += 1
            for align in loads:
                if align % PAGE_SIZE:
                    problems.append(
                        f"{info.filename}: PT_LOAD p_align={align} "
                        "is smaller than / not a multiple of 16384"
                    )
                    break

    print(
        f"checked {checked} native libraries for 16 KB page alignment "
        f"(PAGE_SIZE={PAGE_SIZE})"
    )
    for problem in problems:
        # GitHub Actions annotation syntax; harmless noise elsewhere.
        print(f"::error::{problem}")
    if problems:
        print("16 KB page alignment check FAILED - Google Play would reject this upload")
        return 1
    print("OK: every native library is 16 KB aligned")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(f"usage: {sys.argv[0]} <artifact.aab|artifact.apk>")
    sys.exit(check_artifact(sys.argv[1]))
