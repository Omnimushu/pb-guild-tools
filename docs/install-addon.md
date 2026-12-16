# Installing PD Guild Tools (guild members)

## 1. Install the addon

**With an addon manager (CurseForge app or WowUp):** search for **PD Guild Tools**
and install it for *World of Warcraft Forever*.

**By hand:**
1. Download `PDGuildTools-<version>.zip`.
2. Open your game folder's AddOns folder:
   `World of Warcraft\_forever_\Interface\AddOns\`
3. Unzip it there. You should end up with
   `...\Interface\AddOns\PDGuildTools\PDGuildTools.toc` (not a folder inside a folder).
4. Start the game. On the character screen, click **AddOns** and check
   **PD Guild Tools** is ticked.

## 2. Open it

Click the **guild logo button** on your minimap, or type `/pdgt`.
Right-click the minimap button for a list of every command.

## 3. Connect to your guild's Discord

Usually this happens by itself: if your Battle.net account is linked to Discord, the
bot recognises you the first time the addon sends an update and links all your
characters on that WoW account.

If it doesn't (Discord's `/gold` or `/myquests` say you're not linked):
1. In your guild's Discord, type `/link`. The bot shows you a short code.
2. In game, type `/pdgt link` and paste the code.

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
| `/pdgt` | Open the window |
| `/pdgt lfg Deadmines` | Post a group in the guild's LFG |
| `/pdgt whocan Runecloth Bag` | Ask who can make something |
| `/pdgt spec Holy` | Set your spec by hand (`/pdgt spec auto` to read it from talents) |
| `/pdgt kos` | The Kill on Sight list |
| `/pdgt blacklist` | Players the guild doesn't want to group with (right-click a player to add them) |
| `/pdgt pvp` | Your PvP rank, kills and nemesis |
| `/pdgt minimap off` | Hide the minimap button |

## Something not working?

- Type `/pdgt sync` to see the guild's events, DKP and message of the day your addon has
  (`/pdgt sync now` asks online guild members again).
- Type `/pdgt guildsync` to see whether your updates can reach Discord.
  `/pdgt guildsync resend` sends all your characters' data again.
- Ask an officer to run `/status` in Discord.
