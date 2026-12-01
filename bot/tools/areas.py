"""Preview sheets for the newer features, drawn by the real card code.

    python3 tools/areas.py [output-dir] [area ...]

Each area becomes one PNG with several messages stacked the way they would
appear in a channel. Nothing here talks to Discord.
"""

from __future__ import annotations

import asyncio
import random
import sys
import tempfile
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import MagicMock

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import discord  # noqa: E402
import preview  # noqa: E402
from gallery import setup_emoji  # noqa: E402

from fiordland_bot.cards import community, economy, embeds as embed_cards, utility, welcome  # noqa: E402
from fiordland_bot.images import welcome as welcome_image  # noqa: E402
from fiordland_bot.services import games  # noqa: E402
from fiordland_bot.services.economy import Wallet  # noqa: E402
from fiordland_bot.services.embeds import EmbedDoc  # noqa: E402

OUT = Path(sys.argv[1]) if len(sys.argv) > 1 else ROOT / "previews"
WHEN = datetime(2026, 11, 30, 14, 32, tzinfo=timezone.utc)
AVATAR = "https://cdn.example/avatar.png"
TMP = Path(tempfile.mkdtemp())


def card(view, invoked=None, ephemeral=False, **kw):
    return preview.Message({"components": view.to_components()}, invoked=("taz", invoked) if invoked else None, ephemeral=ephemeral, **kw)


def classic(content, embeds, view=None, invoked=None, ephemeral=False):
    payload = {"content": content, "embeds": [e.to_dict() for e in embeds], "components": view.to_components() if view else []}
    return preview.Message(payload, invoked=("taz", invoked) if invoked else None, ephemeral=ephemeral)


def avatar_obj():
    av = MagicMock()
    av.url = AVATAR
    av.replace.return_value = av
    av.is_animated.return_value = False
    return av


def member(name="taz", uid=1, colour=0x3E7DBB, bot=False):
    m = MagicMock(spec=discord.Member)
    m.display_name, m.name, m.id, m.bot = name, name, uid, bot
    m.colour = discord.Colour(colour)
    m.created_at, m.joined_at = WHEN - timedelta(days=1460), WHEN - timedelta(days=412)
    m.premium_since, m.timed_out_until = WHEN - timedelta(days=90), None
    m.display_avatar = avatar_obj()
    m.roles = [SimpleNamespace(mention="@everyone")] + [SimpleNamespace(mention=f"<@&{i}>") for i in (22, 20)]
    m.mention = f"<@{uid}>"
    m.guild = SimpleNamespace(id=1, name="Fiordland", member_count=1281)
    return m


async def slice_builder():
    """The real builder panel against a fake server."""
    from fiordland_bot.cogs.embeds import Builder, Embeds
    from fiordland_bot.services.embeds import starter
    from tests.fakes import make_bot, make_guild

    with tempfile.TemporaryDirectory() as tmp:
        bot = await make_bot(Path(tmp))
        guild = make_guild()
        guild.member_count = 1281
        interaction = SimpleNamespace(user=member(), guild=guild, channel=guild.get_channel(10))
        cog = Embeds(bot)
        doc = EmbedDoc(
            title="Fiordland 1.0.4 is out",
            description="This release fixes the rollback menu on machines with two Btrfs disks and updates the kernel to 7.3.6.\n\nRun `tawaki upgrade` to get it, or grab the new ISO from the website.",
            url="https://fiordlandlinux.org",
            author_name="Fiordland Linux",
            author_icon=AVATAR,
            footer_text="Released 30 November",
            thumbnail=AVATAR,
            timestamp=True,
            fields=[{"name": "Kernel", "value": "linux-fiord 7.3.6", "inline": True}, {"name": "Installer", "value": "rawaru 0.9.2", "inline": True}, {"name": "Size", "value": "2.8 GB", "inline": True}],
            buttons=[{"label": "Download", "url": "https://fiordlandlinux.org/iso"}, {"label": "Release notes", "url": "https://github.com/Fiordland-Linux/fiordland/releases"}],
        )
        out = {}
        b = Builder(cog, interaction, doc)
        out["embed"] = b.payload()
        card_doc = EmbedDoc(**{**doc.__dict__, "style": "card", "timestamp": False})
        out["card"] = Builder(cog, interaction, card_doc).payload()
        blank = Builder(cog, interaction, starter("Fiordland"))
        out["blank"] = blank.payload()
        sent = doc.to_embed({"server": "Fiordland"})
        sent_view = discord.ui.View()
        for item in doc.link_buttons():
            sent_view.add_item(item)
        out["sent_embed"] = (sent, sent_view)
        out["sent_card"] = embed_cards.doc_card(card_doc)
        await bot.close()
        return out


def build_areas(ctx):
    now = int(WHEN.timestamp())
    users = ctx.users
    users.update({1: "taz", 2: "apollo", 3: "Fiordland", 4: "kea", 5: "moa"})
    ctx.roles.update({22: "Contributor"})
    ctx.urls[AVATAR] = preview.LOGO.as_uri()
    areas: dict[str, list[preview.Message]] = {}

    # Welcome ------------------------------------------------------------------------
    png = TMP / "welcome.png"
    png.write_bytes(welcome_image.render(avatar=__import__("PIL.Image", fromlist=["Image"]).open(ROOT / "assets" / "logo.png").convert("RGBA"), name="kea", detail="Member 1,281"))
    ctx.urls["attachment://welcome.png"] = png.as_uri()
    links = [("Rules", "https://discord.com/channels/1/13", "book"), ("Get help", "https://discord.com/channels/1/11", "message")]
    text = "Welcome to Fiordland, <@4>. You are member 1,281."
    areas["welcome"] = [
        card(welcome.welcome_card(text, avatar=AVATAR, with_image=True, links=links)),
        card(welcome.welcome_card(text, avatar=AVATAR, with_image=False, links=links)),
        card(welcome.leave_card("moa left Fiordland.")),
        card(welcome.verify_card("Fiordland", rules_url="https://discord.com/channels/1/13")),
        card(welcome.dm_card("Welcome to Fiordland. Read the rules first, then ask for help in the support channel with the details `/helpme` lists.", "Fiordland", AVATAR), ephemeral=False),
    ]

    # Utility ------------------------------------------------------------------------
    guild = MagicMock()
    guild.name, guild.id, guild.description, guild.owner_id = "Fiordland", 1, "The community for Fiordland Linux.", 1
    guild.icon, guild.banner = SimpleNamespace(url=AVATAR), None
    guild.created_at = WHEN - timedelta(days=700)
    guild.text_channels, guild.voice_channels, guild.categories = [0] * 31, [0] * 6, [0] * 8
    guild.roles, guild.premium_subscription_count, guild.premium_tier = [0] * 24, 14, 2
    role = MagicMock(spec=discord.Role)
    role.name, role.id, role.mention, role.position, role.hoist, role.mentionable = "Moderator", 20, "<@&20>", 12, True, False
    role.colour, role.created_at, role.members = discord.Colour(0x4FA777), WHEN - timedelta(days=500), [0] * 6
    role.permissions = discord.Permissions(kick_members=True, ban_members=True, moderate_members=True, manage_messages=True)
    reminders = [{"id": 14, "message": "Test the new ISO on the ThinkPad", "due_at": now + 3 * 3600}, {"id": 15, "message": "Review the tawaki pull request", "due_at": now + 86400}]
    poll = utility.poll_card(7, "Which desktop should the next ISO ship?", ["KDE Plasma", "GNOME", "Hyprland", "Cosmic"], [41, 23, 37, 9], closed=False, multi=False, ends_at=now + 5 * 3600, author="<@2>")
    areas["utility"] = [
        card(utility.user_card(member()), "/userinfo"),
        card(utility.server_card(guild, humans=1262, bots=19), "/serverinfo"),
        card(utility.role_card(role), "/roleinfo role: Moderator"),
        card(utility.avatar_card(member()), "/avatar"),
        card(utility.ping_card(38, 112, "6 days, 4 hours"), "/ping", ephemeral=True),
        card(utility.bot_card(servers=1, members=1281, uptime="6 days, 4 hours", commands=63, python="3.12.3", library="2.7.1", version="2.0"), "/botinfo"),
        card(utility.afk_set_card("Compiling a kernel"), "/afk reason: Compiling a kernel", ephemeral=True),
        card(utility.afk_notice("apollo", "Compiling a kernel", now - 2400)),
        card(utility.reminder_set_card("Test the new ISO on the ThinkPad", now + 3 * 3600, 14), "/remind add", ephemeral=True),
        card(utility.reminder_due_card("Test the new ISO on the ThinkPad", now - 3 * 3600, "https://discord.com/channels/1/10/2")),
        card(utility.reminders_card(reminders), "/remind list", ephemeral=True),
        card(utility.tag_card("grub", "If you land in a GRUB rescue prompt after an update, boot the ISO, mount your root and run `fiordland repair`. It reinstalls the bootloader and rebuilds the config."), "/tag show name: grub"),
        card(utility.tag_list_card(["grub", "nvidia", "secureboot", "dualboot", "wifi", "btrfs-snapshots", "report"]), "/tag list", ephemeral=True),
        card(poll, "/poll create"),
    ]

    # Community ----------------------------------------------------------------------
    areas["community"] = [
        card(community.suggestion_card(31, "Add a /wiki command that searches the Arch wiki and our own docs at the same time.", "<@4>", "open", 27, 3, avatar=AVATAR, created_at=now - 7200)),
        card(community.suggestion_card(29, "Pin the latest ISO checksum in the downloads channel.", "<@5>", "approved", 44, 1, avatar=AVATAR, decided_by="<@2>", reason="Done in #downloads, thanks.", created_at=now - 86400 * 3)),
        card(community.starboard_card(6, member("kea", 4), "Booted the Fiordland ISO on a 2012 ThinkPad and the Wi-Fi just worked. Not touching anything.", "https://discord.com/channels/1/10/3", channel="<#10>")),
        card(community.role_menu_card("Pick your roles", "Choose any that fit. Open the menu again to change them.", [discord.SelectOption(label="Announcements", value="1"), discord.SelectOption(label="Release testers", value="2"), discord.SelectOption(label="Hyprland", value="3")])),
        card(community.issue_card("Fiordland-Linux/tawaki", {"title": "tawaki upgrade stalls when the mirror returns a 304", "number": 84, "state": "open", "html_url": "https://github.com/Fiordland-Linux/tawaki/issues/84", "labels": [{"name": "bug"}, {"name": "repo"}], "user": {"login": "apollo"}, "comments": 5, "body": "After the 12 November sync, tawaki upgrade hangs on the first mirror and never tries the second one."})),
        card(community.issue_card("Fiordland-Linux/fiordland", {"title": "Add a rollback entry to the boot menu", "number": 61, "state": "closed", "html_url": "https://github.com/Fiordland-Linux/fiordland/pull/61", "labels": [{"name": "enhancement"}], "user": {"login": "taz"}, "comments": 12, "pull_request": {"merged_at": "2026-11-20T00:00:00Z"}, "body": "Adds a snapshot entry to the Btrfs boot menu."})),
    ]

    # Economy ------------------------------------------------------------------------
    cur = "krill"
    wallet = Wallet(1, 4820, 12000, 6, now, now, 21400, 14900, 187)
    leaders = [Wallet(2, 90210, 40000, 9, 0, 0, 0, 0, 0), Wallet(1, 4820, 12000, 6, 0, 0, 0, 0, 0), Wallet(4, 9000, 2100, 3, 0, 0, 0, 0, 0), Wallet(5, 6400, 0, 1, 0, 0, 0, 0, 0)]
    bj = games.Blackjack(250, random.Random(1))
    bj.player, bj.dealer, bj.finished = [("9", "spades"), ("7", "hearts")], [("K", "clubs"), ("6", "diamonds")], False
    done_bj = games.Blackjack(250, random.Random(1))
    done_bj.player, done_bj.dealer, done_bj.deck = [("10", "spades"), ("9", "hearts")], [("10", "clubs"), ("7", "diamonds")], []
    done_bj.stand()
    ctx_user = member()
    neo = economy.neofetch_card("taz@fiordland", [("OS", "Fiordland Linux x86_64"), ("Host", "Fiordland server"), ("Kernel", "linux-fiord"), ("Uptime", "1 year, 2 months"), ("Packages", "812 (tawaki)"), ("Shell", "fish"), ("DE", "Hyprland"), ("Terminal", "foot"), ("Memory", "3120 MiB / 15.4 GiB")], ["    .--.   ", "   |o_o |  ", "   |:_/ |  ", "  //   \\ \\ ", " (|     | )", "/'\\_   _/`\\", "\\___)=(___/"])
    areas["economy"] = [
        card(economy.balance_card(ctx_user, wallet, 2, cur), "/balance", ephemeral=True),
        card(economy.daily_card(650, 6, 5470, cur), "/daily", ephemeral=True),
        card(economy.work_card("You tracked down a missing dependency.", 187, 5007, cur), "/work", ephemeral=True),
        card(economy.leaderboard_card([(i, w) for i, w in enumerate(leaders, 1)], cur, total=212, viewer_rank=2), "/leaderboard"),
        card(economy.transfer_card("<@1>", "<@4>", 250, cur), "/pay member: kea amount: 250"),
    ]
    areas["games"] = [
        card(economy.game_card("Slots", economy.slots_scene(["star", "star", "star"]), 7250, 12070, cur, bet=250), "/slots bet: 250"),
        card(economy.game_card("Slots", economy.slots_scene(["cpu", "disc", "cpu"]), -250, 4570, cur, bet=250), "/slots bet: 250"),
        card(economy.game_card("Coin flip", economy.coin_scene("heads", "heads"), 195, 5015, cur, bet=200), "/coinflip bet: 200 call: Heads"),
        card(economy.game_card("Dice", economy.dice_scene("over 7", (4, 6)), 300, 5120, cur, bet=250), "/dice bet: 250 guess: Over 7"),
        card(economy.game_card("Roulette", economy.roulette_scene("17", 22), -100, 4720, cur, bet=100), "/roulette bet: 100 on: 17"),
        card(economy.blackjack_card(bj, 1, cur), "/blackjack bet: 250"),
        card(economy.blackjack_card(done_bj, 1, cur, balance=5070, net=-250, label="lose")),
        card(economy.trivia_card("Which signal does kill send by default?", ["SIGKILL", "SIGTERM", "SIGHUP", "SIGSTOP"], 1, "a1b2c3", "medium", cur), "/trivia"),
        card(economy.trivia_card("Which signal does kill send by default?", ["SIGKILL", "SIGTERM", "SIGHUP", "SIGSTOP"], 1, "a1b2c3", "medium", cur, answered=1, correct=1, balance=5150)),
        card(neo, "/neofetch"),
    ]
    areas["utility-info"], areas["utility-tools"] = areas["utility"][:6], areas["utility"][6:]
    areas["games-slots-dice"], areas["games-cards"] = areas["games"][:5], areas["games"][5:]
    del areas["utility"], areas["games"]
    return areas


def build_builder(areas):
    out = asyncio.run(slice_builder())
    e, c, b = out["embed"], out["card"], out["blank"]
    areas["builder"] = [
        classic(e["content"], e["embeds"] and [discord.Embed.from_dict(x.to_dict()) for x in e["embeds"]], e["view"], "/embed create", True),
        card(c["view"], ephemeral=True),
        classic(b["content"], b["embeds"], b["view"], ephemeral=True),
    ]
    sent, sent_view = out["sent_embed"]
    areas["builder-output"] = [classic(None, [sent], sent_view), card(out["sent_card"])]
    return areas


MODALS = {
    "modal-text": ("Text", [("Title", "Fiordland 1.0.4 is out", False, ""), ("Description", "This release fixes the rollback menu on machines with two Btrfs disks...", True, "Markdown works. Placeholders: {server} {channel} {count} {user}"), ("Title link", "https://fiordlandlinux.org", False, ""), ("Message text above the embed", "~Optional", True, "")]),
    "modal-field": ("Add a field", [("Name", "~Kernel", False, ""), ("Value", "~linux-fiord 7.3.6", True, ""), ("Show next to other fields", "Yes, side by side", False, "")]),
    "modal-color": ("Color", [("Hex code or name", "#3e7dbb", False, "amber, black, blue, gold, green, grey, orange, pink, purple, red, sky, teal, white")]),
}


def main() -> None:
    wanted = set(sys.argv[2:])
    ctx = setup_emoji()
    ctx.now = WHEN
    areas = build_areas(ctx)
    build_builder(areas)
    OUT.mkdir(parents=True, exist_ok=True)
    order = ["welcome", "utility-info", "utility-tools", "community", "builder", "builder-output", "economy", "games-slots-dice", "games-cards"]
    for number, name in enumerate(order, 11):
        if wanted and name not in wanted:
            continue
        target = OUT / f"{number}-{name}.png"
        preview.render(areas[name], target, ctx)
        print(target)
    if not wanted or "modals" in wanted:
        for name, (title, inputs) in MODALS.items():
            target = OUT / f"{name}.png"
            preview.screenshot(preview.page(preview.render_modal(title, inputs, "Submit"), 460), target)
            print(target)


if __name__ == "__main__":
    main()
