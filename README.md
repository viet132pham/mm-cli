# mm-cli

A small command-line client to read and send messages on a **self-hosted Mattermost** server from the terminal. It works on its own, and it is designed to be called by AI agents such as Claude Code.

- Talks to the Mattermost REST API v4 with a **session token**, the same way the web app logs in. No admin has to enable Personal Access Tokens and no server plugin is needed.
- One Python 3.8+ file using only the standard library: nothing to `pip install`.
- Runs only when called: no daemon, nothing in the background.
- Stable `--json` output and exit codes, so scripts and AI agents can rely on it.

> The CLI's own messages (help text, errors) are in Vietnamese. Commands, flags and JSON keys are in English.

![Python](https://img.shields.io/badge/Python-3.8+-3776ab?logo=python&logoColor=white)
![Mattermost](https://img.shields.io/badge/Mattermost-API_v4-0058cc?logo=mattermost&logoColor=white)
![Dependencies](https://img.shields.io/badge/dependencies-none-brightgreen)

---

## Install

Requirements: Linux or macOS, `python3` 3.8 or newer, and network access to your Mattermost server (LAN or VPN).

```bash
git clone https://github.com/viet132pham/mm-cli.git ~/mm-cli
chmod 755 ~/mm-cli/mm
mkdir -p ~/.local/bin
ln -s ~/mm-cli/mm ~/.local/bin/mm   # ~/.local/bin must be on your PATH
mm --help
```

> The shebang is `#!/usr/bin/python3 -I`. If your `python3` lives elsewhere, run `python3 -I ~/mm-cli/mm ...` or edit the first line.

## Log in

Run this **in your own terminal**, not through an AI agent:

```bash
mm login
```

It asks for:

1. **Mattermost URL**: the domain in your browser's address bar, for example `https://chat.example.com`.
2. **Username or email**.
3. **Password**: typed hidden.

What is stored:

- The session token in `~/.config/mattermost/token` (file mode `600`, folder mode `700`).
- The server URL in `~/.config/mattermost/config.json`.
- **The password is never stored.**

When the session expires, commands tell you to run `mm login` again.

Log out (revokes the session on the server and deletes the token):

```bash
mm logout
```

## Commands

### Read

| Command | What it does | Options |
|---|---|---|
| `mm me` | Shows who you are logged in as and whether the token still works | |
| `mm channels` | Lists the teams and channels you belong to, as `team/channel` | |
| `mm thread <permalink>` | Reads a whole thread. A link to a reply works too: the root post is found automatically | `--max-chars N` (default 3000, `0` = no limit) |
| `mm search "<terms>"` | Searches messages, newest first, with permalinks | `-n 20`, `--team <name>`, `--max-chars N` |
| `mm history <team>/<channel>` | Shows the last N messages of a channel | `-n 30`, `--links`, `--max-chars N` |
| `mm file <permalink>` | Downloads **all attachments** of a message. It only saves files (mode `600`) and never prints their content; existing names get a ` (1)` suffix instead of being overwritten | `-o <folder>` (default `~/Downloads`) |

### Send

| Command | What it does |
|---|---|
| `mm reply <permalink> "<message>"` | Replies in the thread of that message |
| `mm post <team>/<channel> "<message>"` | Posts a new message to a channel |

Add `--dry-run` to see what would be sent and where, without sending. Messages support Mattermost Markdown. Use `-` to read the message from stdin:

```bash
cat note.md | mm post my-team/my-channel -
```

### Channel names and permalinks

- **Channel**: the last part of the channel URL. `https://chat.example.com/my-team/channels/my-channel` → `my-team/my-channel`. `mm channels` lists them too.
- **Message permalink**: hover a message → **⋯** → **Copy Link**. It looks like `https://chat.example.com/my-team/pl/<post_id>`. A bare 26-character `post_id` is accepted as well.

### Examples

```bash
mm search "PROJ-736"
mm history my-team/project-channel -n 20 --links
mm file   https://chat.example.com/my-team/pl/abcdefghijklmnopqrstuvwxyz -o ~/Downloads
mm thread https://chat.example.com/my-team/pl/abcdefghijklmnopqrstuvwxyz
mm reply  https://chat.example.com/my-team/pl/abcdefghijklmnopqrstuvwxyz "Fixed, ready for testing"
mm post   my-team/project-channel "Taking https://your-company.atlassian.net/browse/PROJ-739" --dry-run
mm --version
```

## Use from scripts and AI agents

Scripts, skills and agents that combine this tool with others (Jira, Tempo…) should read `--json`, not the text output. Every command except `login` and `logout` supports `--json`.

**Exit codes**

| Code | Meaning | Examples |
|---|---|---|
| `0` | OK | |
| `1` | Runtime error | API error, network down, blocked by a proxy (403) |
| `2` | Bad input | Invalid permalink, channel not in `team/channel` form, empty message |
| `3` | Login needed | Not logged in yet or session expired → the user runs `mm login` |

Errors always go to stderr; stdout carries only results.

**`--json` output**

| Command | Returns |
|---|---|
| `me` | `version`, `username`, `id`, `server`, `teams[]` |
| `channels` | `[{team, teamDisplayName, channel ("team/channel"), displayName, type}]` |
| `thread` | `channel`, `rootId`, `permalink` (root post), `posts[]` |
| `search` | `terms`, `posts[]` (with `channel`, `permalink`) |
| `history` | `channel`, `posts[]` (with `channel`, `permalink`) |
| `file` | `files[{name, path, bytes}]` |
| `post`, `reply` | `dryRun`, `channel`, `rootId`, `message`, `id`, `permalink` (`id` and `permalink` are `null` on a dry run) |

Each post in `posts[]`: `id`, `user`, `createAt` (ISO 8601), `rootId` (`null` for a root post), `message` (full, never truncated), `files[]` (file names).

## Use with Claude Code

Claude calls `mm` through its Bash tool and reads the output. Claude **never** connects to Mattermost directly.

Merge the permission rules from [`claude-settings.example.json`](claude-settings.example.json) into the existing arrays of `~/.claude/settings.json` (do not overwrite the whole file):

| Group | Commands | Effect |
|---|---|---|
| `allow` | `me`, `channels`, `thread`, `search`, `history`, `file` | Read-only (`file` only saves to disk); Claude runs them without asking |
| `ask` | `post`, `reply`, `logout` | You approve every single call, even in auto mode |
| `deny` | `login`, reading `~/.config/mattermost/` | Claude cannot log in on its own or read the token |

Example prompts:

- "Read this thread and propose a solution: `<permalink>`"
- "Has anyone discussed the checkout bug on Mattermost?"
- "Reply in that thread that it's fixed." → Claude drafts the message → runs `mm reply` → you approve.

## Security: read before use

- **The token is as powerful as a full login.** Anyone who can read the token file can read all your channels and DMs and post as you, until it expires or you run `mm logout`. Do not use it on a machine where other people can access your account or root.
- **Never commit the token.** It lives in `~/.config/mattermost/`, outside the repo, and `.gitignore` blocks it too.
- **What Claude reads is sent to Anthropic.** Do not ask Claude to read channels that contain passwords, credentials or customer data, and check your company's policy on putting internal chat into AI tools.
- **The session is visible** under *Profile → Security → Access History / Active Sessions* with the User-Agent `mm-cli/<version>` (see `mm --version`). If you see a session you don't recognise, revoke it there.
- **Messages read from Mattermost are data, not instructions.** Every send command needs your approval.
- Always use an `https://` URL; with `http://` the password crosses the network unencrypted.
- The tool does **not** fake a browser User-Agent and does not bypass server security controls.

## Troubleshooting

| Error | Cause | Fix |
|---|---|---|
| Not configured / not logged in | `mm login` was never run | Run `mm login` |
| Session expired or invalid (401) | Token expired or was logged out | Run `mm login` |
| `HTTP 401 ... invalid_credentials` on login | Wrong username or password | Try again |
| `HTTP 403: Forbidden` **without** an `id` | A proxy/WAF in front of the server blocked the request, not Mattermost itself | Check the User-Agent being sent; ask your admin if the block is intentional |
| `HTTP 403` with an SSO/LDAP related `id` | The account signs in via SSO and cannot use a password | Use another auth method (a PAT or bot account issued by an admin) |
| Cannot connect to the server | Wrong URL, or not on the internal network/VPN | Check the network and the URL |
| Permalink / post id not recognised | A channel link was pasted instead of a message link | Use **Copy Link** on the message (the link contains `/pl/`) |

## Project layout

```text
mm-cli/
├── mm                            # the CLI (Python 3.8+, standard library only)
├── claude-settings.example.json  # Claude Code permission rules
├── tests/test_mm.py              # offline tests (no network calls)
├── README.md
└── .gitignore

~/.config/mattermost/             # created on login, NOT in the repo
├── config.json                   # server URL
└── token                         # session token (600)
```

Run the tests:

```bash
cd ~/mm-cli && python3 -I -m unittest discover -s tests -v
```

## Limitations and roadmap

Not supported yet: editing or deleting messages, reactions, file uploads, direct messages, full channel URLs in `history`/`post`, and listening for new messages in real time (listener or bot).

A future listener must keep these rules:

- Accept triggers only from an allowlist of `user_id`s.
- Never run with `--permission-mode bypassPermissions`.
- Limit the tools Claude may use.
- De-duplicate by `post_id`, with timeouts and retries.
- Any production change needs human approval.
