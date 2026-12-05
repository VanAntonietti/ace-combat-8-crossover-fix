#!/usr/bin/env python3
"""Extract candidate ACE COMBAT 8 compute shaders from D3DMetal's bytecode cache.

D3DMetal keeps every DXIL container the game has handed it in:
  $(getconf DARWIN_USER_CACHE_DIR)d3dm/AceCombat8.exe/shaders.cache/*/bytecode_cache.bin

This scans that file for compute shaders whose SFI0 feature flags indicate either:
  - FP64 / doubles (bit 0x1, older game builds such as 25201480), or
  - Wave ops + 64-bit integer ops (bits 0xC000, build 26581806+ where TraceTilesClassifyCS
    triggers D3DMetal's fatal 'Unsupported 64bit wave op' abort).

usage: extract_shader.py <out_dir> [cache_file ...]
"""
import glob, mmap, os, struct, subprocess, sys

DOUBLES = 0x1
WAVE_OPS = 0x4000
INT64_OPS = 0x8000
COMPUTE = 5


def containers(m):
    n, pos = len(m), 0
    while True:
        i = m.find(b"DXBC", pos)
        if i < 0:
            return
        pos = i + 4
        if i + 32 > n:
            return
        ver, total, nparts = struct.unpack_from("<III", m, i + 20)
        if ver != 1 or total < 32 or total > (64 << 20) or nparts > 64 or i + total > n:
            continue
        flags, kind, ok = 0, None, True
        for o in struct.unpack_from("<%dI" % nparts, m, i + 32):
            if o + 8 > total:
                ok = False
                break
            fourcc = m[i + o:i + o + 4]
            size = struct.unpack_from("<I", m, i + o + 4)[0]
            if fourcc == b"SFI0" and size >= 8:
                flags = struct.unpack_from("<Q", m, i + o + 8)[0]
            elif fourcc == b"DXIL":
                kind = (struct.unpack_from("<I", m, i + o + 8)[0] >> 16) & 0xFFFF
        if ok and kind is not None:
            yield i, total, kind, flags
            pos = i + total


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    out_dir = sys.argv[1]
    files = sys.argv[2:]
    if not files:
        cache = subprocess.check_output(["getconf", "DARWIN_USER_CACHE_DIR"]).decode().strip()
        files = glob.glob(os.path.join(cache, "d3dm", "AceCombat8.exe", "shaders.cache", "*", "bytecode_cache.bin"))
    if not files:
        sys.exit("No D3DMetal shader cache for AceCombat8.exe found. Launch the game once (even if it hangs on a black screen), quit, and retry.")
    cand_dir = os.path.join(out_dir, "candidates")
    os.makedirs(cand_dir, exist_ok=True)
    for old in glob.glob(os.path.join(cand_dir, "*.dxbc")):
        os.remove(old)

    seen, total_cs, n_fp64, n_wave64 = set(), 0, 0, 0
    for path in files:
        with open(path, "rb") as f:
            m = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
            for off, size, kind, flags in containers(m):
                if kind != COMPUTE:
                    continue
                total_cs += 1
                is_fp64 = bool(flags & DOUBLES)
                is_wave64 = (flags & (WAVE_OPS | INT64_OPS)) == (WAVE_OPS | INT64_OPS)
                if not (is_fp64 or is_wave64):
                    continue
                blob = m[off:off + size]
                digest = blob[4:20].hex()
                if digest in seen:
                    continue
                seen.add(digest)
                if is_fp64:
                    n_fp64 += 1
                if is_wave64:
                    n_wave64 += 1
                name = os.path.join(cand_dir, "%s.dxbc" % digest)
                with open(name, "wb") as o:
                    o.write(blob)

    print("scanned %d compute shaders (%d FP64, %d wave+int64 candidates)" % (total_cs, n_fp64, n_wave64))
    if not seen:
        sys.exit("No FP64 or wave+int64 compute shaders found in D3DMetal's cache. "
                 "Either the game has not been launched yet, or the shader no longer needs this fix.")


if __name__ == "__main__":
    main()
