#!/bin/sh
# Build the bill textures of a currency pack from pictures of each side: currencies/<CODE>/art/<dir>/<n>a.*
# (front) and <n>b.* (back), any size, jpg or png. Writes currencies/<CODE>/Textures/<CODE>_<n>.png and
# _UV.png with compose_bill.py; the bottom strip (bill_edges.py) gets pack edges in the note's palette colour
# (tapeColors in currency.lua) and the game's band mask unchanged.
# UV layer: <n>a_UV.* and <n>b_UV.* (light on black, drawn over the side pictures, same size) if present,
# else generated (fibres and the glowing denomination).
# Usage: sh tools/compose_scans.sh <CODE> [dir, default scans] [n ...]   (no n: every pair found)
set -e
. "$(dirname "$0")/env.sh"
CODE="${1:?usage: compose_scans.sh <CODE> [dir] [n ...]}"
DIR="$P/currencies/$CODE/art/${2:-scans}"
# scanner margins are trimmed only for scans; drawings are made to size
TRIM=""
[ "${2:-scans}" = scans ] || TRIM="--no-trim"
# art/compose.json of the pack: "rotateFront": 90 turns vertical fronts (tenge) into the front zone
ROT=$(sed -n 's/.*"rotateFront": *\([0-9]*\).*/\1/p' "$P/currencies/$CODE/art/compose.json" 2>/dev/null | head -1)
[ $# -ge 2 ] && shift 2 || shift $#
LIST="$*"
if [ -z "$LIST" ]; then
    LIST=$(ls "$DIR" | sed -n 's/^\([0-9][0-9]*\)a\.[A-Za-z]*$/\1/p' | sort -n)
fi
for n in $LIST; do
    front=$(ls "$DIR"/"$n"a.* | head -1)
    back=$(ls "$DIR"/"$n"b.* | head -1)
    uvf=$(ls "$DIR"/"$n"a_UV.* 2>/dev/null | head -1)
    uvb=$(ls "$DIR"/"$n"b_UV.* 2>/dev/null | head -1)
    color=$(sed -n "s/^ *\[$n\] = '\([0-9A-Fa-f]\{6\}\)'.*/\1/p" "$P/currencies/$CODE/currency.lua" | head -1)
    echo "== $CODE $n (band $color)"
    python -I "$P/tools/compose_bill.py" "$PYLIB" "$front" "$n" "$P/currencies/$CODE/Textures" \
        "$P/reference/EUR50_texture_1024.png" --back "$back" --code "$CODE" $TRIM ${ROT:+--rotate-front "$ROT"} ${color:+--color "$color"} \
        ${uvf:+--uv-front "$uvf"} ${uvb:+--uv-back "$uvb"}
done
