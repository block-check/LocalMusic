#!/usr/bin/env python3
"""Encode a quiet synthetic 15-second MP3 for isolated iOS playback tests.

Uses an extracted Ubuntu LAME library; never installs system packages. No music,
network content or credentials are included. WAV fixture generation is separate.
"""
import argparse
import ctypes
import hashlib
import math
from pathlib import Path
import subprocess

ROOT = Path(__file__).resolve().parents[1]
PACKAGE = 'libmp3lame0_3.100-6build1_amd64.deb'
SHA256 = 'd739e9a3565f98b8b72a9e203a9a537bd1090af6cafb94c98adf8e27f9d3fb94'


def library_path():
    host = ROOT / 'toolchain/host'
    library = host / 'usr/lib/x86_64-linux-gnu/libmp3lame.so.0'
    if not library.exists():
        archive = host / 'downloads' / PACKAGE
        if not archive.is_file():
            raise RuntimeError('Download Ubuntu package libmp3lame0=3.100-6build1 into toolchain/host/downloads first (no system install needed).')
        if hashlib.sha256(archive.read_bytes()).hexdigest() != SHA256:
            raise RuntimeError('Unexpected LAME package checksum')
        subprocess.run(['dpkg-deb', '--extract', str(archive), str(host)], check=True)
    return library


def encode(output, seconds=15):
    library = ctypes.CDLL(str(library_path()))
    library.lame_init.argtypes = []
    library.lame_init.restype = ctypes.c_void_p
    library.lame_close.argtypes = [ctypes.c_void_p]
    library.lame_close.restype = ctypes.c_int
    for name in ['lame_set_in_samplerate', 'lame_set_num_channels', 'lame_set_brate', 'lame_set_mode', 'lame_set_quality']:
        function = getattr(library, name)
        function.argtypes = [ctypes.c_void_p, ctypes.c_int]
        function.restype = ctypes.c_int
    library.lame_init_params.argtypes = [ctypes.c_void_p]
    library.lame_init_params.restype = ctypes.c_int
    library.lame_encode_buffer.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_short),
                                          ctypes.POINTER(ctypes.c_short), ctypes.c_int,
                                          ctypes.POINTER(ctypes.c_ubyte), ctypes.c_int]
    library.lame_encode_buffer.restype = ctypes.c_int
    library.lame_encode_flush.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_ubyte), ctypes.c_int]
    library.lame_encode_flush.restype = ctypes.c_int
    library.lame_get_lametag_frame.argtypes = [ctypes.c_void_p, ctypes.POINTER(ctypes.c_ubyte), ctypes.c_size_t]
    library.lame_get_lametag_frame.restype = ctypes.c_size_t
    encoder = library.lame_init()
    if not encoder:
        raise RuntimeError('Could not initialize LAME')
    try:
        for name, value in [('lame_set_in_samplerate', 44100), ('lame_set_num_channels', 1),
                            ('lame_set_brate', 64), ('lame_set_mode', 3), ('lame_set_quality', 5)]:
            if getattr(library, name)(encoder, value) != 0:
                raise RuntimeError(name + ' failed')
        if library.lame_init_params(encoder) < 0:
            raise RuntimeError('LAME parameter initialization failed')
        buffer = (ctypes.c_ubyte * 70000)()
        output.parent.mkdir(parents=True, exist_ok=True)
        with output.open('wb') as target:
            for second in range(seconds):
                # 5% full-scale, mono 440Hz. Generated content only.
                pcm = (ctypes.c_short * 44100)(*[int(1638 * math.sin(2 * math.pi * 440 * (second + n / 44100))) for n in range(44100)])
                count = library.lame_encode_buffer(encoder, pcm, pcm, 44100, buffer, len(buffer))
                if count < 0:
                    raise RuntimeError('LAME encode failed: ' + str(count))
                target.write(bytes(buffer[:count]))
            count = library.lame_encode_flush(encoder, buffer, len(buffer))
            if count < 0:
                raise RuntimeError('LAME flush failed')
            target.write(bytes(buffer[:count]))
        # Replace the reserved first frame with its finalized Info/LAME tag so
        # AVPlayer can discover duration/seek metadata before all bytes arrive.
        count = library.lame_get_lametag_frame(encoder, buffer, len(buffer))
        if not count or count > len(buffer):
            raise RuntimeError('LAME duration/seek tag unavailable')
        with output.open('r+b') as target:
            if target.read(3) == b'ID3':
                raise RuntimeError('Unexpected ID3 header before reserved LAME frame')
            target.seek(0)
            target.write(bytes(buffer[:count]))
    finally:
        library.lame_close(encoder)
    return output


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=ROOT / 'build/emulator-fixtures/test-tone.mp3')
    args = parser.parse_args()
    result = encode(args.output)
    print('Generated synthetic 15-second 64kbps mono MP3:', result, result.stat().st_size, 'bytes')


if __name__ == '__main__':
    main()
