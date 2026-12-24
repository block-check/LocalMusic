#!/usr/bin/env python3
"""Build a local iOS 6 ARMv7 app using an externally supplied Apple SDK."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import zipfile

from signing import sign_app

ROOT = Path(__file__).resolve().parents[1]
from mbedtls_config import config_flags, require_library, sha256 as tls_sha256, HEADER as TLS_CONFIG_HEADER


def tool(name, default):
    local = ROOT / 'toolchain/linux/iphone/bin' / default
    value = os.environ.get(name, str(local) if local.is_file() else default)
    found = shutil.which(value)
    if not found:
        raise RuntimeError('%s not found: %s' % (name, value))
    return found


def run(args):
    print('+', ' '.join(str(x) for x in args), flush=True)
    subprocess.run([str(x) for x in args], check=True)


def source_hashes(profile=False):
    paths = sorted(p for directory in ['App', 'third_party']
                   for p in (ROOT / directory).rglob('*') if p.is_file())
    paths.extend([ROOT / 'LICENSE', ROOT / 'LICENSING.md'])
    if profile:
        paths.append(ROOT / 'tests/ios/ResourceSampler.m')
    return {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true', help='check build prerequisites only')
    parser.add_argument('--profile', action='store_true', help='build a separate instrumented profile IPA; do not overwrite the release')
    parser.add_argument('--local-library', action='store_true', help='include the optional Documents library and offline file saving')
    args = parser.parse_args()
    errors = []
    if not shutil.which('convert'):
        errors.append('ImageMagick convert is required for PNG UI previews.')
    resolved = {}
    for name, default in [('CLANG', 'clang'), ('LD64', 'ld'), ('LDID', 'ldid')]:
        try:
            resolved[name] = tool(name, default)
        except RuntimeError as exc:
            errors.append(str(exc))
    sdk_text = os.environ.get('SDKROOT', str(ROOT / 'toolchain/iPhoneOS6.1.sdk'))
    sdk = Path(sdk_text)
    for relative in ['usr/include/objc/objc.h', 'usr/lib/libSystem.dylib',
                     'System/Library/Frameworks/UIKit.framework/Headers/UIKit.h',
                     'System/Library/Frameworks/AVFoundation.framework/Headers/AVFoundation.h']:
        if not sdk_text or not (sdk / relative).exists():
            errors.append('SDKROOT missing iPhoneOS SDK file: ' + relative)
    tls_include = ROOT / 'toolchain/mbedtls-3.6.8/include'
    tls_library = ROOT / 'toolchain/mbedtls-armv7/libmbedtls-all.a'
    for required in [tls_include / 'mbedtls/ssl.h', tls_library, ROOT / 'App/cacert.pem']:
        if not required.is_file():
            errors.append('Missing TLS dependency: ' + str(required))
    if tls_library.is_file():
        try:
            require_library(tls_library, 'armv7-apple-ios6.0')
        except RuntimeError as exc:
            errors.append(str(exc))
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        return 2
    print('Prerequisites found; ARMv7 compiler/linker support is verified during build.')
    if args.check:
        return 0
    inputs = source_hashes(args.profile)
    name = 'LocalMusicProfile' if args.profile else 'LocalMusic'
    out = ROOT / 'build/profile' if args.profile else ROOT / 'build'
    if args.local_library:
        out = ROOT / 'build/profile-local-library' if args.profile else ROOT / 'build/local-library'
    app = out / 'Payload' / (name + '.app')
    if app.exists():
        shutil.rmtree(app)
    app.mkdir(parents=True)
    objects = []
    sources = sorted((ROOT / 'App').glob('*.m')) + sorted((ROOT / 'App').glob('*.c'))
    if not args.local_library:
        sources = [source for source in sources if source.name not in {'LPLibraryController.m', 'LMLibraryIndex.m'}]
    if args.profile:
        sources.append(ROOT / 'tests/ios/ResourceSampler.m')
    for source in sources:
        obj = out / (source.stem + '.o')
        run([resolved['CLANG'], '-target', 'armv7-apple-ios6.0', '-isysroot', sdk,
             '-mthumb', '-fno-objc-arc', '-fblocks', '-Os', '-Wall', '-Wextra',
             '-DMBEDTLS_PLATFORM_MS_TIME_ALT', *config_flags(), '-DLM_ENABLE_LOCAL_LIBRARY=' + str(int(args.local_library)), '-I', tls_include,
             '-I', ROOT / 'App', '-c', source, '-o', obj])
        objects.append(obj)
    if not objects:
        raise RuntimeError('No Objective-C sources found')
    executable = app / name
    run([resolved['LD64'], '-arch', 'armv7', '-iphoneos_version_min', '6.0',
         '-syslibroot', sdk, '-dead_strip', '-o', executable, *objects, tls_library, '-lSystem', '-lobjc',
         '-framework', 'Foundation', '-framework', 'UIKit', '-framework', 'AVFoundation',
         '-framework', 'Security', '-framework', 'MediaPlayer', '-framework', 'CoreMedia',
         '-framework', 'ImageIO', '-framework', 'CoreGraphics'])
    executable.chmod(0o755)
    with (ROOT / 'App' / 'Info.plist').open('rb') as f:
        info = plistlib.load(f)
    info['UIFileSharingEnabled'] = args.local_library
    if args.profile:
        info.update(CFBundleIdentifier='org.localmusic.legacy.profile', CFBundleExecutable=name,
                    CFBundleName=name, CFBundleDisplayName='LocalMusic Profile')
    with (app / 'Info.plist').open('wb') as f:
        plistlib.dump(info, f, fmt=plistlib.FMT_BINARY)
    for asset in (ROOT / 'App').glob('*.png'):
        shutil.copy2(asset, app / asset.name)
    if (ROOT / 'App/Assets').is_dir():
        for asset in (ROOT / 'App/Assets').rglob('*.png'):
            destination = app / 'Assets' / asset.relative_to(ROOT / 'App/Assets')
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(asset, destination)
    shutil.copy2(ROOT / 'App/cacert.pem', app / 'cacert.pem')
    notices = app / 'Licenses'
    notices.mkdir()
    for notice in (ROOT / 'third_party').iterdir():
        if notice.is_file():
            shutil.copy2(notice, notices / notice.name)
    for notice_name in ['LICENSE', 'LICENSING.md']:
        shutil.copy2(ROOT / notice_name, notices / notice_name)
    settings = ROOT / 'App/Settings.bundle'
    if settings.is_dir():
        shutil.copytree(settings, app / 'Settings.bundle')
    # Ad-hoc signing is for a suitably configured jailbroken device only.
    entitlements = sign_app(resolved['LDID'], executable, info['CFBundleIdentifier'],
                            out / 'signing-entitlements.plist')
    if source_hashes(args.profile) != inputs:
        raise RuntimeError('Source or resources changed during build; rerun after edits finish')
    ipa = out / (name + '.ipa')
    with zipfile.ZipFile(ipa, 'w', zipfile.ZIP_DEFLATED) as archive:
        for file in sorted(app.rglob('*')):
            if file.is_file():
                archive.write(file, file.relative_to(out))
    manifest = {'ipa_sha256': hashlib.sha256(ipa.read_bytes()).hexdigest(),
                'source_sha256': inputs,
                'mbedtls_sha256': hashlib.sha256(tls_library.read_bytes()).hexdigest(),
                'mbedtls_config_sha256': tls_sha256(TLS_CONFIG_HEADER),
                'target': 'armv7-apple-ios6.0',
                'profile_instrumentation': args.profile,
                'local_library': args.local_library,
                'compiled_sources': [str(source.relative_to(ROOT)) for source in sources],
                'signing_entitlements': entitlements,
                'device_status': 'NOT_TESTED_ON_IOS'}
    from render_ui_previews import generate_versioned as generate_ui_previews
    preview = generate_ui_previews(out / 'previews')
    if source_hashes(args.profile) != inputs:
        raise RuntimeError('Source changed during preview rendering; rebuild after source freeze')
    manifest['ui_previews'] = {'kind': preview['kind'], 'directory': 'previews/' + preview['version'],
                              'artifact_sha256': preview['artifact_sha256']}
    (out / 'build-manifest.json').write_text(json.dumps(manifest, indent=2) + '\n')
    print('Created', ipa)
    print('Ad-hoc signed; installation and playback on iOS 6.1.6 still require device testing.')
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (RuntimeError, subprocess.CalledProcessError, OSError) as exc:
        print('Build failed: %s' % exc, file=sys.stderr)
        sys.exit(1)
