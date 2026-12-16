#!/usr/bin/python3 -B
"""Add palette exchange to this MacBook's existing workspace jobs without changing their schedule."""
import argparse
import fcntl
import os
from pathlib import Path
import tempfile
import time

os.umask(0o077)
parser = argparse.ArgumentParser()
parser.add_argument('--dev', action='store_true')
args = parser.parse_args()
root = Path.home() / 'Library/Application Support/Chatterbox Studio Sync'
if not args.dev:
    root /= 'Production'
src = Path(__file__).resolve().parent / 'lib/model_colors.py'


def install(path, code):
    compile(code, str(path), 'exec')
    if path.exists() and path.read_text() == code:
        return
    if path.exists():
        backup.mkdir(parents=True, exist_ok=True)
        (backup / path.name).write_bytes(path.read_bytes())
    with tempfile.NamedTemporaryFile(dir=root, delete=False) as f:
        f.write(code.encode())
        f.flush()
        os.fsync(f.fileno())
    os.replace(f.name, path)


def patch(code, line, replacement):
    if replacement in code:
        return code
    if code.count(line) != 1:
        raise SystemExit('Unrecognized workspace job. No changes applied.')
    return code.replace(line, replacement)


if not (root / 'pair.py').is_file():
    raise SystemExit('Workspace sync not installed on this Mac.')
backup = root / 'TwoWay/Backups' / ('palette-' + str(time.time_ns()))
with (root / 'sync.lock').open('a') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    peer = root / 'shared_peer.py'
    pair = root / 'pair.py'
    handler = "            elif op=='export':ret=peer.export(*args)"
    service = patch(peer.read_text(), handler,
                    "            elif op=='modelColors':ret=merge_colors(peer.data,*args)\n" + handler)
    script = patch(pair.read_text(), 'from shared_peer import *',
                   'from shared_peer import *\nfrom model_colors import sync_colors')
    old = "    return code+(base/'shared_peer.py').read_text()"
    script = patch(script, old, "    code+=(base/'model_colors.py').read_text()+'\\n'\n" + old)
    old = "            try:report=reconcile(local,remote,not opt.preview,opt.bootstrap)"
    script = patch(script, old, """            try:
                report=reconcile(local,remote,not opt.preview,opt.bootstrap)
                if not opt.preview:
                    report['modelColors']=sync_colors(local,remote)""")
    install(root / 'model_colors.py', src.read_text())
    install(peer, service)
    install(pair, script)
    print('Model color sync ready in',root)
