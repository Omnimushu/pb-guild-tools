# PB Guild Tools: Privacy Policy

> **Draft.** Fill in the parts in [brackets] before publishing. This is a plain-language
> description of what the software does, not legal advice.

_Last updated: [date]_

PB Guild Tools is a World of Warcraft addon and a Discord bot, run by
[operator name] ("we"). This policy explains what the bot stores about you and why.

## What we collect

**From Discord**
- Your Discord user ID and display name, the IDs of servers and channels the bot works
  in, and the server's settings chosen with `/setup`.
- Messages the bot needs to act on: `LFG …` messages, messages containing
  `[Item Name]` links, and the addon's data lines in the Guild Discord channel. The bot
  reads other messages in the channels it can see only to check whether they are one
  of these; it does not store them. Data lines are deleted from Discord after reading.

**From the game** (sent by the addon, only for characters in a guild that uses the bot)
- Character name, level, class, race, zone and guild rank, and a random ID the addon
  makes for your WoW account (not your Battle.net account) so your alts can be grouped.
- Your quest log and quest progress (if "share quests" is on).
- Professions, skill levels and known recipes (if "share professions" is on).
- Item IDs and counts in your bags and bank (if "share inventory" is on).
- Your gold, and daily income and spending by source (shown only to you and your
  guild's officers).
- Guild information that officers' addons send: the roster (names, ranks, levels,
  classes, days since last online).
- Things you or your officers do with the tools: event signups and roles, DKP, loot
  awards, Kill on Sight entries and bounties, the message of the day.

Some features (Guild Loot, Achievements, PvP, the in-game LFG, Members' specs) only
pass data between guildmates' addons in game and are not sent to the bot.

## Why

Only to provide the bot's features to your guild: linking characters to Discord
members, events, LFG, DKP, lookups such as `/crafter`, `/find` and `/whois`, and giving
the guild's member and officer roles.

## Who can see it

Members of your guild's Discord server, through the bot's commands. Some information
(other members' gold, the audit log) is limited to officers. We do not sell or share
your data with anyone else, and it is not used for advertising.

Item and spell look-ups send the search text (not your personal data) to Wowhead.

## Where it's stored and for how long

In a database on our hosting provider, [Railway, United States]. Data is kept while
your guild uses the bot. When a server removes the bot, all of that server's data is
deleted automatically 30 days later (if the bot is added back before then, nothing is
deleted).

## Your choices

- Turn off what the addon shares in its **Settings**, or remove the addon.
- Use **`/forgetme`** in Discord to delete everything the bot stores about you in that
  server right away: your linked characters and their data, signups, LFG posts, DKP and
  loot history, and Kill on Sight bounties. Events and KoS entries you created stay for
  the guild but no longer name you. Use `/forgetme everywhere:True` to do this in every
  server that uses the bot. After `/forgetme` the bot won't link your characters again
  unless you use `/link` yourself. Remove the addon (or turn its sharing off) so your
  characters stop sending data.
- Ask us to delete your data, or your server's data, at [contact: email or Discord
  server]. We will delete it within [30] days.

## Children

The bot is meant for players old enough to use Discord under its terms (13+, or older
where local law requires).

## Changes

We'll post changes here and update the date above.

## Contact

[contact: email or Discord server]
