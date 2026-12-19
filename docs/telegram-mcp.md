# Telegram MCP

The Telegram MCP server ([chigwell/telegram-mcp](https://github.com/chigwell/telegram-mcp))
runs as root from `/data/adb/telegram-mcp` on the phone (Termux provides the
userland) and exposes a Telegram bot (or account) to MCP clients over HTTP.
It lives under `/data/adb` so UBack can back it up - Termux's private storage
is not readable by the backup app even with root.

| | |
| --- | --- |
| Phone service | `/data/adb/telegram-mcp` (root), started by `/data/adb/service.d/93-telegram-mcp.sh` |
| Run script | `/data/adb/telegram-mcp/run.sh` (`uv run telegram-mcp --transport http`) |
| Listen | `127.0.0.1:8765` (`/mcp`), proxied by Caddy as `telegram.home.arpa` |
| Auth | `Authorization: Bearer $TELEGRAM_MCP_HTTP_TOKEN` (`.env`) |
| Account | bot `@sfvshomebot` - session in `.env` as `TELEGRAM_SESSION_STRING` |

Usage details for agents live in the `telegram` MCP tools themselves (and in
ai-utils' `skills/telegram-mcp`). This doc covers the setup.

## Install (Termux)

```sh
pkg install -y python git
# /data/adb is root-only, so the clone goes through su:
su -c 'git clone https://github.com/chigwell/telegram-mcp.git /data/adb/telegram-mcp'
cd /data/adb/telegram-mcp   # from a root shell
HOME=/data/adb/telegram-mcp uv sync --python $PREFIX/bin/python3
```

Gotchas on Termux:

- `uv` must be told to use the system python (`--python $PREFIX/bin/python3`),
  otherwise it tries to download its own CPython build.
- Rust dependencies (`rpds-py`, `pydantic-core`, ...) build from source and need
  `ANDROID_API_LEVEL=30` plus the Termux `rust` package.
- Pillow needs `libjpeg-turbo libtiff libwebp freetype libimagequant littlecms zlib openjpeg xz-utils libxcb pkg-config`.
- A cold build takes hours on the phone. The compiled wheels are kept in
  `artifacts/telegram-mcp/wheels/` - restore them with
  `uv sync --find-links <repo>/artifacts/telegram-mcp/wheels` instead of
  compiling again (see the README there).

## Bot session

`telegram-mcp-generate-session` is made for user accounts and fails with bot
tokens. Generate the bot session with Telethon instead (script:
`scripts/phone/telegram-bot-session.py` in this repo):

```sh
cd /data/adb/telegram-mcp   # from a root shell
TELEGRAM_API_ID=... TELEGRAM_API_HASH=... TELEGRAM_BOT_TOKEN=... \
  uv run python ~/bin/telegram-bot-session.py
```

Store the printed `1A...` string in `.env` as `TELEGRAM_SESSION_STRING` (secret).

## Env

Host secrets (tokens, API hash, session, SSH/UI passwords) live in
`~/.credentials`, loaded by `scripts/lib.sh`; non-secret settings (IPs, ports,
usernames) stay in this repo's `.env`. The phone keeps its own
`/data/adb/telegram-mcp/.env` at runtime.

```sh
# ~/.credentials
export TELEGRAM_API_HASH=...
export TELEGRAM_BOT_TOKEN=...          # secret
export TELEGRAM_SESSION_STRING=...     # secret
export TELEGRAM_MCP_HTTP_TOKEN=...     # secret, clients use it as bearer token
export TELEGRAM_OWNER_CHAT_ID=...      # owner chat id (personal, not a secret)

# .env
TELEGRAM_API_ID=...
TELEGRAM_BOT_NAME=sfvshomebot
TELEGRAM_MCP_PORT=8765
MCP_ALLOWED_HOSTS=telegram.home.arpa,192.168.15.188,localhost,127.0.0.1
```

## Clients

```sh
# OpenCode
opencode mcp add telegram --global --url http://telegram.home.arpa/mcp \
  --header "Authorization=Bearer $TELEGRAM_MCP_HTTP_TOKEN"

# Antigravity (agy)
agy mcp add --header "Authorization: Bearer $TELEGRAM_MCP_HTTP_TOKEN" \
  telegram http://telegram.home.arpa/mcp
```

Both are add-or-replace by name - no duplicates, other MCP servers untouched.
`~/dev/ai-utils/scripts/install-mcp-telegram.sh` runs both.

## MCP roots (file-writing tools)

Tools that save files (`download_media`, exports) are disabled when the MCP
client does not answer `roots/list` - OpenCode does not. The server then
prints: "download_media is disabled because the MCP client never answered
the roots/list request".

Fix (both vars, because fallback only applies when server roots exist):

```sh
TELEGRAM_ALLOWED_ROOTS=/data/adb/telegram-mcp/downloads
TELEGRAM_SERVER_ROOTS_ONLY=1   # skip roots/list entirely
```

Set them in the telegram-mcp environment (`process-compose.yaml`) or in
`/data/adb/telegram-mcp/.env`, then restart the process. Downloaded files
land under the allowed root on the phone (fetch them with `scp`).
`TELEGRAM_ALLOW_SERVER_ROOTS_FALLBACK=1` also works, but only for clients
that answer with an empty list or an error - not for a timeout.
