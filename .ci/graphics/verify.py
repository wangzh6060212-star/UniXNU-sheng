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
required = {'materialize-library-apple=0', 'awdl=1', 'als=2', 'dp=3', 'fingerprint=1', 'native-ufs-root=1', 'aks-data-identity=2', 'data-persist=2', 'gpu-metal=1', 'dpu-scanout=2', 'dpu-ubwc=2',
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
check(rev('device/drivers/QcomCamera') == '9b422724914f1ad1db3de98855dee3f45d07e769', 'Wrong Camera source')
check(rev('device/drivers/QcomIris') == 'd037ff989b174053979275f0cb444811fa397c86', 'Wrong video source')
check(rev('UniXNU/kits/XnuPrelink') == 'c9082c97af3e5445dbce5e1739d24dfa225c0042', 'Wrong prelink tool')
# Keep the complete tested Gen2 command line except for the two sensor/network
# switches and the trial-only control that skips the Library/Apple migration.
check(hashlib.sha256(manifest['kernel_command_line'].encode()).hexdigest() ==
      'd58c7e3070164ef1baa5825ba969b6ecbf7362f6f7585fb769cbfd05fb793449',
      'Unexpected change to the Gen3 trial command line')
check(not any(s.startswith("cam=0") for s in args), 'Camera disabled')
check('camera_tool' not in Path('device/board.toml').read_text(), 'Unexpected legacy camera packaging')
check(rev('device', 'HEAD^{tree}') == 'ee3d39e23a511c9c2d0cc44651c4c8fe95e340f9', 'Unexpected UVC integration')
metal = rev('NativeMetal')
in_tree = rev('UniXNU/drivers/NativeMetal')
staged = rev('UniXNU', ':drivers/NativeMetal')
print('NativeMetal external, submodule, gitlink, manifest', metal, in_tree, staged,
      manifest['revisions'].get('driver:NativeMetal'))
check(rev('NativeMetal', 'HEAD^{tree}') == '0155120ee2956ff04fbb1ec5d6bfc273bd611b49'
      and metal == in_tree == staged == '176ea2fdcaeee9d17d84f660f588cc1d4b99cc10',
      'Wrong NativeMetal source')
check(rev('device', 'HEAD~2^{tree}') == 'a974a4ef236891adb5ce8cf3299de285165168aa', 'Wrong board source')
check(rev('device', 'HEAD~1^{tree}') == '0477da8f8f0d64d7acb156c80fcb3ca495a40f05', 'Wrong graphics tree')
check(rev('device', 'HEAD~1') == '73c2205b6f6bb3e0f4e1c4bcac70b7470a1eec6e', 'Wrong graphics parent')
check(subprocess.check_output(['git','-C','device','diff','--name-only','HEAD~1','HEAD'], text=True).splitlines() == ['package/BootReset.c'], 'Unexpected board changes')
check(rev('device', 'HEAD:package/BootReset.c') == '106f204af09574042f11f481256a29254489a3f3', 'Wrong power fix')
check(sha256(Path('device/package/BootReset.c')) == 'e02fc006b3044dd332c91dfbf10860786b09d973e73879737252a1437d24090b', 'Unexpected BootReset.c')
check(rev("device") == "45a2d2f6bf4bbfe38305f56612ddbfcd686472db", "Unexpected Gen3 board")
check(rev("UniXNU") == "c0748a38f5d55359f21074988a7ce71975b08cd9", "Unexpected Gen3 core")
check(rev("uefi-sheng") == "39e7a6ea91b80941cdf9e1dafaad7264909c2d06", "UEFI changed")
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
