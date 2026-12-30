import base64, json, os, shutil, subprocess, sys
from pathlib import Path
repo = Path(__file__).resolve().parents[2]
out = Path(sys.argv[1]) / 'tmp4587'
out.mkdir(parents=True, exist_ok=True)
log = open(out / 'run.log', 'w')
def say(*a):
    print(*a, file=log, flush=True)
def sh(cmd, **kw):
    say('$', cmd)
    r = subprocess.run(cmd, shell=True, cwd=repo, stdout=log, stderr=subprocess.STDOUT, timeout=2400, **kw)
    say('exit', r.returncode)
    return r.returncode
def b64(path, name):
    say(f'BEGIN64 {name}')
    say(base64.b64encode(Path(path).read_bytes()).decode())
    say('END64')
try:
    fixture = out / 'picture-only-figure.pdf'
    sh(f'swift research/tmp4587/fixture.swift "{fixture}"')
    b64(fixture, 'picture-only-figure.pdf')
    c1 = repo / 'research/C1'
    sh(f'python3 -m venv research/C1/.venv && research/C1/.venv/bin/pip install --quiet -r research/C1/requirements.txt')
    sh('research/C1/mac/sync-app-sources.sh && swift build --package-path research/C1/mac -c release')
    tool = repo / 'research/C1/mac/.build/release/c1-extract'
    # The fixture through the same code.
    froot = repo / 'research/tmp4587/root'
    (froot / 'corpus').mkdir(parents=True, exist_ok=True)
    (froot / 'cache/pdf').mkdir(parents=True, exist_ok=True)
    shutil.copy(fixture, froot / 'cache/pdf/fixture.pdf')
    (froot / 'corpus/manifest.json').write_text(json.dumps({'entries': [{'id': 'fixture'}]}))
    sh(f'"{tool}" --root "{froot}" --figure-clips "{out}/clips"')
    say((out / 'clips/fixture/summary.json').read_text())
    entries = json.loads((c1 / 'corpus/manifest.json').read_text())['entries']
    ids = [e['id'] for e in entries if e.get('license') in ('CC BY', 'CC BY 4.0') and 'image-only' not in e.get('tags', [])]
    chosen, textonly = [], None
    for pid in ids:
        if len(chosen) >= 3 and textonly or ids.index(pid) >= 30:
            break
        sh(f'research/C1/.venv/bin/python research/C1/tools/fetch.py --only {pid}')
        sh(f'"{tool}" --root research/C1 --figure-clips "{out}/clips" --only {pid}')
        summary = out / 'clips' / pid / 'summary.json'
        if not summary.exists():
            continue
        s = json.loads(summary.read_text())
        say('SUMMARY', json.dumps(s))
        if any(f.get('blank') is False for f in s['floats']):
            if len(chosen) < 3:
                chosen.append(pid)
        elif s['caption_floats'] == 0 and textonly is None:
            textonly = pid
    say('CHOSEN', chosen, 'TEXTONLY', textonly)
    for pid in chosen:
        for png in sorted((out / 'clips' / pid).glob('*.png')):
            small = png.with_suffix('.jpg')
            subprocess.run(['sips', '-Z', '700', '-s', 'format', 'jpeg', str(png), '--out', str(small)], stdout=log, stderr=log)
            b64(small, f'{pid}-{small.name}')
    # Import time: this branch against main, 5 runs each.
    sh('git worktree add -f /tmp/main4587 origin/main && cp research/C1/mac/sync-app-sources.sh /tmp/main4587/research/C1/mac/ && /tmp/main4587/research/C1/mac/sync-app-sources.sh && swift build --package-path /tmp/main4587/research/C1/mac -c release')
    main_tool = '/tmp/main4587/research/C1/mac/.build/release/c1-extract'
    timed = chosen + ([textonly] if textonly else [])
    times = {}
    for run in range(5):
        for label, binary in (('main', main_tool), ('branch', str(tool))):
            sh(f'"{binary}" --root research/C1 --v2 --only {" ".join(timed)}')
            for pid in timed:
                record = json.loads((c1 / f'cache/candidates/app-v2/{pid}.json').read_text())
                times.setdefault(pid, {}).setdefault(label, []).append(record.get('elapsed_ms'))
    for pid, t in times.items():
        med = {k: sorted(v)[2] for k, v in t.items()}
        say('TIMING', pid, med, t)
except Exception as error:
    say('STOPPED', repr(error))
