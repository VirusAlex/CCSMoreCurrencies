#!/bin/sh
# Build NewCurrency<CODE>_Story_P (.pak stub + .utoc/.ucas) of a currency pack: quests, dialogues, clients,
# avatars and validation rules of its story, its banknote compendium and market data (quests.json "compendium"),
# plus currencies/<CODE>/story_data.lua for NewCurrencyCore.
# Sources: currencies/<CODE>/story/STORY.md (texts), quests.json (quest data), avatars/<Id>.png (optional).
# Usage: sh tools/build_story.sh <CODE>
#   STORY_LANG=en: the English edition (story/STORY_EN.md, story/en.json) into build/zen-en and
#   currencies/<CODE>/story_data.en.lua; the default, ru, into build/zen and currencies/<CODE>/story_data.lua. Both
#   editions have the same assets and text keys: either pak goes with either core.
#
# 1. gen_story_spec.py turns the sources into build/story-<CODE>/spec.json and story_data.lua.
# 2. The game's own assets serve as templates (retoc to-legacy, cached in build/templates).
# 3. StoryBuilder (UAssetAPI) clones and fills them; make_avatars.py writes the avatar pixels.
# 4. retoc to-zen packs the legacy assets into an IoStore container (no shaders are involved).
set -e
. "$(dirname "$0")/env.sh"
PAKS="$GAME/Content/Paks"
CODE="${1:?usage: build_story.sh <CODE>}"
STORY="$P/currencies/$CODE/story"
NAME="NewCurrency${CODE}_Story_P"
B="$P/build"
STORY_LANG="${STORY_LANG:-ru}"
if [ "$STORY_LANG" = ru ]; then
    SB="$B/story-$CODE"; ZEN="$B/zen"; LUA="$P/currencies/$CODE/story_data.lua"
else
    SB="$B/story-$CODE-$STORY_LANG"; ZEN="$B/zen-$STORY_LANG"; LUA="$P/currencies/$CODE/story_data.$STORY_LANG.lua"
fi
RUN="$SB/run-$(date +%Y%m%d-%H%M%S)"
TPL="$B/templates"

python -I "$P/tools/gen_story_spec.py" "$STORY" "$SB/spec.json" "$LUA" "--lang=$STORY_LANG"

# the compendium's board texture (Textures/<CODE>_Compendium.png): the game's board, exported once, with the pack's frames
if grep -q '"compendium"' "$SB/spec.json"; then
    BOARD="$B/templates-png/T_AllMoneyCompendium_test.png"
    [ -f "$BOARD" ] || sh "$P/tools/ccs.sh" export "T_AllMoneyCompendium_test" "$B/templates-png" | tail -1
    python -I "$P/tools/make_compendium.py" "$PYLIB" "$SB/spec.json" "$BOARD" "$P/currencies/$CODE/Textures/${CODE}_Compendium.png"
fi

for f in DA_Quest_Side_AGentlemanEntersTheChat DA_Quest_Side_TeaOrderAndFullControl DA_Dialogue_AGentlemanEntersTheChat DA_Client_GalyaTheTumblerDoll DA_Client_SIR9000 T_Galja DA_ValidationData BP_AllMoneyCompendium DA_Market; do
    [ -n "$(find "$TPL" -name "$f.uasset" 2>/dev/null)" ] || tool "$T/retoc/retoc.exe" to-legacy --no-shaders --no-script-objects --version UE5_4 -f "$f.uasset" "$PAKS" "$TPL" | tail -1
done

tool "$P/tools/StoryBuilder/bin/Release/net10.0/StoryBuilder.exe" build "$SB/spec.json" "$USMAP" "$TPL/CashCleanerSimulator/Content" "$RUN/legacy/CashCleanerSimulator/Content"
python -I "$P/tools/make_avatars.py" "$PYLIB" "$STORY" "$RUN/legacy/CashCleanerSimulator/Content" \
    "$TPL/CashCleanerSimulator/Content/ThirdParty/Smartphone_TEMP/TaskTracker_TEMP/T_Galja.uexp" "$SB/avatars"

mkdir -p "$RUN/zen" "$B/empty" "$ZEN"
tool "$T/retoc/retoc.exe" to-zen --version UE5_4 "$RUN/legacy" "$RUN/zen/$NAME.utoc" | tail -1
tool "$T/repak/repak.exe" pack --version V11 --mount-point ../../../ -q "$B/empty" "$RUN/zen/$NAME.pak"
tool "$T/retoc/retoc.exe" verify "$RUN/zen/$NAME.utoc" | tail -1
cp "$RUN/zen"/$NAME.* "$ZEN/"
echo "story container ($STORY_LANG): $(ls -1 "$ZEN"/$NAME.* | tr '\n' ' ')"
