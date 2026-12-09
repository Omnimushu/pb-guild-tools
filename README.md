# PB Guild Tools

A guild addon for **World of Warcraft Forever** with a Discord bot that keeps your
guild's Discord and the game in step, with no extra programs to install.

- **In game:** one window (minimap button or `/pbgt`) with sections for Events, Raids,
  Members, LFG, DKP, Guild Loot, Achievements, Professions, Characters, PvP and
  Kill on Sight.
- **In Discord:** events with sign-up buttons, DKP and loot, `/lfg` from the quests
  you actually have, "who can craft this?", the roster, KoS bounties, the guild's
  message of the day, and more.

## How it works

The game has a **Guild Discord** chat channel that Blizzard copies to and from a
Discord channel. The addon sends short hidden data lines through it and the bot
reads them (and deletes them) in Discord. The bot answers the same way. Players
never see these lines.

Guildmates' addons also talk to each other directly in game (professions, loot,
PvP, LFG and so on), so most sections work even without Discord.

## Guides

| You are... | Read |
|---|---|
| A guild member | [Installing the addon](docs/install-addon.md) |
| A guild officer setting it up | [Setting up your guild](docs/officer-setup.md) |
| Running the bot yourself | [Hosting the bot](docs/hosting.md) |

Also: [Privacy policy](docs/privacy.md) · [Terms of use](docs/terms.md) · [Changelog](CHANGELOG.md)

## Repository layout

```
addon/PBGuildTools/   the WoW addon (Interface 16001)
bot/                  the Discord bot (Python, discord.py, SQLite)
docs/                 guides and policies
tools/                packaging (tools/package-addon.ps1 builds dist/PBGuildTools-<version>.zip)
```

## Developing

Bot tests: from `bot/`, run `python -m unittest discover -s tests -t .`

## License

[MIT](LICENSE)
