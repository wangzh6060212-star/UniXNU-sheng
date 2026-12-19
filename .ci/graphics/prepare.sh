#!/bin/bash
set -euo pipefail
root="$(pwd)"
scripts="$root/integration/.ci/graphics"
export GIT_AUTHOR_NAME='Local graphics build' GIT_AUTHOR_EMAIL='graphics@localhost'
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
export GIT_AUTHOR_DATE='2026-12-19T17:00:00Z' GIT_COMMITTER_DATE='2026-12-19T17:00:00Z'
export GIT_TERMINAL_PROMPT=0

board=c47c499ceeb150dc9306ece997b72ccffcb27d51
gpu=fae2ec7be7bcf8cf7f0ced0c51d3bd74a1ecceb3
dp=9da7713b42b460287333351d6e17ca30e3fb350f
metal=82c2454f2289ec37954a408a5d9f8cbb690046c2
m81=7079ab9fc0364ce6b15c704716e888fc3dc39928
m83=215d18827682721199cb2b2aa374536a0c40783d
usb=094920db1ce8348b079add904d037b815867c1b3

# Fetch only public, pinned source. No write credentials are needed.
(
  cd NativeMetal
  git fetch --no-tags --depth=40 origin "$metal" "$m81" "$m83"
  python3 "$scripts/merge-nm.py"
)
(
  cd device
  test "$(git rev-parse HEAD)" = "$board"
  git fetch --no-tags --depth=40 origin "$board" "$gpu" "$dp"
  git merge-base --is-ancestor "$board" "$gpu"
  git merge-base --is-ancestor "$gpu" "$dp"
  git checkout --detach "$dp"
  test "$(git write-tree)" = 536ca8c97e5d54e32cd8cc628912e92cb6e76493
  git -C drivers/QcomDwc3 fetch --no-tags --depth=2 https://github.com/UniXNU/QcomDwc3.git "$usb"
  git -C drivers/QcomDwc3 checkout --detach "$usb"
  test "$(git -C drivers/QcomDwc3 rev-parse 'HEAD^{tree}')" = 78e2f0937657465e91499fd38d01f3310ac03a48
  python3 - <<'PY'
import hashlib, pathlib, re, tomllib
# The 26C5035r prelink hole has 0x1db000 bytes on whole 4 KiB pages.
# Use the read-only segment already used for board diagnostic strings.
# Move format literals only, keeping the full log and every audio driver.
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
# The sheng GMU populates these fields in ShengGmuBuildStartup. Keep both
# requested and provisioned ACD states in the fail-closed GPU restart guard.
probe = pathlib.Path("package/GpuPowerProbe.cpp")
test = pathlib.Path("scripts/check-gpu-power-host.py")
votes = pathlib.Path("package/ShengGmuVotes.c").read_text()
assert "c.acd_enable_mask|=" in votes and "c.acd_count++" in votes
code = probe.read_text()
assert "AdrenoHfiStartupConfig gStartup;" in code
needle = "native_gpu_acd[0] != 0"
assert code.count(needle) == 2 and code.count("gVoteInputs.enable_acd != 0u") == 2
guard = "(gStartup.acd_enable_mask != 0u || gStartup.acd_count != 0u)"
probe.write_text(code.replace(needle, guard))
regression = test.read_text()
assert regression.count(needle) == 1
test.write_text(regression.replace(needle, guard))
# Keep #222's background-only branch explicit on the pinned framebuffer.
external = pathlib.Path("package/ShengExternalDisplay.cpp")
src = external.read_text()
anchor = '#include <string.h>\n'
assert src.count(anchor) == 1 and src.count("native_legacy_background_only_state(") == 1
helper = """
static inline bool native_legacy_background_only_state(uint32_t updated,
    uint32_t disabled, uint32_t background) {
    return updated == 0x80000000U && disabled == updated && background == 0xff000000U;
}
"""
external.write_text(src.replace(anchor, anchor + helper))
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
  git add -- board.toml drivers/QcomDwc3 package/GpuPowerProbe.cpp package/ShengExternalDisplay.cpp package/BootLog.c scripts/check-gpu-power-host.py
  git commit -m 'Use GMU ACD startup state, enable DP and place diagnostic formats in DATA_CONST'
  test "$(git rev-parse 'HEAD^{tree}')" = 667f18ffe9d46be2b15a764c770a168d1aff2cde
  # Apply only the clean shutdown fix from UniXNU/UniXNU-sheng#200,
  # d2821d45d833ee26ba0052e389e9556b7b2c6664, over the verified graphics build.
  test "$(git rev-parse HEAD)" = 13060c008d289aa2bd7e64ecb0ec825677bd45de
  test "$(git rev-parse HEAD:package/BootReset.c)" = b801702b06c12e44aa975e43c0bfe10f72ae865a
  git apply --check --index "$scripts/clean-shutdown.patch"
  git apply --index "$scripts/clean-shutdown.patch"
  test "$(git diff --cached --name-only)" = package/BootReset.c
  test "$(git rev-parse :package/BootReset.c)" = 106f204af09574042f11f481256a29254489a3f3
  git commit -m 'Test sheng #200 on clean shutdown and restart'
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
test "$(git -C UniXNU rev-parse HEAD)" = 185d7baba4d5402c680982607f5dc7d68f119336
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
