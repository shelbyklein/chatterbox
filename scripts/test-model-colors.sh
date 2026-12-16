#!/bin/bash
source "$(dirname "$0")/lib/test-hygiene.sh"
set -euo pipefail
cd "$(dirname "$0")/.."
/usr/bin/python3 -I -B - <<'PY'
import json
from pathlib import Path
import sys
import tempfile
from types import SimpleNamespace

sys.path.insert(0, str(Path("scripts/lib").resolve()))
from model_colors import merge_colors, sync_colors

def colors(**opts):
    return {"choices":{name:{"value":v,"changed":n} for name,(v,n) in opts.items()}}

class Remote:
    def __init__(self,root):
        self.root = root

    def call(self,op,data):
        assert op == 'modelColors'
        return merge_colors(self.root,data)

with tempfile.TemporaryDirectory() as d:
    root = Path(d).resolve()
    left = root / 'MacBook'
    right = root / 'Studio'
    left.mkdir()
    right.mkdir()
    a,b = left/'ModelColors.json',right/'ModelColors.json'
    a.write_text(json.dumps(colors(claude=('pink',2),codex=('accent',3))))
    assert 'waiting' in sync_colors(SimpleNamespace(data=left),Remote(right)) and not b.exists()
    b.write_text(json.dumps(colors(claude=('blue',1),bedrock=('#10A37F',6))))
    assert sync_colors(SimpleNamespace(data=left),Remote(right))=='synced'
    expected = colors(claude=('pink',2),codex=('accent',3),bedrock=('#10A37F',6))
    assert json.loads(a.read_text())==json.loads(b.read_text())==expected
    merge_colors(left,colors(codex=('purple',7)))
    merge_colors(right,colors(codex=('teal',7),claude=('#D97757',9)))
    sync_colors(SimpleNamespace(data=left),Remote(right))
    assert merge_colors(left)==merge_colors(right)==colors(claude=('#D97757',9),codex=('teal',7),bedrock=('#10A37F',6))
    snapshot=a.read_bytes()
    for bad in (colors(queued=('pink',7)),colors(codex=('#short',6)),colors(gemini=('orange',-2)),
                colors(bedrock=('accent',9999999999999)),dict(choices={},theme='light')):
        try: merge_colors(left,bad)
        except ValueError: pass
        else: raise AssertionError("accepted invalid preference")
        assert a.read_bytes()==snapshot
    print("PASS independent provider edits, delayed replies, reset, deterministic ties and unrelated preference rejection")
    syncroot = root/'Library/Application Support/Chatterbox Studio Sync'
    syncroot.mkdir(parents=True)
    (syncroot/'sync.lock').touch()
    (syncroot/'pair.py').write_text("from shared_peer import *\ndef source(base,code):\n    return code+(base/'shared_peer.py').read_text()\ndef pair():\n        try:\n            try:report=reconcile(local,remote,not opt.preview,opt.bootstrap)\n            finally:remote.close()\n        finally:pass\n")
    (syncroot/'shared_peer.py').write_text("def serve():\n            if op=='scan':pass\n            elif op=='export':ret=peer.export(*args)\n")
    runner=Path('scripts/install-model-color-sync.py').read_text()
    # Inject the fixture root before executing so no real Mac can be targeted.
    runner=runner.replace("root = Path.home() / 'Library/Application Support/Chatterbox Studio Sync'","root = Path("+repr(str(syncroot))+")")
    assert "Path.home()" not in runner
    sys.argv=["fixture","--dev"]
    for _ in range(2):
        exec(compile(runner,'fixture','exec'),dict(__file__=str(Path('scripts/install-model-color-sync.py').resolve()),__name__='__main__'))
    assert (syncroot/'pair.py').read_text().count('sync_colors(local,remote)')==1
    assert (syncroot/'shared_peer.py').read_text().count("op=='modelColors'")==1
    assert not (syncroot/'Production').exists()
    print("PASS isolated Dev installation and repeat update")
PY
