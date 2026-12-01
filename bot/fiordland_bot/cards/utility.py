"""Cards for the everyday commands: info, reminders, tags, polls and AFK."""

from __future__ import annotations

from collections.abc import Sequence

import time

import discord

from .. import theme
from ..text import clip, format_duration, ts
from ..ui.kit import Card, fields, link, stats
from ..ui.persistent import action_button

BAR = 12


def user_card(member: discord.Member | discord.User, *, banner: str | None = None, badges: Sequence[str] = ()) -> Card:
    in_guild = isinstance(member, discord.Member)
    colour = member.colour.value if in_guild and member.colour.value else theme.ACCENT
    dates = [("created", ts(member.created_at, "D"))]
    extra: list[tuple[str, object]] = []
    if in_guild:
        if member.joined_at:
            dates.append(("joined", ts(member.joined_at, "D")))
        if member.premium_since:
            dates.append(("boosting since", ts(member.premium_since, "D")))
        if member.timed_out_until:
            extra.append(("Timed out until", ts(member.timed_out_until, "f")))
        roles = [r.mention for r in reversed(member.roles[1:])]
        if roles:
            more = f" and {len(roles) - 12} more" if len(roles) > 12 else ""
            extra.append((f"Roles ({len(roles)})", " ".join(roles[:12]) + more))
    if badges:
        extra.append(("Badges", ", ".join(badges)))
    handle = f"@{member.name}" + ("   Bot" if member.bot else "")
    return Card(
        title=member.display_name,
        description=f"{handle}   `{member.id}`",
        accent=colour,
        thumbnail=member.display_avatar.url,
        blocks=[stats(dates), *fields(extra)],
        media=[banner] if banner else (),
    )


def avatar_card(member: discord.Member | discord.User) -> Card:
    links = [link(fmt, member.display_avatar.replace(format=fmt, size=1024).url) for fmt in ("png", "webp")]
    if member.display_avatar.is_animated():
        links.append(link("gif", member.display_avatar.replace(format="gif", size=1024).url))
    return Card(title=member.display_name, accent=theme.ACCENT, media=[member.display_avatar.replace(size=1024).url], actions=links)


def server_card(guild: discord.Guild, *, humans: int, bots: int) -> Card:
    people = [("owner", f"<@{guild.owner_id}>"), ("created", ts(guild.created_at, "D"))]
    counts = [("members", f"{humans:,}"), ("bots", bots), ("roles", len(guild.roles) - 1), ("boosts", f"{guild.premium_subscription_count} (level {guild.premium_tier})")]
    channels = [("text", len(guild.text_channels)), ("voice", len(guild.voice_channels)), ("categories", len(guild.categories))]
    return Card(
        title=guild.name,
        description=(clip(guild.description, 300) + "\n" if guild.description else "") + f"`{guild.id}`",
        accent=theme.ACCENT,
        thumbnail=guild.icon.url if guild.icon else theme.LOGO_URL,
        blocks=[stats(people), stats(counts), stats(channels)],
        media=[guild.banner.url] if guild.banner else (),
    )


def role_card(role: discord.Role) -> Card:
    perms = [name.replace("_", " ") for name, on in role.permissions if on and name in KEY_PERMISSIONS]
    top = [("members", f"{len(role.members):,}"), ("position", role.position), ("colour", f"#{role.colour.value:06x}" if role.colour.value else "default")]
    flags = [("created", ts(role.created_at, "D")), ("shown separately", "yes" if role.hoist else "no"), ("mentionable", "yes" if role.mentionable else "no")]
    return Card(
        title=role.name,
        description=f"{role.mention}   `{role.id}`",
        accent=role.colour.value or theme.ACCENT,
        blocks=[stats(top), stats(flags), *fields([("Key permissions", ", ".join(perms) or "None")])],
    )


KEY_PERMISSIONS = {"administrator", "manage_guild", "manage_roles", "manage_channels", "manage_messages", "kick_members", "ban_members", "moderate_members", "mention_everyone"}


def ping_card(gateway_ms: float, api_ms: float | None, uptime: str) -> Card:
    rows = [("Gateway", f"{gateway_ms:.0f} ms"), ("Response", f"{api_ms:.0f} ms" if api_ms is not None else None), ("Uptime", uptime)]
    return Card(title="Pong", blocks=[stats([(k, v) for k, v in rows if v])], accent=theme.OK)


def bot_card(*, servers: int, members: int, uptime: str, commands: int, python: str, library: str, version: str) -> Card:
    rows = [("Version", version), ("Servers", f"{servers:,}"), ("Members", f"{members:,}"), ("Commands", commands), ("Uptime", uptime)]
    return Card(
        title="Fiordland Bot",
        description="The bot for the Fiordland Linux community. Support, moderation, tickets and a bit of fun.",
        thumbnail=theme.LOGO_URL,
        blocks=[stats(rows), f"-# Running on Python {python} and discord.py {library}"],
        actions=[link("Website", theme.SITE, "external"), link("Source", theme.GITHUB, "branch")],
    )


def afk_set_card(reason: str | None) -> Card:
    return Card(description="You are marked as away. Send a message to come back." + (f"\nReason: {clip(reason, 200)}" if reason else ""), accent=theme.MUTED)


def afk_notice(name: str, reason: str | None, since: int) -> Card:
    text = f"**{name}** is away since {ts(since, 'R')}" + (f": {clip(reason, 200)}" if reason else ".")
    return Card(description=text, accent=theme.MUTED)


def welcome_back_card(since: int) -> Card:
    text = f"Welcome back. You were away for {format_duration(max(1, int(time.time()) - since))}."
    return Card(description=text, accent=theme.OK)


def reminder_set_card(message: str, due_at: int, rid: int) -> Card:
    return Card(
        title="Reminder set",
        description=clip(message, 600),
        accent=theme.OK,
        blocks=[stats([("when", f"{ts(due_at, 'f')} ({ts(due_at, 'R')})"), ("id", rid)])],
    )


def reminder_due_card(message: str, created_at: int, jump: str | None = None) -> Card:
    return Card(
        title="Reminder",
        description=clip(message, 1500),
        accent=theme.WARN,
        footer=f"You set this {ts(created_at, 'R')}",
        actions=[link("Jump to message", jump)] if jump else [],
    )


def reminders_card(rows: Sequence[dict]) -> Card:
    if not rows:
        return Card(title="Your reminders", description="You have no reminders. Set one with `/remind add`.", accent=theme.MUTED)
    lines = [f"`{r['id']}`  {ts(r['due_at'], 'R')}  {clip(r['message'], 80)}" for r in rows[:15]]
    return Card(title="Your reminders", description="\n".join(lines), accent=theme.ACCENT, footer="Remove one with /remind delete")


def tag_card(name: str, content: str) -> Card:
    return Card(description=content, accent=theme.ACCENT)


def tag_info_card(name: str, author: str, uses: int, created_at: int, size: int) -> Card:
    return Card(title=name, accent=theme.ACCENT, blocks=[stats([("author", author), ("uses", f"{uses:,}"), ("created", ts(created_at, "D")), ("length", f"{size} characters")])])


def tag_list_card(names: Sequence[str]) -> Card:
    if not names:
        return Card(title="Tags", description="There are no tags yet. Staff can add one with `/tag create`.", accent=theme.MUTED)
    return Card(title=f"Tags ({len(names)})", description=", ".join(f"`{n}`" for n in names), accent=theme.ACCENT, footer="Use /tag name to post one")


def poll_card(poll_id: int, question: str, options: Sequence[str], counts: Sequence[int], *, closed: bool, multi: bool, ends_at: int | None, author: str) -> Card:
    total = sum(counts)
    voters = total
    lines = []
    for index, (option, count) in enumerate(zip(options, counts)):
        share = count / total if total else 0
        filled = round(share * BAR)
        lines.append(f"**{clip(option, 80)}**\n{'▰' * filled}{'▱' * (BAR - filled)}  {count} ({share:.0%})")
    status = "Closed" if closed else (f"Closes {ts(ends_at, 'R')}" if ends_at else "Open")
    actions = []
    if not closed:
        for index, option in enumerate(options):
            actions.append(action_button(clip(option, 40), "poll", "vote", f"{poll_id}.{index}"))
        actions.append(action_button("End poll", "poll", "end", poll_id, icon="stop"))
    return Card(
        title=question,
        description="\n\n".join(lines),
        accent=theme.MUTED if closed else theme.ACCENT,
        footer=f"{status}. {voters} {'vote' if voters == 1 else 'votes'}. {'Pick several' if multi else 'Pick one'}. Started by {author}",
        actions=actions,
    )
