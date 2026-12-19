#!/bin/bash
set -euo pipefail
export MACOSX_DEPLOYMENT_TARGET=14.0
out="$RUNNER_TEMP/ShengControl"
mkdir -p "$out"
bundle="$out/小米平板控制中心.app"
exe="$bundle/Contents/MacOS/ShengControl"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
opts=(-swift-version 5 -target arm64-apple-macos14.0 -parse-as-library)
echo 'Checking shell and automation syntax'
/bin/sh -n LockPolicy.sh
/bin/bash -n LockPolicy.sh
python3 - <<'PY'
from pathlib import Path
import plistlib,subprocess,textwrap,re,hashlib
source=Path("LockPolicy.sh").read_text()
assert 'system.login.console' not in source and 'authorizationdb write' not in source
assert '"##' not in source and '\\##(' not in source
Path("Policy.swift").write_text('let lockPolicyProgram = ##"""\n'+source+'\n"""##\n')
osa=Path('Lock.swift').read_text().split('let script = """')[1].split('"""')[0]
subprocess.run(['osacompile','-o','Lock.scpt','-'],text=True,input=textwrap.dedent(osa),check=True)
fields=dict(CFBundleName='小米平板控制中心',CFBundleDisplayName='小米平板控制中心',
 CFBundleDevelopmentRegion='zh_CN',CFBundlePackageType='APPL',CFBundleVersion='1',
 CFBundleIdentifier='local.sheng.tablet.control',CFBundleExecutable='ShengControl',
 CFBundleShortVersionString='1.0',CFBundleInfoDictionaryVersion='6.0',
 LSMinimumSystemVersion='14.0',NSHighResolutionCapable=True,
 CFBundleIconFile='AppIcon',NSPrincipalClass='NSApplication')
Path('Info.plist').write_bytes(plistlib.dumps(fields))
PY
plutil -lint Info.plist
cp Info.plist "$bundle/Contents/"
xcrun swiftc "${opts[@]}" Backend.swift BackendTests.swift -o "$out/Tests"
"$out/Tests"
xcrun swiftc "${opts[@]}" -O App.swift Backend.swift Lock.swift Policy.swift -o "$exe"
xcrun swift Icon.swift
iconutil --convert icns AppIcon.iconset --output "$bundle/Contents/Resources/AppIcon.icns"
codesign --force --sign - --timestamp=none "$bundle"
codesign --verify --deep --strict --verbose=2 "$bundle"
lipo "$exe" -verify_arch arm64
file "$exe"
cd "$out"
ditto -c -k --keepParent --sequesterRsrc "$bundle" ShengControl.zip
mkdir recheck
ditto -x -k ShengControl.zip recheck
codesign --verify --deep --strict "recheck/小米平板控制中心.app"
shasum -a 256 ShengControl.zip > ShengControl.sha256
cat ShengControl.sha256
