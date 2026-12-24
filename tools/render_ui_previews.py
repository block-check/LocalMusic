#!/usr/bin/env python3
"""Render approximate Player previews from the same C frames used by UIKit.

No device, emulator, credentials or network access is used. Control appearance,
font metrics, scrolling and cover transitions are not a UIKit rendering test.
"""
import argparse
import base64
import hashlib
import html
import json
import math
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
from import_legacy_assets import decode_preview, png_dimensions, png_chunks, chunk, SIGNATURE

ROOT = Path(__file__).resolve().parents[1]
FIELDS = ('cover', 'title', 'artist', 'progress', 'repeat', 'time', 'wave', 'status', 'like', 'done', 'loading')
CASES = ((320, 372, False), (320, 392, False), (480, 320, True))


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def geometry():
    """Compile and execute the actual production placement code, not a copy."""
    binary = Path(os.environ.get('LM_LLVM_BIN', ROOT/'toolchain/linux/iphone/bin'))
    for name in ('clang', 'llvm-link', 'lli'):
        if not (binary/name).is_file():
            raise RuntimeError('Preview generation needs bootstrapped clang, llvm-link and lli.')
    source = ['#include "LMPlayerLayout.h"', 'extern int printf(const char *, ...);',
              'int main(void) {', 'printf("[");']
    for index, (width, height, landscape) in enumerate(CASES):
        factory = 'LMPlayerLayoutMakeLandscape' if landscape else 'LMPlayerLayoutMake'
        source.append('{ LMPlayerLayout p=%s(%d,%d);' % (factory,width,height))
        prefix = ('%s{"width":%d,"height":%d,"landscape":%d,"contentHeight":%%g'
                  % (',' if index else '',width,height,landscape))
        source.append('printf(%s, (double)p.contentHeight);' % json.dumps(prefix))
        for field in FIELDS:
            source.append('printf(%s, (double)p.%s.x,(double)p.%s.y,(double)p.%s.width,(double)p.%s.height);'
                          % (json.dumps(',"%s":[%%g,%%g,%%g,%%g]' % field),field,field,field,field))
        source.append('printf("}"); }')
    source += ['printf("]\\n"); return 0; }']
    with tempfile.TemporaryDirectory(prefix='localmusic-ui-preview-') as name:
        temporary = Path(name)
        harness = temporary/'frames.c'
        harness.write_text('\n'.join(source))
        objects = []
        for index, path in enumerate((ROOT/'App/LMPlayerLayout.c', harness)):
            output = temporary/('frames%d.bc' % index)
            subprocess.run([str(binary/'clang'), '-target', 'x86_64-unknown-linux-gnu',
                            '-I', str(ROOT/'App'), '-Wall', '-Wextra', '-Werror',
                            '-emit-llvm', '-c', str(path), '-o', str(output)],
                           check=True, capture_output=True, text=True)
            objects.append(str(output))
        linked = temporary/'frames.bc'
        subprocess.run([str(binary/'llvm-link'), *objects, '-o', str(linked)],
                       check=True, capture_output=True, text=True)
        result = subprocess.run([str(binary/'lli'), str(linked)], check=True,
                                capture_output=True, text=True, timeout=30)
        return json.loads(result.stdout)


def rect(frame, fill, stroke=None, radius=0):
    x, y, width, height = frame
    return '<rect x="%g" y="%g" width="%g" height="%g" rx="%g" fill="%s"%s/>' % (
        x, y, width, height, radius, fill, ' stroke="%s"' % stroke if stroke else '')


def text(frame, label, size=14, color='#222', weight='normal', anchor='middle'):
    x, y, width, height = frame
    at = x + width/2 if anchor == 'middle' else x + 5
    return '<text x="%g" y="%g" font-size="%g" fill="%s" font-weight="%s" text-anchor="%s">%s</text>' % (
        at, y+height/2+size*.35, size, color, weight, anchor, html.escape(label))


def button(frame, label):
    return rect(frame, '#edf1f7', '#9ba5b3', 7) + text(frame, label, 13, '#24568f', 'bold')


def icon(frame, name):
    raw=(ROOT/'App/Assets'/(name+'.png')).read_bytes()
    width,height=png_dimensions(raw)
    payload=base64.b64encode(decode_preview(raw)).decode('ascii')
    return '<image x="%g" y="%g" width="%g" height="%g" xlink:href="data:image/png;base64,%s"/>' % (
        frame[0]+(frame[2]-width)/2,frame[1]+(frame[3]-height)/2,width,height,payload)


def spinner(frame):
    x,y,w,h=frame;cx=x+w/2;cy=y+h/2
    pieces=['<g aria-label="Loading audio">']
    for i in range(12):
        a=i*math.pi/6
        pieces.append('<line x1="%g" y1="%g" x2="%g" y2="%g" stroke="#666" stroke-width="2" opacity="%g"/>' %
            (cx+5*math.cos(a),cy+5*math.sin(a),cx+8*math.cos(a),cy+8*math.sin(a),.15+.85*i/11))
    return ''.join(pieces)+'</g>'


def svg_preview(layout, version, scroll=0, preparing=False):
    width, view_height = layout['width'], layout['height']
    phone_height = view_height+108  # status20 + navigation44 + toolbar44.
    footer = 64
    parts = ['<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" '
             'width="%d" height="%d" viewBox="0 0 %d %d">' %
             (width*2, (phone_height+footer)*2, width, phone_height+footer),
             '<defs><linearGradient id="bar" x2="0" y2="1"><stop stop-color="#e1e6ed"/>'
             '<stop offset="1" stop-color="#9ba9bd"/></linearGradient>'
             '<linearGradient id="button" x2="0" y2="1"><stop stop-color="#fff"/>'
             '<stop offset="1" stop-color="#e6edf6"/></linearGradient>'
             '<clipPath id="viewport"><rect x="0" y="64" width="%d" height="%d"/></clipPath></defs>' % (width, view_height),
             '<g font-family="Nimbus Sans, sans-serif">', rect([0,0,width,phone_height+footer], '#fff'),
             rect([0,0,width,20], '#202020'), text([0,0,width,20], '9:41', 12, '#fff', 'bold'),
             rect([0,20,width,44], '#b9c5d5', '#8b98ab'),
             button([8,27,64,30], 'Tracks'), button([width-112,27,50,30], 'Follow'),
             button([width-58,27,50,30], 'Liked'),
             '<g transform="translate(0,%g)">' % (64-scroll)]
    cover = layout['cover']
    parts += [rect(cover,'#e8ebee','#cbd1d7',2), text(cover,'ARTWORK',20,'#929ba6','bold'),
              text(layout['title'],'Selected track' if preparing else 'Current track',16,'#222','bold'),
              text(layout['artist'],'Artist',14,'#0066cc')]
    fraction = 0 if preparing else .37
    if preparing: parts.append(spinner(layout['loading']))
    x,y,w,h = layout['progress']
    parts += [rect([x+2,y+h/2-2,w-4,4],'#c4cbd3',None,2),
              rect([x+2,y+h/2-2,(w-4)*fraction,4],'#4483cf',None,2),
              '<circle cx="%g" cy="%g" r="8" fill="#f7f7f7" stroke="#9ca3ac"/>' % (x+2+(w-4)*fraction,y+h/2)]
    repeat = layout['repeat']
    asset = ROOT/'App/Assets/player_repeat_off.png'
    if asset.is_file():
        payload = base64.b64encode(decode_preview(asset.read_bytes())).decode('ascii')
        parts.append('<image x="%g" y="%g" width="21" height="16" xlink:href="data:image/png;base64,%s"/>' %
                     (repeat[0]+(repeat[2]-21)/2,repeat[1]+(repeat[3]-16)/2,payload))
    parts += [text(layout['time'],'0:00 / 3:45' if preparing else '1:23 / 3:45',12,'#555'),button(layout['wave'],'My Wave'),
              text(layout['status'],'Cached lyrics' if preparing else 'Lyrics unavailable',12,'#555')]
    bottom = layout['contentHeight']
    for number, line in enumerate(('Lyrics appear here when available.', 'Tap a timed line to seek.')):
        parts.append(text([8,bottom+number*32,width-16,32],line,14,'#333'))
    parts += ['</g>',rect([0,0,width,20],'#202020'),text([0,0,width,20],'9:41',12,'#fff','bold'),
              rect([0,20,width,44],'#b9c5d5','#8b98ab'),
              button([8,27,64,30],'Tracks'),button([width-112,27,50,30],'Follow'),button([width-58,27,50,30],'Liked'),
              rect([0,phone_height-44,width,44],'#b9c5d5','#929eaf'),
              button([8,phone_height-37,70,30],'Shuffle'),
              icon([88,phone_height-44,40,44],'player_prev'),
              icon([136,phone_height-44,40,44],'player_play'),
              icon([184,phone_height-44,40,44],'player_next'),
              button([width-80,phone_height-37,72,30],'Player'),
              rect([0,phone_height,width,footer],'#fff4d8'),
              text([0,phone_height+4,width,18],'LAYOUT PREVIEW — NOT UIKIT',11,'#664900','bold'),
              text([0,phone_height+22,width,16], 'LocalMusic %s · view %d×%d points' % (version,width,view_height),10,'#665b44'),
              text([0,phone_height+38,width,18],'Audio pending; selected metadata visible.' if preparing else 'Shared frames; approximate fonts and controls.',10,'#665b44'),'</g></svg>']
    return ''.join(parts)


def svg_landscape(layout, version, preparing=False):
    width,height=layout['width'],layout['height']
    footer=64
    parts=['<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="%d" height="%d" viewBox="0 0 %d %d">' %
           (width*2,(height+footer)*2,width,height+footer),
           '<defs><linearGradient id="button" x2="0" y2="1"><stop stop-color="#fff"/>'
           '<stop offset="1" stop-color="#e6edf6"/></linearGradient></defs>',
           '<g font-family="Nimbus Sans, sans-serif">',rect([0,0,width,height+footer],'#fff'),
           rect(layout['cover'],'#e8ebee','#cbd1d7',2),text(layout['cover'],'ARTWORK',20,'#929ba6','bold'),
           text(layout['title'],'Selected track' if preparing else 'Current track',18,'#222','bold'),text(layout['artist'],'Artist',14,'#0066cc'),
           text(layout['done'],'Done',15,'#0d5cb8','bold')]
    fraction = 0 if preparing else .37
    if preparing: parts.append(spinner(layout['loading']))
    x,y,w,h=layout['progress']
    parts += [rect([x+2,y+h/2-2,w-4,4],'#c4cbd3',None,2),
              rect([x+2,y+h/2-2,(w-4)*fraction,4],'#4483cf',None,2),
              '<circle cx="%g" cy="%g" r="8" fill="#f7f7f7" stroke="#9ca3ac"/>' % (x+2+(w-4)*fraction,y+h/2)]
    tx,ty,tw,th=layout['time']
    parts.append('<text x="%g" y="%g" font-size="12" fill="#555" text-anchor="end">%s</text>' % (tx+tw,ty+th/2+4,'0:00 / 3:45' if preparing else '1:23 / 3:45'))
    top=layout['title'][1]
    center=x+w/2
    step=min(54,(w-44)/2)
    parts += [icon([center-step-22,top+168,44,44],'player_prev'),
              icon([center-22,top+168,44,44],'player_play'),
              icon([center+step-22,top+168,44,44],'player_next'),
              text(layout['like'],'Liked',15,'#0d5cb8','bold'),
              rect([0,height,width,footer],'#fff4d8'),
              text([0,height+4,width,18],'LAYOUT PREVIEW — NOT UIKIT',11,'#664900','bold'),
              text([0,height+22,width,16],'LocalMusic %s · view %d×%d points' % (version,width,height),10,'#665b44'),
              text([0,height+38,width,18],'Audio pending; selected metadata visible.' if preparing else 'Shared frames; approximate fonts and controls.',10,'#665b44'),'</g></svg>']
    return ''.join(parts)


def generate(output, png='required'):
    output = Path(output)
    output.mkdir(parents=True, exist_ok=True)
    convert = shutil.which('convert')
    if not convert:
        raise RuntimeError('PNG previews require ImageMagick convert.')
    inputs = {str(path.relative_to(ROOT)): sha256(path) for path in
              (ROOT/'App/LMPlayerLayout.h', ROOT/'App/LMPlayerLayout.c', Path(__file__).resolve(),
               ROOT/'App/Info.plist', ROOT/'App/Assets/player_repeat_off.png',ROOT/'tools/import_legacy_assets.py',
               ROOT/'App/Assets/player_prev.png',ROOT/'App/Assets/player_play.png',ROOT/'App/Assets/player_next.png',
               ROOT/'App/LMNowPlayingController.m',ROOT/'App/LMLandscapePlayerController.m')}
    version = plistlib.loads((ROOT/'App/Info.plist').read_bytes())['CFBundleShortVersionString']
    entries = []
    with tempfile.TemporaryDirectory(prefix='localmusic-preview-render-') as name:
        scratch = Path(name)
        for index, layout in enumerate(geometry()):
            variants = [('landscape-3gs' if layout['landscape'] else 'portrait-3gs' if index == 0 else 'portrait-view392',0,False)]
            if index == 0:
                variants.append(('portrait-3gs-controls',max(0,layout['contentHeight']-layout['height']),False))
                variants.append(('portrait-3gs-loading',0,True))
            elif layout['landscape']:
                variants.append(('landscape-3gs-loading',0,True))
            for title, scroll, preparing in variants:
                source = scratch/(title+'.svg')
                source.write_text(svg_landscape(layout,version,preparing) if layout['landscape'] else svg_preview(layout,version,scroll,preparing),encoding='utf-8')
                target = output/(title+'.png')
                result = subprocess.run([convert,'-background','white',str(source),'-strip',str(target)],
                                        capture_output=True,text=True,timeout=45)
                if result.returncode:
                    raise RuntimeError('ImageMagick could not render the offline PNG preview.')
                chunks = png_chunks(target.read_bytes())
                target.write_bytes(SIGNATURE+b''.join(chunk(kind,value) for kind,value in chunks
                    if kind not in (b'tIME',b'tEXt',b'zTXt',b'iTXt')))
                entries.append(dict(name=title,view_bounds=[layout['width'],layout['height']],
                    scroll=scroll,playback_state='preparing' if preparing else 'ready',frames={key:layout[key] for key in FIELDS},artifacts=[target.name]))
    if any(sha256(ROOT/path) != value for path,value in inputs.items()):
        raise RuntimeError('Preview inputs changed during rendering; regenerate after source freeze.')
    notice = ('Approximate layout previews, not UIKit screenshots. Player rectangles come from '
              'the same LMPlayerLayout.c code as the app. Fonts, native control chrome, animation, '
              'accessibility and runtime scrolling are not verified. Sample content only; no account requests.')
    manifest = dict(kind='OFFLINE_LAYOUT_PREVIEW_NOT_UIKIT',version=version,notice=notice,
                    input_sha256=inputs,png_scale=2,cases=entries)
    manifest['artifact_sha256'] = {name:sha256(output/name) for entry in entries for name in entry['artifacts']}
    for legacy in output.iterdir():
        if legacy.is_file() and (legacy.suffix in ('.svg','.html') or legacy.name=='manifest.json'):
            legacy.unlink()
    print('Generated %d offline Player PNG previews in %s (not UIKit screenshots).' % (len(entries),output))
    return manifest


def generate_versioned(output, png='required'):
    version = plistlib.loads((ROOT/'App/Info.plist').read_bytes())['CFBundleShortVersionString']
    if not isinstance(version,str) or not re.fullmatch(r'[0-9]+(?:\.[0-9]+)*',version):
        raise ValueError('Preview version must be a dotted numeric application version.')
    output = Path(output)
    manifest = generate(output/version,png)
    metadata = output.parent/'preview-manifests'
    metadata.mkdir(parents=True,exist_ok=True)
    (metadata/(version+'.json')).write_text(json.dumps(manifest,indent=2)+'\n')
    return manifest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=ROOT/'build/previews')
    parser.add_argument('--png', choices=('required',),default='required')
    args = parser.parse_args()
    generate_versioned(args.output,args.png)


if __name__ == '__main__':
    main()
