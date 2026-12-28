#!/usr/bin/env python3
"""Two real services on this Mac, a pretend Studio and MacBook, joined by a connection this test
cuts at the worst moments. Every case has to end with the news in the main thread once, or with a
stated reason: never twice, never silently gone."""
import json, os, re, socket, subprocess, sys, threading, time, uuid

fixture, tell = sys.argv[1], sys.argv[2]
SUITE = os.environ["NEWS_SUITE"]
LINK = f"{fixture}/link.sock"
HUBS = f"{fixture}/Hubs"
NOW = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def passed(ok, text):
    if not ok:
        raise AssertionError(text)
    print("PASS:", text, flush=True)


def until(text, check, seconds=30):
    end = time.monotonic() + seconds
    while time.monotonic() < end:
        value = check()
        if value:
            return value
        time.sleep(0.05)
    raise AssertionError(f"timed out: {text}")


class Service:
    def __init__(self, name, **env):
        self.name, self.data = name, f"{fixture}/{name}"
        self.env = {**os.environ, "CHATTERBOX_DATA_DIR": self.data, "CHATTERBOX_HOST_DIR": f"{fixture}/{name}-host",
                    "CHATTERBOX_PREFERENCES_SUITE": f"{SUITE}.{name}", "CHATTERBOX_COMPANION_PORT": "0", "CHATTERBOX_CONNECTOR_PORT": "0",
                    "CHATTERBOX_TEST_TRUST_UI": "1", **env}
        os.makedirs(self.data, exist_ok=True)
        json.dump(hubs, open(f"{self.data}/Hubs.json", "w"))
        subprocess.run(["defaults", "write", f"{SUITE}.{name}", "claudePath", os.environ["FAKE_PROVIDER"]], check=True)
        self.process = None

    def start(self):
        log = open(f"{self.data}.log", "a")
        self.process = subprocess.Popen([f"{fixture}/chatterboxd"], env=self.env, stdout=log, stderr=log)
        self.file = None
        until(f"{self.name} starts", self.ready)
        return self

    def ready(self):
        try:
            return self("health")["state"] == "ready"
        except (OSError, ValueError, KeyError):
            self.file = None
            return False

    def stop(self, kill=False):
        self.process.kill() if kill else self.process.terminate()
        self.process.wait(20)
        self.file = None

    def connect(self, role):
        sock = socket.socket(socket.AF_UNIX)
        sock.settimeout(20)
        sock.connect(f"{self.data}/daemon.sock")
        file = sock.makefile("rwb")
        ask(file, "hello", {"role": role})
        return file

    def __call__(self, operation, **body):
        if not self.file:
            self.file = self.connect("ui")
        return ask(self.file, operation, body)

    def items(self, chat):
        return self("get", chatID=chat, limit=200)["record"]["items"]

    def idle(self, chat):
        until("a reply ends", lambda: not self("get", chatID=chat, limit=1)["running"])


def ask(file, operation, body):
    rid = str(uuid.uuid4())
    file.write((json.dumps({"version": 1, "id": rid, "operation": operation, "body": body}) + "\n").encode())
    file.flush()
    while True:
        line = file.readline()
        if not line:
            raise OSError("closed")
        reply = json.loads(line)
        if reply.get("id") == rid:
            if reply.get("error"):
                raise ValueError(reply["error"])
            return reply.get("result")


class Link:
    """The connection between the Macs. `mode`: open, cut, old (a Studio from before this), or
    lose-answer / hang-answer: the MacBook's answer never gets through, once."""
    def __init__(self, target):
        self.target, self.mode, self.lost, self.asked, self.pairs = target, "open", 0, 0, []
        self.listener = socket.socket(socket.AF_UNIX)
        self.listener.bind(LINK)
        self.listener.listen(8)
        threading.Thread(target=self.accept, daemon=True).start()

    def accept(self):
        while True:
            client = self.listener.accept()[0]
            if self.mode == "cut":
                client.close()
                continue
            server = socket.socket(socket.AF_UNIX)
            try:
                server.connect(self.target)
            except OSError:
                client.close()
                continue
            pair = (client, server)
            self.pairs.append(pair)
            threading.Thread(target=self.requests, args=pair, daemon=True).start()
            threading.Thread(target=self.replies, args=pair, daemon=True).start()

    def close(self, pair):
        for end in pair:
            try:
                end.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

    def requests(self, client, server):
        try:
            for line in client.makefile("rb"):
                request = json.loads(line)
                if request["operation"] == "news.next":
                    self.asked += 1
                    if self.mode == "old":
                        client.sendall((json.dumps({"id": request["id"], "error": "unsupported_operation"}) + "\n").encode())
                        continue
                if request["operation"] == "news.answer" and self.mode in ("lose-answer", "hang-answer"):
                    self.lost += 1
                    if self.mode == "hang-answer":
                        continue
                    self.mode = "open"
                    break
                server.sendall(line)
        except (OSError, ValueError):
            pass
        self.close((client, server))

    def replies(self, client, server):
        try:
            while data := server.recv(65536):
                client.sendall(data)
        except OSError:
            pass
        self.close((client, server))

    def cut(self):
        self.mode = "cut"
        for pair in self.pairs:
            self.close(pair)
        self.pairs = []


hub_id = str(uuid.uuid4()).upper()
SPACES = ["Arcade", "Puzzle"]
hubs = [{"id": hub_id, "name": "Games", "kind": "vertical", "folder": f"{HUBS}/Games", "icon": "gamecontroller", "createdAt": NOW, "updatedAt": NOW,
         "spokes": [{"id": str(uuid.uuid4()).upper(), "kind": "project", "target": f"{HUBS}/Games/{s.lower()}", "label": s} for s in SPACES]}]
for s in SPACES:
    os.makedirs(f"{HUBS}/Games/{s.lower()}", exist_ok=True)


def thread(service, title, space="arcade", main=True):
    chat = str(uuid.uuid4()).upper()
    service("create", record={"id": chat, "title": title, "createdAt": NOW, "updatedAt": NOW, "activeBackend": "claude", "claudeMode": "bypassPermissions",
                              "model": "default", "effort": "", "personality": "neutral", "items": [], "hubID": hub_id, "hubFolder": f"{HUBS}/Games",
                              "studioWorkingFolder": f"{HUBS}/Games/{space}"})
    if main:
        service("setMain", chatID=chat, main=True)
    return chat


def run():
    studio = Service("studio").start()
    macbook = Service("macbook", CHATTERBOX_TEST_NEWS_SOCKET=LINK)
    agent = studio("agents", action="createAgent", name="Archie", scopeKind="hub", scopeID=hub_id, scopeLabel="Games", scopes=[{"kind": "hub", "scopeID": hub_id, "label": "Games"}], backend="claude")["agent"]
    archie = agent["sessionID"]
    turns = 0

    def turn():
        nonlocal turns
        turns += 1
        studio.idle(archie)
        studio("send", chatID=archie, text=f"Run {turns}")
        studio.idle(archie)

    def news(text, space="Arcade"):
        turn()
        return studio("tell", chatID=archie, main=space, text=text)["news"]

    def arrived(chat, text):
        return sum(1 for i in macbook.items(chat) if i["kind"] == "user" and text in i["text"])

    def said(text):
        return [i["text"] for i in studio.items(archie) if i["kind"] == "notice" and text in i["text"]]

    def once(chat, text, case):
        until(f"{case}: it arrives", lambda: arrived(chat, text))
        until(f"{case}: the Studio hears", lambda: said("Delivered") and not json.load(open(f"{studio.data}/MainNews.json"))["news"])
        time.sleep(0.6)
        passed(arrived(chat, text) == 1, f"{case}: it arrives once, and the Studio knows")

    # A MacBook that can't collect news.
    turn()
    try:
        studio("tell", chatID=archie, main="Arcade", text="Too early")
        passed(False, "nothing is sent before the MacBook has asked")
    except ValueError as error:
        passed("no main thread" in str(error), "nothing is sent before the MacBook has asked")
    file = studio.connect("agent")
    for operation in ("news.next", "news.answer"):
        try:
            ask(file, operation, {"mains": [], "hold": 0})
            passed(False, f"an agent's connection can't use {operation}")
        except ValueError as error:
            passed(str(error) == "permission_denied", f"an agent's connection can't use {operation}")

    # An older Studio: the MacBook carries on, and doesn't keep asking.
    link = Link(f"{studio.data}/daemon.sock")
    link.mode = "old"
    macbook.start()
    until("the MacBook asks", lambda: link.asked)
    time.sleep(6)
    passed(link.asked == 1 and macbook("health")["state"] == "ready", "an older Studio is left alone, and the MacBook works as before")
    macbook.stop()
    link.mode = "open"

    macbook.start()
    main = thread(macbook, "Arcade work")

    def known(title):
        return any(r["title"] == title for r in json.load(open(f"{studio.data}/MainNews.json"))["reports"]) if os.path.exists(f"{studio.data}/MainNews.json") else False
    until("the Studio learns the main thread", lambda: known("Arcade work"), 40)
    print("PASS: the Studio learns the MacBook's main threads by itself", flush=True)

    # The real command, from the Agent's own turn.
    studio("send", chatID=archie, text="hold")
    until("the Agent is replying", lambda: studio("get", chatID=archie, limit=1)["running"])
    started = time.monotonic()
    command = subprocess.run(["/usr/bin/python3", "-I", tell, "--main", "Games/Arcade", "Sound files arrived."], capture_output=True, text=True,
                             env={**studio.env, "CHATTERBOX_CHAT_ID": archie}, timeout=30)
    took = time.monotonic() - started
    passed(command.returncode == 0 and "Delivered to “Arcade work”" in command.stdout and took < 5, f"tell --main says it's delivered ({took:.1f} s) {command.stderr.strip()}")
    studio("stop", chatID=archie)
    once(main, "Sound files arrived.", "connected")

    # Asleep: it waits, joins up, and survives the Studio restarting too.
    macbook.stop()
    studio.idle(archie)
    studio("send", chatID=archie, text="hold")
    until("the Agent is replying", lambda: studio("get", chatID=archie, limit=1)["running"])
    command = subprocess.run(["/usr/bin/python3", "-I", tell, "--main", "Arcade", "Morning news."], capture_output=True, text=True,
                             env={**studio.env, "CHATTERBOX_CHAT_ID": archie}, timeout=30)
    passed(command.returncode == 0 and command.stdout.startswith("Waiting for the MacBook"), f"asleep: tell --main says it's waiting {command.stderr.strip()}")
    studio("stop", chatID=archie)
    passed(len(said("Waiting for the MacBook")) == 1, "asleep: so does the Agent's chat")
    news("Evening news.")
    studio.stop(kill=True)
    studio.start()
    macbook.start()
    once(main, "Morning news.", "asleep, then back")
    passed(sum("Morning news." in i["text"] and "Evening news." in i["text"] for i in macbook.items(main)) == 1, "a day's news is one message")

    # The connection drops with news on its way back and forth.
    link.mode = "lose-answer"
    news("Answer lost.")
    until("the answer is lost", lambda: link.lost == 1)
    once(main, "Answer lost.", "cut after it arrived")
    link.cut()
    news("While cut.")
    link.mode = "open"
    once(main, "While cut.", "cut before it was collected")

    # The MacBook dies having delivered it, before saying so.
    link.mode = "hang-answer"
    news("Killed.")
    until("the answer hangs", lambda: link.lost == 2)
    macbook.stop(kill=True)
    link.mode = "open"
    macbook.start()
    once(main, "Killed.", "the MacBook stopped before answering")

    # The Studio dies while the MacBook has it.
    link.mode = "hang-answer"
    news("Studio killed.")
    until("the answer hangs", lambda: link.lost == 3)
    studio.stop(kill=True)
    link.mode = "open"
    studio.start()
    link.cut()
    link.mode = "open"
    once(main, "Studio killed.", "the Studio stopped before hearing")

    # Another thread is main by the time it arrives, as after Start Fresh.
    link.cut()
    news("For the new one.")
    fresh = thread(macbook, "Fresh start")
    link.mode = "open"
    once(fresh, "For the new one.", "a new main thread meanwhile")
    passed(arrived(main, "For the new one.") == 0, "and the old one doesn't get it")

    # No main thread by the time it arrives.
    link.cut()
    news("Nobody home.")
    macbook("setMain", chatID=fresh, main=False)
    link.mode = "open"
    until("it's refused", lambda: said("Not delivered"))
    line = said("Not delivered")[0]
    passed("Arcade has no main thread on the MacBook." in line and "Nobody home." in line and arrived(fresh, "Nobody home.") == 0, "no main thread any more: the Agent's chat says why and keeps the text")
    turn()
    heard = [json.loads(l) for l in open(f"{studio.data}/claude-input.jsonl")]
    passed("Nobody home." in heard[-1] and "app_note" in heard[-1], "and the Agent hears in its next run")
    passed(not said("Waiting for the MacBook"), "nothing is left waiting")
    return studio, macbook


services = []
try:
    services = run()
    print("PASS: two services", flush=True)
    code = 0
except (AssertionError, OSError, ValueError, KeyError, subprocess.SubprocessError) as error:
    print(f"FAIL: {type(error).__name__}: {error}", flush=True)
    code = 1
subprocess.run(["pkill", "-TERM", "-f", f"{fixture}/chatterboxd"], check=False)
sys.exit(code)
