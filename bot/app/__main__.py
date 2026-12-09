"""Run the bot:  python -m app"""
from __future__ import annotations

import asyncio
import logging
import os

from .bot import PBGuildToolsBot
from .config import get_settings
from .db import Database


async def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    settings = get_settings()
    folder = os.path.dirname(settings.database)
    if folder:
        os.makedirs(folder, exist_ok=True)
    logging.info("Database: %s", settings.database)
    db = Database(settings.database)
    bot = PBGuildToolsBot(db)
    try:
        await bot.start(settings.discord_token)
    finally:
        await bot.close()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        pass
