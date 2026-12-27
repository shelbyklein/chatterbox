"""Local-only test harness for the real Go relay and the simulator's pinned URLSession."""
import datetime, hashlib, hmac, base64, http.server, json, os, pathlib, secrets, socket, subprocess, sys
def b64(raw):
    return base64.b64encode(raw).decode()

def key():
    # SEC1 from the system OpenSSL, never persisted. P-256 scalar and point.
    private = subprocess.check_output(["/usr/bin/openssl", "ecparam", "-name", "prime256v1",
                                       "-genkey", "-noout", "-outform", "DER"])
    assert private[5:7] == bytes([4, 32]) and private[-65] == 4
    return b64(private[7:39]), b64(private[-65:])

studio = "--studio" in sys.argv
address = "10.0.0.2" if studio else "10.0.0.1"
name = "Test Studio" if studio else "Relay test Mac"
# Two distinct services can hold independent copies of the very same chat.
now = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
earlier = (datetime.datetime.now(datetime.timezone.utc) - datetime.timedelta(minutes=5)).strftime("%Y-%m-%dT%H:%M:%SZ")
chat = dict(id="11111111-1111-1111-1111-111111111111", title="Test project", project="Test project",
            backend="codex", isRunning=False, isWaitingOnYou=False, updatedAt=now)
# Host the Chatterbox project exclusively on the non-active Mac (Relay test Mac) so
# multi-Mac tests verify the Chatterbox tab finds it across paired Macs even when active lacks it.
chatterbox_chat = dict(id="88888888-8888-8888-8888-888888888888", title="Chatterbox", project="Chatterbox",
                       subtitle="Main Chatterbox thread", backend="gemini", isRunning=False,
                       isWaitingOnYou=False, updatedAt=earlier)
chatterbox_sidechat = dict(id="99999999-9999-9999-9999-999999999999", title="Sidechat · Studio migration",
                           subtitle="Nested sidechat", backend="claude", isRunning=False,
                           isWaitingOnYou=False, updatedAt=earlier, sidechatOf=chatterbox_chat["id"])
# The same three on both Macs, with the same IDs: an independent chat, a Hub thread, and a
# sidequest of that Hub thread, which the service files under Chats.
hub_id = "77777777-7777-7777-7777-777777777777"
home = "/Users/studio-user" if studio else "/Users/laptop-user"
loose_chat = dict(id="aaaaaaaa-1111-1111-1111-111111111111", title="Loose chat", backend="claude",
                  isRunning=False, isWaitingOnYou=False, updatedAt=now)
hub_thread = dict(id="bbbbbbbb-1111-1111-1111-111111111111", title="Hub thread", backend="codex",
                  isRunning=False, isWaitingOnYou=False, updatedAt=now, hubID=hub_id, hubName="Synced Hub",
                  spaceName="Agency", threadFolder=home + "/Chatterbox/Hubs/Synced/agency")
hub_quest = dict(id="cccccccc-1111-1111-1111-111111111111", title="Hub sidequest", backend="claude",
                 isRunning=False, isWaitingOnYou=False, updatedAt=now, sidequestOf=hub_thread["id"])
activity_item = dict(id="33333333-3333-3333-3333-333333333333", chatID=chat["id"], title=chat["title"],
                     backend=chat["backend"], endedAt=now)
agent_chat = dict(id="44444444-4444-4444-4444-444444444444", title="Archie", backend="claude",
                  isRunning=False, isWaitingOnYou=False, updatedAt=now,
                  agentID="55555555-5555-5555-5555-555555555555")
agent_record = dict(id="55555555-5555-5555-5555-555555555555", name="Archie", scopeKind="general",
                    scopeLabel="USA Archery", sessionID=agent_chat["id"], enabled=True, createdAt=now)
browser_reply = dict(
    id="77777777-7777-7777-7777-777777777777", kind="assistant",
    text="Draft saved in Outlook.\n\n```actions\nOpen Agent Browser | chatterbox://browser\n```",
    isStreaming=False, isCommentary=False, isPending=False, attachments=[], isQueued=False,
)
browser_tab = dict(id="tab-studio" if studio else "tab-laptop", title=name + " tab",
                   url="https://studio.test/" if studio else "https://laptop.test/")
browser_status_payload = dict(
    isRunning=True, mode="headless", tabs=[browser_tab], selectedTabID=browser_tab["id"],
    currentURL=browser_tab["url"], currentTitle=browser_tab["title"],
    canGoBack=False, canGoForward=False, viewportWidth=1440, viewportHeight=960,
    savedSites=[], frameSeq=0, groups=[],
)
authority, pin = key()
access = secrets.token_hex(32)
token = secrets.token_hex(32)
secret = b64(secrets.token_bytes(32))
upgrade = b64(secrets.token_bytes(32))
legacy = "test-phone-credential"
proof = b64(hmac.digest(hashlib.sha256(legacy.encode()).hexdigest().encode(), upgrade.encode(), "sha256"))

class Fake(http.server.BaseHTTPRequestHandler):
    created = []
    paired = False
    upgraded = False
    chatterbox_enabled = False
    push = []  # every /v1/push registration, for /test/push

    def log_message(self, *args):
        pass

    def reply(self, body, status=200):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        if self.path == "/test/chatterbox":
            Fake.chatterbox_enabled = True
            return self.reply({"ok": True})
        if self.path == "/test/chatterbox-off":
            Fake.chatterbox_enabled = False
            return self.reply({"ok": True})
        if self.path == "/test/only-here":  # a chat the other Mac doesn't have
            Fake.created.append(dict(chat, id="22222222-2222-2222-2222-222222222222", title="Only here"))
            return self.reply({"ok": True})
        gateway = self.headers.get("X-Chatterbox-Gateway") == access
        valid = (gateway and self.headers.get("X-Chatterbox-Token") == token)
        if valid and self.path == "/v1/push":
            Fake.push.append(json.loads(self.rfile.read(int(self.headers["Content-Length"]))))
            # The Studio has no push key yet; the first Mac can send.
            return self.reply({"ok": True, "sends": not studio})
        if valid and self.path == "/v1/browser/detach":
            return self.reply({"ok": True})
        if valid and self.path == "/v1/browser/viewport":
            return self.reply({"ok": True, "status": browser_status_payload})
        if self.path == "/v1/chats" and valid:
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if not studio or body.get("title") != "Choose host" or Fake.created:
                return self.reply({}, 409)
            row = dict(chat, id="22222222-2222-2222-2222-222222222222", title="Choose host")
            Fake.created.append(row)
            return self.reply(dict(revision=1, summary=row, settings="Codex", items=[], earlierCount=0))
        if self.path == "/v1/pair" and self.headers.get("X-Chatterbox-Gateway") == access:
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if not Fake.paired and body.get("code") == secret:
                Fake.paired = True
                return self.reply(dict(token=token, macName=name, addresses=[address]))
            if Fake.paired and not Fake.upgraded and body.get("code") == upgrade and self.headers.get("X-Chatterbox-Upgrade") == proof:
                Fake.upgraded = True
                return self.reply(dict(token=token, macName=name, addresses=[address]))
        self.reply({}, 403)

    def do_DELETE(self):
        if self.path == "/v1/push" and self.headers.get("X-Chatterbox-Gateway") == access and self.headers.get("X-Chatterbox-Token") == token:
            Fake.push.append({"deleted": True})
            return self.reply({"ok": True})
        self.reply({}, 403)

    def do_GET(self):
        if self.path == "/test/push":
            return self.reply(Fake.push)
        gateway = self.headers.get("X-Chatterbox-Gateway") == access
        valid = (gateway and self.headers.get("X-Chatterbox-Token") == token)
        if not valid and (gateway or self.headers.get("X-Chatterbox-Token") != legacy or Fake.upgraded):
            return self.reply({}, 401)
        path = self.path.partition("?")[0]
        if path == "/v1/addresses":
            return self.reply({"addresses": [address, "internet-studio@45.55.22.33" if studio else "internet@45.55.22.33"]})
        if path == "/v1/chats":
            project_chats = [chat] + ([chatterbox_chat, chatterbox_sidechat] if (not studio and Fake.chatterbox_enabled) else []) + Fake.created
            group = dict(id="projects", kind="projects", title="Projects", chats=project_chats)
            agents = dict(id="agents", kind="agents", title="Agents", chats=[agent_chat])
            hubs = dict(id="hub-" + hub_id, kind="studio", title="Synced Hub", hubID=hub_id, chats=[hub_thread])
            loose = dict(id="chats", kind="chats", title="Chats", chats=[loose_chat, hub_quest])
            rev = 1 + len(Fake.created) + (10 if Fake.chatterbox_enabled else 0)
            # The first Mac is on an old version; the Studio is from before versions and says nothing.
            version = {} if studio else {"version": "2026.12.22.5"}
            return self.reply({"revision": rev, "groups": [group, hubs, loose, agents], "activity": [activity_item], **version})
        for created in Fake.created:
            if path == "/v1/chats/" + created["id"]:
                return self.reply(dict(revision=1, summary=created, settings="Codex", items=[], earlierCount=0))
        for row in (loose_chat, hub_thread, hub_quest):
            if path == "/v1/chats/" + row["id"]:
                return self.reply(dict(revision=1, summary=row, settings="Codex", items=[], earlierCount=0))
        if path == "/v1/chats/" + chat["id"]:
            return self.reply(dict(revision=1, summary=chat, settings="Codex", items=[browser_reply], earlierCount=0))
        if not studio and path == "/v1/chats/" + chatterbox_chat["id"]:
            return self.reply(dict(revision=1, summary=chatterbox_chat, settings="Gemini", items=[browser_reply], earlierCount=0))
        if not studio and path == "/v1/chats/" + chatterbox_sidechat["id"]:
            return self.reply(dict(revision=1, summary=chatterbox_sidechat, settings="Claude", items=[browser_reply], earlierCount=0))
        if path == "/v1/chats/" + agent_chat["id"]:
            return self.reply(dict(revision=1, summary=agent_chat, settings="Claude", items=[browser_reply], earlierCount=0))
        if path == "/v1/browser/status":
            return self.reply(browser_status_payload)
        if path == "/v1/browser/frame":
            self.send_response(204)
            self.send_header("X-Frame-Seq", "0")
            self.send_header("X-Viewport-Width", "1440")
            self.send_header("X-Viewport-Height", "960")
            self.send_header("X-Tab-ID", browser_tab["id"])
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        if path == "/v1/agents":
            return self.reply(dict(revision=1, agents=[agent_record] if studio else []))
        if path == "/v1/hubs":
            folder = home + "/Chatterbox/Hubs/Synced"
            space = dict(id="project:" + folder + "/agency", name="Agency", folder=folder + "/agency", threadIDs=[hub_thread["id"]])
            return self.reply({"hubs": [dict(id=hub_id, name="Synced Hub", kind="vertical", folder=folder,
                                             spaces=[space], threadIDs=[hub_thread["id"]])]})
        self.reply({}, 404)

server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Fake)
def free():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]

reverse = free()
rk, rp = key()
gk, gp = key()
helpers = []
def spawn(role, k, peer, ingress=reverse, **extra):
    port = free()
    config = dict(Role=role, Hosts=["127.0.0.1"], Port=port, Reverse=ingress, Key=k, Peer=peer, **extra)
    process = subprocess.Popen([sys.argv[1]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env={"GOMAXPROCS":"2"})
    helpers.append(process)
    process.stdin.write(json.dumps(config).encode() + b"\n")
    process.stdin.flush()
    assert process.stdout.readline() == b"ready\n"
    return port

relay = spawn("relay", rk, gp)
ik, ip = key()
mk, mp = key()
internetIngress = free()
internet = spawn("relay", ik, mp, ingress=internetIngress, InternetProtocol=True)
direct = spawn("gateway", gk, rp, Authority=authority, Access=access, Backend=server.server_port,
               Remote=dict(Host="127.0.0.1", MacPort=internetIngress, Key=mk, Peer=ip))
# Reserve a loopback port without listening. This simulates a lost direct path
# while the relay and the actual Mac gateway stay up.
unavailable = socket.socket()
unavailable.bind(("127.0.0.1", 0))
path = pathlib.Path(os.environ["CHATTERBOX_TEST_PORT_FILE"])
path.with_suffix(".test").write_text(f"{relay}\nCBPAIR1|{address}|{pin}|{secret}\n{unavailable.getsockname()[1]}\nCBPAIR1|{address}|{pin}|{upgrade}\n{server.server_port}\n{internet}\n")
path.write_text(str(direct))
server.serve_forever()
