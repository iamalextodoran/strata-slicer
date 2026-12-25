#!/usr/bin/env python3
"""Uses the real app like a person and like an AI do, and checks what happened. Takes about a minute.

  tools/build-app.sh --checks && tools/check-app.py [folder for pictures] [--only calibration]

The app gets its own empty settings folder, so it never touches yours. A window shows up while this runs.
"""
import base64, json, math, os, re, select, shutil, struct, subprocess, sys, tempfile, threading, time, zipfile
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PROGRAMS = ROOT + '/build/test/Strata Slicer.app/Contents/MacOS/'
TMP = tempfile.mkdtemp(prefix='strata-check-')
ONLY = sys.argv.pop() if '--only' in sys.argv else None
if ONLY: sys.argv.remove('--only')
PICTURES = sys.argv[1] if len(sys.argv) > 1 else None
failed = []


def check(name, ok, why=''):
    print(('✓ ' if ok else '✗ ') + name + ('' if ok else f'\n    {why}'))
    if not ok: failed.append(name)


def mushroom(path):
    """A wide cap on a thin stem: 100 × 100 × 70 mm."""
    t = []
    for r, a, b in [(12, 0, 41), (50, 40, 70)]:
        for i in range(64):
            p, q = [(r * math.cos(k * math.pi / 32), r * math.sin(k * math.pi / 32)) for k in (i, (i + 1) % 64)]
            t += [((0, 0, a), (*q, a), (*p, a)), ((0, 0, b), (*p, b), (*q, b)), ((*p, a), (*q, a), (*q, b)), ((*p, a), (*q, b), (*p, b))]
    with open(path, 'wb') as f:
        f.write(b' ' * 80 + struct.pack('<I', len(t)))
        for tri in t: f.write(struct.pack('<12fH', 0, 0, 0, *[v for p in tri for v in p], 0))


def ball(path, n=720):
    """A ball 60 mm across with 2·n·n triangles, too many to slice quickly."""
    def at(i, j):
        a, b = math.pi * i / n, 2 * math.pi * j / n
        return (30 * math.sin(a) * math.cos(b) + 100, 30 * math.sin(a) * math.sin(b) + 100, 30 - 30 * math.cos(a))
    rows = [[at(i, j) for j in range(n)] for i in range(n + 1)]
    pack = struct.Struct('<12fH').pack
    with open(path, 'wb') as f:
        f.write(b' ' * 80 + struct.pack('<I', 2 * n * n))
        for i in range(n):
            for j in range(n):
                p, q, r, t = rows[i][j], rows[i][(j + 1) % n], rows[i + 1][j], rows[i + 1][(j + 1) % n]
                f.write(pack(0, 0, 0, *p, *r, *q, 0)); f.write(pack(0, 0, 0, *q, *r, *t, 0))


def emblem(path):
    """100 × 100 × 3.4 mm, with flat tops at 2.0, 2.6 and 3.4 mm, closed all around."""
    n = 10; high = lambda x, y: (3.4 if (d := max(abs(x - 4.5), abs(y - 4.5))) < 2 else 2.6 if d < 4 else 2.0) if 0 <= x < n and 0 <= y < n else 0
    t = []; quad = lambda p, q, r, s: t.extend([(p, q, r), (p, r, s)])
    for y in range(n):
        for x in range(n):
            h, a, b = high(x, y), x * 10, y * 10; c, d = a + 10, b + 10
            quad((a, b, h), (c, b, h), (c, d, h), (a, d, h)); quad((a, b, 0), (a, d, 0), (c, d, 0), (c, b, 0))
            for l, p, q in [(high(x - 1, y), (a, d), (a, b)), (high(x + 1, y), (c, b), (c, d)), (high(x, y - 1), (a, b), (c, b)), (high(x, y + 1), (c, d), (a, d))]:
                if l < h: quad((*p, l), (*q, l), (*q, h), (*p, h))
    with open(path, 'wb') as f:
        f.write(b' ' * 80 + struct.pack('<I', len(t)))
        for tri in t: f.write(struct.pack('<12fH', 0, 0, 0, *[v for p in tri for v in p], 0))


def badge(path):
    """A plate with a block on it, for heads 1 and 2, as Bambu Studio and OrcaSlicer save it."""
    def box(i, x, y, z): return f'<object id="{i}" type="model"><mesh><vertices>' + ''.join(f'<vertex x="{a}" y="{b}" z="{c}"/>' for c in (0, z) for a, b in ((0, 0), (x, 0), (x, y), (0, y))) + '</vertices><triangles>' \
        + ''.join('<triangle v1="%d" v2="%d" v3="%d"/>' % v for v in [(0, 2, 1), (0, 3, 2), (4, 5, 6), (4, 6, 7), (0, 1, 5), (0, 5, 4), (1, 2, 6), (1, 6, 5), (2, 3, 7), (2, 7, 6), (3, 0, 4), (3, 4, 7)]) + '</triangles></mesh></object>'
    with zipfile.ZipFile(path, 'w') as z:
        z.writestr('3D/3dmodel.model', f'<model unit="millimeter"><resources>{box(1, 60, 40, 4)}{box(2, 30, 20, 4)}<object id="3" name="badge" type="model"><components><component objectid="1"/><component objectid="2" transform="1 0 0 0 1 0 0 0 1 15 10 4"/></components></object></resources><build><item objectid="3"/></build></model>')
        z.writestr('Metadata/model_settings.config', '<config><object id="3"><metadata key="extruder" value="1"/><part id="1" subtype="normal_part"/><part id="2" subtype="normal_part"><metadata key="extruder" value="2"/></part></object></config>')
        z.writestr('Metadata/project_settings.config', '{"filament_colour": ["#112233", "#0044AB"]}')


def stop_ours():
    """Stops the copies these checks started (their settings folder is in TMP), never one you opened yourself."""
    for pid in subprocess.run(['pgrep', '-f', '^' + re.escape(PROGRAMS)], capture_output=True, text=True).stdout.split():
        env = subprocess.run(['ps', 'eww', '-o', 'command=', '-p', pid], capture_output=True, text=True).stdout
        if 'STRATA_HOME=' + TMP in env: subprocess.run(['kill', pid])


def gcode(path):
    """Moves with plastic, the highest z, and the commands at the start."""
    lines = open(path).read().split('\n'); z = [float(m[1]) for l in lines if (m := re.match(r'G1 .*Z([\d.]+)', l))]
    return lines, max(z), sum(bool(re.match(r'G1 X\S+ Y\S+ E\.?\d', l)) for l in lines)


class App:
    def __init__(self, home=None, args=(), **preferences):
        self.home = home or tempfile.mkdtemp(dir=TMP)
        if not home: json.dump(preferences, open(self.home + '/preferences.json', 'w'))
        self.p = subprocess.Popen([PROGRAMS + 'Strata', *args], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env={**os.environ, 'STRATA_HOME': self.home}, bufsize=1)
        self.ready = int(self.line().split()[1])

    def line(self):
        if not select.select([self.p.stdout], [], [], 12)[0]: self.p.kill(); sys.exit('The app is stuck.')
        return self.p.stdout.readline().strip()

    def __call__(self, *commands):
        for c in commands:
            self.p.stdin.write(c + '\n'); self.p.stdin.flush(); r = self.line()
            if not r: sys.exit(f'The app ended at "{c}" ({self.p.wait()}).')
        return r

    def picture(self, name):
        if PICTURES: os.makedirs(PICTURES, exist_ok=True); self('wait 150', f'shot {os.path.abspath(PICTURES)}/{name}.png')

    state = property(lambda self: self('state'))
    camera = property(lambda self: re.search(r'turn (\S+) tilt (\S+)', self.state).groups())

    def quit(self): self.p.stdin.write('quit\n'); self.p.stdin.flush(); self.p.wait(5)


class AI:
    """An AI app that speaks the given version of the protocol."""
    def __init__(self, home, version='2025-06-18', name='Test AI'):
        self.p = subprocess.Popen([PROGRAMS + 'strata-mcp'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env={**os.environ, 'STRATA_HOME': home}); self.n = 0
        self.hello = self.ask('initialize', protocolVersion=version, capabilities={}, clientInfo={'name': name, 'version': '1'})
        self.send({'jsonrpc': '2.0', 'method': 'notifications/initialized'})

    def send(self, m): self.p.stdin.write(json.dumps(m) + '\n'); self.p.stdin.flush()

    def ask(self, method, **params):
        self.n += 1; self.send({'jsonrpc': '2.0', 'id': self.n, 'method': method, 'params': params})
        while True:
            if not select.select([self.p.stdout], [], [], 12)[0]: self.p.kill(); sys.exit('strata-mcp is stuck.')
            m = json.loads(self.p.stdout.readline())
            if m.get('id') == self.n: return m.get('result') or m

    def tool(self, tool, **a): r = self.ask('tools/call', name=tool, arguments=a); return r, ' '.join(c.get('text', '') for c in r['content'])
    def quit(self): self.p.stdin.close(); return self.p.wait(5)


def limits():
    """A setting that asks for more than the printer allows says what it gets."""
    print('Printer limits')
    for theme in ('light', 'dark'):
        a = App(theme=theme, aiControl=True, showsSettings=True, expert=True); a('size 1280 820'); c = AI(a.home)
        t = c.tool('change_settings', changes=['acceleration=3000', 'travelAcceleration=5000', 'outerWallAcceleration=500'])[1]
        if theme == 'light': check('says when the printer allows less', 'acceleration 3000 (was 800) (limited to 800 by the printer)' in t and t.count('limited to') == 2, t)
        a('key /', 'type acceleration', 'wait 900'); a.picture(f'limits-{theme}'); a.quit()


def guidelines():
    """What people expect of a Mac app: dialogs that keep to themselves, the keyboard everywhere, names for VoiceOver."""
    print('Like a Mac app')
    here = lambda a: a('dialog').split(' | ')[0]
    a = App(theme='light', showsSettings=True); a('size 1280 820', f'open {model}', 'menu a', 'dialog printer', 'wait 200')
    before = a.state; a('menu d', 'menu z', 'menu r', 'menu k', 'menu a')
    check('no shortcut changes the bed behind a dialog', a.state == before and a('sliced') == 'nothing', f'{before}\n    {a.state}')
    t = a('titles'); check('and the menus say so', all(f'{i} (off)' in t for i in ('Open…', 'Slice', 'Settings…', 'Arrange', 'Printer…')) and 'Quit Strata Slicer (off)' not in t, t)
    a('key return', 'wait 200'); check('Return saves the printer', here(a) == 'none', a('dialog'))
    def edit(): a('dialog printer', 'wait 300', 'click 580 347', 'type 200')
    edit(); a('key return', 'key esc', 'wait 200'); a.picture('discard'); a('key return', 'wait 100'); r = a('answer no')
    check("Esc asks before it drops what's typed, and Return doesn't say yes", r.startswith('Discard your changes?') and here(a) == 'printer', r)
    edit(); a('click 822 554', 'wait 300'); r = a('answer yes'); a('wait 200'); check('Cancel counts a number that is still being typed', r.startswith('Discard') and here(a) == 'none', r)
    check('and nothing was saved', '220 × 220' in a.state, a.state)
    a('dialog printer', 'wait 200', 'key esc', 'wait 200'); check('Esc closes it when nothing changed', here(a) == 'none', a('dialog'))
    a('reset everything', 'wait 200'); a.picture('erase'); a('key return', 'wait 100'); r = a('answer no'); check("Return doesn't erase everything", r.startswith('Erase everything'), r)
    a('menu ,', 'wait 200'); check('⌘, opens the settings', here(a) == 'settings', a('dialog')); a.picture('settings'); a('key return', 'wait 200'); check('Return closes them', here(a) == 'none', a('dialog'))
    a('menu r', 'sliced', 'export /nowhere/x.gcode', 'wait 6000'); check('an error stays until you close it', 'nowhere' in a('dialog'), a('dialog'))
    for i, d in enumerate(('none', 'export', 'printer', 'server', 'about', 'settings', 'calibrate', 'learn')):
        a(f'dialog {d}', 'wait 200'); r = a('unnamed'); check(f'VoiceOver has a name for every control: {"the window" if d == "none" else d}', r.endswith('without a name: none') and int(r.split()[0]) >= (40 if i == 0 else 5), r)
    a.quit()

    a = App(theme='light', args=['--tabs'], showsSettings=True); a('size 1280 820', f'open {model}')
    def round(n): return [a('next') for _ in range(n)]
    r = round(90); check('Tab reaches the whole window', len(set(r)) > 60 and 'SceneView' in r, sorted(set(r)))
    for d, least in (('about', 6), ('printer', 19), ('settings', 9)):
        a(f'dialog {d}', 'wait 300'); r = round(24); check(f'and stays in the open dialog: {d}', len(set(r)) >= least and not set(r) & {'SceneView', 'Infill', '144 100'}, r)
    a('back'); a.picture('focus'); a('dialog about', 'wait 300')
    def press(at): return any(a('next') == at for _ in range(12)) and a('space down', 'space up', 'wait 1200')
    updates = lambda: json.load(open(a.home + '/preferences.json')).get('checksUpdates', True)
    press('640 597'); off = updates(); press('640 597'); check('About switches automatic updates off and on, with Space', off is False and updates() is True and here(a) == 'about', (off, updates()))
    press('802 209'); check('and Space on the X closes it', here(a) == 'none', a('dialog')); a.quit()
    for theme in ('light', 'dark'): a = App(theme=theme, args=['--contrast'], showsSettings=True, expert=True); a('size 1280 820', f'open {model}'); a.picture(f'contrast-{theme}'); a.quit()


def calibration():
    """A test print for each number, from the window to the G-code, then saving what looked best."""
    print('Calibration')
    a = App(theme='light', aiControl=True, showsSettings=True); a('size 1280 820'); c = AI(a.home)
    a('dialog calibrate', 'wait 300'); a.picture('calibrate'); a('dialog none')
    for kind, name, parts in [('temperature', 'Temperature tower', 1), ('flow', 'Flow 100 %', 9), ('pressure', 'Pressure advance tower', 1), ('retraction', 'Retraction tower', 1), ('speed', 'Top speed tower', 1)]:
        r, t = c.tool('calibrate', action='start', kind=kind)
        check(f'puts a {kind} test on the bed', not r.get('isError') and name in a.state and f'{parts} model' in a.state and 'No problems' in a.state, t)
        r, t = c.tool('look', view='front' if parts == 1 else 'top')
        if PICTURES: os.makedirs(PICTURES, exist_ok=True); open(f'{PICTURES}/{kind}.png', 'wb').write(base64.b64decode(r['content'][0]['data']))
        a('menu r'); s = a('sliced'); r, t = c.tool('check_print'); check('slices it, with nothing to warn about', 'Ready to print' in t, f'{s} {t}'); a.picture(f'{kind}-sliced')
        r, t = c.tool('look', view='front' if parts == 1 else 'top', sliced=True, zoom=1.8)
        if PICTURES: open(f'{PICTURES}/{kind}-numbers.png', 'wb').write(base64.b64decode(r['content'][0]['data']))
        print('   ', c.tool('slice')[1].split('\n')[0][:200])
    a('dialog calibrate', 'wait 300'); a.picture('calibrate-pick'); a('dialog none')
    r, t = c.tool('calibrate', action='save', kind='retraction', value=4, name='Test PLA'); check('keeps the best one in a new filament', 'Test PLA now has 4 mm' in t and 'with Test PLA' in a.state, t)
    a.quit(); a = App(home=a.home); s = a.state; check('still there after a restart', 'with Test PLA' in s and 'Top speed tower' in s, s); a.quit()


def shaping():
    """Cutting a model with connectors, and layers that follow the shape."""
    print('Cutting, and layers that follow the shape')
    m = TMP + '/post.stl'; mushroom(m)
    a = App(theme='light', aiControl=True, showsSettings=True); a('size 1280 900'); c = AI(a.home)
    a(f'open {m}', 'key c', 'wait 300'); check('C is the cut tool', 'tool cut' in a.state, a.state); before = a.state.count('mushroom')
    t = a('cut z 0.3'); check('finds room for pegs, or says why not', 'fit' in t or 'no room' in t or 'narrow' in t, t); a('wait 300'); a.picture('cut'); print('   ', t)
    t = a('cut go'); s = a.state; check('cuts it in two', '2 models' in s and 'undo takes back: Cut post' in s and 'No problems' in s, f'{t} {s}'); a('wait 300'); a.picture('cut-done')
    a('menu z'); check('one ⌘Z puts it back', '1 model' in a.state, a.state)
    a('key c', 'wait 200'); t = a('cut x 0.5'); check('dowels for a sideways cut', 'fit' in t, t); a('wait 300'); a.picture('cut-side')
    at = []
    for x in [1059, 1102, 1145, 1189, 1233]: a(f'click {x} 315', 'wait 100'); at.append(a('cut'))
    check('1/4 to 3/4 cut at exact places', at == ['x 85.0', 'x 93.33', 'x 110.0', 'x 126.67', 'x 135.0'], at); a.picture('cut-places'); a('click 1145 315', 'wait 300')
    r, t = c.tool('edit_models', action='cut', axis='z', at_mm=5, connectors='pegs', count=1); check('an AI cuts too', not r.get('isError') and 'two pieces' in t and '1 peg' in t, t)
    a('menu r'); s = a('sliced'); check('slices the pieces', 'layers' in s, s); a('menu z')
    r, t = c.tool('change_settings', changes=['adaptiveLayers=true']); check('layers follow the shape', not r.get('isError'), t)
    a('key \t', 'wait 200'); a.picture('follow'); a('menu r'); s = a('sliced'); check('and it slices', 'layers' in s and 'failed' not in s, s); a('wait 300'); a.picture('follow-sliced')
    c.quit(); a.quit()


def plates():
    """Several beds in one window: parts spread over them, one slice each, and all of it back after a restart."""
    print('Plates')
    part = TMP + '/tile.stl'
    with open(part, 'wb') as f:                               # 50 × 60 × 4 mm, so 12 fit on 220 × 220
        c = [(x, y, z) for z in (0, 4) for x, y in ((0, 0), (50, 0), (50, 60), (0, 60))]
        t = [(0, 2, 1), (0, 3, 2), (4, 5, 6), (4, 6, 7), (0, 1, 5), (0, 5, 4), (1, 2, 6), (1, 6, 5), (2, 3, 7), (2, 7, 6), (3, 0, 4), (3, 4, 7)]
        f.write(b' ' * 80 + struct.pack('<I', len(t)))
        for v in t: f.write(struct.pack('<12fH', 0, 0, 0, *[k for i in v for k in c[i]], 0))
    a = App(theme='light', aiControl=True); a('size 1280 820'); a.picture('plates-empty'); a(f'open {part}'); c = AI(a.home)
    r, t = c.tool('edit_models', action='duplicate', count=29); check('30 parts, and some stand outside', '30 models' in a.state and '1 plate' not in a.state, a.state[:300])
    c.tool('edit_models', action='arrange', models=list(range(1, 31))); a('wait 400'); a.picture('plates-left-over')
    r, t = c.tool('manage_plates', action='spread'); a('wait 1200'); p = a('plates')
    check('spread over 3 plates, with pictures', p == 'Plate 1*: 12 pictured, Plate 2: 12 pictured, Plate 3: 6 pictured' and 'No problems' in t, f'{p}\n    {t}'); a.picture('plates')
    a('menu z'); check('one ⌘Z puts them back', a('plates').startswith('Plate 1*: 30') and ',' not in a('plates'), a('plates')); a('menu shift+z')
    a('menu r'); one = a('sliced'); check('slices plate 1', '12 models' in a.state and 'layers' in one, one); a.picture('plates-preview')
    a('menu ]', 'wait 600'); s = a.state; check('⌘] opens the next, not sliced, in Prepare', 'plate 2 (open)' in s and 'Not sliced yet' in s and 'mode prepare' in s, s)
    a('menu ]', 'menu r'); two = a('sliced'); check('slices plate 3 too', 'layers' in two and one.split(',')[1] != two.split(',')[1], two)
    a('menu [', 'menu [', 'wait 500'); again = a('sliced'); check('and plate 1 still has its own slice', again.split(',')[:2] == one.split(',')[:2] and a('plates').count('sliced') == 2, f'{again} {a("plates")}')
    a.picture('plates-back'); a('key esc')
    r, t = c.tool('change_settings', plate=2, changes=['infill=40']); check("an AI changes plate 2's settings only", 'plate 2' in t and 'Plate 2*' in a('plates') and a('plates').count('sliced') == 2, f'{t} {a("plates")}')
    r, t = c.tool('manage_plates', action='rename', plate=2, name='Lids'); check('gives it a name', 'Lids' in a('plates'), t)
    before = a('plates').replace(' sliced', ''); a('menu ,', 'wait 200', 'menu ]'); check('no shortcut opens a plate behind a dialog', a('plates').replace(' sliced', '') == before, a('plates')); a('key esc')
    a('wait 300'); r = a('unnamed'); check('VoiceOver has a name for every control', r.endswith('without a name: none'), r)
    c.quit(); a.quit(); a = App(home=a.home); a('size 1280 820', 'wait 900'); s = a.state
    check('all there after a restart', a('plates') == before and 'infill 40' in s, f'{a("plates")}\n    {before}\n    {s}')
    a('menu ]', 'click 743 115'); check("the open plate's name has a list", a('list') == 'Rename, Duplicate, Move left, Delete', a('list')); a('pick Rename', 'wait 300'); a.picture('plates-rename')
    a('type Boxes', 'key return', 'wait 300'); check('and typing gives it a name', a('plates').endswith('Boxes*: 6 pictured'), a('plates'))
    a('size 1040 640', 'wait 300'); a.picture('plates-small'); a.quit()
    a = App(home=a.home, theme='dark'); a('size 1280 820', 'theme dark', 'wait 900'); a.picture('plates-dark'); a.quit()


def every_plate():
    """All plates sliced and saved in one go, with one that can't be."""
    print('All plates at once')
    a = App(theme='light', aiControl=True); a('size 1280 820', f'open {model}'); c = AI(a.home); out = TMP + '/all'; os.makedirs(out)
    for _ in range(4): c.tool('manage_plates', action='duplicate', plate=1)
    c.tool('edit_models', action='move', x_mm=500, plate=3); c.tool('manage_plates', action='open', plate=1); c.quit(); a('wait 5500')
    a('menu shift+r', 'wait 150'); a.picture('all-running'); r = a('all'); check('slices four of five, and says why not the fifth', r.startswith('4 of 5 sliced, 1 failed') and 'Plate 3: ' in r, r); a.picture('all-sliced')
    r = a(f'all {out}'); n = sorted(os.listdir(out)); check('saves the four, and names the one left out', 'Saved 4 files to all, without Plate 3' in r and [x[-13:] for x in n] == [f'_plate{i}.gcode' for i in (1, 2, 4, 5)], f'{r} {n}')
    check('each a whole print', all(gcode(f'{out}/{x}')[2] > 5000 for x in n)); a.picture('all-saved')
    before = [os.stat(f'{out}/{x}').st_mtime_ns for x in n]; r = a(f'all {out}'); a.picture('all-replace'); a('answer no', 'wait 300')
    check('asks once before replacing them', '4 of these files are in all already' in r and before == [os.stat(f'{out}/{x}').st_mtime_ns for x in n], r)
    a('key esc', 'wait 200'); a.picture('all-prepare'); a('size 1040 640', 'wait 300'); a.picture('all-small'); a('key \t', 'wait 300'); a.picture('all-small-preview'); a('size 1280 820')
    r = a('unnamed'); check('VoiceOver has a name for every control', r.endswith('without a name: none'), r); a.quit()


def projects():
    """Saving all plates as one file, opening it again, and plates from another slicer."""
    print('Projects')
    a = App(theme='light', aiControl=True); a('size 1280 820', f'open {model}'); c = AI(a.home); f = TMP + '/Boxes.3mf'
    c.tool('manage_plates', action='add', name='Lids'); c.tool('add_models', files=[model]); c.tool('change_settings', changes=['infill=44']); c.quit(); a('wait 5500')
    check('a new project has no name', a('project').startswith('none'))
    r = a(f'project save {f}'); check('saves all plates', r.startswith('Boxes | Saved Boxes.3mf') and os.path.getsize(f) > 1000, r); a.picture('project-saved')
    first = os.stat(f).st_mtime_ns; a('menu s', 'wait 700'); check('⌘S saves it again without asking', os.stat(f).st_mtime_ns > first, a('project'))
    a('menu n', 'wait 400'); check('⌘N starts over', 'The bed is empty' in a.state and a('project').startswith('none'), a.state); a.picture('project-new')
    check('it stays under Recent', 'Boxes.3mf' in open(a.home + '/recent.json').read() if os.path.exists(a.home + '/recent.json') else False, str(os.listdir(a.home)))
    a('menu z', 'wait 300'); check('⌘Z brings everything back', '2 plates' in a.state, a.state)
    a('menu n', 'wait 300', f'open {model}'); r = a(f'project open {f}'); a('wait 300')
    check('opening one takes the place of what was there', r.startswith('Boxes | Opened Boxes.3mf. ⌘Z') and '2 plates' in a.state and 'infill' in a.state, r + a.state); a.picture('project-open')
    a('menu z', 'wait 300'); check('one ⌘Z takes it back', '2 plates' not in a.state and '1 model' in a.state, a.state)
    g = TMP + '/plates.3mf'; a(f'project open {f}'); r = a(f'project export {g}'); a('menu n', 'wait 300', f'open {g}', 'wait 300')
    check("another slicer's plates open as plates", '2 plates' in a.state and a('project').startswith('none'), a.state); a.picture('project-plates')
    a.quit()
    a = App(theme='dark'); a('size 1040 640', f'project open {f}', 'wait 300'); a.picture('project-small'); a.quit()


def step_box(path, x, y, z):
    """A box as a CAD program saves it."""
    l = []
    def add(t): l.append(f'#{len(l) + 1}={t};'); return f'#{len(l)}'
    def pt(p): return '(' + ','.join(f'{float(v)}' for v in p) + ')'
    def way(p): return add(f"DIRECTION('',{pt(p)})")
    mm = add('(LENGTH_UNIT()NAMED_UNIT(*)SI_UNIT(.MILLI.,.METRE.))'); rad = add('(NAMED_UNIT(*)PLANE_ANGLE_UNIT()SI_UNIT($,.RADIAN.))'); sr = add('(NAMED_UNIT(*)SI_UNIT($,.STERADIAN.)SOLID_ANGLE_UNIT())')
    ctx = add(f"(GEOMETRIC_REPRESENTATION_CONTEXT(3)GLOBAL_UNIT_ASSIGNED_CONTEXT(({mm},{rad},{sr}))REPRESENTATION_CONTEXT('',''))"); app = add("APPLICATION_CONTEXT('design')")
    c = [(i & 1 and x, i & 2 and y, i & 4 and z) for i in range(8)]; p = [add(f"CARTESIAN_POINT('',{pt(q)})") for q in c]; v = [add(f"VERTEX_POINT('',{q})") for q in p]; edges = {}
    def edge(a, b):
        k = (min(a, b), max(a, b))
        if k not in edges:
            d = [c[k[1]][i] - c[k[0]][i] for i in range(3)]; n = sum(q * q for q in d) ** 0.5; w = way([q / n for q in d]); u = add(f"VECTOR('',{w},1.)"); line = add(f"LINE('',{p[k[0]]},{u})")
            edges[k] = add(f"EDGE_CURVE('',{v[k[0]]},{v[k[1]]},{line},.T.)")
        return add(f"ORIENTED_EDGE('',*,*,{edges[k]},{'.T.' if a < b else '.F.'})")
    faces = []
    for q, n in [((0, 2, 3, 1), (0, 0, -1)), ((4, 5, 7, 6), (0, 0, 1)), ((0, 1, 5, 4), (0, -1, 0)), ((2, 6, 7, 3), (0, 1, 0)), ((0, 4, 6, 2), (-1, 0, 0)), ((1, 3, 7, 5), (1, 0, 0))]:
        e = [edge(q[i], q[(i + 1) % 4]) for i in range(4)]; loop = add(f"EDGE_LOOP('',({','.join(e)}))"); bound = add(f"FACE_BOUND('',{loop},.T.)"); a, b = way(n), way((0, 1, 0) if n[0] else (1, 0, 0))
        at = add(f"AXIS2_PLACEMENT_3D('',{p[q[0]]},{a},{b})"); plane = add(f"PLANE('',{at})"); faces.append(add(f"ADVANCED_FACE('',({bound}),{plane},.T.)"))
    shell = add(f"CLOSED_SHELL('',({','.join(faces)}))"); solid = add(f"MANIFOLD_SOLID_BREP('box',{shell})"); a, b = way((0, 0, 1)), way((1, 0, 0)); at = add(f"AXIS2_PLACEMENT_3D('',{p[0]},{a},{b})")
    shape = add(f"ADVANCED_BREP_SHAPE_REPRESENTATION('',({at},{solid}),{ctx})"); pc = add(f"PRODUCT_CONTEXT('',{app},'mechanical')"); dc = add(f"PRODUCT_DEFINITION_CONTEXT('part definition',{app},'design')")
    pr = add(f"PRODUCT('box','box','',({pc}))"); fo = add(f"PRODUCT_DEFINITION_FORMATION('','',{pr})"); d = add(f"PRODUCT_DEFINITION('design','',{fo},{dc})"); ds = add(f"PRODUCT_DEFINITION_SHAPE('','',{d})"); add(f'SHAPE_DEFINITION_REPRESENTATION({ds},{shape})')
    open(path, 'w').write("ISO-10303-21;\nHEADER;\nFILE_DESCRIPTION((''),'2;1');\nFILE_NAME('','',(''),(''),'','','');\nFILE_SCHEMA(('AUTOMOTIVE_DESIGN'));\nENDSEC;\nDATA;\n" + '\n'.join(l) + '\nENDSEC;\nEND-ISO-10303-21;\n')


def brushes():
    """Painting where the seam and supports go, on a printer with one head."""
    print('Seam and supports')
    a = App(theme='light', aiControl=True); a('size 1280 820', f'open {model}'); c = AI(a.home)
    a('key p'); check('P is the brush with one head too', 'tool paint' in a.state, a.state); a.picture('brush-seam')
    a('drag 760 330 760 400'); s = a.state; check('a drag paints the seam, as one step', 'seam painted: here' in s and 'undo takes back: Paint the Seam' in s, s); a.picture('brush-seam-painted')
    a('brush supports', 'drag 760 345 800 345'); s = a.state; check('and where supports grow', 'supports painted: here' in s and 'Paint Supports' in s, s)
    a('brush supports 2', 'drag 700 330 730 330'); s = a.state; check('and where they never do', 'supports painted: here and avoid' in s, s); a.picture('brush-supports')
    r = a('unnamed'); check('VoiceOver has a name for every control', r.endswith('without a name: none'), r)
    a('menu z', 'menu z'); s = a.state; check('undo takes back a stroke at a time', 'supports painted' not in s and 'seam painted' in s, s)
    c.tool('edit_models', action='clear_paint', what='seam'); r, t = c.tool('edit_models', action='paint', what='supports', mark='here', facing='down', degrees=60); check('an AI paints supports', 'Painted the supports on' in t, t)
    a('key esc', 'menu r'); r = a('sliced'); g = TMP + '/painted.gcode'; a(f'export {g}'); check('and they print with supports off', os.path.exists(g) and ';TYPE:Support' in open(g).read(), r + a.state); a.picture('brush-sliced')
    c.quit(); a.quit(); a = App(theme='dark'); a('size 1040 640', f'open {model}', 'key p', 'brush supports'); a.picture('brush-small'); a.quit()


def files():
    """STEP files, shapes, profiles as files, and G-code to look at."""
    print('More files')
    a = App(theme='light', aiControl=True); a('size 1280 820'); c = AI(a.home); step_box(TMP + '/Plate.step', 50, 30, 8)
    a(f'open {TMP}/Plate.step'); s = a.state; check('opens a STEP file from CAD', '"Plate": 50 × 30 × 8 mm' in s and 'No problems' in s, s); a.picture('step')
    open(TMP + '/bad.step', 'w').write('hello'); a(f'open {TMP}/bad.step'); check('and says when it is not one', "bad.step isn't a STEP file" in a.state, a.state); a('key esc')
    for n in ['cylinder', 'sphere', 'cone', 'tube', 'wedge', 'box']: a(f'shape {n}')
    s = a.state; check('adds shapes', '"Tube": 20 × 20 × 20 mm' in s and '7 models' in s and 'No problems' in s, s); a.picture('shapes')
    r, t = c.tool('add_models', shape='cylinder', x_mm=8, y_mm=8, z_mm=40); check('an AI too', 'Added a cylinder' in t and '8 × 8 × 40 mm' in t, t)
    f = TMP + '/Mine.strataprofile'; a(f'exportprofile {f}'); d = json.load(open(f)) if os.path.exists(f) else {}; check('a profile goes into a file with its printer', d.get('printer', {}).get('name') == 'Ender-3 V2' and 'material' in d, str(d)[:200])
    d['profile']['name'] = 'From a Friend'; d['profile']['settings']['walls'] = 6; json.dump(d, open(f, 'w')); a(f'open {f}'); check('and comes back from one', 'Profile: From a Friend' in a.state, a.state); a.picture('profile-added')
    a('menu r'); a('sliced'); g = TMP + '/Look.gcode'; a(f'export {g}'); a('menu n', 'wait 400', f'open {g}', 'wait 800'); r = a('file')
    check('opens G-code to look at', r.startswith('Look.gcode ') and 'mode preview' in r and 'The bed is empty' in a.state, r + a.state); a.picture('gcode-file')
    a('key down', 'key down', 'wait 200'); check('its layers are there', re.search(r'layers 1-\d+', a.state), a.state); r = a('unnamed'); check('VoiceOver has a name for every control', r.endswith('without a name: none'), r)
    r = a('closefile'); check('closing it goes back to the bed', r == 'true prepare', r); a.picture('gcode-closed')
    open(TMP + '/no.gcode', 'w').write('G28\n'); a(f'open {TMP}/no.gcode'); check('one with no print in it is refused', 'has no printing in it' in a.state, a.state)
    c.quit(); a.quit()


def reach():
    """What an AI needs to do as much as the buttons: see paint, find faces, draw a line, read G-code, rename."""
    print('What AIs can reach')
    a = App(theme='light', aiControl=True); a('size 1280 820', f'open {model}'); c = AI(a.home)
    def look(name, **k):
        r, t = c.tool('look', **k); im = [x for x in r.get('content', []) if x.get('type') == 'image']
        if im and PICTURES: open(f'{PICTURES}/{name}.png', 'wb').write(base64.b64decode(im[0]['data']))
        return bool(im), t
    r, t = c.tool('analyze_models', faces=True); check('lists the flat faces with a point on each', 'flat faces' in t and 'faces up' in t and 'faces down' in t and 'A point on it' in t, t)
    ok, t = look('ai-none', painted='seam'); check('says when nothing is painted', not ok and 'No seam is painted' in t, t)
    r, t = c.tool('edit_models', action='paint', what='seam', mark='here', line=[dict(x=110, y=160, z=42), dict(x=110, y=160, z=68)], width_mm=4); check('draws a seam up the back', 'Painted the seam on' in t, t)
    ok, t = look('ai-seam', painted='seam', view='back'); check('and sees it', ok and 'Blue is where the seam goes' in t, t)
    down = next(l for l in c.tool('analyze_models', faces=True)[1].split('\n') if 'faces down' in l and 'z 40' in l); p = json.loads(re.search(r'(\{.*\})', down).group(1))
    r, t = c.tool('edit_models', action='paint', what='supports', mark='here', point=p); check('paints supports on a face it found', 'Painted the supports on' in t, t); look('ai-supports', painted='supports', tilt_degrees=-30)
    r, t = c.tool('slice'); check('says where the time goes', 'Printing time by kind of line' in t and 'infill' in t and 'support' in t, t)
    g = TMP + '/ai.gcode'; a('sliced'); a(f'export {g}'); lines = open(g).read().split('\n'); a('wait 300')
    r, t = c.tool('open_gcode', file=g); check('reads a G-code file', 'ai.gcode' in t and '350 layers' in t and "Nothing in it goes past" in t and a('file').startswith('ai.gcode'), t + a('file'))
    ok, t = look('ai-gcode', gcode=True, layer=200); check('and looks inside it', ok and 'Up to layer 200 of 350' in t, t)
    r, t = c.tool('open_gcode', close=True); check('and closes it', a('file') == 'none' and '1 model' in a.state, t)
    r, t = c.tool('edit_models', action='rename', models=[1], name='Lid'); check('renames a model', '"Lid"' in a.state, a.state)
    r, t = c.tool('manage_profiles', action='delete_filament', name='PLA'); check("can't delete a filament that comes with Strata", 'comes with Strata' in t, t)
    c.quit(); a.quit()


model = TMP + '/mushroom.stl'
mushroom(model)
try:
    if ONLY: {'calibration': calibration, 'shaping': shaping, 'limits': limits, 'guidelines': guidelines, 'plates': plates, 'every_plate': every_plate, 'projects': projects, 'brushes': brushes, 'files': files, 'reach': reach}[ONLY](); print(f'{len(failed)} failed'); sys.exit(bool(failed))
    calibration()
    shaping()
    limits()
    guidelines()
    plates()
    every_plate()
    projects()
    brushes()
    files()
    reach()

    print('By hand')
    a = App(theme='light', showsSettings=False)
    a('size 1280 820'); a.picture('empty')
    check('opens in under 1.5 s', a.ready < 1500, f'{a.ready} ms')           # the very first start also builds the shaders
    a(f'open {model}'); check('opens a file', 'mushroom' in a.state, a.state)
    a('drag 640 340 760 340'); s = a.state; check('dragging a model moves it', 'middle at x 110 y 110' not in s, s)
    a('menu z'); check('⌘Z', 'middle at x 110 y 110' in a.state, a.state)
    a('menu shift+z'); check('⇧⌘Z', '1 model' in a.state and 'middle at x 110 y 110' not in a.state, a.state); a('menu z')
    a('optdrag 640 340 760 340'); s = a.state; check('⌥-drag leaves it and moves a copy', '2 models' in s and 'middle at x 110 y 110' in s and 'undo takes back: Copy' in s, s); a.picture('copy')
    a('menu z'); check('one ⌘Z takes the copy away', '1 model' in a.state, a.state)
    before = a.camera; a('drag 200 700 300 650'); turned = a.camera; check('dragging next to it turns the view', before != turned, turned)
    a('right 200 700 300 650'); check('dragging with the right button slides the view', turned == a.camera, a.camera)
    before = a.camera
    a('space down'); check('Space shows an open hand', a('pointer') == 'open hand'); a('press 200 700'); check('a closed one while it slides the view', a('pointer') == 'closed hand')
    a('release 200 700'); check('an open one again', a('pointer') == 'open hand'); a('space up'); check('and the arrow when Space is let go', a('pointer') == 'arrow' and a.camera == before)
    a('menu 0', 'wait 400', 'click 200 700'); check('a click on nothing lets go', 'on the bed, selected' not in a.state, a.state)
    a('click 640 340'); check('a click picks', 'on the bed, selected' in a.state, a.state)
    a('click 34 316'); check('tool buttons', 'tool move' in a.state, a.state); a.picture('move')
    a('key esc'); check('Esc closes the tool', 'tool none' in a.state, a.state)
    a('key r', 'drag 728 436 700 380'); check('the rotate handle', 'turned' in a.state, a.state); a('menu z')
    a('key s', 'click 1110 242', 'type 50', 'key return'); check('typing a size', '50 × 50 × 35' in a.state, a.state); a.picture('scale')
    a('menu z'); check('undo after typing', '100 × 100 × 70' in a.state, a.state)
    a('click 1110 242', 'type 7', 'key esc'); check('Esc takes typing back', '100 × 100 × 70' in a.state, a.state)
    a('key f', 'over 640 340'); a.picture('lay-flat'); a('click 640 340'); check('lay flat', 'turned x 180°' in a.state and 'tool none' in a.state, a.state)
    a('menu d'); check('⌘D', '2 models' in a.state, a.state)
    a('key a'); check('arrange makes everything fit', 'No problems' in a.state, a.state)
    a('key delete'); check('⌫', '1 model:' in a.state, a.state); a('menu z'); check('undo delete', '2 models' in a.state, a.state)
    r = a('resizes 60'); m = re.search(r'middle ([\d.]+) ms.*worst ([\d.]+) ms \(', r)
    check('resizing the window keeps up, with no stalls', m and float(m.group(1)) < 25 and float(m.group(2)) < 250, r)
    a('theme dark'); a.picture('dark')
    a('theme light', 'size 1040 640', 'click 998 21', 'key t'); check('nothing happens behind the Connect screen', 'tool none' in a.state, a.state)
    a('key esc', 'key t'); check('Esc closes the Connect screen', 'tool move' in a.state, a.state)
    r = a('report'); check('a bug report says the version, the Mac and the bed, and no paths', re.match(r'Strata Slicer \d+\.\d+\.\d+ ', r) and 'macOS' in r and 'mushroom' in r and '/Users/' not in r, r)
    a('dialog bug'); a.picture('bug'); a('dialog licenses'); a.picture('licenses'); check('the licenses window', 'dialog licenses' in a.state, a.state); a('dialog none')
    a.quit()

    print('Recent files')
    a = App(theme='dark', showsSettings=False); a('size 1280 820'); names = lambda: [r['name'] for r in json.load(open(a.home + '/recent.json'))]
    for n in 'abc': shutil.copy(model, f'{TMP}/part-{n}.stl'); a(f'open {TMP}/part-{n}.stl', 'key delete')
    a('wait 300'); a.picture('recents'); a('click 800 498', 'wait 200'); check('the X takes one file off the list', names() == ['part-b.stl', 'part-a.stl'], names())
    check('and leaves the bed and the file alone', 'The bed is empty' in a.state and os.path.exists(TMP + '/part-c.stl'), a.state)
    a('click 780 485'); a.picture('recents-clear'); a('answer no', 'wait 200'); check('Clear all asks first', len(names()) == 2, names())
    a('click 780 485', 'answer yes', 'wait 300'); check('and empties the list', names() == [], names()); a.picture('recents-empty')
    a.quit()

    print('Shortcuts')
    a = App(theme='dark'); a('size 1280 820', 'key ?'); check('? shows the shortcuts', 'dialog shortcuts' in a.state, a.state); a.picture('shortcuts')
    r = a('shortcuts'); check('every shortcut in the menus is in the list', r == 'all there', r)
    a('key esc', 'menu /'); check('so does ⌘/', 'dialog shortcuts' in a.state, a.state); a('size 1040 640', 'wait 200'); a.picture('shortcuts-small')
    a('key esc'); check('Esc closes them', 'dialog none' in a.state, a.state); a.quit()

    print('Help, About and nozzles')
    a = App(theme='dark'); a('size 1280 820', 'click 110 20'); check('a click on the name opens About', 'dialog about' in a.state, a.state); a.picture('about'); a('key esc')
    a('key h', 'wait 300'); check('H opens the tutorials', 'dialog learn' in a.state, a.state); r = a('lesson 0 0'); check('there are nine', r.startswith('9 lessons'), r); a.picture('learn')
    a('lesson 0 1', 'key right'); a('click 1064 677'); s = a.state; check('Try it closes them', 'dialog none' in s, s)
    a('dialog printer'); a('click 535 306', 'wait 200'); a.picture('nozzles'); a('dialog none')
    r = a('nozzles 0.2'); s = a.state; check('a smaller nozzle brings the layers along', r == '0.2' and 'layerHeight 0.1' in s, s); a.picture('small-nozzle')
    r = a('nozzles 0.4 0.8'); check('two heads can have their own sizes', r == '0.4 0.8', r); a.picture('two-nozzles'); a.quit()

    print('Monitor')
    a = App(theme='light'); a('size 1280 820', f'open {model}', 'click 708 20', 'wait 300'); r = a('monitor'); check('the Monitor tab opens, with nothing connected', r.startswith('monitor nothing'), r); a.picture('monitor-empty')
    before = a.state; a('key delete', 'key a', 'key left'); check('no key changes the bed from there', '1 model' in a.state and a.state.split('| tool')[0] == before.split('| tool')[0], a.state)
    p = subprocess.Popen(['/usr/bin/python3', ROOT + '/tests/print-servers.py'], stdout=subprocess.PIPE, text=True)
    try:
        port = p.stdout.readline().strip()
        a(f'server moonraker 127.0.0.1:{port} right', 'wait 2500'); r = a('monitor'); check('shows what the printer is doing, with its camera', r == 'monitor printing boat.gcode 40 % camera true', r); a.picture('monitor')
        a('click 1030 296', 'wait 800'); r = a('monitor'); check('Pause pauses it', ' paused ' in r, r); a.picture('monitor-paused')
        a('click 1030 296', 'wait 800'); r = a('monitor'); check('Resume goes on', ' printing ' in r, r)
        a('click 1108 296', 'wait 300'); r = a('answer no'); check('Stop asks first', r.startswith('Stop the print on moonraker?'), r); a('wait 500'); check("and doesn't without a yes", ' printing ' in a('monitor'), a('monitor'))
        a('click 1108 296', 'wait 300', 'answer yes', 'wait 900'); r = a('monitor'); check('then stops it', ' idle ' in r, r)
    finally: p.kill()
    a('wait 6000'); r = a('monitor'); check('says so when the printer goes away', "didn't answer" in r, r); a.picture('monitor-gone')
    a('key esc'); check('Esc goes back to the bed', a('monitor').startswith('prepare'), a('monitor')); a.quit()

    print('The list of models')
    a = App(theme='dark'); a('size 1280 820'); names = lambda: re.findall(r'"([^"]+)": 100', a.state)
    for n in ('one', 'two'): shutil.copy(model, f'{TMP}/{n}.stl'); a(f'open {TMP}/{n}.stl')
    a('wait 300', 'twice 1140 110'); a.picture('rename'); a('type Lily', 'key return'); check('a double-click renames a model, and Return keeps it', names() == ['Lily', 'two'], names())
    a('twice 1140 110', 'type Nope', 'key esc'); check('Esc takes the name back', names() == ['Lily', 'two'], names())
    a('twice 1140 110', 'type Rose', 'click 640 700'); check('a click elsewhere keeps it', names() == ['Rose', 'two'], names())
    picked = lambda: [n for n in ('Rose', 'two') if re.search(rf'"{n}": .*selected', a.state)]
    a('click 1140 110', 'shiftclick 1140 141'); check('⇧ click picks another one too', picked() == ['Rose', 'two'], a.state)
    a('cmdclick 1140 141'); check('⌘ click lets it go again', picked() == ['Rose'], a.state)
    a('click 1140 110', 'click 210 150'); s = a('scope model'); check("the settings can be one model's", 'Rose' in s, s); a.picture('model-scope')
    a('click 1140 141', 'click 34 263'); s = a.state; check('and follow to the next one', 'Change Layer height for two' in s, s)
    a('click 640 700', 'click 1140 110', 'click 34 263'); s = a.state; check('but not after letting go', 'layerHeight 0.12 (was' in s or 'Changed: layerHeight 0.12' in s, s)
    a('click 1060 21', 'wait 200'); s = a('list'); check('the printer is in the top bar', 'Ender-3 V2' in s and 'Printer settings…' in s, s); a('key esc')
    a('menu \\', 'wait 500'); a.picture('panel-hidden'); a('menu \\', 'wait 500'); a.picture('panel-back')
    a.quit()

    print('Developer menu')
    a = App(theme='dark'); a('size 1280 820', f'open {model}')
    check("isn't there without ⌥", a('devmenu off') == 'none'); r = a('devmenu on'); check('is there with it', 'Clear the Cache' in r and 'Reset Preferences' in r, r); a('devmenu off')
    a('frame on'); a.picture('ai-frame')
    check('goes into full screen', a('fullscreen on') == 'full screen true'); a.picture('full-screen'); check('and back', a('fullscreen off') == 'full screen false'); a('frame off')
    r = a('reset cache'); a('answer no', 'wait 100'); check('No keeps the cache', 'Clear the cache?' in r and json.load(open(a.home + '/recent.json')), r)
    a('reset cache', 'answer yes', 'wait 300'); check('clearing it empties the recent files and leaves the bed', json.load(open(a.home + '/recent.json')) == [] and '1 model' in a.state, a.state)
    def leave(app, what): app('reset ' + what); app.p.stdin.write('answer yes\n'); app.p.stdin.flush(); app.p.wait(8); return App(home=app.home)
    a = leave(a, 'preferences'); s = a.state; check('resetting the preferences brings the welcome back and keeps the bed', 'onboarding welcome' in s and '1 model' in s, s)
    a = leave(a, 'everything'); s = a.state; check('erasing everything takes the bed too', 'onboarding welcome' in s and 'mushroom' not in s, s); a.quit()

    print('Printing by hand')
    a = App(theme='light'); a('size 1280 820', f'open {model}'); out = TMP + '/out.gcode'
    a('click 34 263'); check('layer height', "Changed: layerHeight 0.12" in a.state, a.state)
    a('click 244 800'); check('the adhesion pictures', "'adhesion'" in a.state.replace('"', "'"), a.state)
    a('click 144 649'); check('the Tree picture turns supports on, in one step', "'supports'" in a.state.replace('"', "'") and 'Change 2 Settings' in a.state, a.state)
    a('drag 46 447 100 447'); check('the infill slider is one step', re.search(r'infill [3-5]\d \(was 15\)', a.state), a.state)
    a('menu z', 'menu z', 'menu z', 'menu z'); check('undo takes settings back', 'changed []' in a.state, a.state)
    a('scope model', 'click 34 263'); s = a.state
    check('a setting for this model only', 'its own settings: layerHeight=0.12' in s and 'changed []' in s and 'Change Layer height for mushroom' in s, s); a.picture('model-settings')
    a('scope print', 'menu z')
    a('menu r')
    r = a('sliced'); check('slices, and the preview is there within 0.2 s', r.startswith('350 layers') and int(r.split()[-3]) < 200, r); s = a.state
    check('opens the preview', 'mode preview layers 1-350' in s and 'Sliced, up to date' in s, s); a.picture('preview')
    a('key down', 'key shift+down'); check('arrow keys move through layers', 'layers 1-339' in a.state, a.state)
    a('key left'); check('and through the lines of one', 'points all' not in a.state, a.state); a.picture('layers')
    a('drag 1243 115 1243 300'); check('the layer bar', re.search(r'layers 1-(1|2)\d\d ', a.state), a.state)
    a('click 1082 97'); check('a click hides a kind of line', 'Infill' in a.state.split('hidden ')[1].split(' travel')[0], a.state); a.picture('no-infill'); a('click 1082 97')
    a('click 1140 73', 'click 1140 128'); check('colors by speed', 'color speed' in a.state, a.state)
    a('play 500', 'wait 700'); h1 = a('playhead'); a('wait 700'); h2 = a('playhead'); s = a.state; a.picture('playing')
    check('plays the print back, here 500 times faster', 'playing true' in s and ' of ' in h1 and int(h2.split()[0]) > int(h1.split()[0]), f'{h1} → {h2}')
    a('key p'); check('P pauses it', 'playing false' in a.state, a.state)
    a('menu e'); check('the export window', 'dialog export' in a.state, a.state); a.picture('export')
    r = a(f'export {out}'); lines, top, moves = gcode(out)
    check('saves G-code the printer understands', 'Saved' in r and lines[0] == ';FLAVOR:Marlin' and 'thumbnail begin 200x200' in '\n'.join(lines[:20]) and 70 < top <= 80.1 and moves > 100000, f'{r} {lines[:3]} {top} {moves}')
    a('key tab', 'click 34 263'); check('a change makes it outdated', 'mode prepare' in a.state and 'up to date' not in a.state, a.state)
    a('menu alt+s', 'type Mine', 'key return'); check('saves a profile', 'Profile: Mine' in a.state and 'changed []' in a.state, a.state)
    home = a.home; a.quit()
    a = App(home=home); a('size 1280 820'); check('remembers the profile and the bed after a restart', 'Profile: Mine' in a.state and '1 model:' in a.state, a.state)
    a('menu r', 'wait 60'); r = a('stop'); t = a.state
    check('Stop stops it in under 0.2 s', int(r.split()[2]) < 200 and 'Not sliced' in t, r + t)
    a('key /', 'type seam'); check('/ searches', a('focus') != 'SceneView', a('focus')); a.picture('search'); a('key esc')
    a.quit()

    print('Everything the fork does')
    a = App(theme='light', showsSettings=False); a('size 1280 820', f'open {model}')
    a('key b'); check('B is the support blocker tool', 'tool block' in a.state, a.state)
    a('click 640 340'); s = a.state; check('a click puts a blocker on the model', 'support blockers: x' in s and 'undo takes back: Block Supports' in s, s); a.picture('blocker')
    a('click 640 340'); s = a.state; check('a click on it takes it away', 'support blockers' not in s, s)
    a('boxes enforcer', 'click 640 340'); s = a.state; check('Add puts a support enforcer there instead', 'support enforcers: x' in s and 'undo takes back: Add Supports Here' in s, s); a.picture('enforcer')
    a('menu z', 'boxes blocker', 'menu z', 'key esc', 'click 640 340')
    a('menu shift+g'); s = a.state; check('splits the cap from the stem', '2 models' in s and 'mushroom 1' in s and 'mushroom 2' in s and 'undo takes back: Split' in s, s)
    a('menu g'); s = a.state; check('merges them again', '1 model:' in s and 'undo takes back: Merge' in s and 'support blockers: x' in s, s)
    a('menu r'); a('sliced'); a('key shift+down', 'key shift+down', 'key shift+down', 'key shift+down', 'key shift+down')
    a('click 1243 474'); a('sliced'); s = a.state
    check('a pause before the layer shown, sliced again', 'Pause at ' in s and 'layers 1-300' in s and 'Sliced, up to date' in s, s); a.picture('pause')
    a('key shift+down', 'key shift+down', 'key shift+down', 'key shift+down', 'key shift+down', 'click 1243 504'); a('sliced'); s = a.state
    check('and a filament change lower down', 'Filament change at ' in s and 'Pause at ' in s, s)
    out = TMP + '/pauses.gcode'; a(f'export {out}'); text = open(out).read()
    check('the G-code parks and pauses, and asks for new filament', text.count('\nM125') == 1 and text.count('\nM600') == 1 and 'M117 Change filament at ' in text and text.index('M600') < text.index('M125'), [l for l in text.split('\n') if l.startswith(('M125', 'M600', 'M117'))])
    a('click 1243 504'); a('sliced'); check('a second click takes it away', 'Filament change' not in a.state and 'Pause at' in a.state, a.state)
    home = a.home; a.quit()
    a = App(home=home); a('size 1280 820'); s = a.state
    check('the bed is there again after a restart', '1 model:' in s and 'support blockers: x' in s and 'Pause at ' in s and 'undo takes back' not in s, s)
    a.quit()
    big = TMP + '/ball.stl'; ball(big)
    a = App(theme='light', showsSettings=False); a('size 1280 820', f'open {big}'); a('wait 300'); q = a('answer yes')
    check('offers to simplify a file with over a million triangles', 'ball has 1036800 triangles' in re.sub(r'(?<=\d)[.,\u202f\u00a0 ](?=\d)', '', q), q); a.picture('simplify')
    for _ in range(40):
        if 'Simplify ball' in a.state: break
        a('wait 250')
    check('and simplifies it, as one step', 'undo takes back: Simplify ball' in a.state and '60 × 60 × 60' in a.state, a.state)
    a.quit()

    print('Cards and printers')
    card = f'SD{os.getpid()}'; image = TMP + '/card.dmg'; servers = None
    subprocess.run(['hdiutil', 'create', '-quiet', '-size', '64m', '-fs', 'MS-DOS FAT32', '-volname', card, image], check=True, stderr=subprocess.DEVNULL)
    a = App(theme='light', showsSettings=False); a('size 1280 820', f'open {model}')
    try:
        subprocess.run(['hdiutil', 'attach', '-quiet', image], check=True, stderr=subprocess.DEVNULL); a('wait 1000')
        check('sees a card that goes in', card in a('cards'), a('cards'))
        a('menu r'); a('sliced'); a.picture('card')
        a('click 1238 779'); check('the arrow next to it has the other ways to save', a('list') == 'Save G-code…, Check and export…, For another slicer (3MF)…', a('list')); a.picture('save-menu')
        a('pick Check and export…'); check('one of them opens the export window', 'dialog export' in a.state, a.state); a('dialog none')
        r = a(f'tocard {card}'); files = [f for f in os.listdir(f'/Volumes/{card}') if f.endswith('.gcode')]
        check('saves on it, with nothing else left there', r == f'Saved to {card}' and len(files) == 1 and not files[0].startswith('._'), f'{r} {files}'); a.picture('card-saved')
        r = a(f'tocard {card}'); check('asks before replacing', 'Replace it?' in r, r); a('answer no', 'wait 200')
        servers = subprocess.Popen(['/usr/bin/python3', ROOT + '/tests/print-servers.py'], stdout=subprocess.PIPE, text=True); port = servers.stdout.readline().strip()
        for kind in ['octoPrint', 'moonraker', 'prusaLink']:
            a(f'server {kind} 127.0.0.1:{port} right'); r = a(f'send {kind}'); sent = json.loads(servers.stdout.readline()) if r.startswith('Sent') else {}
            check(f'sends to {kind} without printing', r == f'Sent to {kind}' and sent['size'] > 100000 and sent['print'] in ('false', '?0'), f'{r} {sent}')
        r = a('send moonraker print'); check('sends and prints, after asking', r == 'moonraker is printing it' and json.loads(servers.stdout.readline())['print'] == 'true', r)
        a(f"server octoPrint 127.0.0.1:{port} right Creality K1"); r = a("send octoPrint print"); check("won't send G-code to another printer", r.startswith("Not sent"), r)
        check("keys aren't in the preferences", 'right' not in open(a.home + '/preferences.json').read())
        a('dialog export', 'wait 500'); a.picture('destinations'); a('dialog server'); a.picture('server'); a('dialog none')
        start = time.time(); r = a(f'eject {card}'); print(f'  ejecting took {time.time() - start:.1f} s'); check('ejects it', 'take' in r and card not in a('cards') and not os.path.exists(f'/Volumes/{card}'), r)
    finally:
        if servers: servers.kill()
        if os.path.exists(f'/Volumes/{card}'): subprocess.run(['hdiutil', 'detach', '-quiet', '-force', f'/Volumes/{card}'])
    a.quit()

    print('Setups')
    a = App(theme='light', showsSettings=False); a('size 1280 820', f'open {model}')
    start = time.time(); a('menu k'); r = a('setups'); took = time.time() - start
    check('Suggest ranks three setups and slices each on the side', r.startswith('A Upside down') and r.count(' g') == 3 and 'failed' not in r, r)
    check('the bed stays as it was meanwhile', 'undo takes back: Add mushroom' in a.state and 'Not sliced' in a.state, a.state)
    check('with numbers in under 30 s', took < 30, f'{took:.1f} s'); a.picture('setups')
    a('menu k'); r = a('setups'); check('asking again gets numbers again', r.count(' g') == 3, r)
    a('wait 400', 'click 1082 289'); s = a.state; check('Use this turns it and changes the settings, as one step', 'undo takes back: Use Setup A' in s and 'turned' in s, s)
    a('menu z'); check('one ⌘Z takes it all back', 'undo takes back: Add mushroom' in a.state and 'changed []' in a.state, a.state)
    a.quit()

    print('Tool changer')
    a = App(theme='light', aiControl=True); a('size 1280 820'); c = AI(a.home)
    r, t = c.tool('manage_printers', action='use', name='Flashforge Creator 5 Pro'); check('the Creator 5 Pro has four heads', '4 heads' in a.state, a.state)
    a(f'open {model}', 'key p'); check('P is the paint brush', 'tool paint' in a.state, a.state); a.picture('brush')
    a('drag 760 345 800 345'); s = a.state; check('a drag paints it with head 2, as one step', 'painted with head 2' in s and 'undo takes back: Paint mushroom' in s, s)
    a('key esc', f'open {model}', 'key 2'); s = a.state
    check('key 2 prints the picked model with head 2', 'undo takes back: Print with Head 2' in s and ', head 2' in s and ', head 1' in s, s)
    r, t = c.tool('edit_models', action='arrange'); check('arranged, both fit on the bed', 'No problems' in a.state, a.state)
    r, t = c.tool('set_head_filament', head=2, material='PETG', color='#16A34A'); check('an AI loads PETG in head 2 and colors it', 'head 2: PETG' in t and 'shown #16A34A' in t, t)
    r, t = c.tool('edit_models', action='paint', head=3, models=[1], from_mm=45, to_mm=55); check('and paints a band on the other one, exactly', '3 (z 45 to 55)' in t and re.search(r'head 3: [^\n]*painted on 1', t), t)
    r, t = c.tool('set_head_filament', head=3, material='ASA'); check('ASA in head 3', 'head 3: ASA' in t, t)
    r, t = c.tool('manage_profiles', action='use', name='PLA 0.2 Fast'); check('the fast profile keeps the printer and its heads', 'Flashforge' in a.state and 'head 3: ASA' in a.state, a.state)
    a.picture('heads')
    a('menu r'); r = a('sliced'); s = a.state; check('slices with three heads, shown by filament', 'Sliced, up to date' in s and 'color filament' in s, r + s); a.picture('heads-preview')
    out = TMP + '/heads.gcode'; a(f'export {out}'); text = open(out).read() if os.path.exists(out) else ''; tools = re.findall(r'^T(\d)\b', text, re.M)
    check('the G-code heats each head and changes between them on the tower', {'0', '1', '2'} <= set(tools) and 'M104 S' in text and re.search(r'^M104 S2\d\d T1', text, re.M) and re.search(r'^M109 S\d+ T[12]', text, re.M), sorted(set(tools)))
    check('and warms the chamber for the ASA, then turns it off', re.search(r'^M191 S60', text, re.M) and re.findall(r'^M141 S(\d+)', text, re.M)[-1:] == ['0'], re.findall(r'^M1[49]1 .*', text, re.M))
    c.quit(); a.quit()

    print('Three colors, by an AI')
    a = App(theme='light', aiControl=True); a('size 1280 820'); c = AI(a.home); emblem(f'{TMP}/emblem.stl')
    c.tool('manage_printers', action='use', name='Flashforge Creator 5 Pro'); c.tool('add_models', files=[f'{TMP}/emblem.stl']); c.tool('change_settings', changes=['firstLayerHeight=0.2'])
    for i, color in enumerate(['#DC0F0F', '#0044AB', '#FFFFFF']): c.tool('set_head_filament', head=i + 1, color=color)
    c.tool('edit_models', action='set_head', head=1); c.tool('edit_models', action='paint', head=2, from_mm=2, to_mm=2.6); r, t = c.tool('edit_models', action='paint', head=3, from_mm=2.6, to_mm=3.4)
    check('paints an emblem by height, and its size stays', '100 × 100 × 3.4 mm' in t and 'painted with head 2 (z 2 to 2.6), 3 (z 2.6 to 3.4)' in t, t); a.picture('emblem')
    r, t = c.tool('slice'); a.picture('emblem-sliced'); r, t = c.tool('save_gcode', file=f'{TMP}/emblem.gcode'); text = open(f'{TMP}/emblem.gcode').read() if os.path.exists(f'{TMP}/emblem.gcode') else ''
    check('all three heads print it', set(re.findall(r'^T(\d)\b', text, re.M)) == {'0', '1', '2'}, t)
    r, t = c.tool('edit_models', action='paint', head=7, all=True); check('a head it doesn\'t have is refused', r.get('isError') and 'has heads 1 to 4, not 7' in t, t)
    r, t = c.tool('save_3mf', file=f'{TMP}/for-orca.3mf'); names = zipfile.ZipFile(f'{TMP}/for-orca.3mf').namelist() if os.path.exists(f'{TMP}/for-orca.3mf') else []
    check('saves it for another slicer, without any settings', '3D/3dmodel.model' in names and 'Metadata/project_settings.config' not in names and zipfile.ZipFile(f'{TMP}/for-orca.3mf').read('3D/3dmodel.model').count(b'paint_color="0C"') > 0, t)
    badge(f'{TMP}/badge.3mf'); a(f'open {TMP}/badge.3mf', 'wait 300'); r = a('answer no'); check('a 3MF from another slicer asks before it changes the colors', 'Head 1: #112233 instead of #DC0F0F' in r, r)
    a('wait 400'); s = a.state; check('and its parts keep their heads, in one model', '2 "badge": 60 × 40 × 8 mm' in s and 'painted with head 2 (z 4 to 8), selected' in s and 'shown #DC0F0F' in s, s); a.picture('badge')
    c.quit(); a.quit()

    print('Welcome')
    a = App(theme='light', pickedPrinter=False); a('size 1280 820')
    check('a new Mac starts with the welcome', 'onboarding welcome' in a.state, a.state); a.picture('welcome')
    a('key return', 'key esc', 'key return'); s = a.state
    check("the printer can't be skipped", 'onboarding printer' in s, s)
    a('key c', 'type reator 5', 'key return'); s = a.state          # typing searches, even after Esc left the search box
    check('typing finds a printer, Return picks it, and the bed changes behind', 'Printer: Flashforge Creator 5 Pro' in s and 'onboarding printer' in s, s); a.picture('welcome-printer')
    a('key return'); s = a.state; check('then the filaments, a head at a time', 'onboarding filaments' in s, s); a.picture('welcome-filaments')
    a('key return'); s = a.state; check('then the tour, from the settings', 'onboarding tour stop 1' in s, s); a.picture('welcome-tour')
    a('key return', 'key return'); s = a.state; check('to the heads and the tools', 'onboarding tour stop 3' in s, s); a.picture('welcome-tour-tools')
    a('key esc'); s = a.state; check('Esc skips the rest of the tour', 'onboarding ai' in s, s); a.picture('welcome-ai')
    a('key esc'); s = a.state; check('the AI is optional too', 'onboarding done' in s and 'after none' in s, s); a.picture('welcome-done')
    a('key return'); s = a.state; check('and then it closes, with nothing turned on', 'onboarding none' in s and 'connect false chat false' in s, s)
    check('the printer is remembered', json.load(open(a.home + '/preferences.json')).get('pickedPrinter') is True)
    a.quit(); b = App(home=a.home); s = b.state; check("it doesn't come back", 'onboarding none' in s and 'Flashforge' in s, s); b.quit()
    a = App(theme='light', pickedPrinter=False)
    a('key esc'); s = a.state; check('skipping the welcome goes straight to the printer', 'onboarding printer' in s, s)
    a('wait 300', 'type prusa mini', 'key return', 'key return'); s = a.state
    check('and once one is picked, it closes', 'onboarding none' in s and 'Printer: Original Prusa MINI+' in s, s); a.quit()
    a = App(theme='light', pickedPrinter=False); a('key return'); a.quit()
    b = App(home=a.home); s = b.state; check('quit before picking a printer, and it opens there next time', 'onboarding printer' in s, s); b.quit()

    print('Tips and guides')
    a = App(theme='light'); a('size 1280 820', 'tips on', f'open {model}', 'wait 900')
    check('a tip comes once a model is on the bed', a('tip') == 'tools', a('tip')); a.picture('tip')
    a('wait 9000'); check('and goes away on its own', a('tip') == 'none', a('tip'))
    a(f'open {model}', 'wait 900'); check('each tip comes only once', a('tip') == 'none', a('tip'))
    for g in ('infill', 'supports', 'adhesion'):
        r = a(f'guide {g} {TMP}/guide.png'); check(f'the {g} guide', r == 'ok' and os.path.getsize(TMP + '/guide.png') > 20000, r)
    a('menu r'); a('sliced'); a.picture('colors-folded')
    a.quit()

    print('By an AI')
    a = App(theme='dark'); a('size 1280 820'); c = AI(a.home)
    r, t = c.tool('add_models', files=[model]); check('nothing works while AI control is off', r.get('isError') and 'Only the user' in t and 'empty' in a.state, t)
    c.quit(); a.quit()
    a = App(theme='dark', aiControl=True); a('size 1280 820')
    for v in ['2024-11-05', '2025-03-26', '2025-06-18', '2025-11-25']:
        c = AI(a.home, v); ok = c.hello['protocolVersion'] == v and len(c.ask('tools/list')['tools']) == 24 and 'bed is empty' in c.tool('get_workspace')[1]
        check(f'protocol {v}', ok and c.quit() == 0, c.hello)
    c = AI(a.home)
    r, t = c.tool('add_models', files=[model]); check('opens a model', '100 × 100 × 70' in t and 'mushroom' in a.state, t)
    r, t = c.tool('edit_models', action='lay_flat', side='top'); check('turns it', 'turned' in t and 'worker Test AI' in a.state, t); a.picture('ai-working')
    start = time.time(); r, t = c.tool('look'); png = base64.b64decode(r['content'][0]['data'])
    check('looks at it', png[:4] == b'\x89PNG' and 'front left' in t and time.time() - start < 1, t)
    if PICTURES: open(PICTURES + '/what-the-ai-sees.png', 'wb').write(png)
    a('menu z'); check('you can undo what it did', 'turned' not in a.state, a.state)
    r, t = c.tool('change_settings', changes={'temp': 310}); check('refuses 310 °C', r.get('isError') and '205 °C' in a.state, t)
    r, t = c.tool('find_settings', words='top layers'); check('finds settings', 'topLayers' in t, t[:200])
    r, t = c.tool('change_settings', changes={'supports': True, 'infill': 10}); check('changes settings', 'infill 10' in t and 'changed ["infill", "supports"]' in a.state, t)
    r, t = c.tool('analyze_models'); check('measures it', 'hangs in the air' in t and 'Upside down' in t, t[:300])
    r, t = c.tool('suggest_setups', goal='strong'); check('suggests setups for a goal', 'A. Upside down' in t and 'walls=5' in t, t[:300])
    before = a.state; r, t = c.tool('compare_setups', setups=['A', 'B']); check('compares them without touching the bed', t.count('g of filament') == 2 and a.state == before, t)
    r, t = c.tool('apply_setup', setup='A'); check('uses one, as one step', 'Using setup A' in t and 'undo takes back: Use Setup A' in a.state, t[:200])
    r, t = c.tool('layer_changes', action='set_range', from_mm=0, to_mm=20, changes=['infill=40']); check('sets other infill for the stem', 'From 0 to 20 mm: infill=40' in t, t)
    r, t = c.tool('layer_changes', action='add_pause', kind='filament', z_mm=45); check('adds a filament change', 'Filament change at 45 mm' in t, t)
    r, t = c.tool('recent_files', action='list'); check('lists recent files', 'mushroom.stl' in t, t)
    r, t = c.tool('check_print'); check('checks before printing', "isn't sliced yet" in t, t)
    r, t = c.tool('slice'); check('slices', 'layers' in t and not r.get('isError'), t); a('sliced')
    r, t = c.tool('look', sliced=True, layer=50); check('looks at layer 50', r['content'][0]['type'] == 'image' and 'layer 50 of' in t, t)
    if PICTURES: open(PICTURES + '/what-the-ai-sees-sliced.png', 'wb').write(base64.b64decode(r['content'][0]['data']))
    out = a.home + '/ai.gcode'; r, t = c.tool('save_gcode', file=out); check('saves a file', os.path.exists(out) and 'Saved' in t, t)
    for yes in ['no', 'yes']:
        before = os.stat(out).st_mtime_ns; got = []; th = threading.Thread(target=lambda: got.append(c.tool('save_gcode', file=out))); th.start(); time.sleep(0.4)
        if yes == 'no': a.picture('ai-asks')
        q = a('answer ' + yes); th.join(); check(f'asks before replacing a file: {yes}', 'Replace' in q and (os.stat(out).st_mtime_ns != before) == (yes == 'yes'), q + got[0][1])
    a('menu z'); r, t = c.tool('save_gcode', file=a.home + '/old.gcode'); check("won't save an outdated slice", r.get('isError') and not os.path.exists(a.home + '/old.gcode'), t)
    r = a('chat open'); check('the chat asks for your own key first', 'chat open true key false' in r, r); a.picture('chat-key')
    a('chat key test', 'chat fake'); r = a('chat what is on the bed')
    check('Claude in the window uses the same tools', r.startswith('you: what is on the bed') and 'tool(failed: false)' in r and r.endswith("claude: There's **one model** on the bed."), r); a.picture('chat')
    a('ai stop'); r, t = c.tool('edit_models', action='remove'); check('Stop stops it', r.get('isError') and 'pressed Stop' in t and '1 model:' in a.state, t); a.picture('ai-stopped')
    a.quit(); r, t = c.tool('get_workspace'); check('opens Strata by itself when it was closed, with the bed as it was', not r.get('isError') and 'mushroom' in t and 'From 0 to 20 mm: infill=40' in t, t); c.quit()

    print('Through macOS')
    stop_ours(); time.sleep(0.5)                                                                     # the one that the AI opened
    part = TMP + '/part [v2].stl'; shutil.copy(model, part)
    subprocess.run(['open', '-g', '-n', '--env', 'STRATA_HOME=' + a.home, '-a', PROGRAMS.split('/Contents')[0], part], check=True); time.sleep(1.5)
    c = AI(a.home); r, t = c.tool('get_workspace'); check('opens a file from Finder', 'part [v2]' in t, t); c.quit()
finally:
    stop_ours()
    shutil.rmtree(TMP, ignore_errors=True)
print(f'\n{len(failed)} failed: {", ".join(failed)}' if failed else '\nAll good.')
sys.exit(bool(failed))
