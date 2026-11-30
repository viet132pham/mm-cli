"""Test offline cho mm-cli (không gọi mạng, không đọc token). Chạy: python3 -I -m unittest discover -s tests -v"""
import argparse
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import unittest

SCRIPT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "mm")
_loader = importlib.machinery.SourceFileLoader("mm_cli", SCRIPT)
_spec = importlib.util.spec_from_loader("mm_cli", _loader)
mm = importlib.util.module_from_spec(_spec)
_loader.exec_module(mm)

ROOT = "a" * 26
REPLY = "b" * 26
CHANNEL = {"id": "c" * 26, "name": "p101-shop", "team_id": "t" * 26, "display_name": "p101 - Shop"}
TEAM = {"id": "t" * 26, "name": "acme", "display_name": "Acme Group"}
POSTS = {
    ROOT: {"id": ROOT, "channel_id": CHANNEL["id"], "user_id": "u1", "create_at": 1763254800000, "root_id": "",
           "message": "e take https://x.atlassian.net/browse/SHOP-739", "type": ""},
    REPLY: {"id": REPLY, "channel_id": CHANNEL["id"], "user_id": "u2", "create_at": 1763258400000, "root_id": ROOT,
            "message": "ok", "type": "", "metadata": {"files": [{"name": "log.txt"}]}},
}


class FakeClient(mm.Client):
    """Client thật, nhưng request() trả dữ liệu giả và ghi lại tin đã gửi."""

    def __init__(self):
        super().__init__("https://chat.example.com", "token")
        self.sent = []

    def request(self, method, path, body=None, raw=False):
        if path == "/users/ids":
            return [{"id": "u1", "username": "viet"}, {"id": "u2", "username": "vinh"}]
        if path.startswith("/posts/") and path.endswith("/thread"):
            return {"posts": POSTS}
        if path.startswith("/posts/"):
            return POSTS[path.split("/")[2]]
        if path.startswith("/channels/"):
            return CHANNEL
        if path.startswith("/teams/name/"):
            return CHANNEL
        if path.startswith("/teams/"):
            return TEAM
        if method == "POST" and path == "/posts":
            self.sent.append(body)
            return dict(body, id="d" * 26)
        raise AssertionError("request không mong đợi: %s %s" % (method, path))


def run(cmd, cli, **kw):
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        cmd(cli, argparse.Namespace(**kw))
    return out.getvalue()


class ParseTest(unittest.TestCase):
    def test_post_id(self):
        self.assertEqual(mm.parse_post_id("https://chat.example.com/acme/pl/%s" % ROOT), ROOT)
        self.assertEqual(mm.parse_post_id(ROOT), ROOT)
        with self.assertRaises(mm.UsageError):
            mm.parse_post_id("https://chat.example.com/acme/channels/p101")

    def test_channel_ref(self):
        self.assertEqual(mm.parse_channel_ref("acme/p101-shop"), ["acme", "p101-shop"])
        for bad in ("p101-shop", "acme/", "a/b/c"):
            with self.assertRaises(mm.UsageError):
                mm.parse_channel_ref(bad)

    def test_message(self):
        self.assertEqual(mm.read_message("  hi  "), "hi")
        with self.assertRaises(mm.UsageError):
            mm.read_message("   ")
        with self.assertRaises(mm.UsageError):
            mm.read_message("x" * (mm.MAX_MESSAGE + 1))

    def test_exit_codes(self):
        self.assertEqual((mm.MMError.exit_code, mm.UsageError.exit_code, mm.AuthError.exit_code), (1, 2, 3))


class ReadTest(unittest.TestCase):
    def test_thread_json(self):
        data = json.loads(run(mm.cmd_thread, FakeClient(), ref=REPLY, max_chars=0, json=True))
        self.assertEqual(data["rootId"], ROOT)
        self.assertEqual(data["channel"], "acme/p101-shop")
        self.assertEqual(data["permalink"], "https://chat.example.com/acme/pl/%s" % ROOT)
        self.assertEqual([p["user"] for p in data["posts"]], ["viet", "vinh"])
        self.assertEqual(data["posts"][1]["files"], ["log.txt"])
        self.assertEqual(data["posts"][1]["rootId"], ROOT)


class SendTest(unittest.TestCase):
    def test_post_json(self):
        cli = FakeClient()
        data = json.loads(run(mm.cmd_post, cli, channel="acme/p101-shop", message="e take X", dry_run=False, json=True))
        self.assertEqual(cli.sent, [{"channel_id": CHANNEL["id"], "message": "e take X"}])
        self.assertEqual(data["permalink"], "https://chat.example.com/acme/pl/%s" % ("d" * 26))
        self.assertFalse(data["dryRun"])

    def test_reply_goes_to_root(self):
        cli = FakeClient()
        data = json.loads(run(mm.cmd_reply, cli, ref=REPLY, message="Docs X", dry_run=False, json=True))
        self.assertEqual(cli.sent[0]["root_id"], ROOT)
        self.assertEqual(data["rootId"], ROOT)

    def test_dry_run_sends_nothing(self):
        cli = FakeClient()
        data = json.loads(run(mm.cmd_post, cli, channel="acme/p101-shop", message="hi", dry_run=True, json=True))
        self.assertEqual(cli.sent, [])
        self.assertTrue(data["dryRun"])
        self.assertIsNone(data["permalink"])
        text = run(mm.cmd_reply, cli, ref=ROOT, message="hi", dry_run=True, json=False)
        self.assertIn("[dry-run]", text)
        self.assertEqual(cli.sent, [])


if __name__ == "__main__":
    unittest.main()
