"""Colours and constants shared by every message the bot sends."""

from __future__ import annotations

SITE = "https://fiordlandlinux.org"
REPO = "Fiordland-Linux/fiordland"
GITHUB = f"https://github.com/{REPO}"
LOGO_URL = f"{SITE}/assets/brand/icon-192.png"
BANNER_URL = f"{SITE}/assets/og.png"

# Palette taken from the website so the bot and the site read as one product.
ACCENT = 0x3E7DBB
OK = 0x4FA777
WARN = 0xD9A441
DANGER = 0xD25B5B
MUTED = 0x4B5058
INFO = 0x7FB4EA
GOLD = 0xFFC72F

# Discord limits worth naming once.
TEXT_DISPLAY_LIMIT = 4000
VIEW_TEXT_LIMIT = 4000
EMBED_DESCRIPTION_LIMIT = 4096
FIELD_VALUE_LIMIT = 1024
MESSAGE_LIMIT = 2000
