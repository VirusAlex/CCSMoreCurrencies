#!/bin/sh
# Build NewBanknotes-MoreCurrencies_P (.pak stub + .utoc/.ucas): the core's tables on top of New Banknotes (Nexus mod
# 154: USD 5, EUR 5, 10, 200; made with its 2.3.2).
# That mod replaces FL_InteractiveObject (its rows in GetDenominations), FL_Visual (its bill and pack materials) and
# BP_QuestGenerator (its ValidationRulesToDenomination), the assets the core's Denoms_P, Materials_P and PerfOrders_P
# replace too. Of several copies of a package the game takes the one in the container whose name comes first
# ("NewBanknotes_P" before "NewCurrencyCore_*", checked 2026-11-29), so with that mod the core adds its rows, currency
# symbols and materials from Lua on every call, and the order layout is the game's. This container has that mod's three
# assets with the core's changes on top (StoryBuilder denoms; materials with NC_OTHER_ROWS=1; perf-orders), and
# "NewBanknotes-" sorts before both. Only for players with New Banknotes: without it its rows have no tags (the core
# reports a lone compatibility container in its log).
# Usage: sh tools/build_nb_compat.sh <folder with that mod's NewBanknotes_P.utoc and .ucas>
# OUT=<dir>: the container there instead of build/zen.
set -e
. "$(dirname "$0")/env.sh"
GAMEPAKS="$GAME/Content/Paks"
B="$P/build"
OUT="${OUT:-$B/zen}"
NB="$1"
NAME="NewBanknotes-MoreCurrencies_P"
SB="$P/tools/StoryBuilder/bin/Release/net10.0/StoryBuilder.exe"
STOCK="$B/stock-current/CashCleanerSimulator/Content"
FLI="CashCleanerSimulator/Content/Core/Objects/System/FL_InteractiveObject"
FLV="CashCleanerSimulator/Content/Core/Objects/System/FL_Visual"
QG="CashCleanerSimulator/Content/Core/Quests/Generation/BP_QuestGenerator"
[ -f "$NB/NewBanknotes_P.utoc" ] && [ -f "$NB/NewBanknotes_P.ucas" ] || { echo "usage: sh tools/build_nb_compat.sh <folder with NewBanknotes_P.utoc/.ucas>"; exit 1; }
tool "$DOTNET" build "$P/tools/StoryBuilder/StoryBuilder.csproj" -c Release | tail -2
RUN="$B/nb-compat/run-$(date +%Y%m%d-%H%M%S)"
mkdir -p "$RUN/paks"
# that mod's copies of the three assets, read with the game's containers (hard links: nothing is copied or changed)
for f in global.utoc global.ucas CashCleanerSimulator-Windows.utoc CashCleanerSimulator-Windows.ucas CashCleanerSimulator-Windows.pak; do
    ln "$GAMEPAKS/$f" "$RUN/paks/$f"
done
cp "$NB/NewBanknotes_P.utoc" "$NB/NewBanknotes_P.ucas" "$RUN/paks/"
for a in FL_InteractiveObject FL_Visual BP_QuestGenerator; do
    tool "$T/retoc/retoc.exe" to-legacy --no-shaders --no-script-objects --version UE5_4 -f "$a.uasset" "$RUN/paks" "$RUN/nb" | tail -1
done
for rel in "$FLI" "$FLV" "$QG"; do
    [ -f "$RUN/nb/$rel.uexp" ] || { echo "$rel: not read from that mod's container"; exit 1; }
    if cmp -s "$RUN/nb/$rel.uexp" "$STOCK/${rel#CashCleanerSimulator/Content/}.uexp"; then
        echo "$rel: the game's own copy, not New Banknotes' (is it in $NB?)"; exit 1
    fi
done
# the bill table and currency symbols with the packs' rows after that mod's
mkdir -p "$RUN/denoms"
python -I "$P/tools/gen_denoms.py" "$P/currencies" "$RUN/denoms/denoms.json"
tool "$SB" denoms "$RUN/nb/$FLI.uasset" "$USMAP" "$RUN/legacy/$FLI.uasset" "$RUN/denoms/denoms.json"
# the material tables: the packs' materials (the assets of NewCurrencyCore_Materials_P) after that mod's rows
python "$P/tools/gen_materials.py" "$P/currencies" "$P/core/ue4ss/NewCurrencyCore/Scripts/vanilla.lua" "$RUN/materials"
TPL="$RUN/tpl/CashCleanerSimulator/Content"
for f in Art/Money/Euro/T_moneyEURO50 Art/Money/MI_MoneyBill_EUR50 Art/Money/MI_MoneyPack_EUR50; do
    mkdir -p "$TPL/$(dirname "$f")"
    cp "$STOCK/$f".u* "$TPL/$(dirname "$f")/"
done
mkdir -p "$TPL/Core/Objects/System" "$RUN/legacy/$(dirname "$FLV")"
cp "$RUN/nb/$FLV".u* "$TPL/Core/Objects/System/"
NC_OTHER_ROWS=1 tool "$SB" materials "$RUN/materials/spec.json" "$USMAP" "$TPL" "$RUN/materials-out/CashCleanerSimulator/Content"
cp "$RUN/materials-out/$FLV".u* "$RUN/legacy/$(dirname "$FLV")/"
# the order layout of the quest generator
tool "$SB" perf-orders "$RUN/nb/$QG.uasset" "$USMAP" "$RUN/legacy/$QG.uasset"
mkdir -p "$RUN/zen" "$B/empty" "$OUT"
tool "$T/retoc/retoc.exe" to-zen --version UE5_4 "$RUN/legacy" "$RUN/zen/$NAME.utoc" | tail -1
tool "$T/repak/repak.exe" pack --version V11 --mount-point ../../../ -q "$B/empty" "$RUN/zen/$NAME.pak"
tool "$T/retoc/retoc.exe" verify "$RUN/zen/$NAME.utoc" | tail -1
cp "$RUN/zen"/$NAME.* "$OUT/"
# what the container was made from, for the core (Scripts/nb_compat.lua in the archive NewBanknotesCompat): the FNV-1a
# 64 of that mod's .utoc (it holds the hashes of all its chunks, so any change of the mod changes it; the core compares
# it with the installed one, TABLE.place) and its version (NB_VERSION=..., as its README gives it)
python -I - "$NB/NewBanknotes_P.utoc" "${NB_VERSION:-unknown}" "$OUT/nb_compat.lua" <<'PY'
import sys, datetime
utoc, version, out = sys.argv[1:4]
h = 0xcbf29ce484222325
for b in open(utoc, 'rb').read():
    h = ((h ^ b) * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
with open(out, 'w', encoding='utf-8', newline='\n') as f:
    f.write('-- written by NewCurrency tools/build_nb_compat.sh: the New Banknotes the container NewBanknotes-MoreCurrencies_P\n'
            '-- was made from (the FNV-1a 64 of its NewBanknotes_P.utoc)\n'
            f"return {{newBanknotes = '{version}', utocHash = '{h:016x}', made = '{datetime.date.today()}'}}\n")
print(open(out, encoding='utf-8').read().strip().splitlines()[-1])
PY
echo "New Banknotes compatibility container: $(ls -1 "$OUT"/$NAME.* | tr '\n' ' ')"
