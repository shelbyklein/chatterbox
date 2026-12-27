"""Copies this Mac's Chatterbox project chats into a test's data folder (read-only on the originals).

Usage: project-chat-fixture.py DATA_DIR LAST_DIR
Links to background hosts are removed, so no agent is reattached. With one chat, a second copy
stands in; with none, the test makes its own (tests/support/ProjectChats.swift). LAST_DIR keeps
the exact copies a run used, so it can be repeated. CHATTERBOX_TEST_SAMPLE_CHATS=1 copies nothing,
as on a Mac with no such chats.
"""
import json, os, pathlib, shutil, sys, tempfile, uuid

out, last = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
data = pathlib.Path.home() / 'Library/Application Support/Chatterbox'
project = str(pathlib.Path.home() / 'Vibes/Chatterbox')
chats = out / 'Conversations'
chats.mkdir()
if os.environ.get('CHATTERBOX_TEST_SAMPLE_CHATS') == '1':
    sys.exit()
for f in (data / 'Conversations').glob('*.json'):
    record = json.loads(f.read_text())
    if record.get('projectFolder') != project:
        continue
    for key in ('claudeHost', 'codexHost'):
        record.pop(key, None)
    (chats / f.name).write_text(json.dumps(record))
copies = list(chats.glob('*.json'))
if len(copies) == 1:
    record = json.loads(copies[0].read_text())
    record['id'] = str(uuid.uuid4()).upper()
    record['title'] = (record.get('title') or 'Chatterbox') + ' copy'
    (chats / (record['id'] + '.json')).write_text(json.dumps(record))
# A Mac with no Studios has no Studios.json.
if (data / 'Studios.json').exists():
    shutil.copy2(data / 'Studios.json', out / 'Studios.json')
# Copied to a private folder first (real chats: this user only), then swapped in, so two runs at
# once can't trip over each other; the last to finish is the one kept.
staged = pathlib.Path(tempfile.mkdtemp(prefix=last.name + '.', dir=last.parent))
shutil.copytree(out, staged, dirs_exist_ok=True)
staged.chmod(0o700)
shutil.rmtree(last, ignore_errors=True)
try:
    staged.rename(last)
except OSError:
    shutil.rmtree(staged, ignore_errors=True)
