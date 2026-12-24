#!/usr/bin/env python3
"""Drives `dart language-server` like an IDE: edits lib/a.dart without
saving and checks that the regen plugin regenerates lib/a.g.dart from
the buffer and publishes generator diagnostics; then changes it on disk only.
Nothing from `regen init` is used: the plugin starts regen's runner
from the package itself.

usage: HOME=<isolated> PUB_CACHE=... lsp_e2e.py [dart]
"""
import json, os, pathlib, shutil, subprocess, sys, threading, time, queue

dart = (sys.argv[1] if len(sys.argv) > 1 else None) or shutil.which('dart')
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
results = []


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
pump(30, lambda: False if False else True)
send('initialized', {}, notify=True)
send('textDocument/didOpen', {'textDocument': {'uri': uri, 'languageId': 'dart', 'version': 1, 'text': saved}}, notify=True)
t0 = time.time()
ok = pump(300, lambda: any('NoJson has no fromJson' in m for m in regen(uri)))
results.append(ok)
print(f'1. open: generator error shown: {ok} ({time.time()-t0:.1f}s)', regen(uri))

# Unsaved edit: fix the field type and add one.
edited = saved.replace('final NoJson bad;', 'final String bad;\n  final double score;').replace(
    'A(this.n, this.bad);', 'A(this.n, this.bad, this.score);')
t0 = time.time()
send('textDocument/didChange', {'textDocument': {'uri': uri, 'version': 2},
                                'contentChanges': [{'text': edited}]}, notify=True)
ok = pump(60, lambda: 'score' in part.read_text() and not regen(uri))
results.append(ok)
print(f'2. unsaved edit: part has new field and no generator error: {ok} ({time.time()-t0:.2f}s)',
      'file on disk unchanged:', a.read_text() == saved)
errors = [d['message'] for d in diags.get(uri, []) if d.get('severity') == 1]
print('   errors in a.dart:', errors)

t0 = time.time()
send('textDocument/didChange', {'textDocument': {'uri': uri, 'version': 3},
                                'contentChanges': [{'text': saved}]}, notify=True)
ok = pump(60, lambda: 'score' not in part.read_text() and any('NoJson' in m for m in regen(uri)))
results.append(ok)
print(f'3. undo: part back, generator error back: {ok} ({time.time()-t0:.2f}s)')

# Changed outside the editor (git checkout, another tool): closed in the
# editor, written on disk.
send('textDocument/didClose', {'textDocument': {'uri': uri}}, notify=True)
pump(1, lambda: False)
t0 = time.time()
a.write_text(edited)
try:
    ok = pump(30, lambda: 'score' in part.read_text())
    results.append(ok)
    print(f'4. changed on disk, not in the editor: part regenerated: {ok} ({time.time()-t0:.2f}s)')
finally:
    a.write_text(saved)
pump(30, lambda: 'score' not in part.read_text())

send('shutdown', None)
pump(5, lambda: False)
send('exit', None, notify=True)
try:
    p.wait(timeout=10)
except subprocess.TimeoutExpired:
    p.kill()

if not (len(results) == 4 and all(results)):
    sys.exit(1)
