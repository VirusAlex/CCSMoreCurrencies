#!/bin/sh
# Build NewCurrencyCore_Materials_P (.pak stub + .utoc/.ucas): the packs' bill and pack materials as cooked assets.
#   textures   BC1 1024x1024 with 11 mip levels from the installed PNGs (tools/gen_materials.py, tools/fill_textures.py)
#   materials  children of the game's bill/pack materials of the base denomination (normal, fake, rare) with the
#              pack's textures and band colours, the same parameters NewCurrencyCore's Lua set on dynamic instances
#   FL_Visual  Get Desired Bill/Pack Material: the game's map literal becomes a switch with the packs' denominations
# A matching NewCurrencyCore install drops its Lua material hooks (build/zen/NewCurrencyCore_Materials_P.json is the
# manifest: the PNG versions the assets were made from; the core keeps its Lua materials when they differ).
# Usage: sh tools/build_materials.sh [Currencies dir]   (default: the game's installed NewCurrencyCore/Currencies)
# TPLROOT=<dir>: the game's assets from there (tools/after_update.py gives a fresh extract); OUT=<dir>: the
# container and its manifest there instead of build/zen (the core's materials_manifest.lua is then left alone).
set -e
. "$(dirname "$0")/env.sh"
GAMEPAKS="$GAME/Content/Paks"
CUR="${1:-$GAME/Binaries/Win64/ue4ss/Mods/NewCurrencyCore/Currencies}"
B="$P/build"
TPLROOT="${TPLROOT:-$B/stock-current}"
TPL="$TPLROOT/CashCleanerSimulator/Content"
OUT="${OUT:-$B/zen}"
M="$B/materials"
NAME="NewCurrencyCore_Materials_P"
python "$P/tools/gen_materials.py" "$CUR" "$P/core/ue4ss/NewCurrencyCore/Scripts/vanilla.lua" "$M"
tool "$DOTNET" build "$P/tools/StoryBuilder/StoryBuilder.csproj" -c Release | tail -2
# the game's own assets (extracted once)
for f in Art/Money/Euro/T_moneyEURO50 Art/Money/MI_MoneyBill_EUR50 Art/Money/MI_MoneyPack_EUR50 Core/Objects/System/FL_Visual; do
    [ -f "$TPL/$f.uasset" ] || tool "$T/retoc/retoc.exe" to-legacy --no-shaders --no-script-objects --version UE5_4 -f "$f.uasset" "$GAMEPAKS" "$TPLROOT" | tail -1
done
RUN="$M/run-$(date +%Y%m%d-%H%M%S)"
tool "$P/tools/StoryBuilder/bin/Release/net10.0/StoryBuilder.exe" materials "$M/spec.json" "$USMAP" "$TPL" "$RUN/legacy/CashCleanerSimulator/Content"
python "$P/tools/fill_textures.py" "$M/spec.json" "$RUN/legacy/CashCleanerSimulator/Content" "$TPL/Art/Money/Euro/T_moneyEURO50.uexp"
mkdir -p "$RUN/zen" "$B/empty" "$OUT"
tool "$T/retoc/retoc.exe" to-zen --version UE5_4 "$RUN/legacy" "$RUN/zen/$NAME.utoc" | tail -1
tool "$T/repak/repak.exe" pack --version V11 --mount-point ../../../ -q "$B/empty" "$RUN/zen/$NAME.pak"
tool "$T/retoc/retoc.exe" verify "$RUN/zen/$NAME.utoc" | tail -1
cp "$RUN/zen"/$NAME.* "$OUT/"
cp "$M/manifest.json" "$OUT/$NAME.json"
[ "$OUT" = "$B/zen" ] && cp "$M/materials_manifest.lua" "$P/core/ue4ss/NewCurrencyCore/Scripts/materials_manifest.lua"
echo "materials container: $(ls -1 "$OUT"/$NAME.* | tr '\n' ' ')"
