# tools/env.sh: this machine's paths for the build scripts (sourced by them: . "$(dirname "$0")/env.sh").
# They come from tools/local.cfg (KEY="value" lines, not in git; copy tools/local.cfg.example) or the environment:
#   GAME      the game's CashCleanerSimulator folder; its Content/Paks hold the game's own assets the tools start from
#   TOOLS     a folder with repak/repak.exe and retoc/retoc.exe (retoc also brings oo2core_9_win64.dll)
#   USMAP     the game's type mappings (UE4SS: Dump USMAP); default research/dump/Mappings.usmap (not in git)
#   PYLIB     a folder with Python packages for the art tools (Pillow, numpy, fontTools) if the Python in use
#             lacks them; default tools/pylib (not in git)
#   PYTHON    the Python of build.sh's fast textures step; default python
#   DOTNET    default dotnet
#   LAUNCHER  a program that starts each tool's process (for example one that keeps their windows hidden);
#             default none: the tools run directly
P="$(cd "$(dirname "$0")/.." && { pwd -W 2>/dev/null || pwd; })"
[ -f "$P/tools/local.cfg" ] && . "$P/tools/local.cfg"
: "${GAME:?GAME is not set: put it in tools/local.cfg (see tools/local.cfg.example)}"
: "${TOOLS:?TOOLS is not set: put it in tools/local.cfg (see tools/local.cfg.example)}"
USMAP="${USMAP:-$P/research/dump/Mappings.usmap}"
PYLIB="${PYLIB:-$P/tools/pylib}"
PYTHON="${PYTHON:-python}"
DOTNET="${DOTNET:-dotnet}"
T="$TOOLS"
tool() { if [ -n "$LAUNCHER" ]; then "$LAUNCHER" "$@"; else "$@"; fi; }
