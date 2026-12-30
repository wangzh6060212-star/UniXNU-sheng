"""Backport NativeMetal #155's two A740 defaults onto the verified G3P2 source."""
from hashlib import sha256
from pathlib import Path
import subprocess

UPSTREAM = "2ff51c48d99817a3ae586108388e8a3af4cd219b"
PATH = Path("cpp/pm4-a740/src/ib_writer.cpp")
BEFORE = "52af10e077e745f6f2628c01486b71c127e799a0749669ea657845523e53bde0"
DONOR = "bbdc700dbc235dc1e4af86cb1d2343f7b2e41631b5a037dc80809eef7414a163"
AFTER = "1d6f64ab3bdfdeba1094682d20d94b896a64251c390e95a203fbc388e5f08bac"


def verify(data, expected):
    actual = sha256(data).hexdigest()
    if actual != expected:
        raise SystemExit(f"Unexpected NativeMetal {PATH} hash {actual}, expected {expected}")


def backport(original, upstream):
    verify(original, BEFORE)
    verify(upstream, DONOR)
    for old, new, stop in (
        (b"    static const bool sDisableFastClearSync =",
         b"    // Default fast clear sync off on A740:",
         b"        if (ds_cleared) {"),
        (b"    static const bool sDisableCsTexUche =",
         b"    // On Adreno 740, skipping CACHE_CLEAN + CACHE_INVALIDATE7",
         b"    static const bool sDisableShaderUcheFastSync ="),
        (b"         (!sDisableCsTexUche &&", b"         (!disable_cs_tex_uche &&", b"\n"),
    ):
        start = original.index(old)
        donor = upstream.index(new)
        original = (original[:start] + upstream[donor:upstream.index(stop, donor)]
                    + original[original.index(stop, start):])
    verify(original, AFTER)
    return original


if __name__ == "__main__":
    source = subprocess.check_output(["git", "show", f"{UPSTREAM}:{PATH.as_posix()}"])
    PATH.write_bytes(backport(PATH.read_bytes(), source))
    print(f"Applied NativeMetal #155 to G3P2, {PATH} SHA-256 {AFTER}")
