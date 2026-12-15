#!/usr/bin/env python3
"""Deterministic preflight for DMG layout contract; Finder review still required."""
import argparse
import json
from pathlib import Path
from PIL import Image


def overlaps(a,b):
    return max(a[0],b[0]) < min(a[2],b[2]) and max(a[1],b[1]) < min(a[3],b[3])


def validate(folder):
    spec=json.loads((folder/'layout.json').read_text(encoding='utf-8'))
    assert spec['version']==2, 'Unexpected manifest version'
    w,h=spec['window_points']; n=spec['icon_size_pt']
    with Image.open(folder/'background.png') as im:
        assert im.size==(w,h), f'Incorrect standard background {im.size}'
    with Image.open(folder/'background@2x.png') as im:
        assert im.size==(2*w,2*h), f'Incorrect Retina background {im.size}'
    zones=spec['icon_safe_zones']; pos=spec['icon_centers']
    assert len(pos)==2 and 'app' in pos and 'applications' in pos
    for key,(x,y) in pos.items():
        assert 20+n/2<x<w-20-n/2, f'{key}: x outside safe content bounds'
        assert 30+n/2<y<h-60-n/2, f'{key}: y outside safe content bounds'
        zone=zones[key]
        assert zone[0]<=x-n/2 and zone[2]>=x+n/2
        assert zone[1]<=y-n/2 and zone[3]>=y+n/2
    assert not overlaps(zones['app'],zones['applications'])
    assert len(spec['artwork_elements'])>=4
    for el in spec['artwork_elements']:
        bbox=el['bbox']
        assert bbox[0]>=10 and bbox[1]>=8 and bbox[2]<=w-10 and bbox[3]<=h-7, (el['key'],bbox)
        for key,zone in zones.items():
            assert not overlaps(bbox,zone), (el['key'],key,bbox,zone)
    assert spec['background_1x_px']==[w,h]
    assert spec['background_2x_px']==[2*w,2*h]
    return {'result':'PASS','window_points':spec['window_points'],'icon_centers':pos,
            'verified_elements':len(spec['artwork_elements']),
            'limits':'Static geometry only; actual mounted Finder UI requires visual acceptance'}

if __name__=='__main__':
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('artwork_dir',type=Path)
    a=ap.parse_args()
    print(json.dumps(validate(a.artwork_dir),indent=2))
