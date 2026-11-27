#!/usr/bin/env python3
"""Build a local iOS 6 ARMv7 app using an externally supplied Apple SDK."""
import argparse
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]


def tool(name, default):
    value = os.environ.get(name, default)
    found = shutil.which(value)
    if not found:
        raise RuntimeError('%s not found: %s' % (name, value))
    return found


def run(args):
    print('+', ' '.join(str(x) for x in args), flush=True)
    subprocess.run([str(x) for x in args], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true', help='check build prerequisites only')
    args = parser.parse_args()
    errors = []
    resolved = {}
    for name, default in [('CLANG', 'clang'), ('LD64', 'ld64'), ('LDID', 'ldid')]:
        try:
            resolved[name] = tool(name, default)
        except RuntimeError as exc:
            errors.append(str(exc))
    sdk_text = os.environ.get('SDKROOT', '')
    sdk = Path(sdk_text)
    for relative in ['usr/include/objc/objc.h', 'usr/lib/libSystem.dylib',
                     'System/Library/Frameworks/UIKit.framework/Headers/UIKit.h',
                     'System/Library/Frameworks/AVFoundation.framework/Headers/AVFoundation.h']:
        if not sdk_text or not (sdk / relative).exists():
            errors.append('SDKROOT missing iPhoneOS SDK file: ' + relative)
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        return 2
    print('Prerequisites found; ARMv7 compiler/linker support is verified during build.')
    if args.check:
        return 0
    out = ROOT / 'build'
    app = out / 'Payload' / 'LocalMusic.app'
    if app.exists():
        shutil.rmtree(app)
    app.mkdir(parents=True)
    objects = []
    for source in sorted((ROOT / 'App').glob('*.m')):
        obj = out / (source.stem + '.o')
        run([resolved['CLANG'], '-target', 'armv7-apple-ios6.0', '-isysroot', sdk,
             '-mthumb', '-fno-objc-arc', '-fblocks', '-Os', '-Wall', '-Wextra',
             '-I', ROOT / 'App', '-c', source, '-o', obj])
        objects.append(obj)
    if not objects:
        raise RuntimeError('No Objective-C sources found')
    executable = app / 'LocalMusic'
    run([resolved['LD64'], '-arch', 'armv7', '-iphoneos_version_min', '6.0',
         '-syslibroot', sdk, '-o', executable, *objects, '-lSystem', '-lobjc',
         '-framework', 'Foundation', '-framework', 'UIKit', '-framework', 'AVFoundation'])
    executable.chmod(0o755)
    with (ROOT / 'App' / 'Info.plist').open('rb') as f:
        info = plistlib.load(f)
    with (app / 'Info.plist').open('wb') as f:
        plistlib.dump(info, f, fmt=plistlib.FMT_BINARY)
    for asset in (ROOT / 'App').glob('*.png'):
        shutil.copy2(asset, app / asset.name)
    # Ad-hoc signing is for a suitably configured jailbroken device only.
    run([resolved['LDID'], '-S', executable])
    ipa = out / 'LocalMusic.ipa'
    with zipfile.ZipFile(ipa, 'w', zipfile.ZIP_DEFLATED) as archive:
        for file in sorted(app.rglob('*')):
            if file.is_file():
                archive.write(file, file.relative_to(out))
    print('Created', ipa)
    print('Ad-hoc signed; installation and playback on iOS 6.1.6 still require device testing.')
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (RuntimeError, subprocess.CalledProcessError, OSError) as exc:
        print('Build failed: %s' % exc, file=sys.stderr)
        sys.exit(1)
