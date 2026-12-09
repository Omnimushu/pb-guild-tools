# Hosting the bot

One running copy of the bot serves every guild that invites it. This guide puts it on
[Railway](https://railway.com) (a few dollars a month), but any host that runs a
Docker image and keeps a folder between restarts will do.

## 1. Create the Discord application (once)

1. Go to <https://discord.com/developers/applications> → **New Application**, name it
   "PB Guild Tools", and on **General Information** upload
   [images/bot-avatar.png](images/bot-avatar.png) as the **App Icon**. That's the
   bot's default picture everywhere; each guild can show its own with `/brand`.
2. **Bot** page:
   - Under **Privileged Gateway Intents**, turn on **Message Content Intent** (reads
     `LFG <quest>` messages, `[Item Name]` links and the game's data lines) and
     **Server Members Intent** (matches members to guild characters for roles).
   - **Public Bot**: on, if other guilds should be able to add it.
3. Still on **Bot**, click **Reset Token** and copy the token. **Never share it or paste
   it into chat, screenshots or code.** Anyone with it controls the bot. If it leaks,
   click **Reset Token** again; the old one stops working at once.
4. **General Information**: fill in the **Privacy Policy URL** and **Terms of Service
   URL** (see [privacy.md](privacy.md) and [terms.md](terms.md); publish them somewhere
   public, e.g. the GitHub repository).

## 2. The invite link

**OAuth2 → URL Generator**: tick the scopes **bot** and **applications.commands**, then
these **Bot Permissions**:

- View Channels, Send Messages, Send Messages in Threads, Embed Links,
  Read Message History, Add Reactions, Use External Emojis
- Manage Messages, Manage Webhooks, Manage Roles, Change Nickname

Copy the **Generated URL**. That's the link guilds use to add the bot.

## 3. Deploy on Railway

1. Put this repository on GitHub (private is fine).
2. On Railway: **New Project → Deploy from GitHub repo**, and pick the repository.
3. Leave **Root Directory** empty. Railway reads `railway.json` and builds the
   `Dockerfile` at the top of the repository. In the service's **Settings**, pick a
   **Region**.
4. **Variables**: add `DISCORD_TOKEN` with the token from step 1. (`DATABASE_PATH` is
   already set to `/data/pbguildtools.db` by the Dockerfile.)
5. **Add a Volume** to the service, mounted at `/data`. **Without it the database is
   wiped every time the bot restarts.**
6. Deploy. In **Logs** you should see `Database: /data/pbguildtools.db` and then the bot
   logging in. It needs no public address or port.

Updating: push to GitHub and Railway rebuilds. The database on the volume is kept.

### Moving an existing database

To keep data from a bot you ran on your own PC, stop it first, then put
`bot/guildlink.db` on the volume as `/data/pbguildtools.db` (Railway's documentation on
volumes explains how to copy files onto one). Or start fresh: guild data refills as
members log in, but DKP, events, links and KoS history would be lost.

## 4. Backups

Everything lives in the one SQLite file on the volume. Railway can snapshot volumes;
otherwise copy the file now and then. Copy it while the bot is stopped, or use
`sqlite3 pbguildtools.db ".backup backup.db"`.

## Running it on your own PC (for testing)

1. Install Python 3.12, then in `bot/`: `python -m venv .venv` and
   `.venv\Scripts\pip install -r requirements.txt`.
2. Copy `.env.example` to `.env` and put the token after `DISCORD_TOKEN=`.
3. Double-click `run-bot.bat`.

Don't run the same token in two places at once: both copies would answer every command.
