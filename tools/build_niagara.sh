#!/bin/sh
# Rebuild NewCurrencyCore_Niagara_P (.pak stub + .utoc/.ucas): the game's money heap effects with spare mesh
# renderers (RendererVisibility 14, 15, ...) for the denominations of the currency packs (NewCurrencyCore gives
# each its material at runtime; denominations without a renderer are drawn as similar vanilla bills).
# Every renderer costs frame time on every heap whose system has it, used or not. So heaps of bills and of packs
# (many in a world) keep the game's systems in the files and get, at runtime, a copy from a pool instead
# (mode pool): <System>_NCP<size>n<nn>, copies with <size> empty slots (renderers cloned from the EUR 50 one, none
# of the game's), to which the core gives the denominations and materials of a heap (the game's money too), so a
# heap pays only for the denominations it has; <System>_NCAll (the game's renderers and all of ours) is the last
# resort, and <System>_NCAllS<k> (NCAll with k empty slots) the last resort of a heap with notes of other mods. Mode variants (<System>_NC<CODE>: the game's renderers plus one pack's) is the earlier way. The dryer
# (one or two in a world) is replaced with all renderers, and copies of it with 16, 32, 64 or 128 empty slots
# (<System>_NCS<k>, mode fullspare) draw the notes of Currency Framework when the core hosts them (foreign.lua).
# Re-run after a game update. Usage: sh tools/build_niagara.sh
#
# 1. retoc to-legacy the three Niagara systems; AssetSurgery add-renderers clones the EUR 50 renderer.
# 2. The package store entry of each system must list its shader maps. retoc only fills them in when
#    the shader library is part of the input, so the game's shader libraries are extracted once
#    (build/shader-cache) and given to to-zen with an asset info file reduced to our three systems.
# 3. That container carries a copy of the whole shader library; it is unpacked into raw chunks and
#    repacked with only the three packages and the container header (the game already has the code).
# Every run works in its own build/run-<time> folder (retoc unpack-raw does not replace old chunks).
set -e
. "$(dirname "$0")/env.sh"
PAKS="$GAME/Content/Paks"
RETOC="$T/retoc/retoc.exe"
SURGERY="$P/tools/AssetSurgery/bin/Release/net10.0/AssetSurgery.exe"
B="$P/build"
RUN="$B/run-$(date +%Y%m%d-%H%M%S)"
# system=mode, mode: pool or variants (renamed copies, see above), full (the system itself with all new
# renderers), orphan (diagnostic: exports added, not referenced), unmodified (diagnostic: only passed through)
MODES="${MODES:-NS_MoneyPile=pool NS_MoneyPacksPile=pool NS_MoneyDryer=fullspare}"
# empty slots of the dryer copies (mode fullspare) for another currency mod's notes
SPARE="${SPARE:-16 32 64 128}"
# pool copies, size:count (a heap of the game's money has up to 4-5 denominations, mixed ones more)
POOL="${POOL:-1:12 2:12 4:12 8:10 16:6 32:3}"
# empty slots of the NCAll copies <System>_NCAllS<k> (mode pool) for the notes of other mods in a heap that gets no
# pool copy (core: NIAG.SPARE_ALL)
SPARE_ALL="${SPARE_ALL:-16 32 64}"
# emitters of a system's pool copies (mode pool) that keep no renderer, "<System>=<emitter>,..." each: the inside of a
# pile of bills (NS_MoneyPile=Insides) is hidden by the bills around it, its renderers cost frame time on every heap
# (Currency Framework 1.20 draws its bill piles without it). Measured 2026-12-15, 16 piles of 30 000 bills in view:
# 4 denominations a pile +1.24 ms a frame with it, +1.06 without; 65 denominations +10.66 ms with it, +4.37 without;
# no visible difference. BARE= (empty) keeps every emitter's renderers.
BARE="${BARE-NS_MoneyPile=Insides}"
bare_of() { for b in $BARE; do [ "${b%%=*}" = "$1" ] && echo "bare=${b#*=}"; done; return 0; }
# spare renderers: the denominations of all packs in currencies/ (tools/niagara_count.py) plus RESERVE (default 0).
# Every renderer costs frame time on every heap even with no particle of its own (measured 2026-11-17, hidden
# rendered game in the test save, heaps in view: 0 spare 37.0 FPS, 29 spare 32.2, 48 spare 26.5, 200 spare 10.2),
# so there is no reserve: tools/build.sh rebuilds this pak (about a minute) when the packs have more
# denominations than its renderers (OUT/NAME.count). COUNT=<n> in the environment overrides it (measurements).
RESERVE="${RESERVE:-0}"
COUNT="${COUNT:-$(( $(python -I "$P/tools/niagara_count.py" "$P") + RESERVE ))}"
OUT="${OUT:-$B/zen}"
# LEGACY=<dir>: the game's systems extracted there; SHADERS=<dir>: the shader libraries cached there
# (tools/after_update.py gives fresh folders for a new game build)
LEGACY="${LEGACY:-$B/legacy}"
SHADERS="${SHADERS:-$B/shader-cache}"
FIRST=14         # first free renderer index = number of vanilla denominations
TEMPLATE=5       # renderer cloned for the new ones (EUR 50); the core swaps its material at runtime
NAME=NewCurrencyCore_Niagara_P
LIB="CashCleanerSimulator/Content/ShaderArchive-CashCleanerSimulator"
INFO="CashCleanerSimulator/Content/ShaderAssetInfo-CashCleanerSimulator"
FX="CashCleanerSimulator/Content/Art/FX"

mkdir -p "$LEGACY" "$RUN/in/$FX" "$RUN/full" "$RUN/slim/chunks" "$OUT" "$B/empty"
echo "run folder: $RUN; modes: $MODES; spare renderers: $COUNT; into $OUT"

# 1. systems
SYSTEMS=""
for pair in $MODES; do
    s="${pair%%=*}"; mode="${pair#*=}"; SYSTEMS="$SYSTEMS $s"
    tool "$RETOC" to-legacy --no-shaders --no-script-objects --version UE5_4 -f "$s.uasset" "$PAKS" "$LEGACY" | tail -1
    case "$mode" in
        unmodified) cp "$LEGACY/$FX/$s.uasset" "$LEGACY/$FX/$s.uexp" "$RUN/in/$FX/"; echo "$s: unmodified";;
        orphan) tool "$SURGERY" add-renderers "$LEGACY/$FX/$s.uasset" "$USMAP" "$RUN/in/$FX/$s.uasset" $TEMPLATE $FIRST $COUNT orphan | tail -2;;
        full) tool "$SURGERY" add-renderers "$LEGACY/$FX/$s.uasset" "$USMAP" "$RUN/in/$FX/$s.uasset" $TEMPLATE $FIRST $COUNT | tail -2;;
        fullspare)
            # as full, plus copies <System>_NCS<k>: the same renderers and k empty slots (RendererVisibility 60000..)
            # for the notes of another currency mod the core hosts (Currency Framework, foreign.lua). The core gives
            # the dryers the smallest copy that fits those notes, and the plain system when there are none: an empty
            # slot costs frame time like any renderer.
            tool "$SURGERY" add-renderers "$LEGACY/$FX/$s.uasset" "$USMAP" "$RUN/in/$FX/$s.uasset" $TEMPLATE $FIRST $COUNT | tail -2
            for k in $SPARE; do
                v="${s}_NCS$k"; SYSTEMS="$SYSTEMS $v=$s"
                tool "$SURGERY" variant "$LEGACY/$FX/$s.uasset" "$USMAP" "$RUN/in/$FX/$v.uasset" $TEMPLATE 1 \
                    "$FIRST-$((FIRST + COUNT - 1)),60000-$((60000 + k - 1))" | tail -1
            done;;
        variants)
            SYSTEMS="${SYSTEMS% $s}"
            [ "$COUNT" -gt 0 ] || continue
            set -- $(python -I "$P/tools/niagara_count.py" --ranges "$P") All "$FIRST-$((FIRST + COUNT - 1))"
            while [ $# -gt 1 ]; do
                v="${s}_NC$1"; SYSTEMS="$SYSTEMS $v=$s"
                tool "$SURGERY" variant "$LEGACY/$FX/$s.uasset" "$USMAP" "$RUN/in/$FX/$v.uasset" $TEMPLATE 1 "$2" | tail -1
                shift 2
            done;;
        pool)
            # copies with only empty slots (none of the game's renderers): RendererVisibility 60000.. until the core
            # gives a copy the denominations of a heap; sizes:copies from POOL, and <System>_NCAll for a heap with more
            SYSTEMS="${SYSTEMS% $s}"
            ba=$(bare_of "$s")
            for sc in $POOL; do
                size="${sc%%:*}"; k=1
                while [ $k -le "${sc#*:}" ]; do
                    v="${s}_NCP${size}n$(printf %02d $k)"; SYSTEMS="$SYSTEMS $v=$s"
                    tool "$SURGERY" variant "$LEGACY/$FX/$s.uasset" "$USMAP" "$RUN/in/$FX/$v.uasset" $TEMPLATE 0 "60000-$((60000 + size - 1))" $ba | tail -1
                    k=$((k + 1))
                done
            done
            if [ "$COUNT" -gt 0 ]; then
                v="${s}_NCAll"; SYSTEMS="$SYSTEMS $v=$s"
                tool "$SURGERY" variant "$LEGACY/$FX/$s.uasset" "$USMAP" "$RUN/in/$FX/$v.uasset" $TEMPLATE 1 "$FIRST-$((FIRST + COUNT - 1))" $ba | tail -1
                # NCAll plus k empty slots: a heap with notes of other mods (Currency Framework's rows after ours) that
                # gets no pool copy; the core fills the slots with those notes (2026-12-03)
                for k in $SPARE_ALL; do
                    v="${s}_NCAllS$k"; SYSTEMS="$SYSTEMS $v=$s"
                    tool "$SURGERY" variant "$LEGACY/$FX/$s.uasset" "$USMAP" "$RUN/in/$FX/$v.uasset" $TEMPLATE 1                         "$FIRST-$((FIRST + COUNT - 1)),60000-$((60000 + k - 1))" $ba | tail -1
                done
            fi;;
        *) echo "unknown mode $mode"; exit 1;;
    esac
done

# 2. shader libraries (cached) + asset info reduced to our systems
if [ ! -f "$SHADERS/$LIB-PCD3D_SM6-PCD3D_SM6.ushaderbytecode" ]; then
    tool "$RETOC" to-legacy --no-assets --no-script-objects --version UE5_4 "$PAKS" "$SHADERS" | tail -1
fi
for v in PCD3D_SM5-PCD3D_SM5 PCD3D_SM6-PCD3D_SM6; do
    cp "$SHADERS/$LIB-$v.ushaderbytecode" "$RUN/in/$LIB-$v.ushaderbytecode"
    python -I "$P/tools/filter_assetinfo.py" "$SHADERS/$INFO-$v.assetinfo.json" "$RUN/in/$INFO-$v.assetinfo.json" $SYSTEMS
done
tool "$RETOC" to-zen --version UE5_4 "$RUN/in" "$RUN/full/$NAME.utoc" | tail -1
# (the full container already has the final name: its header, kept below, carries the container id, and the
# game finds new packages, our heap variants, only through a header whose id is the container's own)

# 3. keep only the packages (type 01) and the container header (type 06)
tool "$RETOC" unpack-raw "$RUN/full/$NAME.utoc" "$RUN/raw" | tail -1
for f in "$RUN/raw/chunks/"*; do
    case "$(basename "$f")" in *01|*06) cp "$f" "$RUN/slim/chunks/";; esac
done
python -I "$P/tools/filter_assetinfo.py" --manifest "$RUN/raw/manifest.json" "$RUN/slim/manifest.json"
tool "$RETOC" pack-raw "$RUN/slim" "$RUN/$NAME.utoc" | tail -1
# the game mounts an IoStore container together with a .pak of the same name: an empty stub
tool "$T/repak/repak.exe" pack --version V11 --mount-point ../../../ -q "$B/empty" "$RUN/$NAME.pak"
tool "$RETOC" verify "$RUN/$NAME.utoc" | tail -1
cp "$RUN"/$NAME.* "$OUT/"
echo "$COUNT" > "$OUT/$NAME.count"
tool "$RETOC" list --path --size --hash "$OUT/$NAME.utoc"
