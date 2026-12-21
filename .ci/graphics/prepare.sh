#!/bin/bash
set -euo pipefail
root="$(pwd)"
scripts="$root/integration/.ci/graphics"
export GIT_AUTHOR_NAME='Local graphics build' GIT_AUTHOR_EMAIL='graphics@localhost'
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
export GIT_AUTHOR_DATE='2026-12-20T12:00:00Z' GIT_COMMITTER_DATE='2026-12-20T12:00:00Z'
export GIT_TERMINAL_PROMPT=0

board=01741f366a1d2a3aba9d311fa5fce5243b029e7b
core=3b3c64562cd4693f2012fc3ccadbd072103c9fd4
metal=db624fa171b0a414a6fd400b20a479749941d123
m83=215d18827682721199cb2b2aa374536a0c40783d
usb=7c13943a757cd5e0234b51e13b159c858de6b57b

# Require the original macOS 16K revalidation fix in the active profile
# before retiring the temporary board patch from the selected series.
profile=profiles/os/macos-27.3-26C5035r/patches
fix=cshash-timebase-fixup-revalidation.patch
test "$(git -C UniXNU rev-parse HEAD)" = "$core"
test "$(git -C UniXNU rev-parse HEAD:drivers/NativeMetal)" = "$metal"
test "$(git -C UniXNU rev-parse "HEAD:$profile/xnu-12377/$fix")" = 81e71f12c756326e474d95b5b43e6c481e435a2c
grep -Fxq "../xnu-12377/$fix" "UniXNU/$profile/xnu/series"
test "$(git -C device/drivers/QcomDwc3 rev-parse HEAD)" = "$usb"
test "$(git -C device/drivers/QcomIris rev-parse HEAD)" = d037ff989b174053979275f0cb444811fa397c86

test "$(git -C device/drivers/QcomCamera rev-parse HEAD)" = a72a3d218f24ed4c1ec640192081d74467fdfb59
# Upstream #81 and the old local integration have the same tree.
(
  cd NativeMetal
  test "$(git rev-parse HEAD)" = "$metal"
  git fetch --no-tags --depth=40 origin "$metal" "$m83"
  python3 "$scripts/merge-nm.py"
)
(
  cd device
  test "$(git rev-parse HEAD)" = "$board"
  test "$(git write-tree)" = 6ae2b285188dfc82b07e684cba4145925a5e7a69
  test -z "$(git status --porcelain --untracked-files=no)"
  python3 - <<'PY'
import hashlib, pathlib, re, tomllib
# Keep the remaining 39 long log formats out of the code segment. Keep the verified additional margin
# for alignment and #200 by moving the same diagnostic literals as before.
log = pathlib.Path("package/BootLog.c")
source = log.read_text()
formats = []
def move_format(match):
    name = f"boot_log_sheng_fmt_{len(formats):02d}"
    formats.append('static const char '+name+'[] __attribute__((section("__DATA_CONST,__const"))) = '+match[2]+';\n')
    return match[1]+name
source = re.sub(r'(\bsnprintf\([^,\n]+,[^,\n]+,\s*)("(?:[^"\\\n]|\\.){55,}")(?=,)', move_format, source)
anchor = "static const char boot_log_touch_cost_format[]"
assert len(formats) == 39 and source.count(anchor) == 1
source = source.replace(anchor, ''.join(formats)+anchor, 1)
assert hashlib.sha256(source.encode()).hexdigest() == "9db65e06e43ab997549447e71a1ea58bb927b32c37d633833bf1af484e1b2e3d"
log.write_text(source)
# Core #398 restores normal signed-text revalidation. Drop #220 from the
# selected series. Keep its inactive source file for porting.toml references.
series = pathlib.Path('patches/xnu-12377/series')
entry = 'sheng-tmp-dyld-initial-page-workaround.patch\n'
original = series.read_text()
assert original.count(entry) == 1 and original.endswith(entry)
series.write_text(original.removesuffix(entry))
# Both GMU reset and background-only handling are provided upstream.
assert 'native_gpu_acd[0]' not in pathlib.Path('package/GpuPowerProbe.cpp').read_text()
assert 'extBackgroundOnlyState(' in pathlib.Path('package/ShengExternalDisplay.cpp').read_text()
p = pathlib.Path("board.toml")
s = p.read_text()
def cmd(text):
    return tomllib.loads(text)["os_overrides"]["macos-27.3-26C5035r"]["payload"]["kernel_args"]
old = cmd(s)
assert {"gpu-metal=1", "dpu-ubwc=2", "dpu-scanout=2", "vsync=120", "vsync-fixed=1"} <= set(old)
assert not any(x.startswith(("dp=", "data-reset=")) for x in old)
marker = '"vm_compression_limit=163840", "ci-mps=0", "fingerprint=1"]'
assert s.count(marker) == 1
s = s.replace(marker, marker[:-1] + ', "dp=3", "materialize-library-apple=0"]')
assert cmd(s) == old + ["dp=3", "materialize-library-apple=0"] and len(" ".join(cmd(s)).encode()) < 1000
p.write_text(s)
PY
  git add -- board.toml patches/xnu-12377/series package/BootLog.c
  git diff --cached --check
  git commit -m 'Enable DP, reserve prelink space and retire temporary dyld workaround after UniXNU #398'
  test "$(git rev-parse 'HEAD^{tree}')" = 0313a8867c5e2a09d5b3da6bf063ac7445b81849
  test "$(git rev-parse HEAD)" = e07857cf9ceea05867d2a4cd3dfb660209768936
  # Apply only the reviewed #200 BootReset.c change.
  test "$(git rev-parse HEAD:package/BootReset.c)" = b801702b06c12e44aa975e43c0bfe10f72ae865a
  git apply --check --index "$scripts/clean-shutdown.patch"
  git apply --index "$scripts/clean-shutdown.patch"
  test "$(git diff --cached --name-only)" = package/BootReset.c
  test "$(git rev-parse :package/BootReset.c)" = 106f204af09574042f11f481256a29254489a3f3
  git commit -m 'Test sheng #200 on clean shutdown and restart'
  test "$(git rev-parse 'HEAD^{tree}')" = 3a658f3a42ddd85bf36571f37a8ca668e6902017
  test "$(git rev-parse HEAD)" = 749fe12feea50b5901e2e844cba672b1f756d515
  # sheng #265 limits the bootloader request to intentional timed resets.
  # sheng #266 selects uefi-sheng #15, including in our workflow checkout.
  python3 - <<'PY'
import pathlib, hashlib, tomllib
def change(file, old, new):
    p=pathlib.Path(file)
    s=p.read_text()
    assert s.count(old)==1, file
    p.write_text(s.replace(old,new))
change("package/BootLog.c", "if (&boot_reset_mark_bootloader) boot_reset_mark_bootloader(", "if (autoreset && &boot_reset_mark_bootloader) boot_reset_mark_bootloader(")
assert hashlib.sha256(pathlib.Path('package/BootLog.c').read_bytes()).hexdigest()=='dbf6152c0fed6ab1ff5652b5c98f020db25c643287f2aceaab9ae94c4c77b9ac'
for fn in [".github/workflows/package.yml","porting.toml"]:
    change(fn, "39e7a6ea91b80941cdf9e1dafaad7264909c2d06", "f8cd5789f33614fabee0901fbb512b050efbaa58")
# The macOS kernel enables platform sleep internally. Retain the safe core
# PSCI selection and enable display standby, without cutting panel bias.
assert ' platform-sleep=1 ' in pathlib.Path("package/BootWatchdogPolicy.c").read_text()
assert 'armcpu_sleep_psci_control(1, 0x40000004u)' in pathlib.Path("package/ShengSleep.cpp").read_text()
assert '0xd0000000:0x11000' in pathlib.Path('board.toml').read_text()
change('board.toml','"dp=3", "materialize-library-apple=0"]','"dp=3", "materialize-library-apple=0", "storage-probe=1", "build-tag=g4s1", "cam=0", "disp-standby=3"]')
args=tomllib.loads(pathlib.Path("board.toml").read_text())['os_overrides']['macos-27.3-26C5035r']['payload']['kernel_args']
assert len(" ".join(args).encode()) == 984
assert not any(a.startswith(("autoreset=", "data-reset=", "platform-sleep=","platform-sleep-psci=")) for a in args)
PY
  git add -- package/BootLog.c .github/workflows/package.yml porting.toml board.toml
  git diff --cached --check
  test "$(git rev-parse :package/BootLog.c)" = 0ebf9a6f8e40a25eaab59d949ce654ba3a53dc5b
  GIT_AUTHOR_DATE='2026-12-21T11:50:00Z' GIT_COMMITTER_DATE='2026-12-21T11:50:00Z' git commit -m 'Gen4: adopt sheng #265 and #266, keep camera off and enable display standby'
  test "$(git rev-parse HEAD)" = 6096cb4cfe89febf829fc1d5fbea6170d4c4b6ce
  test "$(git rev-parse 'HEAD^{tree}')" = bb59a5144528e91f805eca9952cc08b00a0c2260
)
test "$(git -C uefi-sheng rev-parse HEAD)" = f8cd5789f33614fabee0901fbb512b050efbaa58
test "$(git -C uefi-sheng rev-parse 'HEAD^{tree}')" = 84f2f09d127a7c48a2516f5cb59743a1f793cbc8
test "$(git -C uefi-sheng rev-parse HEAD:Platforms/Xiaomi/shengPkg/Library/ShengPlatformSecLib/ShengPlatformSecLib.c)" = 5e389e7b920722d51fec7a1412e75eb0cf193a1f
# Use the same source through both the in-tree path and the plugin builder.
nm_head="$(git -C NativeMetal rev-parse HEAD)"
git -C UniXNU/drivers/NativeMetal fetch --no-tags --update-shallow "$root/NativeMetal" HEAD
git -C UniXNU/drivers/NativeMetal checkout --detach "$nm_head"
# feeds.update_submodules uses the parent index as the target for a clean
# submodule. Stage only the test gitlink in this disposable runner checkout.
git -C UniXNU/drivers/NativeMetal branch -f graphics-ci-pin "$nm_head"
git -C UniXNU add -- drivers/NativeMetal
test "$(git -C UniXNU rev-parse ':drivers/NativeMetal')" = "$nm_head"
test "$(git -C UniXNU diff --cached --name-only)" = drivers/NativeMetal
git -C UniXNU submodule update --init --recursive -- drivers/NativeMetal
test "$(git -C UniXNU/drivers/NativeMetal rev-parse HEAD)" = "$nm_head"
test "$(git -C UniXNU rev-parse HEAD)" = "$core"
test "$(git -C UniXNU/drivers/NativeMetal rev-parse 'HEAD^{tree}')" = 0155120ee2956ff04fbb1ec5d6bfc273bd611b49
git -C device log -1 --format='sheng %H %T'
git -C NativeMetal log -1 --format='NativeMetal %H %T'

# Warm the ignored Iris source cache before the long kernel build. Keep the
# official fetcher and digest checks. Both hosts supply the same Linux commit.
(
  cd device/drivers/QcomIris
  test "$(git rev-parse HEAD)" = d037ff989b174053979275f0cb444811fa397c86
  for delay in 2 5 10; do
    if python3 tools/fetch-sources.py; then break; fi
    sleep "$delay"
  done
  if ! python3 tools/fetch-sources.py --offline; then
    python3 - <<'PY'
from pathlib import Path
import hashlib, json, subprocess
linux = json.loads(Path("tools/source-lock.json").read_text())["linux"]
commit = "d50d994bffa3c7c6db2d8bc4c5f0c55e3f46b0cd"
assert linux["commit"] == commit and len(linux["files"]) == 4
for name, digest in linux["files"].items():
    assert name.startswith("drivers/media/platform/qcom/iris/") and ".." not in Path(name).parts
    target = Path("deps/linux") / name
    if target.is_file() and hashlib.sha256(target.read_bytes()).hexdigest() == digest:
        continue
    url = f"https://raw.githubusercontent.com/gregkh/linux/{commit}/{name}"
    data = subprocess.check_output(["curl", "-fsS", "--retry", "4", "--max-time", "45", url])
    if hashlib.sha256(data).hexdigest() != digest:
        raise SystemExit(f"Unexpected source digest for {name}")
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(data)
PY
  fi
  python3 tools/fetch-sources.py --offline
)
