#!/usr/bin/env python3
"""Patch TraceTilesClassifyCS DXIL LLVM IR to remove 64-bit wave ops (and FP64 on older builds),
and emit the shim's C headers.

usage:
  patch_shader.py ir <in.ll> <out.ll>                                      patch DXIL LLVM IR
  patch_shader.py headers <out_dir> <orig.dxbc> <fixed.dxbc> [...]         write patches.h
"""
import os, re, struct, sys

ENTRY = "TraceTilesClassifyCS"
DOUBLES = 0x1
DOUBLE_EXT = 0x20
INT64_OPS = 0x8000
# Shader flags in the !dx.entryPoints property list (DXIL ShaderFlags bit order), which differ from
# the SFI0 container bits above: bit 2 = EnableDoublePrecision, bit 6 = EnableDoubleExtensions.
IR_DOUBLES = 0x4
IR_DOUBLE_EXT = 0x40
IR_INT64_OPS = 0x100000


def patch_ir(in_path, out_path):
    ll = open(in_path, encoding="latin-1").read()
    if ("define void @%s()" % ENTRY) not in ll:
        sys.exit("Target shader is not %s; the game has changed and this fix does not apply as-is." % ENTRY)

    # Value names are numbered (%89) in stripped shaders, but named (%WaveActiveOp1610) in shaders
    # that still carry debug info, whose lines also end in ", !dbg !N ; comment".
    V = r"%[-\w.$]+"
    TAIL = r"([^\n]*)"
    m = re.search(
        rf"^(  ({V}) = )call i64 @dx\.op\.waveActiveOp\.i64\(i32 119, i64 1, i8 0, i8 0\){TAIL}$",
        ll,
        re.M,
    )
    if not m:
        sys.exit("Expected 'call i64 @dx.op.waveActiveOp.i64(i32 119, i64 1, i8 0, i8 0)' in %s; "
                 "the shader has changed or is already fixed." % ENTRY)

    reg = re.escape(m.group(2))
    ll = ll[:m.start()] + "%scall i32 @dx.op.waveActiveOp.i32(i32 119, i32 1, i8 0, i8 0)%s" % (m.group(1), m.group(3)) + ll[m.end():]

    # Case 1 (build 26581806+): sitofp i64 %reg to float
    m_f32 = re.search(rf"^(  {V} = )sitofp i64 {reg} to float{TAIL}$", ll, re.M)
    # Case 2 (builds 25201480, 26002268): sitofp i64 %reg to double -> fmul double 0.3 -> fptrunc double to float
    m_f64 = re.search(
        rf"^(  ({V}) = )sitofp i64 {reg} to double{TAIL}\n"
        rf"(  ({V}) = )fmul[^\n]* double \2, [^,\n]+{TAIL}\n"
        rf"(  {V} = )fptrunc double \5 to float{TAIL}$",
        ll,
        re.M,
    )

    clear_ir_flags = 0
    if m_f32:
        mode = "64-bit wave op -> 32-bit"
        ll = ll[:m_f32.start()] + "%ssitofp i32 %s to float%s" % (m_f32.group(1), m.group(2), m_f32.group(2)) + ll[m_f32.end():]
        clear_ir_flags = IR_INT64_OPS
    elif m_f64:
        mode = "FP64 + 64-bit wave op -> float32 + 32-bit"
        rep = (
            "%ssitofp i32 %s to float%s\n"
            "%sfmul fast float %s, 0x3FD3333340000000%s\n"
            "%sfadd fast float %s, 0.000000e+00%s"
            % (m_f64.group(1), m.group(2), m_f64.group(3),
               m_f64.group(4), m_f64.group(2), m_f64.group(6),
               m_f64.group(7), m_f64.group(5), m_f64.group(8))
        )
        ll = ll[:m_f64.start()] + rep + ll[m_f64.end():]
        clear_ir_flags = IR_DOUBLES | IR_DOUBLE_EXT | IR_INT64_OPS
    else:
        sys.exit("Unexpected use of %%%s after waveActiveOp.i64 in %s." % (reg, ENTRY))

    # Update function declarations: replace i64 waveActiveOp decl with i32 (or drop if i32 already declared).
    if "@dx.op.waveActiveOp.i32(" in ll.split("define void @%s()" % ENTRY)[0] or "declare i32 @dx.op.waveActiveOp.i32(" in ll:
        ll = re.sub(r"(?:; Function Attrs:[^\n]*\n)?declare i64 @dx\.op\.waveActiveOp\.i64\([^\n]*\n", "", ll)
    else:
        ll = re.sub(
            r"declare i64 @dx\.op\.waveActiveOp\.i64\(i32, i64, i8, i8\)",
            "declare i32 @dx.op.waveActiveOp.i32(i32, i32, i8, i8)",
            ll,
        )

    # Clear shader feature flags in !dx.entryPoints property list if no other i64/double remains.
    body = ll.split("define void @%s()" % ENTRY, 1)[1].split("\n}\n", 1)[0]
    if "@dx.op.waveActiveOp.i64" in body:
        sys.exit("Patched shader still references dx.op.waveActiveOp.i64; refusing to continue.")
    if re.search(r"\bdouble\b", body):
        sys.exit("Patched shader still uses double-precision float; refusing to continue.")
    if re.search(r"\bi64\b", body):
        clear_ir_flags &= ~IR_INT64_OPS

    if clear_ir_flags:
        ep = re.search(r"^!(\d+) = !\{void \(\)\* @%s, !\"%s\", [^,]+, !\d+, !(\d+)\}" % (ENTRY, ENTRY), ll, re.M)
        if ep:
            props_id = ep.group(2)
            pm = re.search(r"^(!%s = !\{i32 0, i64 )(\d+)(,.*\})$" % props_id, ll, re.M)
            if pm:
                old_flags = int(pm.group(2))
                new_flags = old_flags & ~clear_ir_flags
                ll = ll[:pm.start()] + "%s%d%s" % (pm.group(1), new_flags, pm.group(3)) + ll[pm.end():]

    open(out_path, "w", encoding="latin-1").write(ll)
    print("patched IR written: %s (%s)" % (out_path, mode))


def hash_part(b):
    nparts = struct.unpack_from("<I", b, 28)[0]
    for k in range(nparts):
        o = struct.unpack_from("<I", b, 32 + 4 * k)[0]
        if b[o:o + 4] == b"HASH":
            return b[o + 12:o + 28]
    return bytes(16)


def sfi0(b):
    nparts = struct.unpack_from("<I", b, 28)[0]
    for k in range(nparts):
        o = struct.unpack_from("<I", b, 32 + 4 * k)[0]
        if b[o:o + 4] == b"SFI0":
            return struct.unpack_from("<Q", b, o + 8)[0]
    return 0


def carray(b):
    return ",".join("0x%02x" % x for x in b)


def headers(out_dir, pairs):
    blobs, rows = [], []
    for idx, (orig_path, fixed_path) in enumerate(pairs):
        o, f = open(orig_path, "rb").read(), open(fixed_path, "rb").read()
        if sfi0(f) & DOUBLES:
            sys.exit("The reassembled shader (%s) still uses FP64; refusing to continue." % fixed_path)
        odigest = o[4:20]
        has_digest = 1 if any(odigest) else 0
        hpart = hash_part(o)
        has_hash = 1 if any(hpart) else 0
        digest_hex = odigest.hex()
        blobs.append("static const unsigned char kFixedShader_%d[]={%s};\n" % (idx, carray(f)))
        rows.append(
            "  {{%s},{%s},%dUL,%d,%d,kFixedShader_%d,%dUL,\"%s\"}"
            % (carray(odigest), carray(hpart), len(o), has_digest, has_hash, idx, len(f), digest_hex)
        )
        print("patch %d: original %d bytes, digest %s (SFI0=0x%x); fixed %d bytes (SFI0=0x%x)"
              % (idx + 1, len(o), digest_hex, sfi0(o), len(f), sfi0(f)))
    with open(os.path.join(out_dir, "patches.h"), "w") as h:
        h.write("struct ShaderPatch {\n"
                "  unsigned char orig_digest[16];\n"
                "  unsigned char orig_hash[16];\n"
                "  unsigned long orig_size;\n"
                "  int has_digest;\n"
                "  int has_hash;\n"
                "  const unsigned char* fixed_data;\n"
                "  unsigned long fixed_size;\n"
                "  const char* digest_hex;\n"
                "};\n")
        for b in blobs:
            h.write(b)
        h.write("static const ShaderPatch kPatches[] = {\n%s\n};\n" % ",\n".join(rows))
        h.write("static const unsigned long kPatchCount = %dUL;\n" % len(rows))


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "ir":
        patch_ir(sys.argv[2], sys.argv[3])
    elif len(sys.argv) >= 5 and sys.argv[1] == "headers" and (len(sys.argv) - 3) % 2 == 0:
        args = sys.argv[3:]
        headers(sys.argv[2], [(args[i], args[i + 1]) for i in range(0, len(args), 2)])
    else:
        sys.exit(__doc__)
