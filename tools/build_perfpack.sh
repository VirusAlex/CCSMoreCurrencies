#!/bin/sh
# Build NewCurrencyCore_PerfPackInit_P (.pak stub + .utoc/.ucas): the game's BP_MoneyPack and BP_MoneyStack with the
# performance patches of StoryBuilder, applied to the stock assets one after the other:
#   BP_MoneyPack: perf-pack-init (one appearance update per initialization), perf-pack-batch (appearance updates
#     merged while a save loads; 2026-11-21), perf-pack-wet (the idle wet-money effect WetFX hidden while it is
#     switched off; 2026-11-22).
#   BP_MoneyStack: perf-stack-wet (2026-11-23).
# The stock assets are extracted from the game's own containers with retoc to-legacy -f (build/perfpack/stock-20261123
# for the build of 2026-08-26; tools/after_update.py extracts them from a new build). From that stock the chain gives
# byte for byte the container deployed on 2026-11-23 (checked 2026-11-24 against build/perfpack/legacy-production-20261121,
# the former intermediate source, and against the installed container). StoryBuilder refuses a Blueprint whose code
# differs from the one each patch was made for.
# Never convert the deployed container back to legacy and patch that: the zen -> legacy -> zen round trip of retoc lost
# the WetFX component's Niagara system (Asset None) and the pallet batching of CCSPerfFix stopped working.
# Usage: sh tools/build_perfpack.sh   (writes a fresh build/perfpack/run-<time>, then copies the container to build/zen)
#   STOCK=<dir>: the stock assets from there; OUT=<dir>: the container there instead of build/zen.
set -e
. "$(dirname "$0")/env.sh"
SB="$P/tools/StoryBuilder/bin/Release/net10.0/StoryBuilder.exe"
U="$USMAP"
B="$P/build"
NAME="NewCurrencyCore_PerfPackInit_P"
REL="CashCleanerSimulator/Content/Core/Objects/BP_MoneyPack.uasset"
STACK="CashCleanerSimulator/Content/Core/Objects/BP_MoneyStack.uasset"
STOCK="${STOCK:-$B/stock-current}"
OUT="${OUT:-$B/zen}"
tool "$DOTNET" build "$P/tools/StoryBuilder/StoryBuilder.csproj" -c Release | tail -2
RUN="$B/perfpack/run-$(date +%Y%m%d-%H%M%S)"
tool "$SB" perf-pack-init "$STOCK/$REL" "$U" "$RUN/init/$REL"
tool "$SB" perf-pack-batch "$RUN/init/$REL" "$U" "$RUN/batch/$REL"
tool "$SB" perf-pack-wet "$RUN/batch/$REL" "$U" "$RUN/legacy/$REL"
tool "$SB" perf-stack-wet "$STOCK/$STACK" "$U" "$RUN/legacy/$STACK"
mkdir -p "$RUN/zen" "$B/empty" "$OUT"
tool "$T/retoc/retoc.exe" to-zen --version UE5_4 "$RUN/legacy" "$RUN/zen/$NAME.utoc" | tail -1
tool "$T/repak/repak.exe" pack --version V11 --mount-point ../../../ -q "$B/empty" "$RUN/zen/$NAME.pak"
tool "$T/retoc/retoc.exe" verify "$RUN/zen/$NAME.utoc" | tail -1
cp "$RUN/zen"/$NAME.* "$OUT/"
echo "money pack container: $(ls -1 "$OUT"/$NAME.pak "$OUT"/$NAME.ucas "$OUT"/$NAME.utoc | tr '\n' ' ')"
