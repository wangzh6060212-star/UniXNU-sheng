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
            'uefi-watchdog=1', 'vsync=120', 'vsync-fixed=1', 'gpu-dcvs=1'}
check(required.issubset(args) and not any(s.startswith('data-reset=') for s in args),
      'Unexpected normal boot configuration')
for option in required:
    key = option.split('=')[0] + '='
    check(sum(a.startswith(key) for a in args) == 1, 'Duplicate ' + key)
boot = root / 'boot/boot-8gb.img'
record = manifest['outputs']['boot.img']
check(sha256(boot) == record['sha256'] and boot.stat().st_size == record['bytes'], 'Boot mismatch')
check(sha256(root / 'runtime/data.dbr') == manifest['runtime']['inputs']['data_ramdisk'], 'Seed mismatch')
check(rev('device/drivers/QcomDwc3') == '094920db1ce8348b079add904d037b815867c1b3', 'Wrong USB source')
metal = rev('NativeMetal')
in_tree = rev('UniXNU/drivers/NativeMetal')
staged = rev('UniXNU', ':drivers/NativeMetal')
print('NativeMetal external, submodule, gitlink, manifest', metal, in_tree, staged,
      manifest['revisions'].get('driver:NativeMetal'))
check(rev('NativeMetal', 'HEAD^{tree}') == '0155120ee2956ff04fbb1ec5d6bfc273bd611b49'
      and metal == in_tree == staged == '8ca211be6e972344edf0d29fb9a24a6ca7d67985',
      'Wrong NativeMetal source')
check(rev('device', 'HEAD~2^{tree}') == '536ca8c97e5d54e32cd8cc628912e92cb6e76493', 'Wrong board source')
check(rev('device', 'HEAD~1^{tree}') == '667f18ffe9d46be2b15a764c770a168d1aff2cde', 'Wrong graphics tree')
check(rev('device', 'HEAD~1') == '13060c008d289aa2bd7e64ecb0ec825677bd45de', 'Wrong graphics parent')
check(subprocess.check_output(['git','-C','device','diff','--name-only','HEAD~1','HEAD'], text=True).splitlines() == ['package/BootReset.c'], 'Unexpected board changes')
check(rev('device', 'HEAD:package/BootReset.c') == '106f204af09574042f11f481256a29254489a3f3', 'Wrong power fix')
check(sha256(Path('device/package/BootReset.c')) == 'e02fc006b3044dd332c91dfbf10860786b09d973e73879737252a1437d24090b', 'Unexpected BootReset.c')
paths = ['device', 'NativeMetal', 'device/drivers/QcomDwc3', 'UniXNU', 'uefi-sheng']
source = {p: {'commit': rev(p), 'tree': rev(p, 'HEAD^{tree}')} for p in paths}
out = {'sources': source, 'boot_8gb': record, 'settings': sorted(required)}
(root / 'graphics.json').write_text(json.dumps(out, indent=2) + '\n')
print('Verified boot image and pinned source trees', out)
