"""Settings from environment variables (or a local .env file)."""
from __future__ import annotations

import os
from dataclasses import dataclass

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def load_dotenv(path: str = os.path.join(HERE, ".env")) -> None:
    """Minimal .env reader: KEY=value lines; real environment variables win."""
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                line = line.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                key, value = line.split("=", 1)
                os.environ.setdefault(key.strip(), value.strip().strip('"').strip("'"))
    except OSError:
        pass


@dataclass
class Settings:
    discord_token: str
    database: str


def get_settings() -> Settings:
    load_dotenv()
    token = os.environ.get("DISCORD_TOKEN", "").strip()
    if not token:
        if "DISCORD_TOKEN" in os.environ:
            raise SystemExit("DISCORD_TOKEN is set but empty. On Railway this usually means it "
                             "is a reference (${{...}}) to a variable that doesn't exist: give "
                             "it the token itself instead.")
        raise SystemExit("DISCORD_TOKEN is not set. On a host such as Railway, add it as a "
                         "variable on this service; on your own PC, put it in bot/.env "
                         "(see .env.example).")
    return Settings(
        discord_token=token,
        database=os.environ.get("DATABASE_PATH", os.path.join(HERE, "guildlink.db")),
    )
