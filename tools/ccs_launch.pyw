"""Steam launch wrapper: starts the game as usual, then applies the patches of ccs_patch.py to it (no window).

Steam: game Properties -> General -> Launch options:
    "<the folder of Python>\\pythonw.exe" "<NewCurrency>\\tools\\ccs_launch.pyw" %command%
Steam puts the game's own command line in place of %command%. The wrapper starts it, waits for the game
process, patches it, and stays until the game exits (so Steam shows the game as running). What happened is
written to %LOCALAPPDATA%\\CashCleanerSimulator\\Saved\\Logs\\ccs_launch.log. Without arguments it only waits
for a game started some other way and patches it.
"""
import contextlib
import datetime
import os
import subprocess
import sys

here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, here)
logdir = os.path.join(os.environ.get('LOCALAPPDATA', here), 'CashCleanerSimulator', 'Saved', 'Logs')
os.makedirs(logdir, exist_ok=True)
log = open(os.path.join(logdir, 'ccs_launch.log'), 'a', encoding='utf-8')


def note(msg):
    log.write(f'[{datetime.datetime.now():%Y-%m-%d %H:%M:%S}] {msg}\n')
    log.flush()


proc = None
if len(sys.argv) > 1:
    try:
        proc = subprocess.Popen(sys.argv[1:])
        note('started: ' + ' '.join(sys.argv[1:]))
    except OSError as e:
        note(f'ERROR cannot start the game: {e}')
try:
    import ccs_patch as patch
    sys.argv = [sys.argv[0], '--wait']
    with contextlib.redirect_stdout(log):
        rc = patch.main()
    note(f'patch finished with {rc}')
except Exception as e:  # never keep the game from running
    note(f'ERROR patch: {e!r}')
if proc:
    proc.wait()
    note('game exited')
