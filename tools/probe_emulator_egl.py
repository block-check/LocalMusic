#!/usr/bin/env python3
"""Actually create software desktop OpenGL via local Mesa EGL and read pixels."""
import ctypes as C
import json
from pathlib import Path
import subprocess
import sys
from bootstrap_emulator import BASE, environment


def probe():
    lib = C.CDLL(str(BASE / 'deps/usr/lib/x86_64-linux-gnu/libEGL.so.1'))
    pointer = C.c_void_p
    def fn(name, result, arguments):
        function = getattr(lib, name); function.restype = result; function.argtypes = arguments; return function
    error = fn('eglGetError', C.c_uint, [])
    get_display = fn('eglGetPlatformDisplay', pointer, [C.c_uint, pointer, C.POINTER(C.c_int)])
    display = get_display(0x31DD, None, None) # EGL_PLATFORM_SURFACELESS_MESA
    init = fn('eglInitialize', C.c_uint, [pointer, C.POINTER(C.c_int), C.POINTER(C.c_int)])
    major, minor = C.c_int(), C.c_int()
    if not display or not init(display, C.byref(major), C.byref(minor)):
        raise RuntimeError('eglInitialize failed: %#x' % error())
    bind = fn('eglBindAPI', C.c_uint, [C.c_uint])
    if not bind(0x30A2): # EGL_OPENGL_API, as used by the emulator
        raise RuntimeError('eglBindAPI desktop OpenGL failed: %#x' % error())
    choose = fn('eglChooseConfig', C.c_uint, [pointer, C.POINTER(C.c_int), C.POINTER(pointer), C.c_int, C.POINTER(C.c_int)])
    attrs = (C.c_int * 13)(0x3033, 1, 0x3040, 8, 0x3024, 8, 0x3023, 8, 0x3022, 8, 0x3021, 8, 0x3038)
    config, count = pointer(), C.c_int()
    if not choose(display, attrs, C.byref(config), 1, C.byref(count)) or not count.value:
        raise RuntimeError('eglChooseConfig failed: %#x' % error())
    create = fn('eglCreateContext', pointer, [pointer, pointer, pointer, C.POINTER(C.c_int)])
    context_attrs = (C.c_int * 7)(0x3098, 3, 0x30FB, 3, 0x30FD, 1, 0x3038) # OpenGL 3.3 core
    context = create(display, config, None, context_attrs)
    pbuffer = fn('eglCreatePbufferSurface', pointer, [pointer, pointer, C.POINTER(C.c_int)])
    surface_attrs = (C.c_int * 5)(0x3057, 2, 0x3056, 2, 0x3038)
    surface = pbuffer(display, config, surface_attrs)
    current = fn('eglMakeCurrent', C.c_uint, [pointer, pointer, pointer, pointer])
    if not context or not surface or not current(display, surface, surface, context):
        raise RuntimeError('EGL context/surface setup failed: %#x' % error())
    gl = C.CDLL(str(BASE / 'deps/usr/lib/x86_64-linux-gnu/libGL.so.1'))
    gl.glGetString.restype = C.c_char_p; gl.glGetString.argtypes = [C.c_uint]
    info = {name: gl.glGetString(value).decode() for name, value in [('vendor',0x1F00),('renderer',0x1F01),('version',0x1F02)]}
    gl.glClearColor.argtypes = [C.c_float]*4; gl.glClear.argtypes = [C.c_uint]
    gl.glReadPixels.argtypes = [C.c_int,C.c_int,C.c_int,C.c_int,C.c_uint,C.c_uint,pointer]
    gl.glClearColor(0.2,0.4,0.6,1.0); gl.glClear(0x4000)
    pixel = (C.c_ubyte * 4)(); gl.glReadPixels(0,0,1,1,0x1908,0x1401,pixel)
    if any(abs(int(pixel[i])-expected)>1 for i,expected in enumerate([51,102,153,255])):
        raise RuntimeError('Unexpected rendered pixel: '+str(list(pixel)))
    info['pixel'] = list(pixel); info['egl'] = '%d.%d' % (major.value,minor.value); info['status'] = 'PASS'
    print(json.dumps(info,indent=2))
    current(display,None,None,None)
    fn('eglDestroySurface', C.c_uint,[pointer,pointer])(display,surface)
    fn('eglDestroyContext', C.c_uint,[pointer,pointer])(display,context)
    fn('eglTerminate', C.c_uint,[pointer])(display)


if __name__=='__main__':
    if '--child' in sys.argv:
        probe()
    else:
        subprocess.run([sys.executable,str(Path(__file__).resolve()),'--child'],env=environment(),check=True)
