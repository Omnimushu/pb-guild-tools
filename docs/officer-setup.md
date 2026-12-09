# Setting up PB Guild Tools for your guild (officers)

You need: the Guild Master (or an officer who can edit the guild's Discord settings)
in game, and someone with **Manage Server** in your Discord.

## 1. Add the bot to your Discord server

Open the bot's invite link (from whoever runs the bot) and pick your server.
Keep all the permissions it asks for; it uses them to:

- **Read and send messages, embed links, read history:** events, LFG posts, replies.
- **Manage messages:** delete the hidden data lines once it has read them, and
  replace `[Item Name]` messages with linked versions in your trade channel.
- **Manage webhooks:** repost those trade messages under the author's name, and send
  data to the game: Discord doesn't let bots post in the channel linked to the game,
  so the bot uses a webhook there. If the channel has its own permissions, allow
  **Manage Webhooks** for the bot there too.
- **Manage roles:** give linked players the member and officer roles.
- **Change nickname:** for `/brand`.

Then in **Server Settings → Roles**, drag the bot's role **above** the member and
officer roles, or Discord won't let it hand them out.

## 2. Link the guild chat to Discord (in game)

1. Open **Guild & Communities** → **Guild Settings** → **Discord**.
2. Link your guild to your Discord server and pick a channel for guild chat.
3. Tick **Separate Discord chat from Guild chat**. This creates the
   **Guild Discord** channel the addon and bot use to talk to each other.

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
| `loot_rank` | The lowest guild rank that counts as an officer, by number: 0 = Guild Master, 1 = the rank below, and so on. Officers can create events and raids, award DKP and loot, and manage raid signups. Default 1. |
| `timezone` | Hours from UTC, for times typed into `/event create` |
| `trade_channel` | Where `[Item Name]` becomes a Wowhead link (default: a channel with "trade" in its name) |
| `welcome_dm` | Send new Discord members a short how-to (default on) |

`/lfgsetup` picks the channel for LFG posts and how long they stay open.

**Tip:** to keep your server private to the guild, let only the member role see your
channels. The bot gives the role to linked players who are in the guild and takes it
away when they leave.

## 4. Who can do what

- **Officers** (guild rank at or above `loot_rank`, in game) create events and raids,
  accept or bench raid signups, and award DKP and loot.
- **In Discord**, anyone with **Manage Server** can run the officer commands
  (`/event create`, `/dkp award`, `/motd set`, `/setup`, and so on).
- **Everyone** can sign up for events, use LFG, and look things up.

## 5. Make it yours

`/brand` changes the bot's name, picture, banner and "about me" in your server only.
