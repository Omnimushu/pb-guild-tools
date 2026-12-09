"""The link guilds use to add the bot, with exactly the permissions it needs."""
from __future__ import annotations

import discord

PERMISSIONS = discord.Permissions(
    view_channel=True, send_messages=True, send_messages_in_threads=True, embed_links=True,
    read_message_history=True, add_reactions=True, use_external_emojis=True,
    manage_messages=True,    # delete the addon's data lines; replace [Item Name] messages
    manage_webhooks=True,    # repost those trade messages under the author's name
    manage_roles=True,       # member and officer roles
    change_nickname=True,    # /brand
)


def invite_url(application_id: int) -> str:
    return discord.utils.oauth_url(application_id, permissions=PERMISSIONS,
                                   scopes=("bot", "applications.commands"))
