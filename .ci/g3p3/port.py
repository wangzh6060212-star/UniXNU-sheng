"""Backport the v1.1.1 fingerprint service and key-store integration to Gen3."""
from pathlib import Path as P
import hashlib, shutil, tomllib, subprocess
def git(repo,*args):
    return subprocess.check_output(['git','-C',repo,*args],text=True).strip()
def integrate(board,core,source,runtime,bind):
    files=['package/'+x for x in ['KeyStoreProbe.cpp','AksDiagExport.h','ShengFingerprint.h','FingerprintProbe.cpp']]
    files+=['scripts/'+x+'.py' for x in ['build-fingerprint-app','download-sheng-firmware','extract-sheng-firmware','extract-fpcsheng','stage-fingerprint-firmware']]
    for f in files:
        shutil.copy2(source/f,board/f)
    bp=board/'board.toml'
    text=bp.read_text()
    def args(s):
        return tomllib.loads(s)['os_overrides']['macos-27.3-26C5035r']['payload']['kernel_args']
    initial=args(text)
    assert hashlib.sha256(' '.join(initial).encode()).hexdigest()=='d58c7e3070164ef1baa5825ba969b6ecbf7362f6f7585fb769cbfd05fb793449'
    old=next(l for l in text.splitlines() if 'aks-data-identity=2' in l and '"materialize-library-apple=0"' in l)
    new=old.replace('"aks-data-identity=2"','"aks-data-identity=1", "aks-keybag=1"').rstrip()[:-1]+', "cam=0", "gpu-acd=1", "gpu-ifpc=1", "build-tag=g3p3"]'
    text=text.replace(old,new)
    opts=args(text)
    assert len(' '.join(opts).encode())<1000 and len({v.split('=')[0] for v in opts})==len(opts)
    assert not any(v.startswith(('data-reset','passcode-reset')) for v in opts)
    print('G3P3 boot args:',len(' '.join(opts)),hashlib.sha256(' '.join(opts).encode()).hexdigest())
    bp.write_text(text)
    path=core/'scripts/build-boot-runtime.py'
    before=path.read_text()
    official=runtime.read_text()
    a='def build_fingerprint_runtime('
    b='def build_power_bridge_runtime('
    code=before[:before.index(a)]+official[official.index(a):official.index(b)]+before[before.index(b):]
    assert 'libexec / ' in code and 'sheng-biometricd' in code
    compile(code,str(path),'exec')
    path.write_text(code)
    dest=core/'profiles/os/macos-27.3-26C5035r/patches/xnu-12377/macos-addon-sbin.patch'
    assert bind.read_text().replace(', {"/private/var/ngpu/libexec", "/usr/libexec"}','')==dest.read_text()
    shutil.copyfile(bind,dest)
if __name__=='__main__':
    assert git('device','rev-parse','HEAD')=='749fe12feea50b5901e2e844cba672b1f756d515'
    assert git('official','rev-parse','HEAD')=='989cd27e39b52b74dad43d1f2b20541111d936ca'
    assert git('touch','rev-parse','HEAD')=='efd6177d0dc3057c9be8e8e601cdad8f61c10648'
    assert git('newcore','rev-parse','HEAD')=='8d507acef18c003e276199af3a72edecf27fa881'
    integrate(P('device'),P('UniXNU'),P('official'),P('newcore/scripts/build-boot-runtime.py'),P('newcore/profiles/os/macos-27.3-26C5035r/patches/xnu-12377/macos-addon-sbin.patch'))
    mod='drivers/AppleKeyStoreState'
    sha='25b0619fcd700be9e3d0289c7a6b7404a6f69df5'
    assert git('newcore','rev-parse','HEAD:'+mod)==sha
    git('UniXNU/'+mod,'fetch','--depth=1','origin',sha)
    git('UniXNU/'+mod,'checkout','--detach',sha)
    git('UniXNU','add',mod)
    assert git('UniXNU','rev-parse',':'+mod)==sha
