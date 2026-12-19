"""Resolve only the two pinned sheng PRs' overlapping host evidence sections."""
from pathlib import Path
import re
import subprocess
import tomllib

def git(*args):
    return subprocess.check_output(['git', *args], text=True).strip()

def check(condition, message):
    if not condition:
        raise SystemExit(message)

check(git('diff', '--name-only', '--diff-filter=U') == 'porting.toml', 'Unexpected conflicts')
check(git('rev-parse', ':2:porting.toml') == 'c261d7c62e377a5bd47868b7fe3f543fc7525b16', 'Unexpected #224 source')
check(git('rev-parse', ':3:porting.toml') == 'c66d9809636fc32f32b2ad36dc1c05bea73ab128', 'Unexpected #222 source')
path = Path('porting.toml')
pattern = (r'^(\[\[area\.evidence\]\]\nkind = "host"\n(?:reference = [^\n]+\n)?)'
           r'<<<<<<< [^\n]+\n(.*?)^=======\n(.*?)^>>>>>>> [^\n]+\n')
out, count = re.subn(pattern, r'\1\2\n\1\3', path.read_text(), flags=re.M | re.S)
check(count == 4 and len(tomllib.loads(out)['area']) == 18, 'Check evidence sections')
path.write_text(out)
check(git('hash-object', 'porting.toml') == '3315cd48f41d6a3b860c25d015eef9981a4e51ba', 'Unexpected output')
git('add', '--', 'porting.toml')
