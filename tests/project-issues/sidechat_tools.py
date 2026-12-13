"""Exercise the bundled stdio tools against the isolated test runtime."""
import json
import os
from pathlib import Path
import subprocess
import sys
import uuid

data = Path(os.environ["CHATTERBOX_DATA_DIR"])
assert str(data).startswith("/tmp/chatterbox-test-issues.") and (data / "daemon.sock").exists()
chat, parent = sys.argv[1:]
root = data / "Sidechats"


def launch(owner):
    return subprocess.Popen([sys.executable, "-I", "bin/sidechat-tools", str(root), str(data), owner, parent],
                            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)


def request(p, method, **params):
    mid = str(uuid.uuid4())
    p.stdin.write(json.dumps(dict(id=mid, jsonrpc="2.0", method=method, params=params)) + "\n")
    p.stdin.flush()
    reply = json.loads(p.stdout.readline())
    assert reply["id"] == mid and "result" in reply, reply
    return reply["result"]


def call(p, tool, fail=False, **arguments):
    result = request(p, "tools/call", name=tool, arguments=arguments)
    assert bool(result.get("isError")) == fail, (tool, result)
    return result["content"][0]["text"]


with launch(chat) as p:
    assert "tools" in request(p, "initialize", protocolVersion="2025-06-18")["capabilities"]
    names = {t["name"] for t in request(p, "tools/list")["tools"]}
    assert names == {"save_file", "read_file", "list_files", "find_sessions", "send_message"}
    assert "No files" in call(p, "list_files")
    assert not (root / chat).exists()
    path = Path(call(p, "save_file", name="Plan.md", content="draft"))
    assert path == root / chat / "Plan.md" and path.read_text() == "draft"
    call(p, "save_file", name="Plan.md", content="# Plan\nRevised ✓")
    assert call(p, "read_file", name="Plan.md") == "# Plan\nRevised ✓"
    assert str(path) == call(p, "list_files")
    victim = data / "protected.md"
    victim.write_text("untouched")
    (path.parent / "link.md").symlink_to(victim)
    os.link(victim, path.parent / "hard.md")
    for name in ["", "../protected.md", "/tmp/other", "a/b", ".hidden", "link.md", "hard.md"]:
        call(p, "save_file", True, name=name, content="changed")
        call(p, "read_file", True, name=name)
    assert victim.read_text() == "untouched"
    sibling = str(uuid.uuid4()).upper()
    with launch(sibling) as other:
        call(other, "read_file", True, name="Plan.md")
        call(other, "save_file", name="Plan.md", content="sibling")
        call(other, "save_file", True, name=f"../{chat}/Plan.md", content="changed")
        assert path.read_text() == "# Plan\nRevised ✓"
    redirected = str(uuid.uuid4()).upper()
    (root / redirected).symlink_to(data)
    with launch(redirected) as other:
        call(other, "save_file", True, name="protected.md", content="changed")
    assert victim.read_text() == "untouched"
    call(p, "send_message", True, to="parent", message="spoof", sender=parent)
    call(p, "send_message", True, to="parent", message="missing", file="not-here.md")
    assert "Release checklist" in call(p, "find_sessions", query="release")
    assert "Sent to" in call(p, "send_message", to="parent", message="Review this plan", file="Plan.md")
    assert "Sent to" in call(p, "send_message", to="Release checklist", message="Plan ready")
    call(p, "send_message", True, to=chat, message="self")
    call(p, "send_message", True, to="--list", message="no command flags")
