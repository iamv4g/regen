#!/usr/bin/env python3
"""Times buffer edit -> part on disk through the plugin. Drives `dart language-server` like an IDE: edits lib/a.dart without
saving and checks that the regen plugin regenerates lib/a.g.dart from
the buffer and publishes generator diagnostics.

usage: HOME=<isolated> PUB_CACHE=... lsp_e2e.py <dart>
"""
import json, os, pathlib, subprocess, sys, threading, time, queue

dart = sys.argv[1]
root = pathlib.Path.cwd()
a = root / 'lib/a.dart'
part = root / 'lib/a.g.dart'
uri = a.as_uri()
saved = a.read_text()

p = subprocess.Popen([dart, 'language-server', '--protocol=lsp', '--client-id=regen-e2e'],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
msgs = queue.Queue()

def reader():
    while True:
        headers = {}
        while True:
            line = p.stdout.readline()
            if not line:
                msgs.put(None); return
            line = line.decode().strip()
            if not line:
                break
            k, v = line.split(':', 1)
            headers[k.lower()] = v.strip()
        body = p.stdout.read(int(headers['content-length']))
        msgs.put(json.loads(body))

threading.Thread(target=reader, daemon=True).start()
nid = 0
def send(method, params, notify=False):
    global nid
    msg = {'jsonrpc': '2.0', 'method': method, 'params': params}
    if not notify:
        nid += 1; msg['id'] = nid
    data = json.dumps(msg).encode()
    p.stdin.write(f'Content-Length: {len(data)}\r\n\r\n'.encode() + data); p.stdin.flush()
    return msg.get('id')

diags = {}
def pump(timeout, until):
    end = time.time() + timeout
    while time.time() < end:
        try:
            m = msgs.get(timeout=0.2)
        except queue.Empty:
            m = 'tick'
        if m is None: raise SystemExit('server exited')
        if isinstance(m, dict):
            if m.get('method') == 'textDocument/publishDiagnostics':
                diags[m['params']['uri']] = m['params']['diagnostics']
            elif 'id' in m and 'method' in m:  # server request
                resp = {'jsonrpc': '2.0', 'id': m['id'], 'result': None}
                data = json.dumps(resp).encode()
                p.stdin.write(f'Content-Length: {len(data)}\r\n\r\n'.encode() + data); p.stdin.flush()
        if until(): return True
    return False

def regen(u):
    return [d['message'] for d in diags.get(u, []) if str(d.get('code', '')).startswith('regen')]

send('initialize', {'processId': os.getpid(), 'rootUri': root.as_uri(), 'capabilities': {},
                    'workspaceFolders': [{'uri': root.as_uri(), 'name': 'e2e'}]})
pump(30, lambda: True)
send('initialized', {}, notify=True)
send('textDocument/didOpen', {'textDocument': {'uri': uri, 'languageId': 'dart', 'version': 1, 'text': saved}}, notify=True)
t0 = time.time()
pump(120, lambda: any('NoJson' in m for m in regen(uri)))
print(f'open -> first diagnostics {time.time()-t0:.2f}s')
trace = os.environ.get('REGEN_TRACE')
n = int(os.environ.get('N', '12'))
lat = []
for k in range(n):
    text = saved.replace('final NoJson bad;', f'final String bad;\n  final int f{k};').replace(
        'A(this.n, this.bad);', f'A(this.n, this.bad, this.f{k});')
    mark = time.time()
    if trace:
        open(trace, 'a').write(f'edit {int(mark*1e6)} {k}\n')
    send('textDocument/didChange', {'textDocument': {'uri': uri, 'version': k + 2},
                                    'contentChanges': [{'text': text}]}, notify=True)
    ok = False
    end = time.time() + 30
    while time.time() < end:
        if f'f{k}' in part.read_text():
            ok = True; break
        try:
            m = msgs.get(timeout=0.002)
            if m is None: raise SystemExit('server exited')
            if isinstance(m, dict) and m.get('method') == 'textDocument/publishDiagnostics':
                diags[m['params']['uri']] = m['params']['diagnostics']
        except queue.Empty:
            pass
    ms = (time.time() - mark) * 1000
    lat.append(ms)
    print(f'edit {k}: part {"ok" if ok else "MISSING"} after {ms:.0f}ms', flush=True)
    pump(float(os.environ.get('GAP', '1.5')), lambda: False)
s2 = sorted(lat[1:])
print(f'median {s2[len(s2)//2]:.0f}ms  min {s2[0]:.0f}  max {s2[-1]:.0f}  (first {lat[0]:.0f})')
send('textDocument/didChange', {'textDocument': {'uri': uri, 'version': 999},
                                'contentChanges': [{'text': saved}]}, notify=True)
pump(3, lambda: 'NoJson' in part.read_text() or True)
end = time.time() + 10
while time.time() < end and 'f%d' % (n - 1) in part.read_text():
    time.sleep(0.05)
send('shutdown', None)
pump(5, lambda: False)
send('exit', None, notify=True)
try:
    p.wait(timeout=10)
except subprocess.TimeoutExpired:
    p.kill()
