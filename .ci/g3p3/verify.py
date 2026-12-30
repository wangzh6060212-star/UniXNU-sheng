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
required = {'materialize-library-apple=0', 'awdl=1', 'als=2', 'dp=3', 'fingerprint=1', 'native-ufs-root=1', 'aks-data-identity=1','aks-keybag=1','cam=0','build-tag=g3p3','gpu-ifpc=1','gpu-acd=1', 'data-persist=2', 'gpu-metal=1', 'dpu-scanout=2', 'dpu-ubwc=2',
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
check(rev('device/drivers/QcomDwc3') == '7c13943a757cd5e0234b51e13b159c858de6b57b', 'Wrong USB source')
check(rev('device/drivers/QcomCamera') == 'a72a3d218f24ed4c1ec640192081d74467fdfb59', 'Wrong Camera source')
check(rev('device/drivers/QcomIris') == '3944d594347d39c4723e6fb41ac37018483e13e5', 'Wrong video source')
check(rev('UniXNU/kits/XnuPrelink') == '53ff597210bc8c2e0a3fce0d2f6c9996f71acfcd', 'Wrong prelink tool')
check(hashlib.sha256(manifest['kernel_command_line'].encode()).hexdigest() ==
      '55347f39bbd3d5b65a11e2dfae616af3db2429d420ea0fad8a81ff6ebb440a48',
      'Unexpected change to the Gen3 trial command line')
check(manifest['runtime']['data_volume_uuid'].upper()=='56044216-3C28-47F0-8DB9-3CABFF563892','Unexpected Data UUID')
check(manifest['runtime']['inputs']['data_ramdisk']=='99dfe1aa7264eacebef3618a8411c724bce0bcfd61d2be57e879c12eb1f53cd9','Wrong v111 seed')
check(manifest['revisions']['driver:RamBlock']=='847e7207056bd9d2b93543b43cc272fdf6ebf57d','Unexpected data driver')
check(not any(a.startswith('passcode-reset') for a in args),'Reset prohibited')
metal = rev('NativeMetal')
in_tree = rev('UniXNU/drivers/NativeMetal')
staged = rev('UniXNU', ':drivers/NativeMetal')
print('NativeMetal external, submodule, gitlink, manifest', metal, in_tree, staged,
      manifest['revisions'].get('driver:NativeMetal'))
check(metal==in_tree==staged==manifest['revisions']['driver:NativeMetal'],'Wrong Metal link')
check(rev('NativeMetal','HEAD^')=='176ea2fdcaeee9d17d84f660f588cc1d4b99cc10','Wrong graphics parent')
check(manifest['revisions']['driver:QcomIris']==rev('device/drivers/QcomIris')==rev('device',':drivers/QcomIris'),'Wrong Iris link')
check(subprocess.check_output(['git','-C','NativeMetal','diff','--name-only','HEAD^','HEAD'],text=True).splitlines()==['cpp/pm4-a740/src/ib_writer.cpp'],'Unexpected GPU change')
check(sha256(Path('NativeMetal/cpp/pm4-a740/src/ib_writer.cpp'))=='1d6f64ab3bdfdeba1094682d20d94b896a64251c390e95a203fbc388e5f08bac','Wrong GPU backport')
check(rev('device', 'HEAD~2^{tree}') == '6ae2b285188dfc82b07e684cba4145925a5e7a69', 'Wrong board source')
check(rev('device', 'HEAD~1^{tree}') == '0313a8867c5e2a09d5b3da6bf063ac7445b81849', 'Wrong graphics tree')
check(rev('device', 'HEAD~1') == 'e07857cf9ceea05867d2a4cd3dfb660209768936', 'Wrong graphics parent')
check(subprocess.check_output(['git','-C','device','diff','--name-only','HEAD~1','HEAD'], text=True).splitlines() == ['package/BootReset.c'], 'Unexpected board changes')
check(rev('device', 'HEAD:package/BootReset.c') == '106f204af09574042f11f481256a29254489a3f3', 'Wrong power fix')
check(sha256(Path('device/package/BootReset.c')) == 'e02fc006b3044dd332c91dfbf10860786b09d973e73879737252a1437d24090b', 'Unexpected BootReset.c')
check(rev("device") == "749fe12feea50b5901e2e844cba672b1f756d515", "Unexpected Gen3 board")
check(rev("UniXNU") == "3b3c64562cd4693f2012fc3ccadbd072103c9fd4", "Unexpected Gen3 core")
check(rev("uefi-sheng") == "39e7a6ea91b80941cdf9e1dafaad7264909c2d06", "UEFI changed")
check(rev("device/drivers/ShengUfs") == "d9cdb02ce0f9a601224612cbbc791dc71c101801", "Unexpected UFS source")
patches={Path(p).name for p in manifest["patches"]}
check("macos-materialize-library-apple.patch" in patches and "cshash-timebase-fixup-revalidation.patch" in patches
      and "macos-swapin-io-priority.patch" in patches
      and "sheng-tmp-dyld-initial-page-workaround.patch" not in patches,
      "Unexpected set of system patches")
for path,prefix in {"driver:ArmCpu":"13a27d44b1","driver:AppleKeyStoreState":"25b0619fcd",
                    "driver:GopFramebuffer":"53f49cd506","driver:ShengUfs":"d9cdb02ce0",
                    "package:device":rev("device"), "package:main":rev("UniXNU")}.items():
    check(manifest['revisions'][path].startswith(prefix), "Mismatched revision: "+path)
paths = ['touch','official','newcore','device', 'device/drivers/QcomCamera', 'device/drivers/QcomIris', 'NativeMetal', 'device/drivers/QcomDwc3', 'UniXNU', 'uefi-sheng']
source = {p: {'commit': rev(p), 'tree': rev(p, 'HEAD^{tree}')} for p in paths}
out = {'sources': source, 'boot_8gb': record, 'settings': sorted(required)}
(root / 'graphics.json').write_text(json.dumps(out, indent=2) + '\n')
print('Verified boot image and pinned source trees', out)
