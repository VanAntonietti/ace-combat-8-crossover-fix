#!/bin/zsh
# Builds the ACE COMBAT 8 shader-converter shim from your own installed files.
# Nothing from the game, Apple or Microsoft is shipped in this repository.
# Uses CrossOver's bundled libdxcompiler.dylib natively (no downloads, no Wine needed).
#
#   ./build.sh
set -e
HERE=${0:A:h}
B=$HERE/build
CX=${CROSSOVER:-/Applications/CrossOver.app}/Contents/SharedSupport/CrossOver
RES=$CX/lib64/apple_gptk/external/D3DMetal.framework/Versions/A/Resources

die() { print -u2 -- "error: $*"; exit 1 }
# Look only at linked libraries (otool's first line is the file's own path).
links_real() { otool -L "$1" 2>/dev/null | tail -n +2 | grep -q libmetalirconverter_real }

[[ -f $RES/libmetalirconverter.dylib ]] || die "D3DMetal's shader converter not found inside ${CROSSOVER:-/Applications/CrossOver.app} (set CROSSOVER=/path/to/CrossOver.app)"
[[ -f $RES/libdxcompiler.dylib ]] || die "D3DMetal's libdxcompiler.dylib not found inside CrossOver"
for t in clang++ python3 codesign install_name_tool; do command -v $t >/dev/null || die "$t is missing (install Xcode Command Line Tools: xcode-select --install)"; done

was_installed=0
if links_real "$RES/libmetalirconverter.dylib"; then
  print "== Reverting previously installed shim in CrossOver"
  CROSSOVER=${CROSSOVER:-/Applications/CrossOver.app} "$HERE/install.sh" uninstall || die "could not revert previous shim (quit ACE COMBAT 8 first)"
  was_installed=1
fi

mkdir -p "$B"
# Clean outputs from previous builds (including legacy v1 artifacts), keeping libmetalirconverter.dylib.stock.
rm -rf "$B/candidates" "$B/dxc" "$B"/fp64_*.dxbc(N) "$B"/original*(N) "$B"/fixed*(N) \
       "$B/orig_ids.h" "$B/patches.h" "$B/dxc.log" "$B/dxiltool" "$B/shimtest" \
       "$B/libmetalirconverter.dylib" "$B/libmetalirconverter_real.dylib"

print "== 1/5 building native DXIL tool (uses CrossOver's libdxcompiler.dylib)"
clang++ -arch x86_64 -std=c++17 -O2 -mmacosx-version-min=11.0 -w "$HERE/src/dxiltool.cpp" -o "$B/dxiltool"

print "== 2/5 locating TraceTilesClassifyCS in D3DMetal's cache"
python3 "$HERE/tools/extract_shader.py" "$B" "$@"
matches=("${(@f)$("$B/dxiltool" scan "$RES/libdxcompiler.dylib" "$B/candidates")}")
matches=(${matches:#})
(( ${#matches} >= 1 )) || die "TraceTilesClassifyCS (with 64-bit wave op / FP64) was not found in D3DMetal's cache; the game or CrossOver may have fixed it."
print "found ${#matches} matching TraceTilesClassifyCS variant(s)"

print "== 3/5 patching DXIL IR (64-bit wave op / FP64 -> 32-bit) and reassembling"
orig_list=()
pair_args=()
for (( i = 1; i <= ${#matches}; i++ )); do
  src=${matches[i]}
  orig=$B/original_$i.dxbc
  orig_ll=$B/original_$i.ll
  fixed_ll=$B/fixed_$i.ll
  fixed=$B/fixed_$i.dxbc
  cp "$src" "$orig"
  print "  [$i/${#matches}] ${src:t}"
  "$B/dxiltool" dis "$RES/libdxcompiler.dylib" "$orig" "$orig_ll"
  python3 "$HERE/tools/patch_shader.py" ir "$orig_ll" "$fixed_ll" || \
    die "failed to patch ${src:t}; try clearing D3DMetal's cache: rm -r \"\$(getconf DARWIN_USER_CACHE_DIR)d3dm/AceCombat8.exe/shaders.cache\""
  "$B/dxiltool" asm "$RES/libdxcompiler.dylib" "$fixed_ll" "$fixed"
  orig_list+=("$orig")
  pair_args+=("$orig" "$fixed")
done
python3 "$HERE/tools/patch_shader.py" headers "$B" "${pair_args[@]}"

print "== 4/5 building the shim"
if links_real "$RES/libmetalirconverter.dylib"; then
  [[ -f $RES/libmetalirconverter_real.dylib ]] || die "shim installed but real converter missing; run ./install.sh uninstall first"
  cp "$RES/libmetalirconverter_real.dylib" "$B/libmetalirconverter_real.dylib"
else
  cp "$RES/libmetalirconverter.dylib" "$B/libmetalirconverter_real.dylib"
  install_name_tool -id @rpath/libmetalirconverter_real.dylib "$B/libmetalirconverter_real.dylib" 2>/dev/null
  codesign -f -s - "$B/libmetalirconverter_real.dylib" 2>/dev/null
fi
clang++ -arch x86_64 -std=c++17 -O2 -mmacosx-version-min=11.0 -w -dynamiclib -I"$B" "$HERE/src/shim.cpp" \
  -o "$B/libmetalirconverter.dylib" -install_name @rpath/libmetalirconverter.dylib \
  -compatibility_version 0 -current_version 0 \
  -Wl,-reexport_library,"$B/libmetalirconverter_real.dylib" -Wl,-rpath,@loader_path
codesign -f -s - "$B/libmetalirconverter.dylib" 2>/dev/null

print "== 5/5 testing against Apple's converter"
clang++ -arch x86_64 -std=c++17 -O1 -mmacosx-version-min=13.0 -w "$HERE/src/shimtest.cpp" -o "$B/shimtest" \
  -L"$B" -lmetalirconverter -Wl,-rpath,@loader_path
"$B/shimtest" "$B/libmetalirconverter_real.dylib" "${orig_list[@]}" || die "the shim did not make the shader compile"

if (( was_installed )); then
  print "\n== Reinstalling updated shim in CrossOver"
  CROSSOVER=${CROSSOVER:-/Applications/CrossOver.app} "$HERE/install.sh" install
else
  print "\nBuild OK. Quit the game and Steam, then run: ./install.sh install"
fi
