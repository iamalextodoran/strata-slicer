#!/usr/bin/env python3
"""Scores what Strata's Prepare suggests for the 20 test models against answers.json.

  tests/setups/score.py path/to/strata     Prepare alone, no AI: the baseline an AI has to beat

A model passes when the first suggestion lies on an allowed side, uses supports only if needed, fits or says it doesn't,
and adds a brim where one is needed.
"""
import json, os, subprocess, sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
strata = sys.argv[1]
answers = json.load(open(os.path.join(HERE, 'answers.json')))
GOALS = {'balanced', 'strong', 'looks', 'fast'}


def run(name):
    a = answers[name]
    out = subprocess.run([strata, 'setup', os.path.join(HERE, name + '.stl'), a['goal'], '--json'], capture_output=True, text=True, timeout=60)
    if out.returncode: return name, a, None, out.stderr.strip()
    return name, a, json.loads(out.stdout), None


def judge(a, r):
    s = r['suggestions'][0]; why = []
    if not a['fits']:
        if s['fits'] or not s['warnings']: why.append('should say it does not fit')
        return why
    if not s['fits']: why.append('says it does not fit')
    if 'any' not in a['down'] and s['down'] not in a['down']: why.append(f"lies {s['down']}, wanted {'/'.join(a['down'])}")
    sup = s['settings'].get('supports', 'off' if True else None)
    on = s['settings'].get('supports') == 'on' or (s['supportVolume'] > 30 and s['settings'].get('supports') != 'off')
    if a['supports'] is False and on: why.append(f"supports on ({s['supportVolume']:.0f} mm³)")
    if a['supports'] is True and not on: why.append('needs supports')
    if a['spin'] and not s['spin']: why.append('should turn on the bed to fit')
    brim = s['settings'].get('adhesion') == 'brim'
    if a.get('brim') and not brim: why.append('needs a brim')
    if a.get('brim_if_up') and s['down'] == '-z' and not brim: why.append('stands tall, needs a brim')
    return why


with ThreadPoolExecutor(4) as pool: results = list(pool.map(run, answers))
good = 0; times = []
for name, a, r, err in results:
    if err: print(f'✗ {name:14} {err}'); continue
    why = judge(a, r); times.append(r['ms']); s = r['suggestions'][0]
    good += not why
    print(f"{'✓' if not why else '✗'} {name:14} {a['goal']:8} {s['title'][:34]:34} {', '.join(why)}")
print(f'\n{good} of {len(answers)} good. Analysis took {min(times):.0f}–{max(times):.0f} ms per model.')
sys.exit(0 if good >= 16 else 1)
