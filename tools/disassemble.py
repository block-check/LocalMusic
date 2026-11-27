#!/usr/bin/env python3
"""Decode an explicitly selected raw ARM/Thumb byte range using LLVM.

Offsets are file offsets, not Mach-O virtual addresses. The caller must establish
the correct slice, code range, mode and load address independently. Output is
instruction decoding, not recovered Objective-C source or control-flow analysis.
"""

import argparse
import ctypes
import ctypes.util
from pathlib import Path
import sys


def integer(value):
    return int(value, 0)


def read_range(path, offset, size):
    """Read only the requested range; reject truncation and invalid bounds."""
    if offset < 0 or size <= 0:
        raise ValueError("offset must be nonnegative and size must be positive")
    with open(path, "rb") as source:
        length = source.seek(0, 2)
        if offset > length or size > length - offset:
            raise ValueError("requested range exceeds file bounds")
        source.seek(offset)
        data = source.read(size)
    if len(data) != size:
        raise ValueError("input changed or was truncated while reading")
    return data


class Decoder:
    def __init__(self, mode, library=None):
        if mode not in ("arm", "thumb"):
            raise ValueError("mode must be arm or thumb")
        candidates = [library] if library else [
            ctypes.util.find_library("LLVM-18"),
            ctypes.util.find_library("LLVM"),
            "/usr/lib/x86_64-linux-gnu/libLLVM-18.so",
        ]
        errors = []
        for name in candidates:
            if not name:
                continue
            try:
                self.lib = ctypes.CDLL(name)
                break
            except OSError as error:
                errors.append(str(error))
        else:
            raise RuntimeError("LLVM shared library unavailable; use --library PATH: "
                               + "; ".join(errors))
        lib = self.lib
        try:
            for name in ("LLVMInitializeARMTargetInfo", "LLVMInitializeARMTarget",
                         "LLVMInitializeARMTargetMC", "LLVMInitializeARMDisassembler"):
                function = getattr(lib, name)
                function.argtypes = []
                function.restype = None
                function()
            lib.LLVMCreateDisasm.argtypes = [ctypes.c_char_p, ctypes.c_void_p,
                                            ctypes.c_int, ctypes.c_void_p, ctypes.c_void_p]
            lib.LLVMCreateDisasm.restype = ctypes.c_void_p
            lib.LLVMDisasmInstruction.argtypes = [
                ctypes.c_void_p, ctypes.POINTER(ctypes.c_uint8), ctypes.c_uint64,
                ctypes.c_uint64, ctypes.c_char_p, ctypes.c_size_t]
            lib.LLVMDisasmInstruction.restype = ctypes.c_size_t
            lib.LLVMDisasmDispose.argtypes = [ctypes.c_void_p]
            lib.LLVMDisasmDispose.restype = None
        except AttributeError as error:
            raise RuntimeError("LLVM library lacks ARM disassembler C API") from error
        triple = b"armv7-apple-ios6.0" if mode == "arm" else b"thumbv7-apple-ios6.0"
        self.context = lib.LLVMCreateDisasm(triple, None, 0, None, None)
        if not self.context:
            raise RuntimeError("LLVM could not create the ARM disassembler")
        self.mode = mode

    def close(self):
        if self.context:
            self.lib.LLVMDisasmDispose(self.context)
            self.context = None

    def decode(self, data, address=0):
        """Yield (address, raw bytes, instruction); keep undecodable bytes visible."""
        if not self.context:
            raise RuntimeError("decoder is closed")
        if address < 0 or address > 0xFFFFFFFF or len(data) > 0x100000000 - address:
            raise ValueError("range exceeds the ARMv7 32-bit address space")
        alignment = 4 if self.mode == "arm" else 2
        if address % alignment:
            raise ValueError("address must be aligned for the selected instruction mode")
        index = 0
        while index < len(data):
            # An ARM/Thumb instruction is at most four bytes. Never expose bytes
            # beyond the selected file range to the native decoder.
            chunk = data[index:index + 4]
            raw = (ctypes.c_uint8 * len(chunk)).from_buffer_copy(chunk)
            output = ctypes.create_string_buffer(1024)
            count = self.lib.LLVMDisasmInstruction(
                self.context, raw, len(chunk), address + index, output, len(output))
            if count and count <= len(chunk):
                instruction = " ".join(output.value.decode("utf-8", "replace").split())
            else:
                count = min(alignment, len(chunk))
                instruction = ".byte " + ", ".join("0x%02x" % b for b in chunk[:count])
                instruction += " ; undecoded"
            yield address + index, chunk[:count], instruction
            index += count


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("file", type=Path)
    parser.add_argument("--offset", type=integer, default=0, help="file offset (decimal or 0xhex)")
    parser.add_argument("--size", type=integer, required=True, help="number of bytes to decode")
    parser.add_argument("--address", type=integer, default=0, help="virtual start address, without Thumb bit")
    parser.add_argument("--mode", choices=("arm", "thumb"), required=True)
    parser.add_argument("--library", help="LLVM shared-library path")
    args = parser.parse_args(argv)
    decoder = None
    try:
        data = read_range(args.file, args.offset, args.size)
        decoder = Decoder(args.mode, args.library)
        for address, raw, instruction in decoder.decode(data, args.address):
            print("%08x  %-11s  %s" % (address, raw.hex(" "), instruction))
    except (OSError, ValueError, RuntimeError) as error:
        print("error: " + str(error), file=sys.stderr)
        return 1
    finally:
        if decoder:
            decoder.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
