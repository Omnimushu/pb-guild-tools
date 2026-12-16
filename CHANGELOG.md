# Changelog

## 1.0.2

- **Renamed to PD Guild Tools** (Purple Dawn Guild Tools). Commands are now `/pdgt`,
  and the addon folder is `PDGuildTools`. If the old PB Guild Tools is still
  installed, the new one takes over its saved data, switches the old one off and
  asks you to `/reload`. Then delete the old `PBGuildTools` folder.
- **Blacklist:** a guild-wide list of players you don't want to group with or invite
  again. Right-click a player (or `/pdgt blacklist add <name> - <reason>`) to add them.
  You're warned when a blacklisted player joins your group, invites you to one, or is
  invited to or joins the guild, and their tooltip shows the reason. Whoever added
  someone, or an officer, can remove them.
- Officers' addons blacklist guild hoppers by themselves: anyone who leaves within
  7 days of joining (not players who were kicked). Can be turned off in the Blacklist section.

## 1.0.1

- **Fix: updates now reach Discord.** The game only lets addons post to the Guild
  Discord channel straight from a key press, so updates are now sent as you play
  (one every 2.5 seconds while you press keys) instead of from timers, which the
  game silently dropped. Everything is sent once in full after updating.
- Updates still waiting at logout or `/reload` are kept and sent next time.
- **The game is now the source of guild data.** Discord can't send anything into
  the game (it won't relay bot or webhook posts), so events, signups, raid rosters,
  DKP, the message of the day and the officer rank are made in game and shared
  between guild members' addons. Members who log in later catch up from whoever is
  online. Discord shows everything but no longer changes it: sign-up buttons point
  to the game, and `/event create`, `/dkp award`, `/motd set` and `/kos remove` are gone.
- New in game: `/pbgt motd set <text>` (officers), `/pbgt officerrank <n>` (Guild
  Master), `/pbgt sync`, and `/pbgt guildsync resend` to send all your data again.
- Fix: Characters kept showing 0 gold for alts. WoW Forever reports 0 gold while
  logging in and out, which overwrote the real amount; gold income no longer counts
  the whole balance after login either.
- Fix: alts invited to the guild now show their professions in Members and
  Professions straight away, without logging them in first.
- Spec is read from WoW Forever's talent tree (the tree with the most points).
  A spec set by hand still wins.
- The window and minimap button show the PB Guild Tools logo outside Purple Dawn.

## 1.0.0 (first public release)

### Addon
- Main window in the game's own window style, opening beside the game's windows
  (Settings: "Open beside the game's windows" to turn it off and drag it anywhere).
- Sections: Events, Raids, Members, LFG, DKP, Guild Loot, Achievements, Professions,
  Characters, PvP, Kill on Sight, Settings.
- **Events and raids:** made in game or in Discord (officers only); roles, accept or
  bench (officers), and adding them to the in-game calendar.
- **Members:** spec (from talents, or set by hand with "Set my spec" or `/pbgt spec`),
  professions with icons and skill levels, search, filters, whisper or invite.
- **Professions:** who has which profession, and "who can make…?" recipe search
  (you can paste "Pattern: …" names or item links).
- **Guild Loot, Achievements (first kills), PvP (rank, kills, nemesis), LFG**, all
  shared between guildmates in game.
- **Kill on Sight:** shared list, bounties, alerts, a skull over KoS players'
  heads (needs enemy nameplates: V) and a skull raid marker when you target them.
- DKP window with raid-wide awards; recruitment reminders; minimap button.
- The window and minimap button show the PB Guild Tools robot, or Purple Dawn's own
  logo for Purple Dawn members.

### Discord bot
- Live link to the game through the Guild Discord channel: no desktop app needed.
- Events with sign-up buttons, `/lfg` from your own quests, `/dkp`, `/loot`, `/kos`,
  `/crafter`, `/find`, `/gold`, `/alts`, `/whois`, `/roster`, `/activity`, `/motd`,
  `/item` and `/spell` Wowhead links, `/setup`, `/brand`, `/status`.
- Member and officer roles kept in step with the guild roster; welcome DM; audit channel.
- Privacy: `/forgetme` deletes a member's data (in one server or everywhere), and a
  server's data is deleted 30 days after the bot is removed from it.

### Removed
- The old desktop sync app and its `/token` command. Everything now goes through
  the Guild Discord channel.
