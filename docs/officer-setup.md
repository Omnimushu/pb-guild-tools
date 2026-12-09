# Setting up PB Guild Tools for your guild (officers)

You need: the Guild Master (or an officer who can edit the guild's Discord settings)
in game, and someone with **Manage Server** in your Discord.

## 1. Add the bot to your Discord server

Open the bot's invite link (from whoever runs the bot) and pick your server.
Keep all the permissions it asks for; it uses them to:

- **Read and send messages, embed links, read history:** events, LFG posts, replies.
- **Manage messages:** delete the hidden data lines once it has read them, and
  replace `[Item Name]` messages with linked versions in your trade channel.
- **Manage webhooks:** repost those trade messages under the author's name.
- **Manage roles:** give linked players the member and officer roles.
- **Change nickname:** for `/brand`.

Then in **Server Settings → Roles**, drag the bot's role **above** the member and
officer roles, or Discord won't let it hand them out.

## 2. Link the guild chat to Discord (in game)

1. Open **Guild & Communities** → **Guild Settings** → **Discord**.
2. Link your guild to your Discord server and pick a channel for guild chat.
3. Tick **Separate Discord chat from Guild chat**. This creates the
   **Guild Discord** channel the addon uses to send its updates to the bot.

Members with the addon need nothing else. To check: in game type
`/pbgt guildsync test`. A line appears in Discord and vanishes a few seconds later.
In Discord, `/status` should then say it's linked.

## 3. Choose channels and roles (in Discord)

Run `/setup` with any of these options. Run it again any time to change one:

| Option | What it's for |
|---|---|
| `announce_channel` | Level-ups (every 10 levels), new events, MOTD changes |
| `events_channel` | Where events and raids made in game are posted (default: the announce channel) |
| `audit_channel` | An admins-only log of DKP, loot, KoS and role changes, and who made them |
| `member_role` | Role for linked players who are in the guild (default: a role called "Guild Member") |
| `officer_role` | Role for officers (default: a role called "Officer") |
| `trade_channel` | Where `[Item Name]` becomes a Wowhead link (default: a channel with "trade" in its name) |
| `welcome_dm` | Send new Discord members a short how-to (default on) |

`/lfgsetup` picks the channel for LFG posts and how long they stay open.

**Tip:** to keep your server private to the guild, let only the member role see your
channels. The bot gives the role to linked players who are in the guild and takes it
away when they leave.

## 4. Who can do what

Everything guild-wide happens **in game**: Discord can't send anything into the game,
so it only shows what the addons tell it.

- **The Guild Master** picks which ranks are officers: `/pbgt officerrank 2` makes
  ranks 0 to 2 officers (0 = Guild Master). Default: ranks 0 and 1.
- **Officers** create events and raids (`/pbgt` → Events or Raids), accept or bench
  raid signups, give DKP (`/pbgt dkp`), award loot (`/pbgt award`) and set the
  message of the day (`/pbgt motd set <text>`).
- **Everyone** signs up for events in game, and uses LFG and the look-up commands in Discord.
- **In Discord**, anyone with **Manage Server** runs `/setup`, `/brand` and the other
  server settings.

Addons share all of this with each other over the guild's hidden addon channel, so
members who log in later catch up from whoever is online. Type `/pbgt sync` to see
what your addon has, or `/pbgt sync now` to ask again.

## 5. Make it yours

`/brand` changes the bot's name, picture, banner and "about me" in your server only.
