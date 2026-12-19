#!/usr/bin/env python3
"""Merge pinned #83 onto upstream NativeMetal with #81 already integrated."""
import os
from pathlib import Path
import re
import subprocess as sp

BASE = 'db624fa171b0a414a6fd400b20a479749941d123'
COMMON = '82c2454f2289ec37954a408a5d9f8cbb690046c2'
P81 = '7079ab9fc0364ce6b15c704716e888fc3dc39928'
P83 = '215d18827682721199cb2b2aa374536a0c40783d'
TREE81 = 'dbfa2c5f87940336273726f4aed546f85f9e5c79'
TREE = '0155120ee2956ff04fbb1ec5d6bfc273bd611b49'
AIR = 'cpp/air-to-nir/src/air_to_nir_cabi.cpp'
AT = 'cpp/air-to-nir/tests/test_air_v6_unit.cpp'
MM = 'objc/NativeAdrenoMetalV2/NativeAdrenoMetalV2.mm'
MT = 'objc/NativeAdrenoMetalV2/tests/nmv2_objc_runtime_test.mm'
GIT = ['git', '-c', 'merge.conflictStyle=merge', '-c', 'rerere.enabled=false',
       '-c', 'commit.gpgSign=false', '-c', 'merge.stat=false']


def check(ok, msg):
    if not ok:
        raise SystemExit(msg)


def git(*args):
    return sp.check_output(GIT + list(args), text=True)


def once(text, old, new):
    check(text.count(old) == 1, 'Expected one occurrence of ' + old)
    return text.replace(old, new, 1)


def section(text, first, stop):
    a = text.index(first)
    return text[a:text.index(stop, a)]


def resolve():
    expected = {AIR, AT, MM, MT}
    check(set(git('diff', '--name-only', '--diff-filter=U').splitlines()) == expected,
          'Unexpected conflict set')
    marker = re.compile(r'^<<<<<<< [^\n]+\n(.*?)^=======\n(.*?)^>>>>>>> [^\n]+\n', re.M | re.S)

    # Preserve both cache feature flags. Distinguish these shaders from standalone #83.
    text, n = marker.subn(lambda m: m[2], Path(AIR).read_text())
    check(n == 1 and '-nof16div' in text and '-ldgpre' in text, 'AIR revision conflict')
    Path(AIR).write_text(once(text, 'air-to-nir-v117-tpcap', 'air-to-nir-v117-p81-tpcap'))

    # Keep #83's CPU mapping failure cleanup, but use #81's valid A740 null
    # descriptors for allocation and retirement, including reserved slot zero.
    def descriptor(m):
        if 'if (!_tier2' in m[2]:
            return m[2].split('        // Permanently reserve slot 0')[0] + m[1]
        return m[1]

    text, n = marker.subn(descriptor, Path(MM).read_text())
    check(n == 6, 'Tier-2 conflict count changed')
    for kind, flag in [('Tex', 'tex'), ('Smp', 'smp')]:
        push = f'            _tier2{kind}FreeSlots.push_back(s);\n'
        text = once(text, push + f'            {flag}Zeroed = YES;\n', push)
        check(f'if (!_tier2{kind}Heap.cpu_ptr)' in text, 'Missing CPU mapping guard')
    text = text.replace('reserved all-zero safe null descriptor', 'reserved safe null descriptor')
    Path(MM).write_text(text)

    # Both PRs insert independent suites immediately before main(). Keep both.
    main = 'int main() {'
    for file, first, call in [
        (AT, 'static void count_preamble_ldg_in_disasm(',
         '    if (!test_v36_tier2_load_global_no_preamble_hoist(ir3)) ++failures;'),
        (MT, 'static void test_tier2_bindless_always_bound_and_safe_fallback(',
         '        NMV2_RUN_TEST(test_tier2_bindless_always_bound_and_safe_fallback);'),
    ]:
        text = git('show', ':2:' + file)
        extra = git('show', ':3:' + file)
        tests = section(extra, first, main)
        check(call in extra, 'Unexpected test entrypoint')
        if file == AT:
            text = text.replace('air-to-nir-v116-', 'air-to-nir-v117-')
            text = text.replace('current v115 AIR', 'current v117 AIR')
            prior = '    if (!test_v118_fp16_ftz_div_widening(ir3)) ++failures;'
        else:
            helper = 'static bool nmv2_test_selected('
            header = section(extra, 'extern "C" void nm_v2_host_test_tier2_heap_info(', helper)
            text = once(text, helper, header + helper)
            # Test the actual packed fallback descriptors instead of zero bytes.
            old = section(tests, '    auto assertSlot0Zero', '    auto extractBindlessReg64')
            tests = once(tests, old, '''    auto assertNullSlots = [](const void *tex, const void *smp) {
        uint32_t t[16]{}, s[16]{};
        const NmA740SamplerDescParams params{};
        assert(tex && smp);
        assert(nm_a740_pack_null_texture_descriptor(t) == NM_EMIT_OK);
        assert(nm_a740_pack_sampler_descriptor(&params, s) == NM_EMIT_OK);
        assert(memcmp(tex, t, sizeof t) == 0 && memcmp(smp, s, sizeof s) == 0);
    };
''')
            tests = tests.replace('assertSlot0Zero(texCpu);\n        assertSlot0Zero(smpCpu);',
                                  'assertNullSlots(texCpu, smpCpu);')
            check(tests.count('assertNullSlots(texCpu, smpCpu);') == 4, 'Tier-2 test count')
            tests = tests.replace('zeroed', 'initialized')
            prior = '        NMV2_RUN_TEST(test_tier2_null_desc_gpu_handle_and_heap_cs_only_tiled63, dev);'
        text = once(text, main, tests + main)
        Path(file).write_text(once(text, prior, prior + '\n' + call))
    git('add', '--', *sorted(expected))
    git('diff', '--cached', '--check')
    tree = git('write-tree').strip()
    print('NativeMetal combined tree:', tree)
    check(tree == TREE, 'Unexpected combined tree')


def integrate():
    check(git('rev-parse', 'HEAD').strip() == BASE and not git('status', '--porcelain'),
          'Run inside a clean NativeMetal checkout at the #81 merge')
    check(git('rev-parse', 'HEAD^2').strip() == P81 and git('write-tree').strip() == TREE81,
          'Unexpected #81 parent or tree')
    check(git('merge-base', BASE, P83).strip() == COMMON, 'Unexpected #83 merge base')
    for role in ('AUTHOR', 'COMMITTER'):
        os.environ[f'GIT_{role}_NAME'] = 'Local graphics build'
        os.environ[f'GIT_{role}_EMAIL'] = 'graphics@localhost'
        os.environ[f'GIT_{role}_DATE'] = git('show', '-s', '--format=%cI', P83).strip()
    git('checkout', '--detach', BASE)
    result = sp.run(GIT + ['merge', '--no-ff', '--no-commit', '-s', 'ort', P83])
    check(result.returncode == 1, 'Expected the four reviewed #83 conflicts')
    resolve()
    git('commit', '-m', 'Integrate NativeMetal #83 with packed A740 null descriptors')
    check(git('rev-parse', 'HEAD').strip() == '176ea2fdcaeee9d17d84f660f588cc1d4b99cc10',
          'Unexpected NativeMetal commit')


if __name__ == '__main__':
    integrate()
