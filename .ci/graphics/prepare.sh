#!/bin/bash
set -euo pipefail
root="$(pwd)"
scripts="$root/integration/.ci/graphics"
export GIT_AUTHOR_NAME='Local graphics build' GIT_AUTHOR_EMAIL='graphics@localhost'
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
export GIT_AUTHOR_DATE='2026-12-19T17:00:00Z' GIT_COMMITTER_DATE='2026-12-19T17:00:00Z'
export GIT_TERMINAL_PROMPT=0

board=c47c499ceeb150dc9306ece997b72ccffcb27d51
gpu=54994d03618ce6edf9ea99cbd0df863a58c3a593
dp=f6971736b78da8354526fa808aa9189430cf5301
metal=82c2454f2289ec37954a408a5d9f8cbb690046c2
m81=7079ab9fc0364ce6b15c704716e888fc3dc39928
m83=215d18827682721199cb2b2aa374536a0c40783d
usb=3f90727de8e6ef8437f8b10c50a45e20c14a3e09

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
  git checkout --detach "$gpu"
  git -c merge.conflictStyle=merge -c rerere.enabled=false merge --no-commit --no-ff -s ort "$dp" || python3 "$scripts/resolve-porting.py"
  test "$(git write-tree)" = eeafcfef1fc88dbce19dab4f1f43d20e2c07900a
  git commit -m 'Combine sheng #224 and #222 without changing upstream display defaults'
  git -C drivers/QcomDwc3 fetch --no-tags --depth=2 https://github.com/UniXNU/QcomDwc3.git "$usb"
  git -C drivers/QcomDwc3 checkout --detach "$usb"
  test "$(git -C drivers/QcomDwc3 rev-parse 'HEAD^{tree}')" = 154ebde6e5a50cc675933c123129de2267bf74f5
  python3 - <<'PY'
import pathlib, tomllib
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
  git add -- board.toml drivers/QcomDwc3
  git commit -m 'Enable external DP scanout with the QcomDwc3 #3 USB-C hooks'
)
# Use the same source through both the in-tree path and the plugin builder.
nm_head="$(git -C NativeMetal rev-parse HEAD)"
git -C UniXNU/drivers/NativeMetal fetch --no-tags --update-shallow "$root/NativeMetal" HEAD
git -C UniXNU/drivers/NativeMetal checkout --detach "$nm_head"
test "$(git -C UniXNU/drivers/NativeMetal rev-parse 'HEAD^{tree}')" = 0155120ee2956ff04fbb1ec5d6bfc273bd611b49
git -C device log -1 --format='sheng %H %T'
git -C NativeMetal log -1 --format='NativeMetal %H %T'
