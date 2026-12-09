# Changelog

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
