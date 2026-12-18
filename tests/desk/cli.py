"""Check source-link CLI forwarding without connecting to a real service."""
import contextlib
import io
from pathlib import Path
import runpy
import sys

namespace = runpy.run_path(str(Path(__file__).resolve().parents[2] / "bin" / "desk"))
calls = []


class Service:
    def request(self, operation, body):
        calls.append((operation, body))
        return {"incoming": [], "ready": [{"origin": {"kind": "email", "id": "original"}}]}


main = namespace["main"]
main.__globals__["Service"] = Service
url = "https://outlook.office.com/mail/deeplink/read/test-message"
with contextlib.redirect_stdout(io.StringIO()):
    sys.argv = ["desk", "add", "Review email", "--source", "email:test-message",
                "--source-title", "Original subject", "--source-url", url]
    main()
    sys.argv = ["desk", "source", "email:test-message", "--status", "checked",
                "--url", url, "--task", "B700FBB6-DB17-4C64-BB31-B5770D9B6FFB"]
    main()
assert calls[0] == ("desk", {"action": "add", "text": "Review email",
                           "origin": "email:test-message", "originTitle": "Original subject",
                           "originURL": url}), calls[0]
assert calls[1] == ("desk", {"action": "origin", "ref": "email:test-message",
                           "status": "checked", "url": url,
                           "task": "B700FBB6-DB17-4C64-BB31-B5770D9B6FFB"}), calls[1]
print("PASS: CLI preserves source URL/title and targets a single existing Desk task")

with contextlib.redirect_stdout(io.StringIO()) as output:
    sys.argv = ["desk", "list", "--json"]
    main()
import json
assert json.loads(output.getvalue())["ready"][0]["origin"]["id"] == "original"
assert calls[-1] == ("desk", {"action": "get"})
print("PASS: JSON listing retains sources in all board columns for de-duplication")

class ReusedService:
    def request(self, operation, body):
        return {"addition": {"id": "existing-task", "created": False}}
main.__globals__["Service"] = ReusedService
with contextlib.redirect_stdout(io.StringIO()) as output:
    sys.argv = ["desk", "add", "Changed wording", "--source", "email:original"]
    main()
assert "Already on the Desk (task existing-task)" in output.getvalue()
assert "On the Desk, with no place" not in output.getvalue()
print("PASS: CLI reports reused tasks without claiming a new task was created")

class InventoryService:
    def request(self, operation, body):
        return {"incoming": [], "tasks": [{"id": "old-review", "text": "Review this", "chatID": "thread",
                                          "origin": {"kind": "email", "id": "original"}}]}
main.__globals__["Service"] = InventoryService
with contextlib.redirect_stdout(io.StringIO()) as output:
    sys.argv = ["desk", "list"]
    main()
assert "Review this" in output.getvalue() and "email:original" in output.getvalue()
assert "old-review" in output.getvalue() and "linked to thread" in output.getvalue()
print("PASS: plain CLI list includes linked tasks and source references")

import os
calls.clear()
main.__globals__["Service"] = Service
old_aid = os.environ.get("CHATTERBOX_AGENT_ID")
old_legacy_aid = os.environ.get("CHATTERBOX_ASSISTANT_ID")
os.environ["CHATTERBOX_AGENT_ID"] = "11111111-1111-1111-1111-111111111111"
os.environ.pop("CHATTERBOX_ASSISTANT_ID", None)
try:
    with contextlib.redirect_stdout(io.StringIO()):
        sys.argv = ["desk", "list", "--json", "--mine"]
        main()
        sys.argv = ["desk", "update", "task-1", "--append-note", "Samantha commented", "--resume"]
        main()
        sys.argv = ["desk", "suggest-done", "task-1", "--reason", "ClickUp marked complete"]
        main()
finally:
    if old_aid is None:
        os.environ.pop("CHATTERBOX_AGENT_ID", None)
    else:
        os.environ["CHATTERBOX_AGENT_ID"] = old_aid
    if old_legacy_aid is not None:
        os.environ["CHATTERBOX_ASSISTANT_ID"] = old_legacy_aid
assert calls[0] == ("desk", {"action": "get", "mine": True, "agentID": "11111111-1111-1111-1111-111111111111"}), calls[0]
assert calls[1][0] == "desk" and calls[1][1]["action"] == "updateTask" and calls[1][1]["appendNote"] == "Samantha commented" and calls[1][1]["resume"] is True, calls[1]
assert calls[2][0] == "desk" and calls[2][1]["action"] == "suggestDone" and calls[2][1]["reason"] == "ClickUp marked complete", calls[2]
print("PASS: CLI forwards Desk Agent --mine, update, and suggest-done")

class ReviewService:
    def request(self, operation, body):
        calls.append((operation, body))
        if body["action"] == "updateTask":
            res = {}
            if "ready" in body:
                res["draftReady"] = body["ready"]
            if body.get("hold"):
                res["held"] = True
                if body.get("holdReason"):
                    res["heldReason"] = body["holdReason"]
            if body.get("resume"):
                res["held"] = False
            return res
        return {"tasks": [{"id": "r", "text": "Draft", "chatID": "c"},
                          {"id": "w", "text": "Revising", "chatID": "z"}],
                "ready": [{"task": "r", "draftTitle": "Draft ready to review"}],
                "needsYou": [{"kind": "questions", "task": "w"}]}

main.__globals__["Service"] = ReviewService
for flag in ("--ready", "--working"):
    with contextlib.redirect_stdout(io.StringIO()):
        sys.argv = ["desk", "update", "r", flag, "--summary", "Re: Jerseys"]
        main()
    assert calls[-1][1]["ready"] == (flag == "--ready")
    assert calls[-1][1]["agentNote"] == "Re: Jerseys"
    assert "note" not in calls[-1][1]
old_chat = os.environ.get("CHATTERBOX_CHAT_ID")
os.environ["CHATTERBOX_CHAT_ID"] = "c"
try:
    with contextlib.redirect_stdout(io.StringIO()) as out:
        sys.argv = ["desk", "update", "--waiting", "--summary", "Waiting on vendor"]
        main()
    assert calls[-1][1]["id"] == "r" and calls[-1][1]["hold"] is True and calls[-1][1]["holdReason"] == "response" and calls[-1][1]["agentNote"] == "Waiting on vendor", calls[-1]
    assert "Waiting for response" in out.getvalue(), out.getvalue()
    with contextlib.redirect_stdout(io.StringIO()) as out:
        sys.argv = ["desk", "update", "--resume"]
        main()
    assert calls[-1][1]["id"] == "r" and calls[-1][1]["resume"] is True, calls[-1]
    assert "resumed" in out.getvalue(), out.getvalue()
finally:
    if old_chat is None:
        os.environ.pop("CHATTERBOX_CHAT_ID", None)
    else:
        os.environ["CHATTERBOX_CHAT_ID"] = old_chat
with contextlib.redirect_stdout(io.StringIO()) as output:
    sys.argv = ["desk", "list", "--ready", "--json"]
    main()
assert [t["id"] for t in json.loads(output.getvalue())["tasks"]] == ["r"]
print("PASS: Ready, Working, Waiting and Resume are explicit, resolve linked task, preserve notes and filter the review list")
