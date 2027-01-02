"""Chatterbox's voice helper: huggingface/speech-to-speech as ears and mouth only, on this Mac.

Started by the service (ChatterboxDaemon/VoiceHelper.swift) with HF_HOME, NLTK_DATA and TORCH_HOME in
its own folder. The first line on stdin is the key every connection must carry; when stdin closes, the
service has gone and so does this. Prints {"port": N} once it's listening.

The server has no sign-in of its own, so a check goes in front: the key, and never a web page. It also
insists on a language model. Its is a stand-in that says back the words it's given: nothing here thinks,
and no agent is ever called.

    helper.py             run
    helper.py --speak     only the voice, for replies read on the phone: a quarter of the memory, and it
                          never waits for the window's one connection. POST words to /say; their sound
                          comes back whole (24 kHz, 16-bit, one channel)
    helper.py --download  get the models, each at a fixed version (install.sh)
    helper.py --check     load everything once without the internet (install.sh)
"""
import hmac
import json
import os
import socket
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LISTENING = ("mlx-community/parakeet-tdt-0.6b-v3", "ed2b7e8c15f9aaa0b5772e2efb986255eaef7e15")
VOICE = "jean"


class SayBack(BaseHTTPRequestHandler):
    """The stand-in language model: streams the last user message back unchanged."""

    key = ""

    def log_message(self, *args):
        pass

    def do_POST(self):
        if not hmac.compare_digest(self.headers.get("Authorization", ""), "Bearer " + self.key):
            self.send_error(401)
            return
        body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
        said = [m.get("content") for m in body["messages"] if m["role"] == "user"]
        text = said[-1] if said else "Ready."
        if not isinstance(text, str):
            text = " ".join(part.get("text", "") for part in text or [])
        base = {"id": "say", "created": 0, "model": "say-back"}
        usage = {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}
        self.send_response(200)
        if not body.get("stream"):
            reply = {**base, "object": "chat.completion", "usage": usage, "choices": [
                {"index": 0, "finish_reason": "stop", "message": {"role": "assistant", "content": text}}]}
            data = json.dumps(reply).encode()
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()

        def event(delta, finish=None, **more):
            choices = [] if more else [{"index": 0, "delta": delta, "finish_reason": finish}]
            self.wfile.write(f"data: {json.dumps({**base, 'object': 'chat.completion.chunk', 'choices': choices, **more})}\n\n".encode())

        event({"role": "assistant", "content": ""})
        for word in text.split(" "):
            event({"content": word + " "})
        event({}, "stop")
        event({}, usage=usage)
        self.wfile.write(b"data: [DONE]\n\n")


class Gate:
    """In front of the server: no key, or a web page calling, and it never gets that far."""

    def __init__(self, app, key):
        self.app, self.key = app, ("Bearer " + key).encode()

    async def __call__(self, scope, receive, send):
        if scope["type"] in ("http", "websocket"):
            headers = dict(scope["headers"])
            if b"origin" in headers or not hmac.compare_digest(headers.get(b"authorization", b""), self.key):
                if scope["type"] == "websocket":
                    await send({"type": "websocket.close", "code": 1008})
                else:
                    await send({"type": "http.response.start", "status": 401, "headers": []})
                    await send({"type": "http.response.body", "body": b""})
                return
        await self.app(scope, receive, send)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def download():
    from huggingface_hub import snapshot_download

    name, revision = LISTENING
    path = snapshot_download(name, revision=revision)
    # Looked up by its branch later, offline.
    refs = os.path.join(os.path.dirname(os.path.dirname(path)), "refs")
    os.makedirs(refs, exist_ok=True)
    with open(os.path.join(refs, "main"), "w") as f:
        f.write(revision)
    from pocket_tts import TTSModel  # asks for fixed versions itself

    TTSModel.load_model(language="english").get_state_for_audio_prompt(VOICE)


def speak(key, ready):
    os.environ["HF_HUB_OFFLINE"] = "1"
    from pocket_tts import TTSModel

    model = TTSModel.load_model(language="english")
    voice = model.get_state_for_audio_prompt(VOICE)
    one_at_a_time = threading.Lock()

    class Say(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_POST(self):
            allowed = hmac.compare_digest(self.headers.get("Authorization", "").encode(), b"Bearer " + key.encode())
            if not allowed or "Origin" in self.headers:
                return self.send_error(401)
            words = self.rfile.read(int(self.headers.get("Content-Length", 0))).decode()
            with one_at_a_time:
                sound = model.generate_audio(voice, words)
            data = (sound.clamp(-1, 1) * 32767).short().numpy().tobytes()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

    server = ThreadingHTTPServer(("127.0.0.1", 0), Say)
    ready(server.server_port)
    server.serve_forever()


def serve(key, ready):
    os.environ["HF_HUB_OFFLINE"] = "1"
    from speech_to_speech.api.openai_realtime import server
    from speech_to_speech.s2s_pipeline import run_pipeline_command

    create_app = server.create_app
    server.create_app = lambda **kw: Gate(create_app(**kw), key)
    SayBack.key = key
    say_back = ThreadingHTTPServer(("127.0.0.1", 0), SayBack)
    threading.Thread(target=say_back.serve_forever, daemon=True).start()
    port = free_port()

    def watch():
        while True:
            try:
                socket.create_connection(("127.0.0.1", port), 1).close()
                return ready(port)
            except OSError:
                time.sleep(0.1)

    threading.Thread(target=watch, daemon=True).start()
    run_pipeline_command("serve", [
        "--host", "127.0.0.1", "--port", str(port),
        "--stt", "parakeet-tdt", "--tts", "pocket", "--pocket_tts_device", "cpu", "--pocket_tts_voice", VOICE,
        # The button says when you've finished, so it needn't wonder: settle the words soon after a pause,
        # and take a short "yes" for a word.
        "--no_smart_turn", "--speculative_reopen_ms", "200", "--unanswered_reopen_ms", "200", "--min_speech_ms", "120",
        "--llm_backend", "chat-completions", "--model_name", "say-back", "--responses_api_stream",
        "--responses_api_base_url", f"http://127.0.0.1:{say_back.server_port}/v1", "--responses_api_api_key", key,
    ])


def main():
    if "--download" in sys.argv:
        return download()
    # The server prints what's said to its output; only the port ever goes there.
    out = os.fdopen(os.dup(1), "w")
    os.dup2(os.open(os.devnull, os.O_WRONLY), 1)
    if "--check" in sys.argv:
        return serve("check", lambda port: os._exit(0))
    key = sys.stdin.readline().strip()
    if len(key) < 32:
        sys.exit("No key.")

    def leave_with_service():
        while sys.stdin.read(1024):
            pass
        os._exit(0)

    threading.Thread(target=leave_with_service, daemon=True).start()

    def ready(port):
        print(json.dumps({"port": port}), file=out, flush=True)

    (speak if "--speak" in sys.argv else serve)(key, ready)


if __name__ == "__main__":
    main()
