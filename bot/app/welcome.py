"""The DM new Discord members get: what this is and how to use it."""
from __future__ import annotations

import discord


def _channel(guild: discord.Guild, chosen_id: int | None, word: str, skip: set[int]) -> str:
    """'<#id>' for the chosen channel, else the first text channel with `word` in its name."""
    if chosen_id and guild.get_channel(chosen_id):
        return f"<#{chosen_id}>"
    for ch in guild.text_channels:
        if word in ch.name.lower() and ch.id not in skip:
            return f"<#{ch.id}>"
    return f"#{word}"


def text(db, guild: discord.Guild) -> str:
    s = db.server(guild.id)
    game = {r["channel_id"] for r in db.q("SELECT channel_id FROM game_channels WHERE server_id = ?", (guild.id,))}
    lfg = _channel(guild, s["lfg_channel_id"], "lfg", game)
    trade = _channel(guild, s["trade_channel_id"], "trade", game)
    return (
        f"## 👋 Welcome to {guild.name}!\n"
        "This server is linked to our guild in World of Warcraft. Once your account is linked you get the "
        "**Guild Member** role and can see the rest of the server.\n"
        "\n"
        "### 🔗 Link your account\n"
        "**Easiest:** install the **PB Guild Tools** addon (ask an officer) and log in. If your guild chat "
        "already shows up here under your Discord name, that's it: your character links itself, and so do "
        "your alts on the same WoW account. If not, connect Discord to your Battle.net account first "
        "(Battle.net app → Settings → Connections → Discord).\n"
        "**Or with a code:** press **Get my link code** below, then in game type `/pbgt link` and paste "
        "the code.\n"
        "Leave the guild and the roles go away; officers in game get the **Officer** role.\n"
        "\n"
        f"### ⚔️ Find a group in {lfg}\n"
        "Type `LFG` and the quest, e.g. `LFG defias`, or use `/lfg` and pick from your own quest log. "
        "The post shows guildies who have the same quest; press **I'll join** to tag along.\n"
        "\n"
        f"### 💰 Buying and selling in {trade}\n"
        "Put item names in square brackets: `WTS [Peacebloom] x20, 5s each`. I repost your message with "
        "the item linked; hover or click it to see what it is.\n"
        "\n"
        "### 📊 Your DKP\n"
        "Type `/dkp show` to see your points. Everything else (events, DKP, KoS list) is in game: type "
        "`/pbgt` or click the guild logo on your minimap.\n"
        "\n"
        "-# Questions? Ask an officer in game or here."
    )


def link_code_text(code: str) -> str:
    return (f"Your code: **`{code}`**\n\nIn game, type `/pbgt link` and paste it into the box "
            f"(or type `/pbgt link {code}`). It works for 24 hours.\n"
            "You only need to do this once: your alts on the same WoW account link automatically.")


class LinkCodeButton(discord.ui.DynamicItem[discord.ui.Button], template=r"gl:linkcode:(?P<gid>\d+)"):
    """'Get my link code' in the welcome DM. The server id is in the button's id,
    so it works in DMs and after the bot restarts."""

    def __init__(self, guild_id: int):
        super().__init__(discord.ui.Button(label="Get my link code", emoji="🔗",
                                           style=discord.ButtonStyle.primary,
                                           custom_id=f"gl:linkcode:{guild_id}"))
        self.guild_id = guild_id

    @classmethod
    async def from_custom_id(cls, interaction, item, match):
        return cls(int(match["gid"]))

    async def callback(self, interaction: discord.Interaction):
        bot = interaction.client
        guild = bot.get_guild(self.guild_id)
        if guild is None or guild.get_member(interaction.user.id) is None:
            await interaction.response.send_message("You're not in that server any more.")
            return
        code = bot.db.new_link_code(self.guild_id, interaction.user.id)
        await interaction.response.send_message(link_code_text(code))


def view(guild_id: int) -> discord.ui.View:
    v = discord.ui.View(timeout=None)
    v.add_item(LinkCodeButton(guild_id))
    return v
