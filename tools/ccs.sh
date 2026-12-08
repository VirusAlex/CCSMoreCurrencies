#!/bin/sh
# Wrapper: runs CcsTexExport with the game paths filled in (tools/env.sh: GAME, TOOLS, USMAP, LAUNCHER).
# Usage: tools/ccs.sh <mode> <regex|path> [outDir|nameRegex|outFile]
. "$(dirname "$0")/env.sh"
EXE="$P/tools/CcsTexExport/bin/Release/net10.0/CcsTexExport.exe"
PAKS="$GAME/Content/Paks"
mode="$1"; shift
tool "$EXE" "$mode" "$PAKS" "$USMAP" "$T/retoc/oo2core_9_win64.dll" "$@"
