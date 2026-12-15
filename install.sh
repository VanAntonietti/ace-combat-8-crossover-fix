#!/bin/zsh
# Installs / removes the shim inside CrossOver's D3DMetal. Quit the game first.
#   ./install.sh install | uninstall | status
HERE=${0:A:h}
CX=${CROSSOVER:-/Applications/CrossOver.app}/Contents/SharedSupport/CrossOver
RES=$CX/lib64/apple_gptk/external/D3DMetal.framework/Versions/A/Resources
BK=$HERE/build/libmetalirconverter.dylib.stock

# otool's first line is the file's own path; only the linked libraries below it matter.
is_shim() { otool -L "$RES/libmetalirconverter.dylib" 2>/dev/null | tail -n +2 | grep -q libmetalirconverter_real }
running() { pgrep -f 'AceCombat8.exe' >/dev/null }

case "${1:-status}" in
  install)
    [[ -f $HERE/build/libmetalirconverter.dylib && -f $HERE/build/libmetalirconverter_real.dylib ]] || { print -u2 "Run ./build.sh first."; exit 1 }
    running && { print -u2 "The game is running. Quit it first."; exit 1 }
    mkdir -p "${BK:h}"
    if ! is_shim; then cp -p "$RES/libmetalirconverter.dylib" "$BK" || exit 1; fi
    # Remove targets before copying so Rosetta gets fresh inodes instead of stale AOT signatures.
    rm -f "$RES/libmetalirconverter_real.dylib" "$RES/libmetalirconverter.dylib" &&
    cp "$HERE/build/libmetalirconverter_real.dylib" "$RES/libmetalirconverter_real.dylib" &&
    cp "$HERE/build/libmetalirconverter.dylib" "$RES/libmetalirconverter.dylib" &&
    print "Installed. Start the game; ~/Library/Logs/ac8-d3dmetal-shim.log should gain a 'substituted' line." ;;
  uninstall)
    is_shim || { print "Not installed."; exit 0 }
    running && { print -u2 "The game is running. Quit it first."; exit 1 }
    if [[ ! -f $BK && -f $RES/libmetalirconverter_real.dylib ]]; then
      mkdir -p "${BK:h}"
      cp -p "$RES/libmetalirconverter_real.dylib" "$BK" &&
      install_name_tool -id @rpath/libmetalirconverter.dylib "$BK" 2>/dev/null &&
      codesign -f -s - "$BK" 2>/dev/null || { rm -f "$BK"; exit 1 }
    fi
    [[ -f $BK ]] || { print -u2 "Stock converter backup missing ($BK). Reinstall CrossOver to restore it."; exit 1 }
    rm -f "$RES/libmetalirconverter.dylib" "$RES/libmetalirconverter_real.dylib" &&
    cp -p "$BK" "$RES/libmetalirconverter.dylib" &&
    print "Stock converter restored." ;;
  status)
    is_shim && print "Shim installed." || print "Stock converter (shim not installed)." ;;
  *) print -u2 "usage: $0 install|uninstall|status"; exit 1 ;;
esac
