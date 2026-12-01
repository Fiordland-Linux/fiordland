"""Build the preview gallery. Run from the bot directory:

    python3 tools/gallery.py [output-dir]
"""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
sys.path.insert(0, str(Path(__file__).resolve().parent))

import preview  # noqa: E402
from fiordland_bot import emoji  # noqa: E402
from fiordland_bot.cards import distro  # noqa: E402
from fiordland_bot.ui import kit  # noqa: E402

OUT = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parent.parent / "previews"


def payload(view) -> dict:
    return {"components": view.to_components()}


def setup_emoji() -> preview.Context:
    ctx = preview.Context()
    for i, name in enumerate(emoji.asset_names()):
        emoji.emojis.register(name, preview.FAKE_BASE + i)
        ctx.emoji[preview.FAKE_BASE + i] = name
    from fiordland_bot import theme

    ctx.urls[theme.LOGO_URL] = (preview.LOGO).as_uri()
    ctx.users.update({1: "taz", 2: "apollo", 3: "Fiordland"})
    ctx.channels.update({10: "general", 11: "support", 12: "mod-log", 13: "rules", 14: "announcements"})
    ctx.roles.update({20: "Moderator", 21: "Security"})
    return ctx


SAMPLES = []
_PANEL: dict = {}


def sample(name: str, invoked: str | None = None, ephemeral: bool = False):
    def deco(fn):
        SAMPLES.append((name, invoked, ephemeral, fn))
        return fn

    return deco


@sample("iso", "/iso")
def _iso():
    return payload(distro.iso_card({"file": "fiordland-2026.11.23-x86_64.iso", "size": "2.8 GB", "date": "2026.11.23", "sha256": "9f2c1a7e4b6d03a58c91e0f7d2b4a6c8e1f3057a9b2d4c6e8f0a1b3c5d7e9f02", "url": "https://fiordlandlinux.org/iso/x.iso"}))


@sample("pkg", "/pkg name: firefox")
def _pkg():
    hits = [
        distro.PackageHit("fiordland", "firefox-fiord", "139.0-2", "Firefox with Fiordland defaults"),
        distro.PackageHit("extra", "firefox", "139.0.1-1", "Fast, Private and Safe Web Browser", "https://archlinux.org/packages/extra/x86_64/firefox/"),
        distro.PackageHit("extra", "firefox-developer-edition", "140.0b3-1", "Developer Edition of the Firefox browser", "https://archlinux.org/packages/extra/x86_64/firefox-developer-edition/"),
        distro.PackageHit("aur", "firefox-nightly-bin", "141.0a1-1", "Standalone web browser from mozilla.org, nightly build"),
    ]
    return payload(distro.package_card("firefox", hits))


@sample("install", "/install")
def _install():
    return payload(distro.install_card())


@sample("compare", "/compare")
def _compare():
    return payload(distro.compare_card())


@sample("docs", "/docs")
def _docs():
    return payload(distro.docs_card())


@sample("helpme", "/helpme")
def _help():
    return payload(distro.help_card())


@sample("release")
def _release():
    return payload(distro.release_card("Fiordland 1.0.4", "Fixes the rollback menu on machines with two Btrfs disks and updates linux-fiord to 7.3.6.", "https://github.com/Fiordland-Linux/fiordland/releases", "1.0.4"))


for _name, _inv in (("config-overview", "/config"), ("config-logging", None), ("config-tickets", None), ("config-automod", None), ("config-events", None), ("config-channel-picker", None)):
    SAMPLES.append((_name, _inv, True, lambda n=_name: _PANEL[n]))


@sample("notices")
def _notices():
    return payload(kit.ok("Case 118 created. Timed out `taz` for 1 hour."))


def _run(coro):
    import asyncio

    return asyncio.run(coro)


def _panel_samples():
    """Pages of the config panel, built by the real code against a fake server."""
    import tempfile
    from pathlib import Path as P

    sys.path.insert(0, str(P(__file__).resolve().parent.parent))
    from tests.fakes import make_bot, make_guild
    from fiordland_bot.cogs.config import Panel
    from fiordland_bot.events import CATEGORIES
    from fiordland_bot.settings import SCHEMA

    async def go():
        with tempfile.TemporaryDirectory() as tmp:
            bot = await make_bot(P(tmp))
            await bot.settings.set(1, "log.channel.default", 11)
            await bot.settings.set(1, "log.channel.moderation", 11)
            await bot.settings.set(1, "tickets.enabled", True)
            await bot.settings.set(1, "welcome.enabled", True)
            await bot.settings.set(1, "welcome.channel", 10)
            await bot.settings.set(1, "general.staff_roles", [20])
            await bot.settings.set(1, "automod.enabled", True)
            panel = Panel(bot, make_guild(), 1)
            back = lambda n=None: panel.overview()  # noqa: E731
            out = {
                "config-overview": panel.overview(),
                "config-logging": panel.module("logging"),
                "config-tickets": panel.module("tickets"),
                "config-automod": panel.module("automod", "Spam window saved."),
                "config-events": panel.events_editor(SCHEMA["log.events"], "moderation", back),
                "config-channel-picker": panel.picker(SCHEMA["log.channel.default"], 11, back),
            }
            payloads = {k: payload(v) for k, v in out.items()}
            await bot.close()
            return payloads

    return _run(go())


def build(only: set[str] | None = None) -> list[Path]:
    ctx = setup_emoji()
    _PANEL.update(_panel_samples())
    OUT.mkdir(parents=True, exist_ok=True)
    written = []
    for name, invoked, ephemeral, fn in SAMPLES:
        if only and name not in only:
            continue
        msg = preview.Message(fn(), invoked=("taz", invoked) if invoked else None, ephemeral=ephemeral)
        target = OUT / f"{name}.png"
        preview.render([msg], target, ctx)
        written.append(target)
    return written


if __name__ == "__main__":
    for path in build():
        print(path)
