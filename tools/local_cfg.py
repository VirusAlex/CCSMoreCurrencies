"""This machine's paths for the Python build tools: tools/local.cfg (KEY="value" lines, the file tools/env.sh reads
for the shell scripts; see tools/local.cfg.example) or the environment. Keys: see tools/env.sh."""
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
P = os.path.dirname(HERE).replace('\\', '/')


def load():
    cfg = {}
    path = os.path.join(HERE, 'local.cfg')
    if os.path.exists(path):
        with open(path, encoding='utf-8') as f:
            for line in f:
                m = re.match(r'\s*([A-Z_]+)=(["\']?)(.*?)\2\s*$', line)
                if m:
                    cfg[m.group(1)] = m.group(3)
    for key in ('GAME', 'TOOLS', 'USMAP', 'PYLIB', 'PYTHON', 'DOTNET', 'LAUNCHER', 'SH'):
        if os.environ.get(key):
            cfg[key] = os.environ[key]
    cfg.setdefault('USMAP', P + '/research/dump/Mappings.usmap')
    cfg.setdefault('PYLIB', P + '/tools/pylib')
    return cfg


def require(cfg, key):
    if not cfg.get(key):
        raise SystemExit(f'{key} is not set: put it in tools/local.cfg (see tools/local.cfg.example)')
    return cfg[key]


def launch(cfg):
    """the prefix of a tool's command line: [LAUNCHER] or nothing"""
    return [cfg['LAUNCHER']] if cfg.get('LAUNCHER') else []
