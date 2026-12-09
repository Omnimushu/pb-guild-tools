"""Slash commands for guild information: gold, alts, roster, professions, items."""
from __future__ import annotations

import time
from typing import TYPE_CHECKING

import discord
from discord import app_commands

from . import fmt, reports
from .lfg import class_name

if TYPE_CHECKING:
    from .bot import PBGuildToolsBot


def is_officer(interaction: discord.Interaction) -> bool:
    perms = getattr(interaction.user, "guild_permissions", None)
    return bool(perms and perms.manage_guild)


def register(bot: "PBGuildToolsBot") -> None:
    tree, db = bot.tree, bot.db

    # --- /gold ---------------------------------------------------------------------
    @tree.command(name="gold", description="Gold across your characters (IRS-style)")
    @app_commands.describe(member="Officers: see another member's gold",
                           guild="Officers: show the whole guild's total")
    @app_commands.guild_only()
    async def gold(interaction: discord.Interaction, member: discord.Member | None = None, guild: bool = False):
        if (guild or (member and member.id != interaction.user.id)) and not is_officer(interaction):
            await interaction.response.send_message(
                "Only officers (Manage Server) can see other members' gold.", ephemeral=True)
            return
        if guild:
            g = reports.guild_gold(db, interaction.guild_id)
            lines = [f"**Guild total: {fmt.money(g['total'])}**", ""]
            for r in g["members"][:20]:
                who = f"<@{r['user_id']}>" if r["user_id"] else r["who"]
                lines.append(f"{who} — {fmt.money(r['money'])} ({r['n']} char{'s' if r['n'] != 1 else ''})")
            await interaction.response.send_message("\n".join(lines)[:1990], ephemeral=True)
            return

        target = member or interaction.user
        s = reports.gold_summary(db, interaction.guild_id, target.id)
        if not s["chars"]:
            await interaction.response.send_message(
                f"No characters linked to {target.mention} yet.", ephemeral=True)
            return
        embed = discord.Embed(title=f"Gold — {target.display_name}", color=discord.Color.gold())
        embed.add_field(name="Total", value=fmt.money(s["total"]), inline=False)
        embed.add_field(name="Characters", inline=False, value="\n".join(
            f"{name}: {fmt.money(m)}" for name, m in sorted(s["chars"], key=lambda c: -(c[1] or 0)))[:1024])
        embed.add_field(name="Today in", value=fmt.sources_line(s["today_in"])[:1024], inline=False)
        embed.add_field(name="Today out", value=fmt.sources_line(s["today_out"])[:1024], inline=False)
        week_in, week_out = sum(s["week_in"].values()), sum(s["week_out"].values())
        embed.add_field(name="Last 7 days", inline=False,
                        value=f"+{fmt.money(week_in)} / -{fmt.money(week_out)} (net {fmt.money(week_in - week_out)})")
        await interaction.response.send_message(embed=embed, ephemeral=True)

    # --- /alts, /whois -------------------------------------------------------------
    async def character_autocomplete(interaction: discord.Interaction, current: str):
        return [app_commands.Choice(name=n[:100], value=n[:100])
                for n in reports.character_choices(db, interaction.guild_id, current)]

    @tree.command(name="alts", description="A member's characters")
    @app_commands.describe(member="Whose characters (default: yours)")
    @app_commands.guild_only()
    async def alts(interaction: discord.Interaction, member: discord.Member | None = None):
        target = member or interaction.user
        chars = db.user_characters(interaction.guild_id, target.id)
        if not chars:
            await interaction.response.send_message(f"No characters linked to {target.mention} yet.",
                                                    ephemeral=True, allowed_mentions=discord.AllowedMentions.none())
            return
        now = int(time.time())
        lines = [f"{fmt.char_line(c)} — {c['zone'] or '?'} · seen {fmt.ago(c['last_seen'], now)}" for c in chars]
        embed = discord.Embed(title=f"{target.display_name}'s characters", description="\n".join(lines)[:4000],
                              color=discord.Color.blurple())
        await interaction.response.send_message(embed=embed, ephemeral=True)

    @tree.command(name="whois", description="Who plays a character, and their alts")
    @app_commands.describe(character="Character name")
    @app_commands.autocomplete(character=character_autocomplete)
    @app_commands.guild_only()
    async def whois(interaction: discord.Interaction, character: str):
        sid, now = interaction.guild_id, int(time.time())
        c = reports.find_character(db, sid, character)
        r = db.one("SELECT * FROM roster WHERE server_id = ? AND lower(name) = lower(?)",
                   (sid, c["name"] if c else character))
        if not c and not r:
            await interaction.response.send_message(f"I don't know **{character}**.", ephemeral=True)
            return
        name = (c["name"] if c else None) or r["name"]
        embed = discord.Embed(title=name, color=discord.Color.blurple())
        if c:
            detail = " ".join(x for x in [str(c["level"] or ""), class_name(c["class"])] if x)
            embed.add_field(name="Character", value=f"{detail or '?'} · {c['zone'] or '?'}", inline=True)
            embed.add_field(name="Last seen", value=fmt.ago(c["last_seen"], now), inline=True)
        if r:
            last = "online today" if not r["last_days"] else f"{r['last_days']}d ago"
            embed.add_field(name="Guild rank", value=f"{r['rank'] or '?'} · {last}", inline=True)
        if c and c["user_id"]:
            embed.add_field(name="Played by", value=f"<@{c['user_id']}>", inline=True)
            others = [a for a in db.user_characters(sid, c["user_id"]) if a["charkey"] != c["charkey"]]
            if others:
                embed.add_field(name="Alts", value="\n".join(fmt.char_line(a) for a in others)[:1024], inline=False)
        if c:
            profs = db.q("SELECT * FROM professions WHERE server_id = ? AND charkey = ? ORDER BY rank DESC",
                         (sid, c["charkey"]))
            if profs:
                embed.add_field(name="Professions", inline=False, value=", ".join(
                    f"{p['profession']} {p['rank']}/{p['max_rank']}" for p in profs))
        await interaction.response.send_message(embed=embed, ephemeral=True)

    # --- /roster, /activity --------------------------------------------------------
    @tree.command(name="roster", description="The guild roster by rank")
    @app_commands.guild_only()
    async def roster(interaction: discord.Interaction):
        rows = reports.roster_by_rank(db, interaction.guild_id)
        if not rows:
            await interaction.response.send_message(
                "No roster yet. It arrives when an officer with PB Guild Tools is online.", ephemeral=True)
            return
        lines, current = [f"**{len(rows)} members**"], None
        for r in rows:
            if r["rank"] != current:
                current = r["rank"]
                count = sum(1 for x in rows if x["rank"] == current)
                lines.append(f"\n__{current or '?'}__ ({count})")
            lines.append(f"{r['name']} · {r['level'] or '?'} {class_name(r['class'])}")
        text = "\n".join(lines)
        if len(text) > 1990:
            text = text[:1950].rsplit("\n", 1)[0] + "\n…(truncated)"
        await interaction.response.send_message(text, ephemeral=True)

    @tree.command(name="activity", description="Members who haven't been online for a while")
    @app_commands.describe(days="Offline for at least this many days (default 14)")
    @app_commands.guild_only()
    async def activity(interaction: discord.Interaction, days: app_commands.Range[int, 1, 365] = 14):
        rows = reports.inactive(db, interaction.guild_id, days)
        if not rows:
            await interaction.response.send_message(f"Nobody has been offline for {days}+ days. 🎉", ephemeral=True)
            return
        lines = [f"**{len(rows)} member(s) offline {days}+ days**"]
        lines += [f"{r['name']} · {r['rank'] or '?'} · {r['last_days']}d" for r in rows]
        await interaction.response.send_message("\n".join(lines)[:1990], ephemeral=True)

    # --- /crafter ------------------------------------------------------------------
    async def recipe_autocomplete(interaction: discord.Interaction, current: str):
        return [app_commands.Choice(name=n[:100], value=n[:100])
                for n in reports.recipe_choices(db, interaction.guild_id, current)]

    @tree.command(name="crafter", description="Who can craft something, or who has a profession")
    @app_commands.describe(query="A recipe (e.g. Linen Bandage) or a profession (e.g. Tailoring)")
    @app_commands.autocomplete(query=recipe_autocomplete)
    @app_commands.guild_only()
    async def crafter(interaction: discord.Interaction, query: str):
        found = reports.crafters(db, interaction.guild_id, query.strip())
        lines: list[str] = []
        if found["profession"]:
            lines.append(f"**{found['profession'][0]['profession']}**")
            for p in found["profession"]:
                who = f" (<@{p['user_id']}>)" if p["user_id"] else ""
                lines.append(f"{p['char_name']} {p['rank']}/{p['max_rank']}{who}")
        recipes: dict[int, dict] = {}
        for r in found["recipes"]:
            recipes.setdefault(r["recipe_id"], {"name": r["name"], "who": []})["who"].append(
                r["char_name"] + (f" (<@{r['user_id']}>)" if r["user_id"] else ""))
        for rid, r in list(recipes.items())[:15]:
            lines.append(f"\n[{r['name']}](<{recipe_url(rid)}>): " + ", ".join(r["who"][:10]))
        if not lines:
            await interaction.response.send_message(
                f"Nobody's shared **{query}** yet. Crafters need to open their profession window once "
                "with PB Guild Tools installed.", ephemeral=True)
            return
        await interaction.response.send_message("\n".join(lines)[:1990], ephemeral=True,
                                                allowed_mentions=discord.AllowedMentions.none())

    # --- /find ---------------------------------------------------------------------
    async def item_autocomplete(interaction: discord.Interaction, current: str):
        return [app_commands.Choice(name=n[:100], value=n[:100])
                for n in reports.item_choices(db, interaction.guild_id, current)]

    @tree.command(name="find", description="Who has an item in their bags or bank")
    @app_commands.describe(item="Item name (or item id)")
    @app_commands.autocomplete(item=item_autocomplete)
    @app_commands.guild_only()
    async def find(interaction: discord.Interaction, item: str):
        rows = reports.item_holders(db, interaction.guild_id, item.strip())
        if not rows:
            await interaction.response.send_message(
                f"Nobody's shared a **{item}** yet. (Bags are shared automatically; the bank after "
                "you open it once.)", ephemeral=True)
            return
        by_item: dict[int, dict] = {}
        for r in rows:
            it = by_item.setdefault(r["item_id"], {"name": r["item_name"] or f"item {r['item_id']}",
                                                   "total": 0, "who": []})
            it["total"] += r["count"]
            who = r["char_name"] + (f" (<@{r['user_id']}>)" if r["user_id"] else "")
            it["who"].append(f"{who}: {r['count']} in {r['location']}")
        lines = []
        for item_id, it in list(by_item.items())[:10]:
            lines.append(f"**[{it['name']}](<https://www.wowhead.com/forever/item={item_id}>)** "
                         f"— {it['total']} total")
            lines += [f"• {w}" for w in it["who"][:10]]
        await interaction.response.send_message("\n".join(lines)[:1990], ephemeral=True,
                                                allowed_mentions=discord.AllowedMentions.none())


def recipe_url(recipe_id: int) -> str:
    """Recipe ids are spell ids, or the crafted item's id + 10,000,000 (see Professions.lua)."""
    if recipe_id >= 10_000_000:
        return f"https://www.wowhead.com/forever/item={recipe_id - 10_000_000}"
    return f"https://www.wowhead.com/forever/spell={recipe_id}"
