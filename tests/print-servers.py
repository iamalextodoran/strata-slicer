#!/usr/bin/env python3
"""Pretends to be OctoPrint, Moonraker and PrusaLink on one port of this Mac, for the tests. Prints the port, then a line of JSON per upload."""
import base64, hashlib, json, re
from email.parser import BytesParser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

KEY = 'right'
STATE = {'now': 'printing'}          # what they all say they're doing
PICTURE = base64.b64decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==')


class Printer(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'
    def log_message(self, *a): pass

    def reply(self, status, body=None, **headers):
        data = json.dumps(body or {}).encode()
        self.send_response(status)
        for k, v in headers.items(): self.send_header(k.replace('_', '-'), v)
        self.send_header('Content-Length', str(len(data))); self.end_headers(); self.wfile.write(data)

    def digest(self):
        """True if the login is right. Otherwise asks for one."""
        h = dict(re.findall(r'(\w+)="?([^",]+)"?', self.headers.get('Authorization', '')))
        md5 = lambda t: hashlib.md5(t.encode()).hexdigest()
        want = md5(':'.join([md5(f'maker:Printer API:{KEY}'), h.get('nonce', ''), h.get('nc', ''), h.get('cnonce', ''), h.get('qop', ''), md5(f'{self.command}:{self.path}')]))
        if h.get('response') == want: return True
        self.reply(401, WWW_Authenticate='Digest realm="Printer API", nonce="abc123", qop="auth"'); return False

    def picture(self):
        self.send_response(200); self.send_header('Content-Type', 'image/png'); self.send_header('Content-Length', str(len(PICTURE))); self.end_headers(); self.wfile.write(PICTURE)

    def watched(self):
        """What the Monitor asks for. True if this was it."""
        now, path = STATE['now'], self.path
        if path.startswith('/api/') and not path.startswith('/api/v1/') and path != '/api/version':
            if self.headers.get('X-Api-Key') != KEY: self.reply(403); return True
            if path == '/api/job': self.reply(200, {'state': {'printing': 'Printing', 'paused': 'Paused', 'idle': 'Operational'}[now], 'job': {'file': {'name': 'boat.gcode'}}, 'progress': {'completion': 42.0, 'printTime': 600, 'printTimeLeft': 830}}); return True
            if path.startswith('/api/printer'): self.reply(200, {'temperature': {'tool0': {'actual': 204.8, 'target': 205}, 'tool1': {'actual': 30, 'target': 0}, 'bed': {'actual': 60, 'target': 60}}}); return True
            if path == '/api/settings': self.reply(200, {'webcam': {'streamUrl': '/webcam/?action=stream', 'snapshotUrl': 'http://127.0.0.1:8080/?action=snapshot'}}); return True
        if path.startswith('/printer/objects/query'):
            self.reply(200, {'result': {'status': {'print_stats': {'state': {'idle': 'standby'}.get(now, now), 'filename': 'boat.gcode', 'print_duration': 600, 'message': '', 'info': {'current_layer': 42, 'total_layer': 100}},
                'virtual_sdcard': {'progress': 0.4}, 'extruder': {'temperature': 204.8, 'target': 205}, 'extruder1': {}, 'heater_bed': {'temperature': 60, 'target': 60}}}}); return True
        if path == '/server/webcams/list': self.reply(200, {'result': {'webcams': [{'enabled': False, 'snapshot_url': '/no'}, {'enabled': True, 'snapshot_url': '/webcam/?action=snapshot'}]}}); return True
        if path == '/webcam/?action=snapshot': self.picture(); return True
        if path in ('/api/v1/status', '/api/v1/job', '/api/v1/cameras/snap'):
            if not self.digest(): return True
            if path.endswith('snap'): self.picture()
            elif path.endswith('job'): self.reply(200, {'id': 7, 'file': {'name': 'BOAT~1.GCO', 'display_name': 'boat.gcode'}})
            else: self.reply(200, {'printer': {'state': now.upper(), 'temp_nozzle': 204.8, 'target_nozzle': 205, 'temp_bed': 60, 'target_bed': 60}, **({} if now == 'idle' else {'job': {'id': 7, 'progress': 42.0, 'time_remaining': 830, 'time_printing': 600}})})
            return True
        return False

    def control(self, what): STATE['now'] = {'pause': 'paused', 'resume': 'printing', 'cancel': 'idle'}[what]; self.reply(200)

    def do_DELETE(self):
        if self.digest() and self.path == '/api/v1/job/7': self.control('cancel')

    def do_GET(self):
        if self.watched(): return
        if self.path == '/moved/api/version': return self.reply(302, Location='/api/version')
        if self.path == '/server/info': return self.reply(200, {'result': {'klippy_state': 'ready'}})
        if self.path == '/api/v1/storage' and self.digest(): return self.reply(200, {'storage_list': [{'path': '/local', 'available': False}, {'path': '/usb', 'available': True, 'read_only': False}]})
        if self.path == '/api/version':
            if 'X-Api-Key' in self.headers: return self.reply(200, {'text': 'OctoPrint 1.11'}) if self.headers['X-Api-Key'] == KEY else self.reply(403)
            if self.digest(): self.reply(200, {'text': 'PrusaLink 0.8'})
        elif self.path != '/api/v1/storage': self.reply(404)

    def body(self): return self.rfile.read(int(self.headers['Content-Length']))
    def tell(self, **what): print(json.dumps(what), flush=True)

    def do_POST(self):
        data = self.body() if 'Content-Length' in self.headers else b''
        if self.path.startswith('/printer/print/'): return self.control(self.path.rsplit('/', 1)[1])
        if self.path == '/api/job':
            if self.headers.get('X-Api-Key') != KEY: return self.reply(403)
            o = json.loads(data); return self.control(o.get('action', o['command']))
        if self.path == '/api/files/local' and not (self.headers.get('X-Api-Key') == KEY and self.headers.get('Authorization') == f'Bearer {KEY}'): return self.reply(403)
        m = BytesParser().parsebytes(b'Content-Type: ' + self.headers['Content-Type'].encode() + b'\r\n\r\n' + data)
        parts = {p.get_param('name', header='content-disposition'): p for p in m.get_payload()}
        f = parts.pop('file'); fields = {k: p.get_payload() for k, p in parts.items()}
        name = re.search(rb'filename="([^"]*)"', data)[1].decode()                      # raw, since the parser only knows ASCII
        self.tell(path=self.path, name=name, size=len(f.get_payload(decode=True)), **fields)
        started = fields.get('print') == 'true'
        self.reply(201, {'done': True, 'effectivePrint': started} if self.path == '/api/files/local' else {'print_started': started})

    def do_PUT(self):
        data = self.body() if 'Content-Length' in self.headers else b''
        if not self.digest(): return
        if self.path.startswith('/api/v1/job/7/'): return self.control(self.path.rsplit('/', 1)[1])
        self.tell(path=self.path, size=len(data), print=self.headers['Print-After-Upload'], overwrite=self.headers['Overwrite'])
        self.reply(201)


if __name__ == '__main__':
    s = ThreadingHTTPServer(('127.0.0.1', 0), Printer)
    print(s.server_port, flush=True); s.serve_forever()
