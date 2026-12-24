#!/usr/bin/env python3
"""Drives `flutter run --machine` on the headless flutter-tester device:
starts the app through regen's compiler starter (no generated part exists
yet), adds a field to User, hot reloads, and checks that the regenerated
toJson() includes it. Exits non-zero if any step fails.

usage (from tests/flutter_reload): python3 tool/reload_test.py [flutter] [iterations]
"""
import json, pathlib, queue, re, shutil, subprocess, sys, threading, time

flutter = (sys.argv[1] if len(sys.argv) > 1 else None) or shutil.which('flutter')
iterations = int(sys.argv[2]) if len(sys.argv) > 2 else 3
root = pathlib.Path.cwd()
starter = root / 'tool' / 'regen_starter.dart'
models = root / 'lib' / 'models.dart'
part = root / 'lib' / 'models.g.dart'
# Bytes, so the file keeps its line endings on Windows.
original = models.read_bytes()
eol = '\r\n' if b'\r\n' in original else '\n'
# The starter writes it before the first compile.
part.unlink(missing_ok=True)

cmd = [flutter, '--show-test-device', 'run', '--machine', '-d', 'flutter-tester',
       f'--frontend-server-starter-path={starter}', '--enable-experiment=augmentations']
proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE, text=True, encoding='utf-8', bufsize=1)
events = queue.Queue()


def read_stdout():
    for line in proc.stdout:
        line = line.strip()
        if line.startswith('[{') or line.startswith('[ {'):
            try:
                for msg in json.loads(line):
                    events.put(msg)
                continue
            except json.JSONDecodeError:
                pass
        if line:
            events.put({'raw': line})
    events.put(None)


def read_stderr():
    for line in proc.stderr:
        print('stderr:', line.rstrip(), flush=True)


threading.Thread(target=read_stdout, daemon=True).start()
threading.Thread(target=read_stderr, daemon=True).start()


def log_text(msg):
    # flutter-tester prints the app's output as plain lines; devices send
    # app.log events.
    if 'raw' in msg:
        return msg['raw']
    if msg.get('event') == 'app.log':
        return msg['params']['log']
    return ''


def wait(pred, timeout=300):
    end = time.time() + timeout
    while time.time() < end:
        try:
            msg = events.get(timeout=end - time.time())
        except queue.Empty:
            break
        if msg is None:
            raise SystemExit('flutter exited')
        t = log_text(msg)
        if t and ('RELOAD' in t or 'rror' in t):
            print('  ', t[:300], flush=True)
        if msg.get('event') == 'app.progress' and msg['params'].get('finished') is False:
            print('  progress:', msg['params'].get('message'), flush=True)
        if pred(msg):
            return msg
    raise SystemExit('timeout')


req_id = 0


def request(method, params):
    global req_id
    req_id += 1
    proc.stdin.write(json.dumps([{'id': req_id, 'method': method, 'params': params}]) + '\n')
    proc.stdin.flush()
    return req_id


def write_models(text):
    models.write_bytes(text.replace('\n', eol).encode())


results = []
app_id = None
try:
    t0 = time.time()
    started_ok = []

    def started(m):
        if '"first_name":"An"' in log_text(m):
            started_ok.append(True)
        return m.get('event') == 'app.started'

    msg = wait(started)
    app_id = msg['params']['appId']
    if not started_ok:
        try:
            wait(lambda m: '"first_name":"An"' in log_text(m), timeout=10)
            started_ok.append(True)
        except SystemExit:
            pass
    results.append(bool(started_ok))
    print(f'start: {time.time() - t0:.1f}s, toJson works: {bool(started_ok)}', flush=True)

    base = original.decode().replace('\r\n', '\n')
    for k in range(1, iterations + 1):
        field = f'extra{k}'
        src = base.replace('  final Map<String, int>? counters;\n',
                           f'  final Map<String, int>? counters;\n  final String? {field};\n')
        src = src.replace('this.counters});', f'this.counters, this.{field}}});')
        assert field in src
        write_models(src)
        t = time.time()
        rid = request('app.restart', {'appId': app_id, 'fullRestart': False,
                                      'reason': 'manual', 'pause': False})
        seen = []

        def done(m):
            if f'"{field}":null' in log_text(m):
                seen.append(True)
            return m.get('id') == rid

        res = wait(done)
        dt = time.time() - t
        ok = bool(seen)
        if not ok:
            try:
                wait(lambda m: f'"{field}":null' in log_text(m), timeout=10)
                ok = True
            except SystemExit:
                pass
        ok = ok and 'error' not in res
        results.append(ok)
        print(f'reload {k}: {dt * 1000:.0f}ms result={res.get("result") or res.get("error")} '
              f'toJson has {field}: {ok}', flush=True)
finally:
    models.write_bytes(original)
    # Generated for the last edit, which was just undone.
    part.unlink(missing_ok=True)
    try:
        if app_id:
            request('app.stop', {'appId': app_id})
        proc.wait(timeout=30)
    except Exception:
        proc.kill()

passed = len(results) == iterations + 1 and all(results)
print('PASS' if passed else 'FAIL', flush=True)
sys.exit(0 if passed else 1)
