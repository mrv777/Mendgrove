#!/usr/bin/env python3
"""Run the built XCTest suite against two disposable local API fixtures.

No user library is used. If either address is already in use the script exits
before XCTest runs. Existing servers are never touched or stopped.
"""
import argparse
import contextlib
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import subprocess
import threading
import uuid

TOKEN = str(uuid.uuid4())
FAULTS = []
COUNTS = {}


class Chat(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    @property
    def ollama(self):
        return self.server.server_port == 11434

    def respond(self, payload):
        data = json.dumps(payload).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        route = "/api/tags" if self.ollama else "/v1/models"
        if self.path != route:
            FAULTS.append("Unexpected GET or followed redirect")
            self.send_error(400)
            return
        key, label = ("models", "name") if self.ollama else ("data", "id")
        self.respond({key: [{label: TOKEN}, {label: "hidden:cloud"}]})

    def do_POST(self):
        try:
            assert self.path == ("/api/chat" if self.ollama else "/v1/chat/completions")
            length = int(self.headers.get("Content-Length", "0"))
            assert 0 < length < 4096
            data = json.loads(self.rfile.read(length))
            assert data["model"] == TOKEN and data["stream"] is False
            assert "tools" not in data and "images" not in data
            assert self.headers.get("Cookie") is None
            assert self.headers.get("Authorization") is None
            assert [m["role"] for m in data["messages"]] == ["system", "user"]
            structured = "format" in data or "response_format" in data
            if structured:
                schema = data["format"] if self.ollama else data["response_format"]["json_schema"]["schema"]
                assert schema["properties"]["points"]["items"]["required"] == ["number", "quote", "answer"]
                assert "one exact quote" in data["messages"][0]["content"]
            else:
                assert "Cite each fact" in data["messages"][0]["content"]
            if self.ollama:
                assert data["options"]["num_predict"] == 1000
                assert data["think"] is False
            else:
                assert data["max_tokens"] == 1000
            prompt = data["messages"][1]["content"]
            port = self.server.server_port
            COUNTS[port] = COUNTS.get(port, 0) + 1
            if prompt == "Redirect " + TOKEN:
                self.send_response(302)
                self.send_header("Location", "/should-never-be-called")
                self.end_headers()
                return
            if structured:
                excerpt = "Bring the blue travel log to the next visit."
                assert json.loads(prompt.split("\n",1)[1]) == {
                    "question":"Which log do I bring?", "passages":[{"number":1,"excerpt":excerpt}]}
                answer = {"points":[{"number":1,"quote":excerpt,"answer":"The note asks for the blue travel log."}]}
                choice = {"message":{"role":"assistant","content":json.dumps(answer)}}
                self.respond(dict(choice, done=True) if self.ollama else {"choices":[choice]})
                return
            assert prompt == "Fictional request [1] · " + TOKEN
            choice = {"message": {"role": "assistant", "content": "Fixture [1] " + TOKEN}}
            self.respond(dict(choice, done=True) if self.ollama else {"choices": [choice]})
        except (AssertionError, KeyError, ValueError, IndexError):
            FAULTS.append("Unexpected chat payload")
            self.send_error(400)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--release", action="store_true")
    parser.add_argument("--apple-model", action="store_true")
    parser.add_argument("--hardware", action="store_true")
    parser.add_argument("--all", action="store_true", help="Run the entire XCTest suite")
    options = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    folder = "release" if options.release else "debug"
    target = root / ".build" / folder / "MendgrovePackageTests.xctest"
    if not target.exists():
        raise SystemExit("Build the matching tests first with Scripts/swift.sh test")
    with contextlib.ExitStack() as stack:
        servers = []
        for port in (11434, 1234):
            try:
                servers.append(stack.enter_context(HTTPServer(("127.0.0.1", port), Chat)))
            except OSError as error:
                raise SystemExit(f"Could not bind loopback port {port}. No tests started. {error}")
        for server in servers:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            stack.callback(server.shutdown)
        env = dict(os.environ, MENDGROVE_TEST_LOCAL_FIXTURE=TOKEN)
        if options.apple_model:
            env["MENDGROVE_TEST_APPLE_MODEL"] = "1"
        if options.hardware:
            env["MENDGROVE_TEST_HARDWARE"] = "1"
        command = ["xcrun", "xctest"]
        if not options.all:
            command += ["-XCTest", "MendgroveCoreTests.AssistantTests"]
        code = subprocess.run(command + [str(target)], cwd=root, env=env).returncode
        if code:
            raise SystemExit(code)
        if FAULTS or COUNTS != {11434: 3, 1234: 3}:
            raise SystemExit("Loopback fixture expectations were not met.")
        print("Both local server contracts passed, including rejection of redirects and unknown models.")


if __name__ == "__main__":
    main()
