#!/usr/bin/env python3
"""Create a DMG background at correct 1x/2x sizes, a layout contract, and QA-only overlay.

The *installer* background never contains application icons or their Finder labels.
"""
from __future__ import annotations
import argparse
import colorsys
import json
import re
import subprocess
import tempfile
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

WINDOW = (720, 460)                         # logical content coordinates, points
ICON_CENTERS = {"app": (194, 274), "applications": (526, 274)}
ICON_SIZE = 104                             # native Finder icon size, points
LABEL_SIZE = 12                             # native Finder label size, points
CARD = (38, 177, 682, 379)
FOOTER_START = 397
# The restricted rectangles conservatively cover Finder's icon + text label.
ICON_SAFE_ZONES = {"app": (108, 216, 280, 362),
                   "applications": (440, 216, 612, 362)}


def color(value):
    if not isinstance(value, str) or not re.fullmatch(r"#[0-9a-fA-F]{6}", value):
        raise ValueError(f"Color must be #RRGGBB, got {value!r}")
    return tuple(int(value[j:j+2], 16) for j in (1, 3, 5))


def hexc(rgb):
    return '#' + ''.join(f'{round(min(255,max(0,v))):02X}' for v in rgb)


def blend(a, b, t):
    return tuple(round(x*(1-t)+y*t) for x,y in zip(a,b))


def luminance(rgb):
    v = [i / 255 for i in rgb]
    t = [i / 12.92 if i <= .04045 else ((i+.055)/1.055)**2.4 for i in v]
    return .2126*t[0] + .7152*t[1] + .0722*t[2]


def contrast(a,b):
    hi,lo=sorted((luminance(a),luminance(b)), reverse=True)
    return (hi+.05)/(lo+.05)


def accessible(fg,bg,ratio=4.5):
    if contrast(fg,bg)>=ratio:
        return fg
    target=(31,30,42) if contrast((31,30,42),bg)>=contrast((255,255,255),bg) else (255,255,255)
    for j in range(1,101):
        c=blend(fg,target,j/100)
        if contrast(c,bg)>=ratio:
            return c
    return target


def sample_icon(path):
    if not path or not Path(path).is_file():
        return None
    source=Path(path)
    with tempfile.TemporaryDirectory(prefix='dmg-icon-') as work:
        if source.suffix.lower()=='.icns':
            imagepath=Path(work)/'icon.png'
            try:
                subprocess.run(['sips','-s','format','png',str(source),'--out',str(imagepath)],
                               capture_output=True,check=True,timeout=20)
                source=imagepath
            except (OSError,subprocess.CalledProcessError,subprocess.TimeoutExpired):
                return None
        try:
            im=Image.open(source).convert('RGBA')
            im.thumbnail((128,128))
            scores={}
            for r,g,b,a in (im.get_flattened_data() if hasattr(im, 'get_flattened_data') else im.getdata()):
                if a<170: continue
                h,s,v=colorsys.rgb_to_hsv(r/255,g/255,b/255)
                if s<.24 or v<.20 or v>.95: continue
                key=(round(h*20)%20,round(s*4),round(v*4))
                old=scores.get(key,[0.0,0,0,0,0])
                old[0]+=s*(.5+.5*v);old[1]+=r;old[2]+=g;old[3]+=b;old[4]+=1
                scores[key]=old
            if not scores: return None
            _,r,g,b,n=max(scores.values(),key=lambda x:x[0])
            return (round(r/n),round(g/n),round(b/n))
        except (OSError,ValueError):
            return None


def font(size,bold=False):
    # size is actual PIXELS at the scale currently being rendered.
    mac=(['/System/Library/Fonts/Supplemental/Arial Bold.ttf',
          '/System/Library/Fonts/Supplemental/Helvetica Neue Bold.ttf'] if bold else
         ['/System/Library/Fonts/Supplemental/Arial.ttf',
          '/System/Library/Fonts/Supplemental/Helvetica Neue.ttf'])
    linux=['/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf' if bold else
           '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf']
    for path in mac+linux:
        try: return ImageFont.truetype(path, max(8,round(size)))
        except OSError: pass
    return ImageFont.load_default()


def arch_label(archs):
    s=set(archs or [])
    if 'arm64' in s and 'x86_64' in s: return 'Apple Silicon + Intel'
    if 'arm64' in s or 'arm64e' in s: return 'Apple Silicon'
    if 'x86_64' in s: return 'Intel'
    return None


def fitting_font(draw, text, nominal, max_w, min_size, bold=False, scale=2):
    for points in range(nominal,min_size-1,-1):
        f=font(points*scale,bold)
        if draw.textlength(text,font=f)<=max_w*scale:
            return f, points
    raise ValueError(f'Text too long for layout: {text!r}; use short subtitle/marketing name override')


def intersect(a,b):
    return max(a[0],b[0])<min(a[2],b[2]) and max(a[1],b[1])<min(a[3],b[3])


def render(inspection, config, out):
    app=inspection.get('app') or {}
    name=str(config.get('displayName') or config.get('name') or app.get('name') or '').strip()
    if not name: raise ValueError('No app name discovered; supply an actual .app or displayName for draft only')
    if len(name)>90 or any(c in name for c in '\r\n'):
        raise ValueError('App name is too long or contains line breaks')
    accent=config.get('primaryColor') or (inspection.get('brand') or {}).get('project_accent')
    origin='dmg.config.json' if config.get('primaryColor') else 'project accent asset'
    if not accent:
        sample=sample_icon(app.get('icon'))
        accent=hexc(sample) if sample else '#4D486F'
        origin='sampled app icon' if sample else 'neutral fallback'
    primary=color(accent)
    bg=color(config['backgroundColor']) if config.get('backgroundColor') else blend(primary,(255,255,255),.967)
    card=blend(bg,(255,255,255),.90)
    ink=accessible(blend(primary,(27,27,36),.26),bg)
    subtle=accessible(blend(primary,(104,100,116),.65),bg)
    border=blend(primary,(255,255,255),.81)
    subtitle=str(config.get('subtitle') or f'Drag {name} into Applications to install.')
    footer=str(config.get('footer') or config.get('footerOverride') or f'Then open {name} from Applications.')
    if config.get('compatibilityText'):
        compatibility=str(config['compatibilityText'])
        compat_source='config override (verify manually)'
    else:
        p=[]
        if app.get('min_macos'): p.append('macOS '+str(app['min_macos'])+'+')
        if arch_label(app.get('architectures')): p.append(arch_label(app['architectures']))
        compatibility='  ·  '.join(p)
        compat_source='actual bundle and executable' if len(p)==2 else 'partial bundle metadata'
    if not compatibility:
        # Do not emit unverified platform claims on a shipping background.
        compatibility=''
        compat_source='not available'
    if any('\n' in s or '\r' in s for s in (subtitle,footer,compatibility)):
        raise ValueError('Subtitle/footer cannot contain newlines')
    out.mkdir(parents=True,exist_ok=True)
    S=2
    im=Image.new('RGB',(WINDOW[0]*S,WINDOW[1]*S),bg)
    d=ImageDraw.Draw(im)
    placements=[]
    def text_at(key,value,x,top,nominal,min_size,max_w,fill,bold=False):
        f,points=fitting_font(d,value,nominal,max_w,min_size,bold=bold,scale=S)
        xx,yy=x*S,top*S
        # top-anchoring corrected for font's baseline metric.
        bbox=d.textbbox((xx,yy),value,font=f,anchor='lt')
        d.text((xx,yy),value,font=f,anchor='lt',fill=fill)
        placements.append({'key':key,'text':value,'bbox':[round(n/S,1) for n in bbox],'font_pt':points})
    def roundrect(xy,radius,**kwargs):
        d.rounded_rectangle(tuple(v*S for v in xy),radius=radius*S,**kwargs)
    # Background painter only: finder icons and labels are deliberately absent.
    roundrect((0,0,720,460),0,fill=bg)
    roundrect(CARD,24,fill=card,outline=border,width=2)
    text_at('wordmark',name.upper(),45,31,13,10,610,ink,bold=True)
    text_at('heading',f'Welcome to {name}',44,76,34,24,632,ink,bold=True)
    text_at('subtitle',subtitle,46,130,16,12,628,subtle)
    # Arrow is in the gap between the *icon-safe-zones*.
    y=274*S
    d.line((326*S,y,393*S,y),fill=ink,width=4)
    d.line((385*S,266*S,395*S,y),fill=ink,width=4)
    d.line((385*S,282*S,395*S,y),fill=ink,width=4)
    placements.append({'key':'arrow','bbox':[325,264,397,284]})
    text_at('footer',footer,45,394,14,11,630,ink)
    if compatibility:
        text_at('compatibility',compatibility,46,422,12,10,630,subtle)
    # Fail rather than ship art overlapping actual Finder item envelopes.
    for el in placements:
        for key,zone in ICON_SAFE_ZONES.items():
            if intersect(el['bbox'],zone):
                raise ValueError(f'Layout collision: {el["key"]} intersects {key} Finder zone')
        bounds=el['bbox']
        if bounds[0]<15 or bounds[1]<10 or bounds[2]>WINDOW[0]-15 or bounds[3]>WINDOW[1]-8:
            raise ValueError(f'Art outside safe window: {el["key"]} {bounds}')
    # Save exact 1x and 2x assets; do not feed the @2x PNG as 1x builder background.
    img1=im.resize(WINDOW,Image.Resampling.LANCZOS)
    img1.save(out/'background.png',optimize=True,dpi=(72,72))
    im.save(out/'background@2x.png',optimize=True,dpi=(144,144))
    # QA-only visual is separate from shipping artwork; preview includes simulated item positions.
    qa=img1.convert('RGBA')
    q=ImageDraw.Draw(qa)
    for ident,zone in ICON_SAFE_ZONES.items():
        q.rounded_rectangle(zone, radius=15, outline=(155,94,180,185),width=2)
    for ident,(x,y) in ICON_CENTERS.items():
        sz=ICON_SIZE; xy=(x-sz//2,y-sz//2,x+sz//2,y+sz//2)
        q.rounded_rectangle(xy, radius=24 if ident=='app' else 12,
                            fill=(124,108,220,180) if ident=='app' else (50,157,219,175),
                            outline=(255,255,255,220),width=2)
        marker='APP' if ident=='app' else 'APPS'
        ft=font(17,True)
        q.text((x,y),marker,font=ft,fill='white',anchor='mm')
        label=(name if ident=='app' else 'Applications')
        label_font=font(LABEL_SIZE)
        # Finder may use wrapping, so this is approximate, never a substitute for real Finder.
        if q.textlength(label,font=label_font)>154: label=label[:18]+'…'
        q.text((x,y+ICON_SIZE/2+8),label,font=label_font,fill=(50,50,58),anchor='mt')
    qa.convert('RGB').save(out/'layout-preview-QA-ONLY.png',optimize=True)
    manifest={
        'version':2,'app_name':name,'bundle_filename':app.get('bundle_name'),
        'app_version':app.get('version'),'app_path':app.get('path'),
        'primary_color':hexc(primary),'color_source':origin,
        'background_color':hexc(bg),'text_color':hexc(ink),
        'compatibility':compatibility,'compatibility_source':compat_source,
        'window_points':list(WINDOW),'background_1x_px':list(WINDOW),
        'background_2x_px':[WINDOW[0]*2,WINDOW[1]*2],
        'card_bbox':list(CARD),'icon_size_pt':ICON_SIZE,'label_size_pt':LABEL_SIZE,
        'icon_centers':{k:list(v) for k,v in ICON_CENTERS.items()},
        'icon_safe_zones':{k:list(v) for k,v in ICON_SAFE_ZONES.items()},
        'artwork_elements':placements,
        'background_1x':str((out/'background.png').resolve()),
        'background_2x':str((out/'background@2x.png').resolve()),
        'retina_note':'For dmgbuild, prefer multirepresentation TIFF made with tiffutil; inspect mounted Finder scaling.',
        'preview_note':'layout-preview-QA-ONLY.png uses placeholders; it is NOT the shipping background and NOT Finder proof.'
    }
    (out/'layout.json').write_text(json.dumps(manifest,indent=2,ensure_ascii=False)+'\n',encoding='utf-8')
    return manifest


def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--inspection',required=True)
    ap.add_argument('--config')
    ap.add_argument('--output-dir',required=True)
    args=ap.parse_args()
    data=json.loads(Path(args.inspection).read_text(encoding='utf-8'))
    config=(data.get('brand') or {}).get('config') or {}
    if args.config: config={**config,**json.loads(Path(args.config).read_text(encoding='utf-8'))}
    print(json.dumps(render(data,config,Path(args.output_dir)),indent=2,ensure_ascii=False))

if __name__=='__main__': main()
