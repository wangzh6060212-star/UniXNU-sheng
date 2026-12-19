"""Validate a temporary sheng 8GB boot package before publishing its artifacts."""
import hashlib
import json
from pathlib import Path
import subprocess
import sys


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def sha256(path):
    digest = hashlib.sha256()
    with path.open('rb') as reader:
        for block in iter(lambda: reader.read(1024 * 1024), b''):
            digest.update(block)
    return digest.hexdigest()


def rev(path, ref='HEAD'):
    return subprocess.check_output(['git', '-C', path, 'rev-parse', ref], text=True).strip()


root = Path(sys.argv[1])
manifest = json.loads((root / 'package.manifest.json').read_text())
check(manifest['device'] == 'sheng' and manifest['configuration'] == 'sheng_macos_defconfig'
      and manifest['os_profile'] == 'macos-27.3-26C5035r', 'Unexpected target')
args = manifest['kernel_command_line'].split()
required = {'dp=3', 'gpu-metal=1', 'dpu-scanout=2', 'dpu-ubwc=2',
            'vsync=120', 'vsync-fixed=1', 'gpu-dcvs=1'}
check(required.issubset(args) and not any(s.startswith('data-reset=') for s in args),
      'Unexpected normal boot configuration')
for option in required:
    key = option.split('=')[0] + '='
    check(sum(a.startswith(key) for a in args) == 1, 'Duplicate ' + key)
boot = root / 'boot/boot-8gb.img'
record = manifest['outputs']['boot.img']
check(sha256(boot) == record['sha256'] and boot.stat().st_size == record['bytes'], 'Boot mismatch')
check(sha256(root / 'runtime/data.dbr') == manifest['runtime']['inputs']['data_ramdisk'], 'Seed mismatch')
check(rev('device/drivers/QcomDwc3') == '3f90727de8e6ef8437f8b10c50a45e20c14a3e09', 'Wrong USB source')
check(rev('NativeMetal', 'HEAD^{tree}') == '0155120ee2956ff04fbb1ec5d6bfc273bd611b49'
      and rev('NativeMetal') == rev('UniXNU/drivers/NativeMetal'), 'Wrong NativeMetal source')
check(rev('device', 'HEAD~1^{tree}') == 'eeafcfef1fc88dbce19dab4f1f43d20e2c07900a', 'Wrong board source')
paths = ['device', 'NativeMetal', 'device/drivers/QcomDwc3', 'UniXNU', 'uefi-sheng']
source = {p: {'commit': rev(p), 'tree': rev(p, 'HEAD^{tree}')} for p in paths}
out = {'sources': source, 'boot_8gb': record, 'settings': sorted(required)}
(root / 'graphics.json').write_text(json.dumps(out, indent=2) + '\n')
print('Verified boot image and pinned source trees', out)
