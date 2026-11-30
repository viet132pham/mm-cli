#!/usr/bin/python3 -I
"""mm - CLI tối giản cho Mattermost self-hosted (REST API v4, session token).

Đọc:  mm me | mm channels | mm thread <permalink|post_id> | mm search "<từ khóa>" [--team T]
      mm history <team>/<channel> [-n 30] | mm file <permalink|post_id> [-o DIR]
Ghi:  mm reply <permalink|post_id> "<nội dung>" | mm post <team>/<channel> "<nội dung>"   [--dry-run]
      (nội dung là "-" thì đọc từ stdin)
Auth: mm login | mm logout   (chỉ chạy trong terminal của bạn)

Mọi lệnh có --json (cấu trúc gọn, ổn định cho script/AI). Exit: 0 OK, 1 lỗi, 2 sai cú pháp/dữ liệu nhập, 3 cần login.
Token lưu ở ~/.config/mattermost/token (chmod 600), không lưu password.
"""
from __future__ import annotations

import argparse
import getpass
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from datetime import datetime
from typing import Any, Dict, List, Optional

VERSION = "1.1.0"
CONF_DIR = os.path.expanduser("~/.config/mattermost")
CONF_FILE = os.path.join(CONF_DIR, "config.json")
TOKEN_FILE = os.path.join(CONF_DIR, "token")
TIMEOUT = 20
POST_ID_RE = re.compile(r"^[a-z0-9]{26}$")
MAX_MESSAGE = 16000
EXIT_ERROR = 1
EXIT_USAGE = 2
EXIT_AUTH = 3
USER_AGENT = "mm-cli/%s (personal Mattermost CLI)" % VERSION


class MMError(Exception):
    """Lỗi khi chạy (API, mạng...). Message đã an toàn để in ra. Exit 1."""

    exit_code = EXIT_ERROR


class UsageError(MMError):
    """Dữ liệu nhập sai (permalink, channel, nội dung...). Exit 2."""

    exit_code = EXIT_USAGE


class AuthError(MMError):
    """Chưa đăng nhập, session hết hạn. Exit 3."""

    exit_code = EXIT_AUTH


# --------------------------------------------------------------------------- config

def load_config() -> Dict[str, Any]:
    try:
        with open(CONF_FILE, encoding="utf-8") as f:
            return json.load(f)
    except (FileNotFoundError, ValueError):
        return {}


def write_private(path: str, content: str) -> None:
    os.makedirs(CONF_DIR, mode=0o700, exist_ok=True)
    os.chmod(CONF_DIR, 0o700)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(content)
    os.chmod(path, 0o600)


def read_token() -> str:
    try:
        with open(TOKEN_FILE, encoding="utf-8") as f:
            token = f.read().strip()
    except FileNotFoundError:
        token = ""
    if not token:
        raise AuthError("Chưa đăng nhập. Chạy trong terminal: mm login")
    return token


# --------------------------------------------------------------------------- http

class Client:
    def __init__(self, base_url: str, token: Optional[str]) -> None:
        self.base = base_url.rstrip("/")
        self.token = token
        self._users: Dict[str, str] = {}
        self._channels: Dict[str, Dict[str, Any]] = {}
        self._teams: Dict[str, Dict[str, Any]] = {}

    def request(self, method: str, path: str, body: Any = None, raw: bool = False):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(self.base + "/api/v4" + path, data=data, method=method)
        req.add_header("Content-Type", "application/json")
        req.add_header("X-Requested-With", "XMLHttpRequest")
        # Proxy chặn UA mặc định "Python-urllib" -> tự xưng tên thật của công cụ (không giả trình duyệt)
        req.add_header("User-Agent", USER_AGENT)
        if self.token:
            req.add_header("Authorization", "Bearer " + self.token)
        try:
            resp = urllib.request.urlopen(req, timeout=TIMEOUT)
        except urllib.error.HTTPError as e:
            if e.code == 401 and self.token:
                raise AuthError("Session hết hạn hoặc không hợp lệ. Chạy trong terminal: mm login") from None
            text = e.read().decode(errors="replace")
            try:
                payload = json.loads(text or "{}")
            except ValueError:
                payload = {}
            if isinstance(payload, dict) and payload.get("message"):
                detail = "%s (id: %s)" % (payload["message"], payload.get("id", "?"))
            else:  # không phải JSON của Mattermost -> có thể do proxy/WAF trả về
                snippet = re.sub(r"<[^>]+>", " ", text)
                snippet = re.sub(r"\s+", " ", snippet).strip()[:200]
                detail = "%s [không phải phản hồi Mattermost; server=%s; body: %s]" % (
                    e.reason, e.headers.get("Server", "?"), snippet or "(trống)")
            raise MMError("HTTP %s: %s" % (e.code, detail)) from None
        except urllib.error.URLError as e:
            raise MMError("Không kết nối được tới %s (%s)" % (self.base, e.reason)) from None
        if raw:
            return resp
        text = resp.read().decode()

        return json.loads(text) if text else None

    # ---- lookup helpers (có cache trong 1 lần chạy)
    def usernames(self, ids: List[str]) -> Dict[str, str]:
        missing = [i for i in set(ids) if i and i not in self._users]
        if missing:
            for u in self.request("POST", "/users/ids", missing) or []:
                self._users[u["id"]] = u.get("username", u["id"])
        return self._users

    def channel(self, channel_id: str) -> Dict[str, Any]:
        if channel_id not in self._channels:
            self._channels[channel_id] = self.request("GET", "/channels/" + channel_id)
        return self._channels[channel_id]

    def team(self, team_id: str) -> Dict[str, Any]:
        if team_id not in self._teams:
            self._teams[team_id] = self.request("GET", "/teams/" + team_id)
        return self._teams[team_id]

    def my_teams(self) -> List[Dict[str, Any]]:
        return self.request("GET", "/users/me/teams") or []

    def channel_by_name(self, ref: str) -> Dict[str, Any]:
        team, chan = parse_channel_ref(ref)
        q = urllib.parse.quote
        ch = self.request("GET", "/teams/name/%s/channels/name/%s" % (q(team), q(chan)))
        self._channels[ch["id"]] = ch

        return ch

    def team_name(self, channel_id: str) -> str:
        team_id = self.channel(channel_id).get("team_id")
        if not team_id:  # DM/group không có team -> dùng team đầu tiên
            teams = self.my_teams()
            team_id = teams[0]["id"] if teams else ""
        return self.team(team_id)["name"] if team_id else "_"

    def channel_ref(self, channel_id: str) -> str:
        return "%s/%s" % (self.team_name(channel_id), self.channel(channel_id).get("name", "?"))

    def permalink(self, post: Dict[str, Any]) -> str:
        return "%s/%s/pl/%s" % (self.base, self.team_name(post["channel_id"]), post["id"])


# --------------------------------------------------------------------------- helpers

def parse_post_id(ref: str) -> str:
    ref = ref.strip()
    m = re.search(r"/pl/([a-z0-9]{26})", ref)
    if m:
        return m.group(1)
    if POST_ID_RE.match(ref):
        return ref
    raise UsageError("Không nhận ra permalink/post id: %s" % ref)


def parse_channel_ref(ref: str) -> List[str]:
    parts = ref.strip().strip("/").split("/")
    if len(parts) != 2 or not all(parts):
        raise UsageError("Channel phải có dạng <team>/<channel>, ví dụ: acme/town-square")
    return parts


def fmt_time(ms: int) -> str:
    return datetime.fromtimestamp(ms / 1000).strftime("%Y-%m-%d %H:%M")


def iso_time(ms: int) -> str:
    return datetime.fromtimestamp(ms / 1000).astimezone().isoformat(timespec="seconds")


def read_message(value: str) -> str:
    msg = sys.stdin.read() if value == "-" else value
    msg = msg.strip()
    if not msg:
        raise UsageError("Nội dung trống.")
    if len(msg) > MAX_MESSAGE:
        raise UsageError("Nội dung quá dài (>%d ký tự)." % MAX_MESSAGE)

    return msg


def ordered(resp: Dict[str, Any]) -> List[Dict[str, Any]]:
    posts = (resp or {}).get("posts") or {}

    return sorted(posts.values(), key=lambda p: p["create_at"])


def visible(posts: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    return [p for p in posts if not p.get("type", "").startswith("system_")]


def print_json(data: Any) -> None:
    print(json.dumps(data, indent=2, ensure_ascii=False))


def post_view(cli: Client, p: Dict[str, Any], with_link: bool = True) -> Dict[str, Any]:
    """Cấu trúc --json của 1 tin nhắn (nội dung đầy đủ, không cắt)."""
    users = cli.usernames([p.get("user_id", "")])
    view = {
        "id": p["id"],
        "user": users.get(p.get("user_id"), p.get("user_id")),
        "createAt": iso_time(p["create_at"]),
        "rootId": p.get("root_id") or None,
        "message": p.get("message", ""),
        "files": [f.get("name", "?") for f in (p.get("metadata") or {}).get("files") or []],
    }
    if with_link:
        view["channel"] = cli.channel_ref(p["channel_id"])
        view["permalink"] = cli.permalink(p)

    return view


def print_posts(cli: Client, posts: List[Dict[str, Any]], max_chars: int, show_link: bool = False) -> None:
    users = cli.usernames([p.get("user_id", "") for p in posts])
    for p in posts:
        msg = p.get("message", "")
        if max_chars and len(msg) > max_chars:
            msg = msg[:max_chars] + " …[cắt bớt, dùng --max-chars 0 để xem đủ]"
        files = (p.get("metadata") or {}).get("files") or []
        if files:
            msg += "\n[file: %s]" % ", ".join(f.get("name", "?") for f in files)
        head = "[%s] @%s" % (fmt_time(p["create_at"]), users.get(p.get("user_id"), "?"))
        if p.get("root_id"):
            head += " (reply)"
        if show_link:
            head += "  " + cli.permalink(p)
        print(head)
        for line in msg.splitlines() or [""]:
            print("    " + line)
        print()


# --------------------------------------------------------------------------- auth

def cmd_login(args, conf) -> None:
    if not sys.stdin.isatty():
        raise UsageError("mm login phải chạy trực tiếp trong terminal của bạn.")
    url = args.url or conf.get("url") or input("Mattermost URL (vd https://chat.cong-ty.vn): ").strip()
    url = url.rstrip("/")
    if not url.startswith("https://") and not url.startswith("http://"):
        raise UsageError("URL phải bắt đầu bằng https:// hoặc http://")
    login_id = input("Username/email: ").strip()
    password = getpass.getpass("Password: ")
    body = {"login_id": login_id, "password": password}
    cli = Client(url, None)
    try:
        resp = cli.request("POST", "/users/login", body, raw=True)
    except MMError as e:
        if "mfa" not in str(e).lower():
            raise
        body["token"] = input("Mã MFA: ").strip()
        resp = cli.request("POST", "/users/login", body, raw=True)
    finally:
        password = body["password"] = ""
    token = resp.headers.get("Token")
    if not token:
        raise MMError("Server không trả về token.")
    user = json.loads(resp.read().decode())
    conf["url"] = url
    write_private(CONF_FILE, json.dumps(conf, indent=2))
    write_private(TOKEN_FILE, token)
    print("Đăng nhập OK: @%s. Token lưu ở %s (600)." % (user.get("username"), TOKEN_FILE))


def cmd_logout(cli: Client, args) -> None:
    try:
        cli.request("POST", "/users/logout", {})
    finally:
        if os.path.exists(TOKEN_FILE):
            os.remove(TOKEN_FILE)
    print("Đã logout và xóa token.")


# --------------------------------------------------------------------------- commands

def cmd_me(cli: Client, args) -> None:
    me = cli.request("GET", "/users/me")
    teams = [t["name"] for t in cli.my_teams()]
    if args.json:
        print_json({"version": VERSION, "username": me["username"], "id": me["id"], "server": cli.base, "teams": teams})
        return
    print("@%s  (id %s)\nServer: %s\nTeams: %s" % (me["username"], me["id"], cli.base, ", ".join(teams)))


def cmd_channels(cli: Client, args) -> None:
    rows = []
    for t in cli.my_teams():
        chans = cli.request("GET", "/users/me/teams/%s/channels" % t["id"]) or []
        for c in sorted(chans, key=lambda c: c["name"]):
            if c.get("type") in ("O", "P"):
                rows.append({"team": t["name"], "teamDisplayName": t.get("display_name", ""),
                             "channel": "%s/%s" % (t["name"], c["name"]), "displayName": c.get("display_name", ""),
                             "type": "private" if c["type"] == "P" else "public"})
    if args.json:
        print_json(rows)
        return
    team = None
    for r in rows:
        if r["team"] != team:
            team = r["team"]
            print("== %s (%s)" % (team, r["teamDisplayName"]))
        print("  %s  — %s [%s]" % (r["channel"], r["displayName"], r["type"]))


def cmd_thread(cli: Client, args) -> None:
    post = cli.request("GET", "/posts/" + parse_post_id(args.ref))
    root_id = post.get("root_id") or post["id"]
    posts = visible(ordered(cli.request("GET", "/posts/%s/thread" % root_id)))
    root_link = cli.permalink({"id": root_id, "channel_id": post["channel_id"]})
    if args.json:
        print_json({"channel": cli.channel_ref(post["channel_id"]), "rootId": root_id, "permalink": root_link,
                    "posts": [post_view(cli, p, with_link=False) for p in posts]})
        return
    ch = cli.channel(post["channel_id"])
    print("# Thread trong ~%s (%d tin) — %s\n" % (ch.get("name"), len(posts), root_link))
    print_posts(cli, posts, args.max_chars)


def cmd_search(cli: Client, args) -> None:
    teams = cli.my_teams()
    if args.team:
        teams = [t for t in teams if t["name"] == args.team]
        if not teams:
            raise UsageError("Không thấy team '%s' trong các team của bạn." % args.team)
    found: List[Dict[str, Any]] = []
    for t in teams:
        body = {"terms": args.terms, "is_or_search": False, "page": 0, "per_page": args.n}
        resp = cli.request("POST", "/teams/%s/posts/search" % t["id"], body) or {}
        found.extend((resp.get("posts") or {}).values())
    found = sorted(visible(found), key=lambda p: p["create_at"], reverse=True)[: args.n]
    if args.json:
        print_json({"terms": args.terms, "posts": [post_view(cli, p) for p in found]})
        return
    if not found:
        print("Không có kết quả.")
        return
    print("# %d kết quả cho: %s\n" % (len(found), args.terms))
    print_posts(cli, found, args.max_chars, show_link=True)


def cmd_history(cli: Client, args) -> None:
    ch = cli.channel_by_name(args.channel)
    posts = visible(ordered(cli.request("GET", "/channels/%s/posts?per_page=%d" % (ch["id"], args.n))))
    if args.json:
        print_json({"channel": cli.channel_ref(ch["id"]), "posts": [post_view(cli, p) for p in posts]})
        return
    print("# ~%s — %d tin gần nhất\n" % (ch["name"], len(posts)))
    print_posts(cli, posts, args.max_chars, show_link=args.links)


def safe_filename(name: str, fallback: str) -> str:
    name = os.path.basename(name or "").strip()
    name = re.sub(r"[\x00-\x1f/\\]", "_", name)
    if name in ("", ".", ".."):
        name = fallback

    return name.lstrip(".") or fallback


def unique_path(directory: str, name: str) -> str:
    stem, ext = os.path.splitext(name)
    path, i = os.path.join(directory, name), 1
    while os.path.exists(path):
        path = os.path.join(directory, "%s (%d)%s" % (stem, i, ext))
        i += 1

    return path


def cmd_file(cli: Client, args) -> None:
    post = cli.request("GET", "/posts/" + parse_post_id(args.ref))
    files = (post.get("metadata") or {}).get("files") or []
    if not files:
        raise UsageError("Tin nhắn này không có file đính kèm.")
    out_dir = os.path.abspath(os.path.expanduser(args.out))
    os.makedirs(out_dir, exist_ok=True)
    saved = []
    for f in files:
        dest = unique_path(out_dir, safe_filename(f.get("name", ""), f["id"]))
        resp = cli.request("GET", "/files/" + f["id"], raw=True)
        fd = os.open(dest, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        size = 0
        with os.fdopen(fd, "wb") as out:
            while True:
                chunk = resp.read(65536)
                if not chunk:
                    break
                out.write(chunk)
                size += len(chunk)
        saved.append({"name": f.get("name", ""), "path": dest, "bytes": size})
        if not args.json:
            print("Đã tải: %s (%d bytes)" % (dest, size))
    if args.json:
        print_json({"files": saved})


def send(cli: Client, args, channel_id: str, root_id: Optional[str]) -> None:
    message = read_message(args.message)
    target = cli.channel_ref(channel_id)
    if args.dry_run:
        if args.json:
            print_json({"dryRun": True, "channel": target, "rootId": root_id, "message": message,
                        "id": None, "permalink": None})
            return
        print("[dry-run] Sẽ %s ~%s:\n" % ("reply thread trong" if root_id else "đăng vào", target))
        for line in message.splitlines():
            print("    " + line)
        print("\nChưa gửi gì.")
        return
    body = {"channel_id": channel_id, "message": message}
    if root_id:
        body["root_id"] = root_id
    created = cli.request("POST", "/posts", body)
    link = cli.permalink(created)
    if args.json:
        print_json({"dryRun": False, "channel": target, "rootId": root_id, "message": message,
                    "id": created["id"], "permalink": link})
        return
    print("%s: %s" % ("Đã reply" if root_id else "Đã đăng", link))


def cmd_reply(cli: Client, args) -> None:
    post = cli.request("GET", "/posts/" + parse_post_id(args.ref))
    send(cli, args, post["channel_id"], post.get("root_id") or post["id"])


def cmd_post(cli: Client, args) -> None:
    send(cli, args, cli.channel_by_name(args.channel)["id"], None)


# --------------------------------------------------------------------------- main

def add_json(s: argparse.ArgumentParser) -> None:
    s.add_argument("--json", action="store_true", help="in JSON gọn (cấu trúc ổn định, cho script/AI)")


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="mm", description="Mattermost CLI (session token).",
                                epilog="Exit: 0 OK, 1 lỗi, 2 sai cú pháp/dữ liệu nhập, 3 cần login.")
    p.add_argument("--version", action="version", version="mm-cli %s" % VERSION)
    sub = p.add_subparsers(dest="cmd", required=True)

    s = sub.add_parser("login", help="đăng nhập, lưu token (chạy trong terminal)")
    s.add_argument("--url")
    sub.add_parser("logout", help="thu hồi session + xóa token")

    s = sub.add_parser("me", help="test kết nối")
    add_json(s)
    s = sub.add_parser("channels", help="liệt kê team/channel đang tham gia")
    add_json(s)

    s = sub.add_parser("thread", help="đọc cả thread")
    s.add_argument("ref", help="permalink .../pl/<id> hoặc post id")
    s.add_argument("--max-chars", type=int, default=3000)
    add_json(s)

    s = sub.add_parser("search", help="tìm tin nhắn")
    s.add_argument("terms")
    s.add_argument("--team")
    s.add_argument("-n", type=int, default=20)
    s.add_argument("--max-chars", type=int, default=1000)
    add_json(s)

    s = sub.add_parser("history", help="N tin gần nhất của channel")
    s.add_argument("channel", help="<team>/<channel>")
    s.add_argument("-n", type=int, default=30)
    s.add_argument("--max-chars", type=int, default=1500)
    s.add_argument("--links", action="store_true", help="in kèm permalink")
    add_json(s)

    s = sub.add_parser("file", help="tải file đính kèm của 1 tin nhắn (không in nội dung)")
    s.add_argument("ref", help="permalink .../pl/<id> hoặc post id")
    s.add_argument("-o", "--out", default="~/Downloads", help="thư mục lưu (mặc định ~/Downloads)")
    add_json(s)

    s = sub.add_parser("reply", help="[GHI] reply vào thread")
    s.add_argument("ref")
    s.add_argument("message", help='nội dung, hoặc "-" để đọc stdin')
    s.add_argument("--dry-run", action="store_true", help="chỉ in, không gửi")
    add_json(s)

    s = sub.add_parser("post", help="[GHI] đăng tin mới vào channel")
    s.add_argument("channel", help="<team>/<channel>")
    s.add_argument("message", help='nội dung, hoặc "-" để đọc stdin')
    s.add_argument("--dry-run", action="store_true", help="chỉ in, không gửi")
    add_json(s)

    return p


COMMANDS = {
    "logout": cmd_logout,
    "me": cmd_me,
    "channels": cmd_channels,
    "thread": cmd_thread,
    "search": cmd_search,
    "history": cmd_history,
    "file": cmd_file,
    "reply": cmd_reply,
    "post": cmd_post,
}


def main() -> None:
    args = build_parser().parse_args()
    conf = load_config()
    try:
        if args.cmd == "login":
            cmd_login(args, conf)
            return
        if not conf.get("url"):
            raise AuthError("Chưa cấu hình. Chạy trong terminal: mm login")
        COMMANDS[args.cmd](Client(conf["url"], read_token()), args)
    except MMError as e:
        print("Lỗi: %s" % e, file=sys.stderr)
        sys.exit(e.exit_code)
    except KeyboardInterrupt:
        sys.exit(130)


if __name__ == "__main__":
    main()
