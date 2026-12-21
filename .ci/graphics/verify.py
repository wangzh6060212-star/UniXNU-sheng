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
required = {'storage-probe=1', 'build-tag=g4s1', 'cam=0', 'disp-standby=3', 'buttons=1', 'keyboard=1', 'materialize-library-apple=0', 'awdl=1', 'als=2', 'dp=3', 'fingerprint=1', 'native-ufs-root=1', 'aks-data-identity=2', 'data-persist=2', 'gpu-metal=1', 'dpu-scanout=2', 'dpu-ubwc=2',
            'uefi-watchdog=1', 'vsync=120', 'vsync-fixed=1', 'gpu-dcvs=1'}
check(required.issubset(args) and not any(s.startswith('data-reset=') for s in args),
      'Unexpected normal boot configuration')
for option in required:
    key = option.split('=')[0] + '='
    check(sum(a.startswith(key) for a in args) == 1, 'Duplicate ' + key)
boot = root / 'boot/boot-8gb.img'
record = manifest['outputs']['boot.img']
check(sha256(boot) == record['sha256'] and boot.stat().st_size == record['bytes'], 'Boot mismatch')
with boot.open('rb') as reader:
    hdr = reader.read(4096)
check(len(hdr) == 4096 and hdr[:8] == b'ANDROID!' and
      int.from_bytes(hdr[40:44], 'little') == 4 and not any(hdr[44:1580]),
      'Expected Android v4 image without a second command line')
check(0 < boot.stat().st_size <= 192 * 1024 * 1024 and
      len((manifest['kernel_command_line'] + ' data-reset=1').encode()) < 1000,
      'Boot image or menu command line is too large')
print('Gen4 image SHA256=' + record['sha256'])
check(sha256(root / 'runtime/data.dbr') == manifest['runtime']['inputs']['data_ramdisk'], 'Seed mismatch')
check(rev('device/drivers/QcomDwc3') == '7c13943a757cd5e0234b51e13b159c858de6b57b', 'Wrong USB source')
check(rev('device/drivers/QcomCamera') == 'a72a3d218f24ed4c1ec640192081d74467fdfb59', 'Wrong Camera source')
check(rev('device/drivers/QcomIris') == 'd037ff989b174053979275f0cb444811fa397c86', 'Wrong video source')
check(rev('UniXNU/kits/XnuPrelink') == '53ff597210bc8c2e0a3fce0d2f6c9996f71acfcd', 'Wrong prelink tool')
# Preserve the Gen3 options with the inspected sleep and camera configuration.
check(hashlib.sha256(manifest['kernel_command_line'].encode()).hexdigest() ==
      '9cea702db4679c89a6b88192ca02be16e963c83861adf7d972cd00c2d7e1e70a',
      'Unexpected change to the Gen4 trial command line')
check(not any(s.startswith(('autoreset=', 'data-reset=', 'platform-sleep=', 'platform-sleep-psci=')) for s in args), 'Unsafe boot argument')
check(manifest['runtime']['inputs']['data_ramdisk']=='8c656434f22e6383d510a811fa51b96e085a824dcaba7969cd0c318c3f5cc1b2', 'Original seed changed')
check(rev('device','HEAD:package/BootLog.c')=='0ebf9a6f8e40a25eaab59d949ce654ba3a53dc5b', 'Unexpected reboot behavior')
check(rev('device','HEAD^{tree}')=='bb59a5144528e91f805eca9952cc08b00a0c2260','Unexpected Gen4 tree')
check(rev('uefi-sheng','HEAD^{tree}')=='84f2f09d127a7c48a2516f5cb59743a1f793cbc8','Unexpected UEFI source')
check(rev('device','HEAD^')=='749fe12feea50b5901e2e844cba672b1f756d515','Wrong Gen3 parent')
metal = rev('NativeMetal')
in_tree = rev('UniXNU/drivers/NativeMetal')
staged = rev('UniXNU', ':drivers/NativeMetal')
print('NativeMetal external, submodule, gitlink, manifest', metal, in_tree, staged,
      manifest['revisions'].get('driver:NativeMetal'))
check(rev('NativeMetal', 'HEAD^{tree}') == '0155120ee2956ff04fbb1ec5d6bfc273bd611b49'
      and metal == in_tree == staged == '176ea2fdcaeee9d17d84f660f588cc1d4b99cc10',
      'Wrong NativeMetal source')
check(rev('device', 'HEAD~3^{tree}') == '6ae2b285188dfc82b07e684cba4145925a5e7a69', 'Wrong board source')
check(rev('device', 'HEAD~2^{tree}') == '0313a8867c5e2a09d5b3da6bf063ac7445b81849', 'Wrong graphics tree')
check(rev('device', 'HEAD~2') == 'e07857cf9ceea05867d2a4cd3dfb660209768936', 'Wrong graphics parent')
check(subprocess.check_output(['git','-C','device','diff','--name-only','HEAD~2','HEAD~1'], text=True).splitlines() == ['package/BootReset.c'], 'Unexpected board changes')
check(rev('device', 'HEAD:package/BootReset.c') == '106f204af09574042f11f481256a29254489a3f3', 'Wrong power fix')
check(sha256(Path('device/package/BootReset.c')) == 'e02fc006b3044dd332c91dfbf10860786b09d973e73879737252a1437d24090b', 'Unexpected BootReset.c')
check(rev("device") == "6096cb4cfe89febf829fc1d5fbea6170d4c4b6ce", "Unexpected Gen4 board")
check(rev("UniXNU") == "3b3c64562cd4693f2012fc3ccadbd072103c9fd4", "Unexpected Gen3 core")
check(rev("uefi-sheng") == "f8cd5789f33614fabee0901fbb512b050efbaa58", "UEFI changed")
check(rev("device/drivers/ShengUfs") == "d9cdb02ce0f9a601224612cbbc791dc71c101801", "Unexpected UFS source")
patches={Path(p).name for p in manifest["patches"]}
check("macos-materialize-library-apple.patch" in patches and "cshash-timebase-fixup-revalidation.patch" in patches
      and "macos-swapin-io-priority.patch" in patches
      and "sheng-tmp-dyld-initial-page-workaround.patch" not in patches,
      "Unexpected set of system patches")
for path,prefix in {"driver:ArmCpu":"13a27d44b1","driver:AppleKeyStoreState":"22556aeea6",
                    "driver:GopFramebuffer":"53f49cd506","driver:ShengUfs":"d9cdb02ce0",
                    "package:device":rev("device"), "package:main":rev("UniXNU")}.items():
    check(manifest['revisions'][path].startswith(prefix), "Mismatched revision: "+path)
paths = ['device', 'device/drivers/QcomCamera', 'device/drivers/QcomIris', 'NativeMetal', 'device/drivers/QcomDwc3', 'UniXNU', 'uefi-sheng']
source = {p: {'commit': rev(p), 'tree': rev(p, 'HEAD^{tree}')} for p in paths}
out = {'sources': source, 'boot_8gb': record, 'settings': sorted(required)}
(root / 'graphics.json').write_text(json.dumps(out, indent=2) + '\n')
print('Verified boot image and pinned source trees', out)
