#!/bin/sh
# Build NewCurrencyCore_Denoms_P (.pak stub + .utoc/.ucas): the game's FL_InteractiveObject whose GetDenominations
# denomination and currency-symbol tables include all packs (tools/gen_denoms.py, StoryBuilder denoms).
# A matching NewCurrencyCore install removes the Lua hooks for GetDenominations and GetCurrencies.
# Usage: sh tools/build_denoms.sh
# TPL=<dir>: the game's asset from there (tools/after_update.py gives a fresh extract); OUT=<dir>: the container there
# instead of build/zen.
set -e
. "$(dirname "$0")/env.sh"
GAMEPAKS="$GAME/Content/Paks"
B="$P/build"
TPL="${TPL:-$B/stock-current}"
OUT="${OUT:-$B/zen}"
D="$B/denoms"
NAME="NewCurrencyCore_Denoms_P"
REL="CashCleanerSimulator/Content/Core/Objects/System/FL_InteractiveObject.uasset"
mkdir -p "$D"
python -I "$P/tools/gen_denoms.py" "$P/currencies" "$D/denoms.json"
tool "$DOTNET" build "$P/tools/StoryBuilder/StoryBuilder.csproj" -c Release
# the game's own asset (extracted once; StoryBuilder refuses a table that already has a pack's denomination)
[ -f "$TPL/$REL" ] || tool "$T/retoc/retoc.exe" to-legacy --no-shaders --no-script-objects --version UE5_4 -f "FL_InteractiveObject.uasset" "$GAMEPAKS" "$TPL" | tail -1
RUN="$D/run-$(date +%Y%m%d-%H%M%S)"
tool "$P/tools/StoryBuilder/bin/Release/net10.0/StoryBuilder.exe" denoms "$TPL/$REL" "$USMAP" "$RUN/legacy/$REL" "$D/denoms.json"
mkdir -p "$RUN/zen" "$B/empty" "$OUT"
tool "$T/retoc/retoc.exe" to-zen --version UE5_4 "$RUN/legacy" "$RUN/zen/$NAME.utoc" | tail -1
tool "$T/repak/repak.exe" pack --version V11 --mount-point ../../../ -q "$B/empty" "$RUN/zen/$NAME.pak"
tool "$T/retoc/retoc.exe" verify "$RUN/zen/$NAME.utoc" | tail -1
cp "$RUN/zen"/$NAME.* "$OUT/"
cp "$D/denoms.json" "$OUT/$NAME.json"
# the core reads where each pack's rows sit in this table (only for the pak in build/zen, the one build.sh installs)
[ "$OUT" = "$B/zen" ] && cp "$D/denoms_manifest.lua" "$P/core/ue4ss/NewCurrencyCore/Scripts/denoms_manifest.lua"
echo "denominations container: $(ls -1 "$OUT"/$NAME.* | tr '\n' ' ')"
