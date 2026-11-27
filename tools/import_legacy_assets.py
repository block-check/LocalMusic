#!/usr/bin/env python3
"""Inventory/copy selected original PNG bytes; decode CgBI previews for review.

Only explicit PNG basenames below are read from the user-provided IPA. No code,
libraries, hooks or executable files are extracted. Preview conversion is solely
for inspection; UIKit receives original byte-identical PNGs after selection.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import struct
import subprocess
import zipfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
SOURCE_SHA256 = 'c464806d04c805e493f6566eb28cd3e1be10577c1f2ac1c78be9ecd1fa24345d'
SIGNATURE = b'\x89PNG\r\n\x1a\n'
MAX_PNG = 4 * 1024 * 1024
MAX_PIXELS = 1024 * 1024
CANDIDATES = (
    'Icon', 'Icon-Small', 'about_icon', 'player_play', 'player_play_pressed',
    'player_pause', 'player_pause_pressed', 'player_next', 'player_next_pressed',
    'player_prev', 'player_prev_pressed', 'player_repeat_off', 'player_repeat_on',
    'player_repeat_track', 'player_shuffle_off', 'player_shuffle_on',
    'player_like', 'player_like_pressed', 'player_dislike', 'player_dislike_pressed',
    'download_icon', 'player_save_radio', 'player_save_radio_full', 'cover_placeholder',
    'player_cover_local', 'player_cover_big', 'find_icon', 'find_icon_activ',
    'pl_icon', 'pl_icon_activ', 'main_page_icon', 'main_page_icon_active',
    'radio_icon', 'radio_icon_activ', 'sett_icon', 'sett_icon_activ',
    'airplay', 'airplay_selected', 'cloud_icon', 'player_list',
)
REVIEWED_UI = (
    'player_play', 'player_play_pressed', 'player_pause', 'player_pause_pressed',
    'player_prev', 'player_prev_pressed', 'player_next', 'player_next_pressed',
    'cover_placeholder', 'download_icon', 'main_page_icon', 'main_page_icon_active',
    'find_icon', 'find_icon_activ', 'pl_icon', 'pl_icon_activ', 'player_list',
    'player_repeat_off', 'player_repeat_on', 'player_repeat_track',
    'player_shuffle_off', 'player_shuffle_on', 'radio_icon', 'radio_icon_activ',
)


class AssetError(ValueError):
    pass


def png_chunks(data):
    if len(data) > MAX_PNG or not data.startswith(SIGNATURE):
        raise AssetError('Invalid or oversized PNG')
    position = 8
    chunks = []
    while position < len(data):
        if len(data) - position < 12 or len(chunks) > 1000:
            raise AssetError('Truncated PNG or too many chunks')
        size = struct.unpack_from('>I', data, position)[0]
        if size > MAX_PNG or size > len(data) - position - 12:
            raise AssetError('PNG chunk outside file')
        kind = data[position + 4:position + 8]
        if any(not (65 <= c <= 90 or 97 <= c <= 122) for c in kind):
            raise AssetError('Invalid PNG chunk type')
        value = data[position + 8:position + 8 + size]
        crc = struct.unpack_from('>I', data, position + 8 + size)[0]
        if crc != zlib.crc32(kind + value) & 0xffffffff:
            raise AssetError('PNG CRC mismatch')
        chunks.append((kind, value))
        position += size + 12
        if kind == b'IEND':
            if size or position != len(data):
                raise AssetError('Data after PNG IEND')
            break
    if not chunks or chunks[-1][0] != b'IEND':
        raise AssetError('PNG has no IEND')
    headers = [value for kind, value in chunks if kind == b'IHDR']
    if len(headers) != 1 or len(headers[0]) != 13 or not any(kind == b'IDAT' for kind, _ in chunks):
        raise AssetError('PNG has invalid IHDR/IDAT layout')
    allowed_first = [kind for kind, _ in chunks[:2]]
    if allowed_first[0] != b'IHDR' and allowed_first != [b'CgBI', b'IHDR']:
        raise AssetError('Unexpected PNG header order')
    if sum(kind == b'CgBI' for kind, _ in chunks) > 1:
        raise AssetError('Duplicate CgBI chunk')
    if any(kind == b'CgBI' for kind, _ in chunks) and chunks[0][0] != b'CgBI':
        raise AssetError('CgBI must precede IHDR')
    return chunks


def png_dimensions(data):
    """Return checked width/height, including optimized PNGs with CgBI first."""
    chunks = png_chunks(data)
    header = next(value for kind, value in chunks if kind == b'IHDR')
    width, height = struct.unpack_from('>II', header)
    if not width or not height or width > 4096 or height > 4096 or width * height > MAX_PIXELS:
        raise AssetError('PNG dimensions exceed inspection limits')
    return width, height


def chunk(kind, value):
    return struct.pack('>I', len(value)) + kind + value + struct.pack('>I', zlib.crc32(kind + value) & 0xffffffff)


def paeth(a, b, c):
    p = a + b - c
    distances = (abs(p - a), abs(p - b), abs(p - c))
    return (a, b, c)[distances.index(min(distances))]


def decode_preview(data):
    chunks = png_chunks(data)
    width, height = png_dimensions(data)
    header = next(value for kind, value in chunks if kind == b'IHDR')
    _, _, depth, color, compression, filtering, interlace = struct.unpack('>IIBBBBB', header)
    if depth != 8 or color not in (2, 6) or compression or filtering or interlace:
        raise AssetError('Preview supports only non-interlaced 8-bit RGB/RGBA PNG')
    optimized = any(kind == b'CgBI' for kind, _ in chunks)
    bpp = 4 if color == 6 else 3
    stride = width * bpp
    expected = height * (stride + 1)
    compressed = b''.join(value for kind, value in chunks if kind == b'IDAT')
    inflater = zlib.decompressobj(-15 if optimized else zlib.MAX_WBITS)
    try:
        raw = inflater.decompress(compressed, expected + 1)
        if len(raw) > expected or inflater.unconsumed_tail:
            raise AssetError('PNG expands beyond declared dimensions')
        raw += inflater.flush(expected + 1 - len(raw))
    except zlib.error as error:
        raise AssetError('Invalid PNG deflate stream') from error
    if len(raw) != expected or not inflater.eof or inflater.unused_data:
        raise AssetError('Invalid PNG scanline length or trailing compressed data')
    previous = bytearray(stride)
    rows = bytearray()
    for y in range(height):
        position = y * (stride + 1)
        method = raw[position]
        row = bytearray(raw[position + 1:position + stride + 1])
        if method > 4:
            raise AssetError('Unknown PNG row filter')
        for x in range(stride):
            left = row[x - bpp] if x >= bpp else 0
            up = previous[x]
            upper_left = previous[x - bpp] if x >= bpp else 0
            predictor = (0, left, up, (left + up) // 2, paeth(left, up, upper_left))[method]
            row[x] = (row[x] + predictor) & 255
        rows.append(0)  # Standard PNG preview uses unfiltered rows.
        for x in range(0, stride, bpp):
            r, g, b = row[x:x + 3]
            a = row[x + 3] if bpp == 4 else 255
            if optimized:
                r, b = b, r
                if bpp == 4:
                    r, g, b = tuple(min(255, (c * 255 + a // 2) // a) if a else 0 for c in (r, g, b))
            rows.extend((r, g, b, a))
        previous = row
    standard_header = struct.pack('>IIBBBBB', width, height, 8, 6, 0, 0, 0)
    return SIGNATURE + chunk(b'IHDR', standard_header) + chunk(b'IDAT', zlib.compress(bytes(rows))) + chunk(b'IEND', b'')


def selected_entries(archive, names):
    infos = archive.infolist()
    if len(infos) > 10000 or sum(info.file_size for info in infos) > 512 * 1024 * 1024:
        raise AssetError('Oversized source archive')
    entries = {}
    for info in infos:
        path = PurePosixPath(info.filename)
        if path.is_absolute() or '..' in path.parts or '\\' in info.filename:
            raise AssetError('Unsafe archive path')
        if path.name not in names:
            continue
        if len(path.parts) != 3 or path.parts[0] != 'Payload' or not path.parts[1].endswith('.app'):
            continue
        if path.name in entries:
            raise AssetError('Ambiguous or duplicate selected asset')
        if (info.external_attr >> 16) & 0o170000 == 0o120000:
            raise AssetError('Selected assets cannot be symbolic links')
        if info.file_size > MAX_PNG or info.flag_bits & 1:
            raise AssetError('Oversized/encrypted selected asset')
        entries[path.name] = info
    missing = names - set(entries)
    if missing:
        raise AssetError('Selected PNG missing: ' + ', '.join(sorted(missing)))
    return entries


def prepare(ipa, originals, previews, names=None, expected_sha=SOURCE_SHA256):
    ipa, originals, previews = Path(ipa), Path(originals), Path(previews)
    if ipa.stat().st_size > 128 * 1024 * 1024:
        raise AssetError('Source archive exceeds size limit')
    actual_sha = hashlib.sha256(ipa.read_bytes()).hexdigest()
    if expected_sha and actual_sha != expected_sha:
        raise AssetError('Source IPA checksum mismatch')
    if names is None:
        names = {base + scale + '.png' for base in CANDIDATES for scale in ('', '@2x')}
    if any('/' in name or '\\' in name or not name.endswith('.png') for name in names):
        raise AssetError('Only explicit PNG basenames are accepted')
    records = []
    originals.mkdir(parents=True, exist_ok=True)
    previews.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(ipa) as archive:
        entries = selected_entries(archive, names)
        for name in sorted(entries):
            info = entries[name]
            with archive.open(info) as stream:
                data = stream.read(MAX_PNG + 1)
            if len(data) != info.file_size or len(data) > MAX_PNG:
                raise AssetError('Selected asset exceeds size limit')
            preview = decode_preview(data)
            (originals / name).write_bytes(data)
            (previews / name).write_bytes(preview)
            metadata = []
            for kind, value in png_chunks(data):
                if kind in (b'tEXt', b'iTXt'):
                    metadata.append(dict(kind=kind.decode('ascii'), text=value[:65536].decode('utf-8', 'replace')))
            records.append(dict(source=info.filename, filename=name, source_sha256=hashlib.sha256(data).hexdigest(),
                                original=str(originals / name), preview=str(previews / name),
                                dimensions=png_dimensions(data), metadata=metadata,
                                visual_review='pending', copied_to_app=False))
    manifest = dict(source_ipa_sha256=actual_sha, source_ipa=str(ipa), assets=records,
                    policy='Original PNG bytes preserved. Decoded previews are for inspection only. No executable/library copied.')
    (originals.parent / 'asset-import-manifest.json').write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + '\n')
    return manifest


def contact_sheets(previews):
    images = sorted(Path(previews).glob('*.png'))
    sheets = []
    cache = ROOT / 'build/asset-font-cache'
    cache.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, XDG_CACHE_HOME=str(cache))
    for page in range(0, len(images), 40):
        target = Path(previews).parent / ('asset-contact-%d.png' % (page // 40 + 1))
        args = ['montage', '-background', '#777777', '-fill', 'white', '-font', 'DejaVu-Sans', '-pointsize', '10']
        for image in images[page:page + 40]:
            args.extend(['-label', image.name, str(image)])
        args.extend(['-thumbnail', '96x80>', '-gravity', 'center', '-geometry', '170x116+4+4', '-tile', '5x', str(target)])
        subprocess.run(args, env=env, check=True)
        sheets.append(str(target))
    return sheets


def install_reviewed(ipa, app=ROOT / 'App', manifest_path=ROOT / 'docs/asset-manifest.json'):
    """Install exactly the assets approved after root's contact-sheet review."""
    ipa, app, manifest_path = Path(ipa), Path(app), Path(manifest_path)
    if ipa.stat().st_size > 128 * 1024 * 1024 or hashlib.sha256(ipa.read_bytes()).hexdigest() != SOURCE_SHA256:
        raise AssetError('Reviewed source IPA checksum mismatch')
    root_names = {base + scale + '.png' for base in ('Icon', 'Icon-Small') for scale in ('', '@2x')}
    ui_names = {base + scale + '.png' for base in REVIEWED_UI for scale in ('', '@2x')}
    records = []
    with zipfile.ZipFile(ipa) as archive:
        entries = selected_entries(archive, root_names | ui_names)
        # Validate every selected PNG before modifying any destination.
        payloads = {}
        for name, info in entries.items():
            with archive.open(info) as stream:
                data = stream.read(MAX_PNG + 1)
            if len(data) != info.file_size or len(data) > MAX_PNG:
                raise AssetError('Invalid reviewed PNG size')
            png_dimensions(data)
            payloads[name] = data
        for name in sorted(payloads):
            data = payloads[name]
            destination = app / name if name in root_names else app / 'Assets' / name
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(data)  # No re-encoding or metadata rewriting.
            records.append(dict(source_member=entries[name].filename,
                                destination='App/' + str(destination.relative_to(app)),
                                sha256=hashlib.sha256(data).hexdigest(), dimensions=png_dimensions(data),
                                original_bytes_preserved=True, visual_review='approved'))
    manifest = dict(source_ipa_filename=ipa.name, source_ipa_sha256=SOURCE_SHA256,
                    review='Root visually inspected the icon contact sheet and both 80-candidate sheets; no unwanted text or watermark was spotted in the selected images.',
                    review_scope='Selected PNG images only; no conclusion about source executable behavior.',
                    assets=records)
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    manifest_path.write_text(json.dumps(manifest, indent=2, ensure_ascii=False) + '\n')
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('ipa', type=Path)
    parser.add_argument('--originals', type=Path, default=ROOT / 'audit/asset-candidates')
    parser.add_argument('--previews', type=Path, default=ROOT / 'audit/asset-previews')
    parser.add_argument('--contact-sheets', action='store_true')
    parser.add_argument('--install-reviewed', action='store_true', help='copy only the fixed, visually approved PNG set into App, preserving original bytes')
    args = parser.parse_args()
    if args.install_reviewed:
        manifest = install_reviewed(args.ipa)
        print('Installed', len(manifest['assets']), 'visually approved original PNG files; hashes recorded in docs/asset-manifest.json.')
        return
    manifest = prepare(args.ipa, args.originals, args.previews)
    print('Prepared', len(manifest['assets']), 'original candidates and inspection-only previews; App assets unchanged.')
    if args.contact_sheets:
        print('\n'.join(contact_sheets(args.previews)))


if __name__ == '__main__':
    main()
