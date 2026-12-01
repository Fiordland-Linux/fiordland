"""Cards for the distribution commands: ISO, packages, install, compare, links, help."""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass

from .. import theme
from ..text import clip, code
from ..ui.kit import Card, Field, fields, link, stats

SOURCE_LABELS = {"fiordland": "Fiordland repo", "core": "Arch core", "extra": "Arch extra", "multilib": "Arch multilib", "aur": "AUR"}

HELP_STEPS = (
    ("Version", "Fiordland version and kernel from `uname -r`"),
    ("Desktop", "Desktop or window manager you are using"),
    ("What happened", "What you did and what you expected"),
    ("Error", "The exact error text, pasted as text and not as a photo"),
    ("Hardware", "CPU, GPU and whether it is a virtual machine"),
)

INSTALL_STEPS = (
    "Write the ISO to a USB stick, in DD image mode if asked",
    "Turn off Secure Boot, boot the stick and try the live session",
    "Run the installer and pick a desktop",
)

COMPARE_ROWS = (
    ("One command for repo, Flathub and AUR", "yes", "no", "no"),
    ("Snapshot before every update", "yes", "yes", "optional"),
    ("Boot an older snapshot from GRUB", "yes", "yes", "optional"),
    ("Migrations bring old installs up to date", "yes", "no", "no"),
    ("Switches to low-end profile by itself", "yes", "no", "no"),
    ("Stable channel pinned to an Arch date", "yes", "no", "by hand"),
    ("Packages rebuilt for x86-64-v3 and v4", "no", "yes", "no"),
    ("Secure Boot signing helper", "no", "yes", "by hand"),
    ("Graphical installer", "yes", "yes", "text menu"),
)


@dataclass(frozen=True)
class PackageHit:
    source: str
    name: str
    version: str
    desc: str = ""
    url: str | None = None


def iso_card(info: dict[str, str]) -> Card:
    return Card(
        title=f"Fiordland {info['date']}",
        description="The latest ISO. Check the checksum before you write it to a stick.",
        thumbnail=theme.LOGO_URL,
        blocks=[
            stats([("size", info["size"]), ("released", info["date"]), ("arch", "x86_64")]),
            *fields([("File", code(info["file"])), ("SHA-256", code(info["sha256"]))]),
        ],
        actions=[
            link("Download ISO", info["url"], "download"),
            link("Verify the download", f"{theme.SITE}/docs/install/", "shield"),
            link("Mirrors", f"{theme.SITE}/mirrors/", "globe"),
        ],
    )


def _hit_line(hit: PackageHit) -> str:
    name = f"[{code(hit.name)}]({hit.url})" if hit.url else code(hit.name)
    line = f"{name} {hit.version}"
    if hit.desc:
        line += f"\n-# {clip(hit.desc, 110)}"
    return line


def package_card(query: str, hits: Sequence[PackageHit]) -> Card:
    """Package search results grouped by where they come from."""
    groups: dict[str, list[PackageHit]] = {}
    for hit in hits:
        groups.setdefault(hit.source, []).append(hit)
    blocks: list[Field | str] = []
    for source, items in groups.items():
        label = SOURCE_LABELS.get(source, source)
        blocks.append(Field(label, "\n".join(_hit_line(h) for h in items)))
    top = hits[0]
    install = f"tawaki install {top.name}"
    return Card(
        title=f"Packages for {query}",
        description=f"Install the top match with `{install}`.",
        blocks=blocks,
        footer=f"{len(hits)} shown, from {len(groups)} source{'s' if len(groups) != 1 else ''}",
        actions=[
            link("Arch packages", f"https://archlinux.org/packages/?q={query}", "package"),
            link("AUR", f"https://aur.archlinux.org/packages?K={query}", "external"),
            link("tawaki docs", f"{theme.SITE}/docs/apps/", "book"),
        ],
    )


def nothing_found(query: str, *, suggest: str | None = None) -> Card:
    from ..ui.kit import info

    hint = f" Try {suggest}." if suggest else ""
    return info(f"Nothing found for {code(query)}.{hint}")


def install_card() -> Card:
    steps = "\n".join(f"{i}. {text}" for i, text in enumerate(INSTALL_STEPS, 1))
    return Card(
        title="Install Fiordland",
        description=steps,
        thumbnail=theme.LOGO_URL,
        blocks=[
            stats([("RAM", "4 GB"), ("disk", "20 GB"), ("USB", "4 GB")]),
            "-# The installer can use a whole disk, or free space next to Windows on a UEFI machine. Back up first.",
        ],
        actions=[
            link("Full guide", f"{theme.SITE}/docs/install/", "book"),
            link("Download", f"{theme.SITE}/download/", "download"),
        ],
    )


def compare_card() -> Card:
    header = f"{'':<42}{'Fiordland':<11}{'CachyOS':<9}Arch"
    lines = [header] + [f"{label:<42}{a:<11}{b:<9}{c}" for label, a, b, c in COMPARE_ROWS]
    table = "```\n" + "\n".join(lines) + "\n```"
    return Card(
        title="Fiordland, CachyOS and Arch",
        description="What each one sets up after a default install. Fiordland sits on top of Arch and keeps its repos.",
        blocks=[table],
        actions=[link("Full comparison", f"{theme.SITE}/why/#compare", "chart"), link("Why Fiordland", f"{theme.SITE}/why/", "book")],
    )


def docs_card() -> Card:
    return Card(
        title="Fiordland links",
        thumbnail=theme.LOGO_URL,
        blocks=[
            Field("Website", theme.SITE),
            Field("Source", theme.GITHUB),
            Field("Package repo", f"{theme.SITE}/repo/x86_64/"),
        ],
        actions=[
            link("Website", theme.SITE, "globe"),
            link("Documentation", f"{theme.SITE}/docs/", "book"),
            link("Source", theme.GITHUB, "branch"),
            link("Packages", f"{theme.SITE}/repo/x86_64/", "package"),
            link("Donate", f"{theme.SITE}/donate/", "heart"),
        ],
    )


def help_card() -> Card:
    body = "\n".join(f"**{i}. {name}**  {text}" for i, (name, text) in enumerate(HELP_STEPS, 1))
    commands = "```\nfiordland report\ninxi -Fxz\njournalctl -b -p err --no-pager | tail -50\n```"
    return Card(
        title="Asking for help",
        description="Include these so we can answer in one go.",
        blocks=[
            body,
            Field("Collect it for me", commands),
            "-# `fiordland report` replaces your user and host names and uploads nothing. Never paste passwords or WiFi keys.",
        ],
        actions=[link("Getting help", f"{theme.SITE}/docs/help/", "wrench"), link("Wiki", f"{theme.SITE}/docs/", "book")],
    )


def faq_card(entry) -> Card:
    return Card(
        title=entry.title,
        description=clip(entry.body, 1700),
        accent=theme.ACCENT,
        actions=[link("Read more", theme.SITE + entry.link, "book")],
    )


def faq_index_card(entries) -> Card:
    lines = "\n".join(f"**{e.title}**  `{e.id}`" for e in entries)
    return Card(title="Fiordland FAQ", description="Run `/faq` with one of these topics.", blocks=[lines], thumbnail=theme.LOGO_URL)


def release_card(title: str, notes: str, url: str, tag: str | None = None) -> Card:
    return Card(
        title=title,
        description=clip(notes, 900) or "A new Fiordland release is out.",
        thumbnail=theme.LOGO_URL,
        blocks=[stats([("release", tag)])] if tag else [],
        actions=[link("Release notes", url, "external"), link("Download", f"{theme.SITE}/download/", "download")],
    )


def status_card(rows: Sequence[tuple[str, bool, str]]) -> Card:
    """rows are (name, healthy, detail)."""
    from ..emoji import emojis

    lines = []
    for name, healthy, detail in rows:
        glyph = emojis("check" if healthy else "cross")
        lines.append(f"{glyph} **{name}**  {detail}".strip())
    ok = all(healthy for _, healthy, _ in rows)
    return Card(
        title="Fiordland status",
        description="\n".join(lines),
        accent=theme.OK if ok else theme.WARN,
        actions=[link("Status of GitHub", "https://www.githubstatus.com", "external")],
    )
