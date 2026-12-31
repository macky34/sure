import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import tempfile
import threading
import unittest
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).parents[1] / "ansible/files/kakeibo-sakura"
loader = importlib.machinery.SourceFileLoader("kakeibo_sakura", str(SCRIPT))
sakura = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
with mock.patch("sys.dont_write_bytecode", True):
    loader.exec_module(sakura)

TOKEN = "dummy-token"


class FakeApi(BaseHTTPRequestHandler):
    formats = ()
    tools = True
    status = 200

    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        wanted = body.get("response_format", {}).get("type")
        if self.status != 200 or (wanted and wanted not in self.formats):
            return self.answer(self.status if self.status != 200 else 400, {"error": f"rejected {self.headers['Authorization']}"})
        message = {"content": '{"category": "食費"}' if wanted else "はい"}
        if "tools" in body:
            message = {"content": None, "tool_calls": [{"function": {"name": "get_accounts", "arguments": "{}"}}]} if self.tools else message
        self.answer(200, {"choices": [{"message": message}]})

    def answer(self, status, body):
        self.send_response(status)
        self.end_headers()
        self.wfile.write(json.dumps(body).encode())

    def log_message(self, *args):
        pass


class SakuraTest(unittest.TestCase):
    def run_check(self, **behaviour):
        handler = type("Handler", (FakeApi,), behaviour)
        server = HTTPServer(("127.0.0.1", 0), handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        env = {"OPENAI_URI_BASE": f"http://127.0.0.1:{server.server_port}/v1", "OPENAI_MODEL": "m"}
        self.output = io.StringIO()
        with contextlib.redirect_stdout(self.output), mock.patch.dict(os.environ, {"no_proxy": "127.0.0.1"}):
            return sakura.check(env, TOKEN)

    def test_picks_the_strictest_json_mode_that_works(self):
        self.assertEqual(self.run_check(formats=("json_schema", "json_object")), "strict")
        self.assertEqual(self.run_check(formats=("json_object",)), "json_object")
        self.assertEqual(self.run_check(), "none")

    def test_fails_without_tool_calls(self):
        self.assertIsNone(self.run_check(tools=False))

    def test_never_prints_the_token(self):
        self.assertIsNone(self.run_check(status=401))
        self.assertIn("401", self.output.getvalue())
        self.assertNotIn(TOKEN, self.output.getvalue())

    def test_write_env_keeps_other_values_and_stays_private(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / ".env"
            path.write_text("A=1\nOPENAI_ACCESS_TOKEN=\n")
            with mock.patch.object(sakura, "ENV_FILE", path):
                sakura.write_env({"OPENAI_ACCESS_TOKEN": TOKEN})
                self.assertEqual(sakura.read_env(), {"A": "1", "OPENAI_ACCESS_TOKEN": TOKEN})
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)


if __name__ == "__main__":
    unittest.main()
