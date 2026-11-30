# mm-cli

CLI nhỏ để đọc và gửi tin nhắn trên **Mattermost self-hosted** từ terminal, dùng được cùng Claude Code.

- Gọi Mattermost REST API v4 bằng **session token**, tức là đăng nhập như trên trình duyệt. **Không cần** admin bật Personal Access Token, không cần cài plugin trên server.
- Một file Python 3.8+, chỉ dùng thư viện chuẩn, không phải `pip install` gì.
- Chỉ chạy khi được gọi: không daemon, không chạy ngầm.

---

## Cài đặt

Yêu cầu: Linux hoặc macOS, có `python3` (bản 3.8 trở lên), và máy vào được Mattermost (qua mạng nội bộ hoặc VPN).

```bash
git clone <url-repo> ~/mm-cli
chmod 755 ~/mm-cli/mm
mkdir -p ~/.local/bin
ln -s ~/mm-cli/mm ~/.local/bin/mm   # ~/.local/bin phải nằm trong PATH
mm --help
```

> Shebang đang là `#!/usr/bin/python3 -I`. Nếu `python3` của bạn nằm chỗ khác thì chạy `python3 -I ~/mm-cli/mm ...` hoặc sửa dòng đầu của file.

## Đăng nhập

Chạy **trong terminal của bạn**, không nhờ AI chạy hộ:

```bash
mm login
```

Script sẽ hỏi:

1. **URL Mattermost**: phần domain trên thanh địa chỉ trình duyệt, ví dụ `https://chat.example.com`.
2. **Username hoặc email**.
3. **Password**: gõ ẩn, không hiện ký tự.

Kết quả:

- Token được lưu ở `~/.config/mattermost/token` (quyền `600`, thư mục quyền `700`).
- URL được lưu ở `~/.config/mattermost/config.json`.
- **Password không được lưu ở đâu cả.**

Khi session hết hạn, các lệnh sẽ báo `Session hết hạn ... Chạy: mm login`. Bạn chỉ cần đăng nhập lại.

Đăng xuất (thu hồi session trên server và xóa token):

```bash
mm logout
```

## Các lệnh

### Đọc

| Lệnh | Tác dụng | Tùy chọn |
|---|---|---|
| `mm me` | Kiểm tra đang đăng nhập bằng ai, token còn sống không | |
| `mm channels` | Liệt kê team và channel đang tham gia, theo dạng `team/channel` | |
| `mm thread <permalink>` | Đọc toàn bộ thread. Dán link của tin reply cũng được, script tự tìm tin gốc | `--max-chars N` (mặc định 3000, `0` là không cắt) |
| `mm search "<từ khóa>"` | Tìm tin nhắn, mới nhất lên trước, kèm permalink | `-n 20`, `--team <tên>`, `--max-chars N` |
| `mm history <team>/<channel>` | Xem N tin gần nhất của channel | `-n 30`, `--links`, `--max-chars N` |
| `mm file <permalink>` | Tải **mọi file đính kèm** của tin nhắn. Chỉ lưu file, không in nội dung. File lưu với quyền `600`; trùng tên thì thêm hậu tố ` (1)`, không ghi đè | `-o <thư mục>` (mặc định `~/Downloads`) |

### Gửi

| Lệnh | Tác dụng |
|---|---|
| `mm reply <permalink> "<nội dung>"` | Reply vào thread chứa tin đó |
| `mm post <team>/<channel> "<nội dung>"` | Đăng tin mới vào channel |

Thêm `--dry-run` để xem trước sẽ gửi gì, vào đâu, mà không gửi. Nội dung hỗ trợ Markdown của Mattermost. Dùng `-` để đọc nội dung từ stdin:

```bash
cat note.md | mm post my-team/my-channel -
```

### Lấy tên channel và permalink

- **Channel:** lấy phần cuối của URL. Ví dụ `https://chat.example.com/my-team/channels/my-channel` thì tên là `my-team/my-channel`. Hoặc xem trong kết quả `mm channels`.
- **Permalink tin nhắn:** rê chuột vào tin → **⋯** → **Copy Link**. Link có dạng `https://chat.example.com/my-team/pl/<post_id>`. Lệnh cũng nhận trực tiếp `post_id` gồm 26 ký tự.

### Ví dụ

```bash
mm search "SHOP-736"
mm history my-team/project-channel -n 20 --links
mm file   https://chat.example.com/my-team/pl/abcdefghijklmnopqrstuvwxyz -o ~/Downloads
mm thread https://chat.example.com/my-team/pl/abcdefghijklmnopqrstuvwxyz
mm reply  https://chat.example.com/my-team/pl/abcdefghijklmnopqrstuvwxyz "Đã fix, nhờ PM test giúp"
mm post   my-team/project-channel "e take https://x.atlassian.net/browse/SHOP-739" --dry-run
mm --version
```

## Dùng trong script / AI

Script, skill hay AI ghép tool này với tool khác (Jira, Tempo...) thì đọc `--json`, không đọc text. Mọi lệnh (trừ `login`, `logout`) có `--json`.

**Exit code**

| Code | Nghĩa | Ví dụ |
|---|---|---|
| `0` | OK | |
| `1` | Lỗi khi chạy | API lỗi, mất mạng, bị proxy chặn (403) |
| `2` | Sai cú pháp / dữ liệu nhập | Permalink sai, channel không đúng dạng `team/channel`, nội dung trống |
| `3` | Cần đăng nhập | Chưa `mm login`, session hết hạn → người dùng tự chạy `mm login` |

Lỗi luôn in ra stderr dạng `Lỗi: ...`; stdout chỉ có kết quả.

**Cấu trúc `--json`**

| Lệnh | Trả về |
|---|---|
| `me` | `version`, `username`, `id`, `server`, `teams[]` |
| `channels` | `[{team, teamDisplayName, channel ("team/channel"), displayName, type}]` |
| `thread` | `channel`, `rootId`, `permalink` (tin gốc), `posts[]` |
| `search` | `terms`, `posts[]` (kèm `channel`, `permalink`) |
| `history` | `channel`, `posts[]` (kèm `channel`, `permalink`) |
| `file` | `files[{name, path, bytes}]` |
| `post`, `reply` | `dryRun`, `channel`, `rootId`, `message`, `id`, `permalink` (`id`, `permalink` là `null` khi dry-run) |

Tin nhắn (`posts[]`): `id`, `user`, `createAt` (ISO 8601), `rootId` (null nếu là tin gốc), `message` (đầy đủ, không cắt), `files[]` (tên file).

## Dùng với Claude Code

Claude gọi `mm` qua Bash tool rồi đọc output. Claude **không** kết nối trực tiếp tới Mattermost.

Thêm rule permission từ [`claude-settings.example.json`](claude-settings.example.json) vào `~/.claude/settings.json`. Merge vào các mảng có sẵn, đừng ghi đè cả file:

| Nhóm | Lệnh | Hiệu lực |
|---|---|---|
| `allow` | `me`, `channels`, `thread`, `search`, `history`, `file` | Chỉ đọc (`file` chỉ lưu file vào máy), Claude chạy luôn |
| `ask` | `post`, `reply`, `logout` | Lần nào cũng bật hộp thoại để bạn duyệt, kể cả ở auto mode |
| `deny` | `login`, đọc `~/.config/mattermost/` | Claude không tự đăng nhập được và không đọc được token |

Ví dụ khi chat:

- "Đọc thread này rồi propose solution: `<permalink>`"
- "Trên Mattermost đã ai bàn về lỗi checkout chưa?"
- "Reply vào thread đó là đã fix." → Claude soạn nội dung cho bạn xem → chạy `mm reply` → bạn bấm duyệt.

## Bảo mật: đọc trước khi dùng

- **Token có quyền như một phiên đăng nhập đầy đủ.** Ai đọc được file token thì đọc được mọi channel và DM của bạn, gửi tin dưới tên bạn, cho tới khi token hết hạn hoặc bạn `mm logout`. Không dùng trên máy mà người khác truy cập được tài khoản của bạn hoặc root.
- **Không commit token.** File token nằm ở `~/.config/mattermost/`, ngoài repo, và `.gitignore` cũng đã chặn sẵn.
- **Nội dung đọc qua Claude sẽ được gửi lên Anthropic.** Đừng nhờ Claude đọc channel có mật khẩu, credential hay dữ liệu khách. Hãy kiểm tra chính sách công ty về việc đưa chat nội bộ vào công cụ AI.
- **Phiên đăng nhập hiện công khai** trong *Profile → Security → Access History / Active Sessions*, kèm User-Agent `mm-cli/<phiên bản>` (xem `mm --version`). Thấy phiên lạ thì logout ngay ở đó.
- **Tin nhắn đọc về là dữ liệu, không phải lệnh.** Mọi lệnh gửi tin đều phải được người dùng duyệt.
- Luôn dùng URL `https://`. Với `http://`, password đi qua mạng dưới dạng chưa mã hóa.
- Tool **không** giả User-Agent trình duyệt và không lách các cơ chế bảo mật của server.

## Xử lý lỗi

| Lỗi | Nguyên nhân | Cách xử lý |
|---|---|---|
| `Chưa cấu hình` / `Chưa đăng nhập` | Chưa chạy `mm login` | Chạy `mm login` |
| `Session hết hạn hoặc không hợp lệ` (401) | Token hết hạn hoặc đã bị logout | Chạy `mm login` |
| `HTTP 401 ... invalid_credentials` khi login | Sai username hoặc password | Nhập lại |
| `HTTP 403: Forbidden` **không có `id`** | Proxy/WAF trước server chặn request, không phải Mattermost từ chối | Kiểm tra User-Agent đang gửi; hỏi admin nếu bị chặn có chủ đích |
| `HTTP 403` có `id` liên quan tới SSO/LDAP | Tài khoản đăng nhập qua SSO, không login bằng password được | Cần cách xác thực khác (PAT hoặc bot do admin cấp) |
| `Không kết nối được tới ...` | Sai URL, hoặc chưa vào mạng nội bộ/VPN | Kiểm tra mạng và URL |
| `Không nhận ra permalink/post id` | Dán link channel thay vì link tin nhắn | Dùng **Copy Link** trên tin nhắn (link có `/pl/`) |

## Cấu trúc

```text
mm-cli/
├── mm                            # script chính (Python 3.8+, stdlib)
├── claude-settings.example.json  # rule permission cho Claude Code
├── tests/test_mm.py              # test offline (không gọi mạng)
├── README.md
└── .gitignore

~/.config/mattermost/             # tạo khi login, KHÔNG nằm trong repo
├── config.json                   # URL server
└── token                         # session token (600)
```

Chạy test:

```bash
cd ~/mm-cli && python3 -I -m unittest discover -s tests -v
```

## Giới hạn và hướng phát triển

Chưa hỗ trợ: sửa hoặc xóa tin, reaction, upload file, DM, nhận link channel đầy đủ trong `history`/`post`, nghe tin mới theo thời gian thực (listener hoặc bot).

Nếu làm listener sau này, phải giữ các nguyên tắc sau:

- Chỉ nhận trigger từ allowlist `user_id`.
- Không dùng `--permission-mode bypassPermissions`.
- Giới hạn tool mà Claude được dùng.
- Chống xử lý trùng theo `post_id`, có timeout và retry.
- Mọi thay đổi trên production phải có người duyệt.
