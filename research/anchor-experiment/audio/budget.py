#!/usr/bin/env python3
"""How many of an episode's twelve Margins the app's landmark scan reaches before its 24 MB budget ends.   python budget.py WORKDIR KBPS [PART/PARTS]

The app sends every Margin of a streamed episode in one scan (StreamedPodcastLandmarks.swift). P placed, . not placed."""
import os, sys, tempfile
from run import *

def scan(work, e, eps, R, kbps):
    f = f'{tempfile.gettempdir()}/{e}.{kbps}.mp3'
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-i', f'{work}/{e}.light.mp3', '-b:a', f'{kbps}k', '-abr', '0', '-write_xing', '0', f], check=True)
    ep = Episode(work, eps[e]); s = plan(work, ep)['sender'][0]; v = sorted((r for r in R if r['ep'] == e), key=lambda r: r['t'])
    o = swift([dict(op='land', sender=f'{work}/{e}.sender.mp3', listener=f, times=[int(s.places(ep.time[r['t']])[-1] * 1000) for r in v])])[0]; os.remove(f)
    return dict(ep=e, kbps=kbps, map=''.join('P' if o['placed'].get(str(i), -1) >= 0 else '.' for i in range(len(v))), stop=o['stop'], mb=round(o['bytes'] / 2 ** 20, 1))

if __name__ == '__main__':
    work, kbps = sys.argv[1], int(sys.argv[2]); k, n = map(int, (sys.argv[3] if len(sys.argv) > 3 else '0/1').split('/'))
    eps = {e['id']: e for e in json.load(open(f'{work}/manifest.json'))}
    R = [r for r in json.load(open(f'{work}/rows/landmark-test-copies_light.heavy.wrong.json')) if r['copy'] == 'light']
    for e in sorted({r['ep'] for r in R})[k::n]: print(json.dumps(scan(work, e, eps, R, kbps)), flush=True)
