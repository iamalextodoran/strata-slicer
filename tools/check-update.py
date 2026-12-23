#!/usr/bin/env python3
"""Updates a copy of the app the way GitHub would, from a server on this Mac. Takes about half a minute.

  tools/build-app.sh --checks && tools/check-update.py

It runs a copy in a folder of its own, never the one in build/ and never yours in Applications.
"""
import hashlib, http.server, json, os, plistlib, shutil, subprocess, sys, tempfile, threading, time
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
BUILT = ROOT + '/build/test/Strata Slicer.app'
TMP = tempfile.mkdtemp(prefix='strata-update-')
failed = []


def check(name, ok, why=''):
    print(('✓ ' if ok else '✗ ') + name + ('' if ok else f'\n    {why}'))
    if not ok: failed.append(name)


slow = False                 # every answer takes 1.5 s, to see what shows meanwhile
PICTURES = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else None


def version(app): return plistlib.load(open(app + '/Contents/Info.plist', 'rb'))['CFBundleShortVersionString']


def install(folder):
    """The old version, where a person would have it."""
    os.makedirs(folder, exist_ok=True); app = folder + '/Strata Slicer.app'
    shutil.rmtree(app, ignore_errors=True); subprocess.run(['ditto', BUILT, app], check=True)
    return app


class Feed(http.server.BaseHTTPRequestHandler):
    """GitHub's latest release, and the disk image. /bad lists another checksum."""
    def do_GET(self):
        if slow: time.sleep(1.5)
        if self.path == '/offline': self.send_response(503); self.end_headers(); return
        if self.path.endswith('.dmg'):
            body = open(dmg, 'rb').read(); kind = 'application/octet-stream'
        else:
            digest = '0' * 64 if self.path == '/bad' else sha
            body = json.dumps({'tag_name': f'v{NEW}', 'html_url': 'https://github.com/x/releases', 'body': 'Faster.\n\n## Installing\n\nDrag it.',
                               'assets': [{'name': f'Strata-Slicer-{NEW}.dmg', 'size': size, 'digest': f'sha256:{digest}',
                                           'browser_download_url': f'http://127.0.0.1:{port}/Strata-Slicer-{NEW}.dmg'}]}).encode(); kind = 'application/json'
        self.send_response(200); self.send_header('Content-Type', kind); self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass


class App:
    def __init__(self, app, feed, home):
        env = {**os.environ, 'STRATA_HOME': home, 'STRATA_UPDATE_FEED': f'http://127.0.0.1:{port}/{feed}', 'STRATA_UPDATE_OPENER': '/usr/bin/true'}
        self.p = subprocess.Popen([app + '/Contents/MacOS/Strata'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env, bufsize=1); self.p.stdout.readline()
    def __call__(self, c):
        self.p.stdin.write(c + '\n'); self.p.stdin.flush(); return self.p.stdout.readline().strip()
    def picture(self, name):
        if PICTURES: os.makedirs(PICTURES, exist_ok=True); self('wait 500'); self(f'shot {PICTURES}/{name}.png')
    def until(self, word, seconds=30):
        end = time.time() + seconds
        while time.time() < end:
            s = self('update')
            if word in s: return s
            time.sleep(0.2)
        return s
    def quit(self): self.p.stdin.write('quit\n'); self.p.stdin.flush(); self.p.wait(10)


def swapped(app, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        try:
            if version(app) == NEW: return True
        except Exception: pass
        time.sleep(0.2)
    return False


try:
    OLD = version(BUILT); NEW = OLD.rsplit('.', 1)[0] + '.' + str(int(OLD.rsplit('.', 1)[1]) + 1)
    new = TMP + '/new/Strata Slicer.app'; os.makedirs(TMP + '/new'); subprocess.run(['ditto', BUILT, new], check=True)
    subprocess.run(['/usr/libexec/PlistBuddy', '-c', f'Set :CFBundleShortVersionString {NEW}', new + '/Contents/Info.plist'], check=True)
    subprocess.run(['codesign', '--force', '--sign', '-', new], check=True, capture_output=True)
    out = subprocess.run([ROOT + '/tools/dmg.sh', '--app', new, '--to', TMP], check=True, capture_output=True, text=True).stdout
    dmg = f'{TMP}/Strata-Slicer-{NEW}.dmg'; size = os.path.getsize(dmg); sha = hashlib.sha256(open(dmg, 'rb').read()).hexdigest()
    check('tools/dmg.sh makes the disk image', sha in out, out)
    server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Feed); port = server.server_address[1]
    threading.Thread(target=server.serve_forever, daemon=True).start()
    home = TMP + '/home'; os.makedirs(home)

    app = install(TMP + '/Applications')
    slow = True
    a = App(app, 'latest', home); a('size 1280 820'); a('dialog about'); a('update check'); s = a('dialog'), a('update')
    check('About stays open while it checks', s[0].startswith('about') and s[1] == 'checking', s); a.picture('checking')
    a.until('downloading'); s = a('dialog'); check('a new version opens the update window at once', s.startswith('update'), s); a.picture('downloading')
    a.until('ready'); s = a('dialog'); check('which then offers the restart', s.startswith('update'), s); a.picture('ready')
    a.p.kill(); slow = False
    a = App(app, 'offline', home); a('size 1280 820'); a('dialog about'); a('update check'); a.until('idle'); s = a('dialog')
    check("About says when it couldn't check", s.startswith('about | GitHub answered 503'), s); a.picture('no-answer')
    a('dialog none'); a('dialog about'); s = a('dialog'); check('and forgets it once closed', s.startswith('about | -'), s); a.p.kill()
    a = App(app, 'bad', home); a('update check'); s = a.until('failed')
    check('a failed download closes the update window and says so', a('dialog').startswith("none | - | The update didn't install"), a('dialog'))
    check('refuses a download whose checksum isn\'t the one listed', 'changed on the way' in s and version(app) == OLD, s); a.quit()

    a = App(app, 'latest', home); start = time.time(); a('update check'); s = a.until('ready'); took = time.time() - start
    check(f'downloads and checks {OLD} → {NEW} ({took:.1f} s)', s.startswith('ready'), s)
    check('shows Restart to update', a('dialog update') == 'update', a('update'))
    a('update restart'); a.p.wait(10)
    check('Restart puts it in', swapped(app), open(home + '/update.log').read() if os.path.exists(home + '/update.log') else 'no log')
    for _ in range(40):
        log = open(home + '/update.log').read()
        if 'done' in log: break
        time.sleep(0.25)
    check('and writes down each step', 'new version in place' in log and 'done' in log, log)
    check("and doesn't wait for anything that isn't there", 'still running' not in log and 'stopping' not in log, log)
    b = App(app, 'latest', home); s = b('update check') and b.until('upToDate', 15); check('the new one runs, and is up to date', 'upToDate' in s, s); b.quit()

    app = install(TMP + '/Applications')
    a = App(app, 'latest', home); a('update check'); a.until('ready'); a.quit()
    check('quitting with an update ready puts it in too', swapped(app), open(home + '/update.log').read())
    left = [f for f in os.listdir(TMP + '/Applications')]; check('and leaves nothing behind', left == ['Strata Slicer.app'], left)
    server.shutdown()
finally:
    subprocess.run(['pkill', '-f', '^' + TMP])
    shutil.rmtree(TMP, ignore_errors=True)
print(f'\n{len(failed)} failed: {", ".join(failed)}' if failed else '\nAll good.')
sys.exit(bool(failed))
