#!/usr/bin/env python3
"""Create a Telethon StringSession for a Telegram bot and print it.

Needs TELEGRAM_API_ID, TELEGRAM_API_HASH and TELEGRAM_BOT_TOKEN in the
environment (.env). Run inside telegram-mcp's uv environment on the phone:

    cd ~/telegram-mcp
    uv run python ~/bin/telegram-bot-session.py

The printed session string is a secret - store it in .env only.
"""

import asyncio
import os

from telethon import TelegramClient
from telethon.sessions import StringSession

api_id = int(os.environ["TELEGRAM_API_ID"])
api_hash = os.environ["TELEGRAM_API_HASH"]
token = os.environ["TELEGRAM_BOT_TOKEN"]


async def main() -> None:
    client = TelegramClient(StringSession(), api_id, api_hash)
    await client.connect()
    try:
        await client.sign_in(bot_token=token)
        print(client.session.save())
    finally:
        await client.disconnect()


asyncio.run(main())
