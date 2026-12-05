# ACE COMBAT 8 on Mac (CrossOver): black screen fix

Unofficial workaround for **ACE COMBAT 8: WINGS OF THEVE** hanging on a black screen at startup
(build 26581806+) or rendering a black 3D world in missions and cutscenes (build 25201480) when run
through CrossOver / D3DMetal on Apple silicon.

| Before | After |
|---|---|
| ![black mission](docs/img/before-mission.jpg) | ![sky and canopy](docs/img/after-sky-canopy.jpg) |

## Status

Works on the one setup it was built on. Please report results for others in the issues.

| | Tested |
|---|---|
| Mac | M5 Pro, macOS 27.0 |
| CrossOver | 26.3 (D3DMetal 3.0) |
| Game | Steam builds 25201480 and 26581806 |

Known issue: one freeze followed by the game's "unexpected error (Error 01)" was seen once during
earlier testing, when focus was switched to another app in the middle of a cutscene. It has not
come back in normal play. Error 01 is also reported by Windows players, so it may be unrelated to
this fix.

## What is wrong

The game's custom sky/cloud renderer has one compute shader, `TraceTilesClassifyCS`, that breaks
Apple's Metal shader converter inside D3DMetal:

- **Build 26581806+ (full black screen hang at startup):** The update fixed the earlier `0.3`
  double literal to `0.3f` (and stripped embedded HLSL source), but left `WaveActiveSum(1)` as a
  64-bit integer (`dx.op.waveActiveOp.i64`). Apple's converter now gets past the FP64 check and
  aborts with `Fatal: Unsupported 64bit wave op` (`SIGABRT`). Wine's exception unwinder faults
  while unwinding through `libmetalirconverter.dylib` and spins at ~100% CPU, leaving the whole
  screen black.
- **Build 25201480 (black 3D scene, working menus):** `WaveActiveSum(1) * 0.3` pulled in 64-bit
  floating point, so Apple's converter rejected the shader with a soft error ("Unhandled FP64
  usage", error 19). Menus worked, while sky and sun/sky lighting stayed at zero.

Details and evidence: [docs/ANALYSIS.md](docs/ANALYSIS.md).

## What this does

`build.sh` finds `TraceTilesClassifyCS` in D3DMetal's cache on your Mac, disassembles its DXIL
LLVM IR using CrossOver's bundled `libdxcompiler.dylib`, patches the 64-bit wave op (and FP64 on
older builds) to 32-bit (`dx.op.waveActiveOp.i32` + `sitofp i32 -> float`), and reassembles it
natively. It then builds a small pass-through library that sits in front of Apple's converter and
swaps in the corrected shader when D3DMetal asks for that one. Every other shader is passed through
untouched.

- No game files are modified.
- No external downloads or Wine invocations are required during the build.
- This repository contains no game code, no Apple code and no Microsoft binaries. Everything is
  produced from your own installation.

## Requirements

- Apple silicon Mac with CrossOver installed in `/Applications`, and the game installed in a bottle
- Xcode Command Line Tools: `xcode-select --install`
- The game launched at least once (even if it hangs on a black screen), so D3DMetal has cached
  the shader bytecode

## Install

```sh
git clone https://github.com/VanAntonietti/ace-combat-8-crossover-fix.git
cd ace-combat-8-crossover-fix
./build.sh
# quit the game and Steam, then:
./install.sh install
```

The build ends with a self-test that must print (on build 26581806+):

```
original shader, Apple converter directly: CRASHED (signal 6)
original shader, through the shim:         compiled (code 0)
```

(On build 25201480, the first line prints `FAILED (code 19)` instead of `CRASHED (signal 6)`.)

Start the game. `~/Library/Logs/ac8-d3dmetal-shim.log` gets a
`substituted TraceTilesClassifyCS` line on each launch that used the fix.

## Uninstall

```sh
./install.sh uninstall
```

## Things to know

- **It modifies CrossOver.** Two files are placed in
  `CrossOver.app/.../D3DMetal.framework/Versions/A/Resources/`, and the stock converter is backed
  up in `build/`. While installed, `codesign --verify` on CrossOver.app fails. If macOS ever
  refuses to open CrossOver, run the uninstall, or reinstall CrossOver.
- **CrossOver updates remove it.** Run `./build.sh && ./install.sh install` again afterwards.
- **Game updates may break it.** If the developer changes that shader, the screen goes black
  again; launch the game once so D3DMetal caches the new bytecode, quit it, and rerun `./build.sh`
  and `./install.sh install`. If the build says `TraceTilesClassifyCS` was not found, the game or
  CrossOver has probably fixed the problem and you should uninstall.
- **It affects every D3DMetal game** in the sense that all shaders now pass through the shim, but
  it only acts on this one shader, matched by hash.
- **Use at your own risk.** Not affiliated with Bandai Namco, CodeWeavers, Apple or Microsoft.

## Optional: hide the "AMD graphics driver has known issues" popup

D3DMetal identifies itself as an AMD card with an old driver, and the game warns about it on every
launch. The game deletes a user `Engine.ini` at startup unless the file is locked:

```sh
CFG="$HOME/Library/Application Support/CrossOver/Bottles/Steam/drive_c/users/crossover/AppData/Local/BANDAI NAMCO Entertainment/ACE COMBAT 8/Saved/Config/Windows"
printf '[SystemSettings]\nr.WarnOfBadDrivers=0\n' > "$CFG/Engine.ini" && chflags uchg "$CFG/Engine.ini"
# undo:  chflags nouchg "$CFG/Engine.ini" && rm "$CFG/Engine.ini"
```

## Troubleshooting

- `error: shim installed but real converter missing` on a fresh CrossOver: this was a bug in
  `build.sh` (it always believed the fix was already installed). Fixed on 2026-10-01; run
  `git pull` and build again.
- `No D3DMetal shader cache for AceCombat8.exe found`: launch the game once, quit, rebuild.
- Still black after installing: check the log file above. No `substituted` line means the shader
  did not match; rebuild after launching the current game version once.
- To see D3DMetal's own shader errors:
  `/usr/bin/log show --last 10m --predicate 'senderImagePath CONTAINS[c] "D3DMetal"'`.
  About 28 `UnsupportedWaveSize` errors per launch are normal and harmless.

## License

MIT for the code in this repository. See [LICENSE](LICENSE).
