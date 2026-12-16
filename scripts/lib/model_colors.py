"""Merge the four versioned model colors on an existing authenticated workspace link."""
import fcntl
import json
import os
from pathlib import Path
import re
import tempfile
import time


def color_choices(data):
    if not isinstance(data, dict) or data.keys() != {'choices'}:
        raise ValueError('Invalid palette')
    choices = data['choices']
    if not isinstance(choices, dict) or set(choices) - {'claude', 'codex', 'gemini', 'bedrock'}:
        raise ValueError('Unknown provider')
    for item in choices.values():
        if not isinstance(item, dict) or set(item) != {'changed', 'value'}:
            raise ValueError('Invalid color record')
        if type(item['changed']) is not int or not 0 < item['changed'] <= time.time_ns() // 1_000_000 + 300_000:
            raise ValueError('Invalid color revision')
        if not re.fullmatch(r'#[a-fA-F0-9]{6}|accent|blue|purple|pink|orange|teal|gray', item['value']):
            raise ValueError('Invalid color value')
    return choices


def merge_colors(root, incoming=None):
    """Share only this file. Match the app's lock, timestamps and tie-break rule."""
    root = Path(root)
    path = root / 'ModelColors.json'
    if not path.exists():
        # Each host must import its legacy preferences before accepting peers.
        return None
    if path.resolve() != path or not path.is_file() or path.stat().st_size > 1024:
        raise ValueError('Unexpected palette file')
    fd = os.open(root / 'ModelColors.lock', os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
    with os.fdopen(fd, 'r+b') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        current = color_choices(json.loads(path.read_bytes()))
        result = dict(current)
        if incoming is not None:
            for name, other in color_choices(incoming).items():
                here = current.get(name)
                if not here or (other['changed'], other['value']) > (here['changed'], here['value']):
                    result[name] = other
        if result != current:
            with tempfile.NamedTemporaryFile(dir=root, prefix='.palette-', delete=False) as f:
                tmp = Path(f.name)
                f.write(json.dumps(dict(choices=result), separators=(',', ':')).encode())
                f.flush()
                os.fsync(f.fileno())
            try:
                os.replace(tmp, path)
            finally:
                tmp.unlink(missing_ok=True)
        return dict(choices=result)


def sync_colors(local, remote):
    # No lock is held over the network. Re-merge on return for concurrent edits.
    before = merge_colors(local.data)
    if before is None:
        return 'waiting for local palette'
    received = remote.call('modelColors', before)
    if received is None:
        return 'waiting for Studio palette'
    final = merge_colors(local.data, received)
    return 'synced' if final == received else 'local edit pending'
