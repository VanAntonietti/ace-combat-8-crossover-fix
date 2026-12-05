# Analysis: black screen in ACE COMBAT 8 under D3DMetal

## Summary

Both the launch black-world bug (build `25201480`) and the post-update full black-screen hang
(build `26581806`) come from the exact same compute shader in the game's custom "Cloudly"
sky/cloud renderer: **`TraceTilesClassifyCS`**.

- **Build `25201480`:** `WaveActiveSum(1) * 0.3` produced both a 64-bit wave op and 64-bit
  floating point. Apple's Metal shader converter rejected it early with a soft error
  (`error:19, Unhandled FP64 usage`), so menus worked while the 3D scene in missions and cutscenes
  stayed black.
- **Build `26581806`:** Bandai Namco changed `0.3` to `0.3f` (and stripped embedded `ILDB` HLSL
  source), removing FP64, **but left `WaveActiveSum(1)` as 64-bit (`dx.op.waveActiveOp.i64`)**.
  Without FP64, `libmetalirconverter.dylib` proceeds past validation and hits a hard abort:
  `metal-shaderconverter: [callSIMDOp:6647] Fatal: Unsupported 64bit wave op`. Wine catches
  `SIGABRT` (`EXCEPTION_WINE_ASSERTION`), faults (`EXCEPTION_ACCESS_VIOLATION`) while unwinding
  through `libmetalirconverter.dylib`, and spins forever at ~100% CPU, leaving the entire screen
  black at startup.

## Environment
- Game: ACE COMBAT 8: WINGS OF THEVE, Steam app 2288340, builds `25201480` and `26581806`
- Engine: Unreal Engine 5.4.3 (customized), DirectX 12 only, Shader Model 6.6
- CrossOver 26.3.0.39832, D3DMetal 3.0, MSync on
- Apple M5 Pro (20-core GPU), 64 GB, macOS 27.0

## Evidence (build 26581806)

macOS unified log during startup PSO precompilation:

    [D3DMetal:] Unsupported 64bit wave op   (Fault -> abort())

Wine SEH trace (`--debugmsg +seh`) at the same instant:

    trace:seh:dispatch_exception code=80000101 (EXCEPTION_WINE_ASSERTION) flags=1 addr=00007FF8103A37F6
    trace:unwind:libunwind_virtual_unwind ip 0x2150397ca  (inside libmetalirconverter.dylib)
    trace:seh:dispatch_exception code=c0000005 (EXCEPTION_ACCESS_VIOLATION) flags=1 addr=00006FFFFFFA35F8
    ... (repeats indefinitely at 100% CPU; GameThread / RenderThread / RHIThread stay blocked)

Disassembling the offending 6,956-byte compute shader (`d069df4f216f7516f71a800abd4a0b1a`,
`SFI0 = 0xC000`, `HASH = d78ad599fbe1cd797b98969f515443f2`, `ILDB` stripped) from D3DMetal's
bytecode cache shows:

```llvm
define void @TraceTilesClassifyCS() {
  ...
  %88 = call float @dx.op.waveActiveOp.f32(i32 119, float %87, i8 0, i8 0)
  %89 = call i64 @dx.op.waveActiveOp.i64(i32 119, i64 1, i8 0, i8 0)
  %90 = sitofp i64 %89 to float
  %91 = fmul fast float %90, 0x3FD3333340000000
  %92 = fcmp fast ogt float %88, %91
```

Feeding this DXBC directly to `libmetalirconverter.dylib` reproduces the abort offline:

    metal-shaderconverter: [callSIMDOp:6647] Fatal: Unsupported 64bit wave op
    Abort trap: 6

## Evidence (build 25201480)

macOS unified log, once per game launch, during startup shader precompilation:

    [MetalIRConverter:] FP64Usage : Unhandled FP64 usage
    [D3DMetal:] Failed to compile stage Compute - error:19, <private>

Query: `/usr/bin/log show --last 10m --predicate 'senderImagePath CONTAINS[c] "D3DMetal"'`

In build `25201480`, the shader had `SFI0 = 0xC021` and embedded HLSL (`ILDB` part):

    bLowResTile = (WaveActiveSum(near_tile || no_clouds_tile) > WaveActiveSum(1) * 0.3) && ...

Also logged on every launch, believed harmless (unused alternate variants of stock UE shaders):

    28x [MetalIRConverter:] UnsupportedWaveSize : Wave size is not supported. Must be 32.
    28x [D3DMetal:] Failed to compile stage Compute - error:6
     5x [MetalIRConverter:] Compute quad ops in SM6.6 are only supported for 1D threadgroup size

## Root cause and verified workaround

Because build `26581806` strips `ILDB` embedded HLSL source, `build.sh` patches the DXIL LLVM IR
directly using CrossOver's bundled `libdxcompiler.dylib` (`IDxcCompiler::Disassemble` and
`IDxcAssembler::AssembleToContainer`):

- Replaces `call i64 @dx.op.waveActiveOp.i64(i32 119, i64 1, i8 0, i8 0)` with
  `call i32 @dx.op.waveActiveOp.i32(i32 119, i32 1, i8 0, i8 0)` and `sitofp i64` with `sitofp i32`
  (and on build `25201480`, also replaces the `double` multiply + `fptrunc` with `float`).
- Clears the `Int64Ops` (and `Doubles` if present) metadata flags on `TraceTilesClassifyCS`.
- Substitutes the reassembled DXBC container at `IRObjectCreateFromDXIL`.

With the shim installed, `TraceTilesClassifyCS` compiles cleanly (`err=0`), the startup hang is
gone, and all threads and rendering run normally.

## What would fix it properly
- Developer: change `WaveActiveSum(1)` to `WaveActiveSum(1u)` in `TraceTilesClassifyCS`.
- Apple / CodeWeavers: support 64-bit wave ops in `libmetalirconverter.dylib` (or return a normal
  compile error instead of calling `abort()`).
