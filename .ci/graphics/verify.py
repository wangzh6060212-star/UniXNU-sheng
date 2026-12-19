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
required = {'dp=3', 'fingerprint=1', 'native-ufs-root=1', 'aks-data-identity=2', 'data-persist=2', 'gpu-metal=1', 'dpu-scanout=2', 'dpu-ubwc=2',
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
      and metal == in_tree == staged == '176ea2fdcaeee9d17d84f660f588cc1d4b99cc10',
      'Wrong NativeMetal source')
check(rev('device', 'HEAD~2^{tree}') == 'e53ec472f5f2081cea431ed0ee35f9be24dc6611', 'Wrong board source')
check(rev('device', 'HEAD~1^{tree}') == '3ce1676affb5bad0d832e54657071c8ed9f0750f', 'Wrong graphics tree')
check(rev('device', 'HEAD~1') == '7398dc8bd80100d1458fdb8807ad0b1fed8fbf23', 'Wrong graphics parent')
check(subprocess.check_output(['git','-C','device','diff','--name-only','HEAD~1','HEAD'], text=True).splitlines() == ['package/BootReset.c'], 'Unexpected board changes')
check(rev('device', 'HEAD:package/BootReset.c') == '106f204af09574042f11f481256a29254489a3f3', 'Wrong power fix')
check(sha256(Path('device/package/BootReset.c')) == 'e02fc006b3044dd332c91dfbf10860786b09d973e73879737252a1437d24090b', 'Unexpected BootReset.c')
check(rev("device") == "5061d6b26f8fa0eaaf6717f5685f81dca4d21b9f", "Unexpected Gen2 board")
check(rev("UniXNU") == "2d8ccca90233ae45f4e100ca7e97bdf668e2db4a", "Unexpected Gen2 core")
check(rev("uefi-sheng") == "39e7a6ea91b80941cdf9e1dafaad7264909c2d06", "UEFI changed")
check(rev("device/drivers/ShengUfs") == "d9cdb02ce0f9a601224612cbbc791dc71c101801", "Unexpected UFS source")
patches={Path(p).name for p in manifest["patches"]}
check("cshash-timebase-fixup-revalidation.patch" in patches
      and "macos-swapin-io-priority.patch" in patches
      and "sheng-tmp-dyld-initial-page-workaround.patch" not in patches,
      "Unexpected set of system patches")
for path,prefix in {"driver:ArmCpu":"13a27d44b1","driver:AppleKeyStoreState":"22556aeea6",
                    "driver:GopFramebuffer":"53f49cd506","driver:ShengUfs":"d9cdb02ce0",
                    "package:device":rev("device"), "package:main":rev("UniXNU")}.items():
    check(manifest['revisions'][path].startswith(prefix), "Mismatched revision: "+path)
paths = ['device', 'NativeMetal', 'device/drivers/QcomDwc3', 'UniXNU', 'uefi-sheng']
source = {p: {'commit': rev(p), 'tree': rev(p, 'HEAD^{tree}')} for p in paths}
out = {'sources': source, 'boot_8gb': record, 'settings': sorted(required)}
(root / 'graphics.json').write_text(json.dumps(out, indent=2) + '\n')
print('Verified boot image and pinned source trees', out)
