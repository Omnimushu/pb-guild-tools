# Installing PB Guild Tools (guild members)

## 1. Install the addon

**With an addon manager (CurseForge app or WowUp):** search for **PB Guild Tools**
and install it for *World of Warcraft Forever*.

**By hand:**
1. Download `PBGuildTools-<version>.zip`.
2. Open your game folder's AddOns folder:
   `World of Warcraft\_forever_\Interface\AddOns\`
3. Unzip it there. You should end up with
   `...\Interface\AddOns\PBGuildTools\PBGuildTools.toc` (not a folder inside a folder).
4. Start the game. On the character screen, click **AddOns** and check
   **PB Guild Tools** is ticked.

## 2. Open it

Click the **guild logo button** on your minimap, or type `/pbgt`.
Right-click the minimap button for a list of every command.

## 3. Connect to your guild's Discord

Usually this happens by itself: if your Battle.net account is linked to Discord, the
bot recognises you the first time the addon sends an update and links all your
characters on that WoW account.

If it doesn't (Discord's `/gold` or `/myquests` say you're not linked):
1. In your guild's Discord, type `/link`. The bot shows you a short code.
2. In game, type `/pbgt link` and paste the code.

You only do this once per WoW account; your alts link automatically.

## What it shares

In **Settings** (in the addon window) you choose what's shared with your guild:
quests (for `/lfg`), professions and recipes, bags and bank (for `/find`), rare and
epic loot, and PvP stats. Gold totals are only shown to you and your officers.

To delete everything the bot has stored about you, type `/forgetme` in Discord
(see the [privacy policy](privacy.md)).

## Useful commands

| Command | What it does |
|---|---|
| `/pbgt` | Open the window |
| `/pbgt lfg Deadmines` | Post a group in the guild's LFG |
| `/pbgt whocan Runecloth Bag` | Ask who can make something |
| `/pbgt spec Holy` | Set your spec by hand (`/pbgt spec auto` to read it from talents) |
| `/pbgt kos` | The Kill on Sight list |
| `/pbgt blacklist` | Players the guild doesn't want to group with (right-click a player to add them) |
| `/pbgt pvp` | Your PvP rank, kills and nemesis |
| `/pbgt minimap off` | Hide the minimap button |

## Something not working?

- Type `/pbgt sync` to see the guild's events, DKP and message of the day your addon has
  (`/pbgt sync now` asks online guild members again).
- Type `/pbgt guildsync` to see whether your updates can reach Discord.
  `/pbgt guildsync resend` sends all your characters' data again.
- Ask an officer to run `/status` in Discord.
