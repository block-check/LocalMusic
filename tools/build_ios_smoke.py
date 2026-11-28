#!/usr/bin/env python3
"""Build an isolated UIKit/audio/Keychain fixture IPA; never install it."""
from pathlib import Path
import argparse
import hashlib
import json
import plistlib
import shutil
import subprocess
import zipfile

from signing import sign_app

ROOT = Path(__file__).resolve().parents[1]
BIN = ROOT / 'toolchain/linux/iphone/bin'
SDK = ROOT / 'toolchain/iPhoneOS6.1.sdk'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--profile', action='store_true', help='build a separate resource-sampling smoke IPA')
    args = parser.parse_args()
    name = 'LocalMusicSmokeProfile' if args.profile else 'LocalMusicSmoke'
    out = ROOT / ('build/runtime-smoke-profile' if args.profile else 'build/runtime-smoke')
    app = out / 'Payload' / (name + '.app')
    app.mkdir(parents=True, exist_ok=True)
    subprocess.run(['python3', str(ROOT / 'tools/make_audio_fixture.py')], cwd=ROOT, check=True)
    subprocess.run(['python3', str(ROOT / 'tools/make_mp3_fixture.py')], cwd=ROOT, check=True)
    shutil.copy2(ROOT / 'build/emulator-fixtures/test-tone.wav', app / 'test-tone.wav')
    shutil.copy2(ROOT / 'build/emulator-fixtures/test-tone.mp3', app / 'test-tone.mp3')
    objects = []
    sources = [ROOT / 'tests/ios/RuntimeSmokeApp.m', ROOT / 'App/LMNowPlayingController.m',
                   ROOT / 'App/LMCredentials.m', ROOT / 'App/LMAudioCoordinator.m',
                   ROOT / 'App/LMStreamProxy.m', ROOT / 'App/LMHTTPRules.c',
                   ROOT / 'App/LMAPIClient.m', ROOT / 'App/LMSearchJSON.m', ROOT / 'App/LMSearchResults.m', ROOT / 'App/LMTransportRules.c']
    if args.profile:
        sources.append(ROOT / 'tests/ios/ResourceSampler.m')
    checked_sources = sources + sorted((ROOT / 'App').glob('*.h'))
    inputs = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in checked_sources}
    for source in sources:
        obj = out / (source.stem + '.o')
        subprocess.run([str(BIN / 'clang'), '-target', 'armv7-apple-ios6.0', '-isysroot', str(SDK),
                        '-mthumb', '-fblocks', '-fno-objc-arc', '-Os', '-Wall', '-Wextra',
                        '-Wno-unused-parameter', *(['-DLM_PROFILE=1'] if args.profile else []),
                        '-I' + str(ROOT / 'App'), '-c', str(source), '-o', str(obj)], check=True)
        objects.append(str(obj))
    exe = app / name
    subprocess.run([str(BIN / 'ld'), '-arch', 'armv7', '-iphoneos_version_min', '6.0',
                    '-syslibroot', str(SDK), '-o', str(exe), *objects, '-lSystem', '-lobjc',
                    '-framework', 'Foundation', '-framework', 'UIKit', '-framework', 'Security',
                    '-framework', 'AVFoundation', '-framework', 'MediaPlayer', '-framework', 'CoreMedia',
                    '-framework', 'ImageIO', '-framework', 'CoreGraphics'], check=True)
    exe.chmod(0o755)
    info = plistlib.loads((ROOT / 'App/Info.plist').read_bytes())
    info.update(CFBundleIdentifier='org.localmusic.legacy.smoke.profile' if args.profile else 'org.localmusic.legacy.smoke',
                CFBundleExecutable=name, CFBundleDisplayName='LocalMusic Smoke Profile' if args.profile else 'LocalMusic Test', CFBundleName=name)
    (app / 'Info.plist').write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
    for icon in (ROOT / 'App').glob('*.png'):
        shutil.copy2(icon, app / icon.name)
    if (ROOT / 'App/Assets').is_dir():
        shutil.copytree(ROOT / 'App/Assets', app / 'Assets', dirs_exist_ok=True)
    entitlements = sign_app(BIN / 'ldid', exe, info['CFBundleIdentifier'],
                            out / 'signing-entitlements.plist')
    if inputs != {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in checked_sources}:
        raise RuntimeError('Smoke sources changed during build; rerun after edits finish')
    ipa = out / (name + '.ipa')
    with zipfile.ZipFile(ipa, 'w', zipfile.ZIP_DEFLATED) as archive:
        for file in sorted(app.rglob('*')):
            if file.is_file():
                archive.write(file, file.relative_to(out))
    manifest = dict(ipa_sha256=hashlib.sha256(ipa.read_bytes()).hexdigest(), profile_instrumentation=args.profile,
                    source_sha256=inputs, signing_entitlements=entitlements,
                    device_status='NOT_TESTED_ON_IOS')
    (out / 'build-manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print('Built, NOT RUN:', ipa)
    print('Fixture includes production loopback streaming and isolated real Keychain; execution remains unverified until launched on iOS.')


if __name__ == '__main__':
    main()
