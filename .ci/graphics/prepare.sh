#!/bin/bash
set -euo pipefail
root="$(pwd)"
scripts="$root/integration/.ci/graphics"
export GIT_AUTHOR_NAME='Local graphics build' GIT_AUTHOR_EMAIL='graphics@localhost'
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
export GIT_AUTHOR_DATE='2026-12-20T12:00:00Z' GIT_COMMITTER_DATE='2026-12-20T12:00:00Z'
export GIT_TERMINAL_PROMPT=0

board=2b312fb569841bb39500164381d7a53bafe2bb83
core=2d8ccca90233ae45f4e100ca7e97bdf668e2db4a
metal=db624fa171b0a414a6fd400b20a479749941d123
m83=215d18827682721199cb2b2aa374536a0c40783d
usb=094920db1ce8348b079add904d037b815867c1b3

# Require the original macOS 16K revalidation fix in the active profile
# before retiring the temporary board patch from the selected series.
profile=profiles/os/macos-27.3-26C5035r/patches
fix=cshash-timebase-fixup-revalidation.patch
test "$(git -C UniXNU rev-parse HEAD)" = "$core"
test "$(git -C UniXNU rev-parse HEAD:drivers/NativeMetal)" = "$metal"
test "$(git -C UniXNU rev-parse "HEAD:$profile/xnu-12377/$fix")" = 81e71f12c756326e474d95b5b43e6c481e435a2c
grep -Fxq "../xnu-12377/$fix" "UniXNU/$profile/xnu/series"
test "$(git -C device/drivers/QcomDwc3 rev-parse HEAD)" = "$usb"
test "$(git -C device/drivers/QcomIris rev-parse HEAD)" = 0fe88e30dcf171ba12861ab60216fb4f120dcad5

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
  test "$(git write-tree)" = e53ec472f5f2081cea431ed0ee35f9be24dc6611
  test -z "$(git status --porcelain --untracked-files=no)"
  python3 - <<'PY'
import hashlib, pathlib, re, tomllib
# #240 moves 1.7 KiB of constant tables. Keep the verified additional margin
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
assert len(formats) == 62 and source.count(anchor) == 1
source = source.replace(anchor, ''.join(formats)+anchor, 1)
assert hashlib.sha256(source.encode()).hexdigest() == "c5f2e0828556f151c3498d6ef97c62c436165dc25f13385ab0ce386af1e3a67f"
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
s = s.replace(marker, marker[:-1] + ', "dp=3"]')
assert cmd(s) == old + ["dp=3"] and len(" ".join(cmd(s)).encode()) < 1000
p.write_text(s)
PY
  git add -- board.toml patches/xnu-12377/series package/BootLog.c
  git diff --cached --check
  git commit -m 'Enable DP, reserve prelink space and retire temporary dyld workaround after UniXNU #398'
  test "$(git rev-parse 'HEAD^{tree}')" = 3ce1676affb5bad0d832e54657071c8ed9f0750f
  test "$(git rev-parse HEAD)" = 7398dc8bd80100d1458fdb8807ad0b1fed8fbf23
  # Apply only the reviewed #200 BootReset.c change.
  test "$(git rev-parse HEAD:package/BootReset.c)" = b801702b06c12e44aa975e43c0bfe10f72ae865a
  git apply --check --index "$scripts/clean-shutdown.patch"
  git apply --index "$scripts/clean-shutdown.patch"
  test "$(git diff --cached --name-only)" = package/BootReset.c
  test "$(git rev-parse :package/BootReset.c)" = 106f204af09574042f11f481256a29254489a3f3
  git commit -m 'Test sheng #200 on clean shutdown and restart'
  test "$(git rev-parse 'HEAD^{tree}')" = a475010c1d19b7d87d7c598e5bd12e6656279032
  test "$(git rev-parse HEAD)" = 5061d6b26f8fa0eaaf6717f5685f81dca4d21b9f
)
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
  test "$(git rev-parse HEAD)" = 0fe88e30dcf171ba12861ab60216fb4f120dcad5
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
