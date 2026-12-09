"""The Discord side: slash commands, LFG posts and live updates."""
from __future__ import annotations

import logging
import time

import discord
from discord import app_commands
from discord.ext import tasks

from . import commands_events, commands_officer, gamefeed, guildchat, lfg, privacy, roles, welcome
from .commands_links import handle_link_message, link_replies, register_link_commands
from .db import Database
from .ingest import Event, Ingestor
from .wowhead import Wowhead

log = logging.getLogger("guildlink.bot")

OPEN_COLOR = discord.Color.from_rgb(87, 199, 133)
CLOSED_COLOR = discord.Color.dark_grey()
MAX_OTHERS = 8
NO_PINGS = discord.AllowedMentions.none()


class PBGuildToolsBot(discord.Client):
    def __init__(self, db: Database):
        intents = discord.Intents.default()
        intents.message_content = True   # read "LFG <quest>" messages
        intents.members = True
        super().__init__(intents=intents)
        self._warned_delete: set[int] = set()
        self.db = db
        self.ingestor = Ingestor(db)
        self.feed = gamefeed.Feed(self)   # Discord -> game data lines
        self.tree = app_commands.CommandTree(self)
        self.wowhead = Wowhead(db.conn)   # item/spell lookups (Forever data)
        register_commands(self)
        register_link_commands(self)      # /item, /spell

    async def setup_hook(self) -> None:
        self.add_view(LfgView(self))      # buttons keep working after restarts
        self.add_view(commands_events.EventView(self))
        self.add_dynamic_items(welcome.LinkCodeButton)
        self.expire_posts.start()
        self.check_roles.start()
        self.purge_old_servers.start()

    # --- servers the bot was removed from -------------------------------------------
    @tasks.loop(hours=24)
    async def purge_old_servers(self) -> None:
        """Delete the data of servers the bot left more than 30 days ago."""
        for sid in privacy.purge_due(self.db):
            log.info("Deleted the data of server %s (bot removed %d+ days ago)", sid, privacy.PURGE_AFTER_DAYS)

    @purge_old_servers.before_loop
    async def _purge_wait(self) -> None:
        await self.wait_until_ready()
        privacy.sync_servers(self.db, {g.id for g in self.guilds})   # removed while the bot was offline

    async def on_guild_remove(self, guild: discord.Guild) -> None:
        privacy.mark_left(self.db, guild.id)
        log.info("Removed from %s; its data is deleted in %d days unless I'm added back",
                 guild, privacy.PURGE_AFTER_DAYS)

    # --- roles and welcome ------------------------------------------------------------
    @tasks.loop(minutes=15)
    async def check_roles(self) -> None:
        """Fixes roles that drifted, e.g. while the bot was offline."""
        for guild in self.guilds:
            try:
                await roles.sync_guild(self, guild)
            except Exception:
                log.exception("Role check failed in %s", guild)

    @check_roles.before_loop
    async def _roles_wait(self) -> None:
        await self.wait_until_ready()

    async def on_member_join(self, member: discord.Member) -> None:
        if member.bot:
            return
        if self.db.server(member.guild.id)["welcome_dm"]:
            try:
                await member.send(welcome.text(self.db, member.guild), view=welcome.view(member.guild.id),
                                  allowed_mentions=NO_PINGS)
            except discord.HTTPException:
                log.info("Couldn't DM the welcome to %s (DMs closed)", member)
        # Someone who linked before and left Discord gets their roles back.
        await roles.sync_guild(self, member.guild, only={member.id})

    async def on_ready(self) -> None:
        for guild in self.guilds:         # per-server sync shows commands instantly
            self.tree.copy_global_to(guild=guild)
            await self.tree.sync(guild=guild)
        log.info("Logged in as %s in %d server(s)", self.user, len(self.guilds))

    async def close(self) -> None:
        await self.wowhead.close()
        await super().close()

    async def on_guild_join(self, guild: discord.Guild) -> None:
        privacy.mark_back(self.db, guild.id)
        self.tree.copy_global_to(guild=guild)
        await self.tree.sync(guild=guild)

    # --- live addon updates through Blizzard's guild chat sync -------------------
    async def handle_guild_chat(self, message: discord.Message) -> bool:
        """'[GL1]...' lines Blizzard copied from guild chat: ingest, then delete.
        Returns True when the message was one of ours."""
        if message.author.id == self.user.id or (message.webhook_id and message.author.bot):
            return (message.content or "").startswith(guildchat.TAG)   # our own data lines for the game
        if guildchat.from_game(message.application_id, message.author.bot):
            self.db.run("INSERT OR REPLACE INTO game_channels VALUES (?,?,?)",
                        (message.channel.id, message.guild.id, int(time.time())))
            if (message.content or "").startswith((guildchat.TAG + "B", guildchat.TAG + ">")):
                # Someone typed bot data into the Guild Discord chat in game: the addons
                # may have believed it, so send the real data again and tell the admins.
                await commands_officer.audit(self, message.guild.id,
                    f"⚠️ {message.author.mention} posted fake {self.user.display_name} data in guild chat. "
                    "I've sent the real data again.")
                self.loop.create_task(self.feed.request(message.guild.id, 0, force=True))
                try:
                    await message.delete()
                except discord.HTTPException:
                    pass
                return True
        ours, events, result = guildchat.process(
            self.ingestor, message.guild.id, message.author.id, message.application_id,
            message.author.bot, message.content)
        if not ours:
            return False
        if result is None:
            log.info("Ignored a [GL1] line typed into Discord by %s", message.author)
            return True
        parsed = guildchat.parse_line(message.content) or {}
        log.info("game line %s from %s (%s): %s", parsed.get("kind"), message.author,
                 (parsed.get("fields") or {}).get("f", "?"),
                 "rejected" if result.rejected else "duplicate" if result.duplicates else "ok")
        if result.rejected:
            log.info("guild chat line from %s rejected: %s", message.author, result.to_json()["reason"])
        if events:
            self.loop.create_task(self.handle_events(events))
        sid = message.guild.id
        try:
            await message.delete()
        except discord.Forbidden:
            if sid not in self._warned_delete:
                self._warned_delete.add(sid)
                log.warning("Can't delete [GL1] lines in #%s: give the bot Manage Messages there.",
                            getattr(message.channel, "name", "?"))
        except discord.HTTPException:
            pass
        return True

    async def on_raw_message_delete(self, payload: discord.RawMessageDeleteEvent) -> None:
        """When a message the bot answered with a card is deleted, delete the card too."""
        reply = link_replies.pop(payload.message_id, None)
        if reply is None:
            return
        channel = self.get_channel(payload.channel_id)
        if channel is None:
            return
        try:
            await channel.get_partial_message(reply).delete()
        except discord.HTTPException:
            pass

    def is_trade_channel(self, message: discord.Message) -> bool:
        channel = message.channel
        if isinstance(channel, discord.Thread) and channel.parent:
            channel = channel.parent
        if self.db.one("SELECT 1 FROM game_channels WHERE channel_id = ?", (channel.id,)):
            return False
        chosen = self.db.server(message.guild.id)["trade_channel_id"]
        if chosen:
            return channel.id == chosen
        return "trade" in getattr(channel, "name", "").lower()

    # --- plain "LFG <quest>" messages -------------------------------------------
    async def on_message(self, message: discord.Message) -> None:
        if message.guild and await self.handle_guild_chat(message):
            return
        if message.author.bot or not message.guild:
            return
        # [Item Name] / [spell:Name]: in #trade the message is reposted with
        # links; elsewhere (and in channels linked to the game, where a repost
        # would echo into WoW) the bot replies with the tooltip card.
        if await handle_link_message(self, message, repost=self.is_trade_channel(message)):
            return
        text = message.content.strip()
        if not (text.lower() == "lfg" or text.lower().startswith("lfg ")):
            return
        server = self.db.server(message.guild.id)
        if server["lfg_channel_id"] and message.channel.id != server["lfg_channel_id"]:
            return
        query = text[3:].strip()
        quests = self.db.user_quests(message.guild.id, message.author.id)
        if not quests:
            await message.reply(not_linked_text(), allowed_mentions=NO_PINGS)
            return
        matches = lfg.match_quests(query, quests)
        if len(matches) == 1:
            await self.create_post(message.guild, message.channel, message.author, matches[0], note=None)
        elif matches:
            view = PickQuestView(self, message.author.id, matches[:25])
            await message.reply("Which quest?", view=view, allowed_mentions=NO_PINGS)
        else:
            await message.reply(
                f"I couldn't find **{discord.utils.escape_markdown(query)}** in your quest log. "
                "Try `/lfg` and pick from the list.", allowed_mentions=NO_PINGS)

    # --- LFG posts ------------------------------------------------------------------
    async def create_post(self, guild, channel, user, quest_row, note: str | None) -> discord.Message | None:
        server = self.db.server(guild.id)
        target = guild.get_channel(server["lfg_channel_id"]) if server["lfg_channel_id"] else channel
        target = target or channel
        now = int(time.time())
        # One open post per player per quest.
        for old in self.db.open_posts(guild.id, quest_row["quest_id"], quest_row["charkey"]):
            await self.close_post(old["id"], "replaced by a new post")
        cur = self.db.run(
            """INSERT INTO lfg_posts (server_id, channel_id, user_id, charkey, quest_id, note, created_at, expires_at)
               VALUES (?,?,?,?,?,?,?,?)""",
            (guild.id, target.id, user.id, quest_row["charkey"], quest_row["quest_id"],
             (note or "")[:300] or None, now, now + int(server["lfg_hours"] * 3600)))
        post = self.db.post(cur.lastrowid)
        msg = await target.send(content=f"{user.mention} is looking for a group",
                                embed=self.post_embed(post), view=LfgView(self),
                                allowed_mentions=NO_PINGS)
        self.db.run("UPDATE lfg_posts SET message_id = ? WHERE id = ?", (msg.id, post["id"]))
        return msg

    def post_embed(self, post) -> discord.Embed:
        db = self.db
        info = db.quest_info(post["quest_id"])
        title = info["title"] if info and info["title"] else f"Quest #{post['quest_id']}"
        is_open = post["status"] == "open"
        embed = discord.Embed(title=f"LFG · {title}", color=OPEN_COLOR if is_open else CLOSED_COLOR,
                              url=lfg.quest_url(post["quest_id"]))
        if post["note"]:
            embed.description = f"> {post['note']}"

        details = []
        if info:
            if info["level"]:
                details.append(f"Level {info['level']}")
            if info["zone"]:
                details.append(info["zone"])
            if info["grp"]:
                details.append(f"Group of {info['grp']}")
            if info["elite"]:
                details.append("Elite")
        if details:
            embed.add_field(name="Quest", value=" · ".join(details), inline=False)

        holders = db.quest_holders(post["server_id"], post["quest_id"])
        poster = next((h for h in holders if h["charkey"] == post["charkey"]), None)
        char = db.character(post["server_id"], post["charkey"])
        label = lfg.char_label(char["name"] if char else post["charkey"],
                               char["level"] if char else None, char["class"] if char else None)
        progress = lfg.progress_text(poster["progress"], poster["complete"]) if poster else "—"
        embed.add_field(name="Posted by", value=f"<@{post['user_id']}> as **{label}**\nProgress: {progress}",
                        inline=False)

        others = [h for h in holders if h["charkey"] != post["charkey"] and h["user_id"] != post["user_id"]]
        if others:
            lines = []
            for h in others[:MAX_OTHERS]:
                who = lfg.char_label(h["name"], h["char_level"], h["class"])
                mention = f" · <@{h['user_id']}>" if h["user_id"] else ""
                lines.append(f"**{who}** — {lfg.progress_text(h['progress'], h['complete'])}{mention}")
            if len(others) > MAX_OTHERS:
                lines.append(f"…and {len(others) - MAX_OTHERS} more")
            embed.add_field(name="Guildies also on this quest", value="\n".join(lines), inline=False)

        joiners = [j for j in (post["joiners"] or "").split(",") if j]
        if joiners:
            embed.add_field(name="Joining", value=" ".join(f"<@{j}>" for j in joiners), inline=False)

        if is_open:
            embed.add_field(name="​", value=f"Closes <t:{post['expires_at']}:R> · updates live", inline=False)
        else:
            embed.add_field(name="​", value=f"Closed — {post['closed_why'] or 'done'}", inline=False)
        return embed

    async def refresh_post(self, post_id: int) -> None:
        post = self.db.post(post_id)
        if not post or not post["message_id"]:
            return
        channel = self.get_channel(post["channel_id"])
        if not channel:
            return
        try:
            msg = channel.get_partial_message(post["message_id"])
            view = LfgView(self) if post["status"] == "open" else None
            await msg.edit(embed=self.post_embed(post), view=view)
        except discord.HTTPException as e:
            log.warning("Couldn't update LFG post %s: %s", post_id, e)

    async def close_post(self, post_id: int, why: str) -> None:
        self.db.run("UPDATE lfg_posts SET status = 'closed', closed_why = ? WHERE id = ?", (why, post_id))
        await self.refresh_post(post_id)

    @tasks.loop(minutes=1)
    async def expire_posts(self) -> None:
        now = int(time.time())
        for post in self.db.q("SELECT id FROM lfg_posts WHERE status = 'open' AND expires_at <= ?", (now,)):
            await self.close_post(post["id"], "timed out")

    @expire_posts.before_loop
    async def _wait_ready(self) -> None:
        await self.wait_until_ready()

    # --- live events from the sync API ---------------------------------------------
    async def handle_events(self, events: list[Event]) -> None:
        refresh: set[int] = set()
        refresh_events: set[int] = set()
        role_servers: set[int] = set()
        dkp_servers: set[int] = set()
        started = int(time.time())
        for ev in events:
            try:
                if ev.kind == "sync":
                    self.loop.create_task(self.feed.request(ev.server_id, ev.ref))
                if ev.kind in ("dkp", "loot"):
                    dkp_servers.add(ev.server_id)
                if ev.kind == "quest_gone":
                    for post in self.db.open_posts(ev.server_id, ev.quest_id, ev.charkey):
                        await self.close_post(post["id"], f"quest {ev.reason}")
                elif ev.kind == "quest_changed":
                    refresh.update(p["id"] for p in self.db.open_posts(ev.server_id, ev.quest_id))
                elif ev.kind == "linked":
                    if ev.reason == "alt":
                        text = f"✅ **{ev.charkey}** linked automatically (same WoW account)."
                    else:
                        text = f"✅ **{ev.charkey}** is now linked to your Discord account."
                        if ev.alts:
                            text += "\nAlso linked: " + ", ".join(f"**{a}**" for a in ev.alts)
                        text += "\nYour other characters link automatically the next time you log in on them."
                        if ev.reason == "guildchat":
                            text += "\n(Linked from your guild chat, no code needed. Wrong? Ask an officer.)"
                    await self.dm(ev.user_id, text)
                elif ev.kind == "event_created":
                    await commands_events.post_new_event(self, ev.ref)
                elif ev.kind == "event_changed":
                    refresh_events.add(ev.ref)
                elif ev.kind in ("levelup", "loot", "dkp", "kos"):
                    await commands_officer.post_event(self, ev)
                elif ev.kind == "kos_bounty":
                    await self.dm(ev.user_id, ev.reason)
                elif ev.kind == "test":
                    log.info("TEST message from %s (server %s)", ev.charkey, ev.server_id)
            except Exception:
                log.exception("Error handling %s", ev)
            if ev.kind in ("linked", "roles"):
                role_servers.add(ev.server_id)
        for sid in role_servers:
            guild = self.get_guild(sid)
            if guild:
                try:
                    await roles.sync_guild(self, guild)
                except Exception:
                    log.exception("Role sync failed in %s", guild)
        for sid in dkp_servers:
            try:
                await self.feed.dkp_changed(sid, since=started - 120)
            except Exception:
                log.exception("Couldn't send DKP to the game in %s", sid)
        for post_id in refresh:
            await self.refresh_post(post_id)
        for event_id in refresh_events:
            await commands_events.refresh_event(self, event_id)

    async def dm(self, user_id: int, text: str) -> None:
        try:
            user = self.get_user(user_id) or await self.fetch_user(user_id)
            await user.send(text)
        except discord.HTTPException:
            pass   # DMs closed; not important


def split_lines(lines: list[str], limit: int) -> list[str]:
    """Join lines into messages of at most limit characters, breaking only between lines."""
    chunks, cur = [], ""
    for line in lines:
        line = line if len(line) <= limit else line[:limit - 1] + "…"
        if cur and len(cur) + 1 + len(line) > limit:
            chunks.append(cur)
            cur = line.lstrip("\n")
        else:
            cur = f"{cur}\n{line}" if cur else line
    if cur or not chunks:
        chunks.append(cur or "—")
    return chunks


def not_linked_text() -> str:
    return ("I don't have any quests for you yet. Link your character first:\n"
            "1. Type `/link` here to get a code\n"
            "2. In game, type `/pbgt link` and paste the code\n"
            "Your quests appear the next time you log in with PB Guild Tools.")


# =====================================================================================
# Buttons and menus
# =====================================================================================
class ForgetView(discord.ui.View):
    """/forgetme's confirm step (only the person who asked can press it)."""

    def __init__(self, db: Database, user_id: int, servers: list[int]):
        super().__init__(timeout=120)
        self.db, self.user_id, self.servers = db, user_id, servers

    async def interaction_check(self, interaction: discord.Interaction) -> bool:
        return interaction.user.id == self.user_id

    @discord.ui.button(label="Delete my data", style=discord.ButtonStyle.danger)
    async def confirm(self, interaction: discord.Interaction, _button: discord.ui.Button):
        chars = 0
        for sid in self.servers:
            chars += privacy.forget_user(self.db, sid, self.user_id)["characters"]
        log.info("/forgetme: deleted a user's data in %d server(s)", len(self.servers))
        self.stop()
        await interaction.response.edit_message(
            content=f"Done. Deleted your data ({chars} character(s)) in {len(self.servers)} server(s).", view=None)
        for sid in self.servers:                   # no linked characters now: member role comes off
            guild = interaction.client.get_guild(sid)
            if guild:
                try:
                    await roles.sync_guild(interaction.client, guild, only={self.user_id})
                except Exception:
                    log.exception("Role update after /forgetme failed in %s", guild)

    @discord.ui.button(label="Cancel", style=discord.ButtonStyle.secondary)
    async def cancel(self, interaction: discord.Interaction, _button: discord.ui.Button):
        self.stop()
        await interaction.response.edit_message(content="Cancelled. Nothing was deleted.", view=None)


class LfgView(discord.ui.View):
    """Join/Close buttons. Persistent: found by message id after restarts."""

    def __init__(self, bot: PBGuildToolsBot):
        super().__init__(timeout=None)
        self.bot = bot

    def _post(self, interaction: discord.Interaction):
        return self.bot.db.post_by_message(interaction.message.id) if interaction.message else None

    @discord.ui.button(label="I'll join", emoji="⚔️", style=discord.ButtonStyle.success, custom_id="gl:lfg:join")
    async def join(self, interaction: discord.Interaction, _button: discord.ui.Button):
        post = self._post(interaction)
        if not post or post["status"] != "open":
            await interaction.response.send_message("This LFG is closed.", ephemeral=True)
            return
        uid = interaction.user.id
        if uid == post["user_id"]:
            await interaction.response.send_message("That's your own post 🙂", ephemeral=True)
            return
        joiners = [j for j in (post["joiners"] or "").split(",") if j]
        leaving = str(uid) in joiners
        joiners = [j for j in joiners if j != str(uid)] if leaving else joiners + [str(uid)]
        self.bot.db.run("UPDATE lfg_posts SET joiners = ? WHERE id = ?", (",".join(joiners), post["id"]))
        await interaction.response.edit_message(embed=self.bot.post_embed(self.bot.db.post(post["id"])))
        if not leaving:
            await interaction.followup.send(
                f"<@{post['user_id']}>, {interaction.user.mention} wants to join you!",
                allowed_mentions=discord.AllowedMentions(users=True))

    @discord.ui.button(label="Close", style=discord.ButtonStyle.secondary, custom_id="gl:lfg:close")
    async def close(self, interaction: discord.Interaction, _button: discord.ui.Button):
        post = self._post(interaction)
        if not post:
            await interaction.response.send_message("I can't find this post.", ephemeral=True)
            return
        perms = interaction.channel.permissions_for(interaction.user) if interaction.channel else None
        if interaction.user.id != post["user_id"] and not (perms and perms.manage_messages):
            await interaction.response.send_message("Only the poster can close this.", ephemeral=True)
            return
        self.bot.db.run("UPDATE lfg_posts SET status = 'closed', closed_why = ? WHERE id = ?",
                        (f"closed by {interaction.user.display_name}", post["id"]))
        await interaction.response.edit_message(embed=self.bot.post_embed(self.bot.db.post(post["id"])), view=None)


class PickQuestView(discord.ui.View):
    """Dropdown when "LFG <text>" matches several quests."""

    def __init__(self, bot: PBGuildToolsBot, user_id: int, rows: list):
        super().__init__(timeout=120)
        self.bot, self.user_id = bot, user_id
        self.rows = {lfg.choice_value(r): r for r in rows}
        select = discord.ui.Select(placeholder="Pick your quest", options=[
            discord.SelectOption(label=lfg.choice_label(r)[:100], value=lfg.choice_value(r)) for r in rows])
        select.callback = self.picked
        self.add_item(select)

    async def picked(self, interaction: discord.Interaction):
        if interaction.user.id != self.user_id:
            await interaction.response.send_message("This menu isn't for you.", ephemeral=True)
            return
        row = self.rows.get(interaction.data["values"][0])
        await interaction.response.edit_message(content="Posted ✅", view=None)
        if row:
            await self.bot.create_post(interaction.guild, interaction.channel, interaction.user, row, note=None)


# =====================================================================================
# Slash commands
# =====================================================================================
def register_commands(bot: PBGuildToolsBot) -> None:
    from . import commands_guild
    commands_guild.register(bot)       # /gold /alts /whois /roster /activity /crafter /find
    commands_events.register(bot)      # /event
    commands_officer.register(bot)     # /dkp /loot /motd /setup
    tree, db = bot.tree, bot.db

    @tree.command(name="link", description="Link your WoW character to your Discord account")
    @app_commands.guild_only()
    async def link(interaction: discord.Interaction):
        code = db.new_link_code(interaction.guild_id, interaction.user.id)
        await interaction.response.send_message(welcome.link_code_text(code), ephemeral=True)

    @tree.command(name="welcome", description="See the welcome message new members get, or DM it to someone")
    @app_commands.describe(member="Officers: DM the welcome to this member (default: just show it to you)")
    @app_commands.guild_only()
    async def welcome_cmd(interaction: discord.Interaction, member: discord.Member | None = None):
        body = welcome.text(db, interaction.guild)
        if member is None or member.id == interaction.user.id:
            await interaction.response.send_message(body, view=welcome.view(interaction.guild_id),
                                                    ephemeral=True, allowed_mentions=NO_PINGS)
            return
        if not interaction.user.guild_permissions.manage_guild:
            await interaction.response.send_message("Only officers (Manage Server) can DM it to others.",
                                                    ephemeral=True)
            return
        try:
            await member.send(body, view=welcome.view(interaction.guild_id), allowed_mentions=NO_PINGS)
            note = f"Sent the welcome to {member.mention}."
        except discord.HTTPException:
            note = f"Couldn't DM {member.mention} (their DMs are closed)."
        await interaction.response.send_message(note, ephemeral=True, allowed_mentions=NO_PINGS)

    async def quest_autocomplete(interaction: discord.Interaction, current: str):
        rows = db.user_quests(interaction.guild_id, interaction.user.id)
        if current:
            rows = lfg.match_quests(current, rows) or [
                r for r in rows if current.lower() in (r["title"] or "").lower()]
        return [app_commands.Choice(name=lfg.choice_label(r), value=lfg.choice_value(r)) for r in rows[:25]]

    @tree.command(name="lfg", description="Look for a group for one of your quests")
    @app_commands.describe(quest="Start typing; shows quests from your characters' quest logs",
                           note="Optional message, e.g. 'need a healer'")
    @app_commands.autocomplete(quest=quest_autocomplete)
    @app_commands.guild_only()
    async def lfg_cmd(interaction: discord.Interaction, quest: str, note: str | None = None):
        rows = db.user_quests(interaction.guild_id, interaction.user.id)
        if not rows:
            await interaction.response.send_message(not_linked_text(), ephemeral=True)
            return
        picked = lfg.parse_choice(quest)
        row = None
        if picked:
            row = next((r for r in rows if r["quest_id"] == picked[0] and r["charkey"] == picked[1]), None)
        if row is None:                         # typed text without picking
            matches = lfg.match_quests(quest, rows)
            row = matches[0] if len(matches) == 1 else None
        if row is None:
            await interaction.response.send_message(
                "Pick a quest from the list that appears while you type.", ephemeral=True)
            return
        await interaction.response.defer(ephemeral=True)
        msg = await bot.create_post(interaction.guild, interaction.channel, interaction.user, row, note)
        await interaction.followup.send(f"Posted: {msg.jump_url}" if msg else "Couldn't post.", ephemeral=True)

    @tree.command(name="myquests", description="Show the quests PB Guild Tools knows for your characters")
    @app_commands.guild_only()
    async def myquests(interaction: discord.Interaction):
        rows = db.user_quests(interaction.guild_id, interaction.user.id)
        if not rows:
            await interaction.response.send_message(not_linked_text(), ephemeral=True)
            return
        lines, current = [], None
        for r in sorted(rows, key=lambda r: (r["name"] or "", r["quest_level"] or 0)):
            if r["name"] != current:
                current = r["name"]
                lines.append(f"\n**{current}**")
            label = lfg.quest_label(r["title"], r["quest_level"], r["zone"], r["quest_id"])
            if not r["title"]:      # only the ID so far: the details come with the next update
                lines.append(f"• [{label}](<{lfg.quest_url(r['quest_id'])}>) — *details on the way*")
                continue
            lines.append(f"• [{label}](<{lfg.quest_url(r['quest_id'])}>) — "
                         f"{lfg.progress_text(r['progress'], r['complete'])}")
        # Discord allows 2000 characters a message: split between lines, never inside one.
        chunks = split_lines(lines, 1990)
        await interaction.response.send_message(chunks[0], ephemeral=True)
        for chunk in chunks[1:]:
            await interaction.followup.send(chunk, ephemeral=True)

    @tree.command(name="lfgsetup", description="Choose where LFG posts go and how long they stay open")
    @app_commands.describe(channel="Channel for LFG posts", hours="Hours before a post closes (default 2)")
    @app_commands.default_permissions(manage_guild=True)
    @app_commands.guild_only()
    async def lfgsetup(interaction: discord.Interaction, channel: discord.TextChannel,
                       hours: app_commands.Range[float, 0.25, 24.0] | None = None):
        db.set_lfg(interaction.guild_id, channel.id, hours)
        server = db.server(interaction.guild_id)
        await interaction.response.send_message(
            f"LFG posts go to {channel.mention} and close after {server['lfg_hours']:g}h. "
            f"Members can type `LFG <quest>` there or use `/lfg`.", ephemeral=True)

    @tree.command(name="forgetme", description="Delete everything PB Guild Tools has stored about you")
    @app_commands.describe(everywhere="Also in every other server that uses PB Guild Tools (default: just this one)")
    @app_commands.guild_only()
    async def forgetme(interaction: discord.Interaction, everywhere: bool = False):
        uid = interaction.user.id
        servers = privacy.user_servers(db, uid) if everywhere else [interaction.guild_id]
        where = (f"in **{len(servers)} server(s)**" if everywhere else "in this server")
        view = ForgetView(db, uid, servers)
        await interaction.response.send_message(
            f"This deletes everything PB Guild Tools has stored about you {where}: your linked characters and "
            "their quests, gold, bags, professions and recipes, your event signups and LFG posts, **your DKP "
            "and loot history**, and KoS bounties you posted. Your name is taken off entries you made. "
            "**This can't be undone.**\n\n"
            "The bot also stops linking you automatically. To stop the addon sending new data, turn sharing off "
            "in its Settings or remove it. You can link again any time with `/link`.",
            view=view, ephemeral=True)

    @tree.command(name="status", description="Is PB Guild Tools receiving live data from the game?")
    @app_commands.guild_only()
    async def status(interaction: discord.Interaction):
        sid, now = interaction.guild_id, int(time.time())
        ch = db.one("SELECT channel_id, last_seen FROM game_channels WHERE server_id = ? "
                    "ORDER BY last_seen DESC LIMIT 1", (sid,))
        last = db.one("SELECT name, last_seen FROM characters WHERE server_id = ? ORDER BY last_seen DESC LIMIT 1",
                      (sid,))
        if not ch:
            text = ("🔴 No game data yet. In game, an officer ticks **Separate Discord chat from Guild chat** in "
                    "Guild Settings → Discord, and members with PB Guild Tools log in.")
        else:
            text = (f"🟢 Linked to the game through <#{ch['channel_id']}>. "
                    f"Last update <t:{ch['last_seen']}:R>")
            if last and last["name"]:
                text += f" (latest character seen: **{last['name']}**, <t:{last['last_seen']}:R>)"
            text += "."
            if now - ch["last_seen"] > 3600:
                text += " Nobody with the addon has been online in the last hour."
        await interaction.response.send_message(text, ephemeral=True)
