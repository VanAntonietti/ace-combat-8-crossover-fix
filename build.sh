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
[[ -f $RES/libmetalirconverter.dylib ]] || die "D3DMetal's shader converter not found inside ${CROSSOVER:-/Applications/CrossOver.app} (set CROSSOVER=/path/to/CrossOver.app)"
[[ -f $RES/libdxcompiler.dylib ]] || die "D3DMetal's libdxcompiler.dylib not found inside CrossOver"
for t in clang++ python3 codesign install_name_tool; do command -v $t >/dev/null || die "$t is missing (install Xcode Command Line Tools: xcode-select --install)"; done
mkdir -p $B

print "== 1/5 building native DXIL tool (uses CrossOver's libdxcompiler.dylib)"
clang++ -arch x86_64 -std=c++17 -O2 -mmacosx-version-min=11.0 -w $HERE/src/dxiltool.cpp -o $B/dxiltool

print "== 2/5 locating TraceTilesClassifyCS in D3DMetal's cache"
python3 $HERE/tools/extract_shader.py $B
matches=("${(@f)$($B/dxiltool scan "$RES/libdxcompiler.dylib" "$B/candidates")}")
matches=(${matches:#})
(( ${#matches} >= 1 )) || die "TraceTilesClassifyCS (with 64-bit wave op / FP64) was not found in D3DMetal's cache; the game or CrossOver may have fixed it."
(( ${#matches} == 1 )) || die "multiple matching shaders found (${matches[*]}); this build only knows how to patch one."
cp "${matches[1]}" $B/original.dxbc
print "found: ${matches[1]:t}"

print "== 3/5 patching DXIL IR (64-bit wave op / FP64 -> 32-bit) and reassembling"
rm -f $B/original.ll $B/fixed.ll $B/fixed.dxbc
$B/dxiltool dis "$RES/libdxcompiler.dylib" $B/original.dxbc $B/original.ll
python3 $HERE/tools/patch_shader.py ir $B/original.ll $B/fixed.ll
$B/dxiltool asm "$RES/libdxcompiler.dylib" $B/fixed.ll $B/fixed.dxbc
python3 $HERE/tools/patch_shader.py headers $B/original.dxbc $B/fixed.dxbc $B

print "== 4/5 building the shim"
# Is the converter inside CrossOver the stock one, or our shim from an earlier install?
# Look only at the libraries it links (otool's first line is the file's own path).
links_real() { otool -L "$1" 2>/dev/null | tail -n +2 | grep -q libmetalirconverter_real }
rm -f $B/libmetalirconverter_real.dylib $B/libmetalirconverter.dylib
if links_real $RES/libmetalirconverter.dylib; then
  # The shim is already installed; take the pristine converter that install.sh kept beside it.
  [[ -f $RES/libmetalirconverter_real.dylib ]] || die "shim installed but real converter missing; run ./install.sh uninstall first"
  cp $RES/libmetalirconverter_real.dylib $B/libmetalirconverter_real.dylib
else
  cp $RES/libmetalirconverter.dylib $B/libmetalirconverter_real.dylib
  install_name_tool -id @rpath/libmetalirconverter_real.dylib $B/libmetalirconverter_real.dylib 2>/dev/null
  codesign -f -s - $B/libmetalirconverter_real.dylib 2>/dev/null
fi
clang++ -arch x86_64 -std=c++17 -O2 -mmacosx-version-min=11.0 -w -dynamiclib -I$B $HERE/src/shim.cpp \
  -o $B/libmetalirconverter.dylib -install_name @rpath/libmetalirconverter.dylib \
  -compatibility_version 0 -current_version 0 \
  -Wl,-reexport_library,$B/libmetalirconverter_real.dylib -Wl,-rpath,@loader_path
codesign -f -s - $B/libmetalirconverter.dylib 2>/dev/null

print "== 5/5 testing against Apple's converter"
clang++ -arch x86_64 -std=c++17 -O1 -mmacosx-version-min=13.0 -w $HERE/src/shimtest.cpp -o $B/shimtest \
  -L$B -lmetalirconverter -Wl,-rpath,@loader_path
$B/shimtest $B/original.dxbc $B/libmetalirconverter_real.dylib || die "the shim did not make the shader compile"

print "\nBuild OK. Quit the game and Steam, then run: ./install.sh install"
