#!/usr/bin/env python3
"""Generate a quiet synthetic WAV for isolated player/runtime tests."""
import argparse
import math
from pathlib import Path
import struct
import wave


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=Path('build/emulator-fixtures/test-tone.wav'))
    args = parser.parse_args()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(args.output), 'wb') as output:
        output.setparams((1, 2, 44100, 0, 'NONE', 'not compressed'))
        for second in range(5):
            samples = [int(1638 * math.sin(2 * math.pi * 440 * (second + n / 44100))) for n in range(44100)]
            output.writeframes(struct.pack('<44100h', *samples))
    print('Generated synthetic 5-second mono WAV:', args.output)


if __name__ == '__main__':
    main()
