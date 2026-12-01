"""Render the bot's real message payloads as Discord-style screenshots.

The bot builds messages as discord.py objects. This module takes the payloads
those objects serialize to and draws them with HTML and CSS that mimic Discord's
dark theme, then screenshots the result with Chromium. It exists so messages
can be reviewed without a live server and so reviewers can see a change in a
pull request. It is development tooling and is never imported by the bot.

Requires playwright and its Chromium build.
"""

from __future__ import annotations

import html
import re
import tempfile
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

ASSETS = Path(__file__).resolve().parent.parent / "assets"
LOGO = ASSETS / "emoji" / "logo.png"
FAKE_BASE = 900_000_000_000_000_000

CSS = """
*{box-sizing:border-box}
body{margin:0;background:#313338;font-family:Inter,'gg sans',system-ui,sans-serif;color:#dbdee1;-webkit-font-smoothing:antialiased}
.stage{padding:20px 22px;width:__WIDTH__px}
.msg{display:flex;gap:14px;margin-bottom:18px}
.msg:last-child{margin-bottom:0}
.avatar{width:40px;height:40px;border-radius:50%;background:#1e1f22 center/cover;flex:none;margin-top:2px}
.main{min-width:0;flex:1}
.invoke{display:flex;align-items:center;gap:6px;font-size:13px;color:#949ba4;margin:0 0 4px 54px}
.invoke .a{width:16px;height:16px;border-radius:50%;background:#5865f2;display:inline-block}
.invoke b{color:#dbdee1;font-weight:500}.invoke .cmd{color:#00a8fc;font-weight:500}
.head{display:flex;align-items:center;gap:6px;margin-bottom:2px}
.name{font-weight:600;font-size:16px;color:#f2f3f5}
.tag{background:#5865f2;color:#fff;font-size:10px;font-weight:600;border-radius:3px;padding:1px 4px;line-height:13px}
.time{font-size:12px;color:#949ba4}
.text{font-size:16px;line-height:1.375;white-space:pre-wrap;word-wrap:break-word}
.eph{display:flex;align-items:center;gap:5px;font-size:12px;color:#949ba4;margin-top:6px}
.eph svg{width:14px;height:14px}
.eph a{color:#00a8fc}
.container{background:#2b2d31;border:1px solid #3f4147;border-radius:8px;padding:16px;max-width:520px;position:relative;margin-top:4px;overflow:hidden}
.container.accent{border-left:4px solid var(--accent);padding-left:14px}
.container>*+*{margin-top:8px}
.td{font-size:16px;line-height:1.375;word-wrap:break-word}
.td h1{font-size:24px;margin:0;color:#f2f3f5;line-height:1.2}.td h2{font-size:20px;margin:0;color:#f2f3f5;line-height:1.25}.td h3{font-size:16px;margin:0;color:#f2f3f5}
.td h1,.td h2,.td h3{font-weight:700;margin-top:2px}
.sub{font-size:12px;line-height:1.3333;color:#949ba4;display:block}
.sec{display:flex;gap:16px;align-items:flex-start;justify-content:space-between}
.sec .body{flex:1;min-width:0}
.thumb{width:80px;height:80px;border-radius:8px;background:#1e1f22 center/cover;flex:none}
.sep{height:1px;background:#4e5058;margin:8px 0;opacity:.6}.sep.big{margin:16px 0}.sep.inv{background:none;margin:2px 0;height:0}
.gallery{display:grid;gap:4px;border-radius:8px;overflow:hidden}
.gallery.n1{grid-template-columns:1fr}.gallery.n2,.gallery.n4{grid-template-columns:1fr 1fr}.gallery.n3{grid-template-columns:1fr 1fr}
.gallery img{width:100%;display:block;object-fit:cover;max-height:300px}
.row{display:flex;flex-wrap:wrap;gap:8px}
.btn{display:inline-flex;align-items:center;gap:6px;height:32px;padding:2px 16px;border-radius:8px;font-size:14px;font-weight:500;color:#fff;background:#4e5058;white-space:nowrap}
.btn.s1{background:#5865f2}.btn.s3{background:#248046}.btn.s4{background:#da373c}.btn.s5{background:#4e5058}
.btn.dis{opacity:.5}
.btn img.emoji{width:18px;height:18px}
.btn svg{width:14px;height:14px;opacity:.9}
.select{display:flex;align-items:center;justify-content:space-between;height:40px;width:100%;background:#1e1f22;border-radius:8px;padding:0 12px;color:#949ba4;font-size:14px;border:1px solid #1e1f22}
.select svg{width:16px;height:16px}
.select.val{color:#dbdee1}
.embed{background:#2b2d31;border-left:4px solid var(--c,#1e1f22);border-radius:4px;padding:8px 16px 16px 12px;max-width:520px;margin-top:6px;display:grid;grid-template-columns:auto;gap:8px;position:relative}
.embed .ea{display:flex;align-items:center;gap:8px;font-size:14px;font-weight:600;color:#f2f3f5}
.embed .ea img{width:24px;height:24px;border-radius:50%}
.embed .et{font-size:16px;font-weight:600;color:#f2f3f5}.embed .et a{color:#00a8fc}
.embed .ed{font-size:14px;line-height:1.375}
.embed .ef{display:grid;grid-template-columns:repeat(12,1fr);gap:8px}
.embed .fld{grid-column:1/13;min-width:0}.embed .fld.in{grid-column:span 4}.embed .fld.in2{grid-column:span 6}
.embed .fn{font-size:14px;font-weight:600;color:#f2f3f5;margin-bottom:2px}.embed .fv{font-size:14px;line-height:1.375}
.embed .ei{border-radius:4px;max-width:100%;max-height:300px}
.embed .eth{position:absolute;right:16px;top:8px;width:80px;height:80px;border-radius:4px;object-fit:cover}
.embed .eft{display:flex;align-items:center;gap:8px;font-size:12px;color:#949ba4;font-weight:500}.embed .eft img{width:20px;height:20px;border-radius:50%}
.attach{margin-top:6px;border-radius:8px;overflow:hidden;max-width:520px;line-height:0}.attach img{max-width:100%;border-radius:8px;display:block}
code{background:#1e1f22;border-radius:4px;padding:0 .25em;font-family:'JetBrains Mono','DejaVu Sans Mono',monospace;font-size:.85em}
pre{background:#1e1f22;border:1px solid #1a1b1e;border-radius:4px;padding:8px;margin:4px 0;font-family:'JetBrains Mono','DejaVu Sans Mono',monospace;font-size:.82em;white-space:pre-wrap;line-height:1.3}
pre code{background:none;padding:0;border-radius:0}
a{color:#00a8fc;text-decoration:none}
.mention{background:rgba(88,101,242,.3);color:#c9cdfb;border-radius:3px;padding:0 2px;font-weight:500}
img.emoji{width:1.375em;height:1.375em;vertical-align:-0.3em;object-fit:contain}
blockquote{margin:0;padding:0 8px 0 12px;border-left:4px solid #4e5058}
ul,ol{margin:4px 0;padding-left:24px}
.spoiler{background:#1e1f22;color:transparent;border-radius:3px}
.tsx{background:rgba(255,255,255,.06);border-radius:3px;padding:0 2px}
.modal{background:#313338;border-radius:8px;width:440px;box-shadow:0 8px 24px rgba(0,0,0,.4);overflow:hidden}
.modal h4{margin:0;padding:20px 20px 8px;font-size:20px;color:#f2f3f5}
.modal .mb{padding:8px 20px 20px}.modal label{display:block;font-size:12px;font-weight:700;text-transform:uppercase;color:#b5bac1;margin:14px 0 8px}
.modal .inp{background:#1e1f22;border-radius:4px;padding:10px;font-size:16px;color:#dbdee1;min-height:40px}
.modal .inp.ph{color:#6d6f78}.modal .inp.tall{min-height:96px}
.modal .hint{font-size:12px;color:#949ba4;margin-top:6px}
.modal .mf{background:#2b2d31;padding:16px 20px;display:flex;justify-content:flex-end;gap:12px}
.modal .mf .btn{height:38px;padding:2px 22px;border-radius:3px}
"""

ICON_EXTERNAL = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M15 3h6v6M10 14 21 3M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/></svg>'
ICON_CHEVRON = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="m6 9 6 6 6-6"/></svg>'
ICON_EYE = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M2 12s3-7 10-7 10 7 10 7-3 7-10 7-10-7-10-7Z"/><circle cx="12" cy="12" r="3"/></svg>'


@dataclass
class Context:
    """Names the preview should show for ids in mentions and custom emoji."""

    users: dict[int, str] = field(default_factory=dict)
    roles: dict[int, str] = field(default_factory=dict)
    channels: dict[int, str] = field(default_factory=dict)
    emoji: dict[int, str] = field(default_factory=dict)  # id -> asset name
    now: datetime = field(default_factory=lambda: datetime(2026, 11, 30, 14, 32, tzinfo=timezone.utc))
    urls: dict[str, str] = field(default_factory=dict)  # remote url -> local file, for offline previews


def _emoji_src(ctx: Context, emoji_id: int) -> str | None:
    name = ctx.emoji.get(emoji_id)
    return (ASSETS / "emoji" / f"{name}.png").as_uri() if name else None


def inline(text: str, ctx: Context) -> str:
    """Discord inline markdown to HTML."""
    out = html.escape(text, quote=False)
    out = re.sub(r"`([^`\n]+)`", lambda m: f"<code>{m.group(1)}</code>", out)
    out = re.sub(r"\[([^\]]+)\]\((https?://[^)\s]+)\)", r'<a href="\2">\1</a>', out)
    out = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", out)
    out = re.sub(r"(?<![\w*])\*(?!\s)(.+?)(?<!\s)\*(?!\*)", r"<i>\1</i>", out)
    out = re.sub(r"__(.+?)__", r"<u>\1</u>", out)
    out = re.sub(r"~~(.+?)~~", r"<s>\1</s>", out)
    out = re.sub(r"\|\|(.+?)\|\|", r'<span class="spoiler">\1</span>', out)
    out = re.sub(r"&lt;@!?(\d+)&gt;", lambda m: f'<span class="mention">@{html.escape(ctx.users.get(int(m.group(1)), "user"))}</span>', out)
    out = re.sub(r"&lt;@&amp;(\d+)&gt;", lambda m: f'<span class="mention">@{html.escape(ctx.roles.get(int(m.group(1)), "role"))}</span>', out)
    out = re.sub(r"&lt;#(\d+)&gt;", lambda m: f'<span class="mention">#{html.escape(ctx.channels.get(int(m.group(1)), "channel"))}</span>', out)

    def emoji(m: re.Match[str]) -> str:
        src = _emoji_src(ctx, int(m.group(3)))
        return f'<img class="emoji" src="{src}">' if src else ""

    out = re.sub(r"&lt;(a?):(\w+):(\d+)&gt;", emoji, out)

    def stamp(m: re.Match[str]) -> str:
        when = datetime.fromtimestamp(int(m.group(1)), tz=timezone.utc)
        style = m.group(2) or "f"
        delta = int((ctx.now - when).total_seconds())
        if style == "R":
            text = _relative(delta)
        elif style == "t":
            text = when.strftime("%-I:%M %p")
        elif style == "d":
            text = when.strftime("%m/%d/%Y")
        elif style == "D":
            text = when.strftime("%B %-d, %Y")
        elif style == "F":
            text = when.strftime("%A, %B %-d, %Y %-I:%M %p")
        else:
            text = when.strftime("%B %-d, %Y %-I:%M %p")
        return f'<span class="tsx">{text}</span>'

    out = re.sub(r"&lt;t:(\d+)(?::([a-zA-Z]))?&gt;", stamp, out)
    return out


def _relative(delta: int) -> str:
    future = delta < 0
    delta = abs(delta)
    for size, unit in ((31536000, "year"), (2592000, "month"), (86400, "day"), (3600, "hour"), (60, "minute")):
        if delta >= size:
            n = delta // size
            label = f"{n} {unit}{'s' if n != 1 else ''}"
            return f"in {label}" if future else f"{label} ago"
    return "in a few seconds" if future else "a few seconds ago"


def markdown(text: str, ctx: Context, *, small: bool = False) -> str:
    """Block level markdown: headings, subtext, quotes, lists and code blocks."""
    parts: list[str] = []
    pieces = re.split(r"(```[\s\S]*?```)", text)
    for piece in pieces:
        if piece.startswith("```") and piece.endswith("```"):
            body = piece[3:-3]
            body = body.split("\n", 1)[1] if "\n" in body and re.match(r"^[\w+-]*\n", body) else body
            parts.append(f"<pre><code>{html.escape(body.strip(chr(10)))}</code></pre>")
            continue
        lines = piece.split("\n")
        i = 0
        buf: list[str] = []
        while i < len(lines):
            line = lines[i]
            if m := re.match(r"^(#{1,3}) (.*)$", line):
                buf.append(f"<h{len(m.group(1))}>{inline(m.group(2), ctx)}</h{len(m.group(1))}>")
            elif m := re.match(r"^-# (.*)$", line):
                buf.append(f'<span class="sub">{inline(m.group(1), ctx)}</span>')
            elif line.startswith("> "):
                quote = []
                while i < len(lines) and lines[i].startswith("> "):
                    quote.append(inline(lines[i][2:], ctx))
                    i += 1
                buf.append("<blockquote>" + "<br>".join(quote) + "</blockquote>")
                continue
            elif re.match(r"^[-*] ", line):
                items = []
                while i < len(lines) and re.match(r"^[-*] ", lines[i]):
                    items.append(f"<li>{inline(lines[i][2:], ctx)}</li>")
                    i += 1
                buf.append("<ul>" + "".join(items) + "</ul>")
                continue
            elif re.match(r"^\d+\. ", line):
                items = []
                while i < len(lines) and re.match(r"^\d+\. ", lines[i]):
                    items.append(f"<li>{inline(re.sub(r'^\d+\. ', '', lines[i]), ctx)}</li>")
                    i += 1
                buf.append("<ol>" + "".join(items) + "</ol>")
                continue
            else:
                buf.append(inline(line, ctx) + ("" if i == len(lines) - 1 else "<br>"))
            i += 1
        parts.append("".join(buf))
    joined = "".join(parts)
    return re.sub(r"(</(?:h[1-3]|ul|ol|blockquote|pre)>)<br>", r"\1", joined)


def _emoji_html(ctx: Context, emoji: dict | None) -> str:
    if not emoji:
        return ""
    if emoji.get("id"):
        src = _emoji_src(ctx, int(emoji["id"]))
        return f'<img class="emoji" src="{src}">' if src else ""
    return html.escape(emoji.get("name", ""))


def _button(c: dict, ctx: Context) -> str:
    style = c.get("style", 2)
    classes = f"btn s{style}" + (" dis" if c.get("disabled") else "")
    label = html.escape(c.get("label") or "")
    icon = _emoji_html(ctx, c.get("emoji"))
    ext = ICON_EXTERNAL if style == 5 else ""
    return f'<span class="{classes}">{icon}{label}{ext}</span>'


def _select(c: dict, ctx: Context) -> str:
    placeholder = html.escape(c.get("placeholder") or {3: "Make a selection", 5: "Select users", 6: "Select roles", 7: "Select", 8: "Select channels"}.get(c["type"], "Select"))
    return f'<div class="select">{placeholder}{ICON_CHEVRON}</div>'


def _action_row(c: dict, ctx: Context) -> str:
    inner = []
    for child in c.get("components", []):
        if child["type"] == 2:
            inner.append(_button(child, ctx))
        else:
            inner.append(_select(child, ctx))
    if len(inner) == 1 and "select" in inner[0]:
        return inner[0]
    return f'<div class="row">{"".join(inner)}</div>'


_URLS: dict[str, str] = {}


def _media_url(m: dict | str | None) -> str:
    url = m.get("url", "") if isinstance(m, dict) else (m or "")
    return _URLS.get(url, url)


def _component(c: dict, ctx: Context) -> str:
    t = c["type"]
    if t == 10:
        return f'<div class="td">{markdown(c["content"], ctx)}</div>'
    if t == 9:
        body = "".join(f'<div class="td">{markdown(x["content"], ctx)}</div>' for x in c["components"])
        acc = c["accessory"]
        side = ""
        if acc["type"] == 11:
            side = f'<div class="thumb" style="background-image:url(\'{_media_url(acc["media"])}\')"></div>'
        elif acc["type"] == 2:
            side = _button(acc, ctx)
        return f'<div class="sec"><div class="body">{body}</div>{side}</div>'
    if t == 14:
        cls = "sep" + (" big" if c.get("spacing") == 2 else "") + ("" if c.get("divider", True) else " inv")
        return f'<div class="{cls}"></div>'
    if t == 12:
        items = c["items"]
        imgs = "".join(f'<img src="{_media_url(i["media"])}">' for i in items)
        return f'<div class="gallery n{min(len(items), 4)}">{imgs}</div>'
    if t == 1:
        return _action_row(c, ctx)
    if t == 13:
        return f'<div class="row"><span class="btn">{_media_url(c.get("file"))}</span></div>'
    if t == 17:
        accent = c.get("accent_color")
        style = f' style="--accent:#{accent:06x}"' if accent is not None else ""
        cls = "container accent" if accent is not None else "container"
        return f'<div class="{cls}"{style}>' + "".join(_component(x, ctx) for x in c["components"]) + "</div>"
    return ""


def _embed(e: dict, ctx: Context) -> str:
    color = e.get("color")
    style = f' style="--c:#{color:06x}"' if color is not None else ""
    out = [f'<div class="embed"{style}>']
    if a := e.get("author"):
        icon = f'<img src="{_URLS.get(a["icon_url"], a["icon_url"])}">' if a.get("icon_url") else ""
        out.append(f'<div class="ea">{icon}{html.escape(a["name"])}</div>')
    if e.get("title"):
        title = html.escape(e["title"])
        if e.get("url"):
            title = f'<a href="{e["url"]}">{title}</a>'
        out.append(f'<div class="et">{title}</div>')
    if e.get("description"):
        out.append(f'<div class="ed">{markdown(e["description"], ctx)}</div>')
    if e.get("fields"):
        cells = []
        for f in e["fields"]:
            cls = "fld in" if f.get("inline") else "fld"
            cells.append(f'<div class="{cls}"><div class="fn">{inline(f["name"], ctx)}</div><div class="fv">{markdown(f["value"], ctx)}</div></div>')
        out.append(f'<div class="ef">{"".join(cells)}</div>')
    if im := e.get("image"):
        out.append(f'<img class="ei" src="{_media_url(im)}">')
    if th := e.get("thumbnail"):
        out.append(f'<img class="eth" src="{_media_url(th)}">')
    foot = []
    if f := e.get("footer"):
        if f.get("icon_url"):
            foot.append(f'<img src="{_URLS.get(f["icon_url"], f["icon_url"])}">')
        foot.append(html.escape(f["text"]))
    if e.get("timestamp"):
        foot.append("Today at 2:32 PM")
    if foot:
        out.append(f'<div class="eft">{" - ".join(foot) if len(foot) > 1 and not f.get("icon_url") else " ".join(foot)}</div>')
    out.append("</div>")
    return "".join(out)


@dataclass
class Message:
    """One message in a preview. payload is a dict with components, embeds, content."""

    payload: dict[str, Any]
    author: str = "Fiordland"
    invoked: tuple[str, str] | None = None  # (user, command)
    ephemeral: bool = False
    attachments: list[str] = field(default_factory=list)  # image paths or urls
    avatar: str | None = None


def render_message(msg: Message, ctx: Context) -> str:
    _URLS.clear()
    _URLS.update(ctx.urls)
    p = msg.payload
    body = []
    if p.get("content"):
        body.append(f'<div class="text">{markdown(p["content"], ctx)}</div>')
    for e in p.get("embeds", []):
        body.append(_embed(e, ctx))
    for img in msg.attachments:
        src = Path(img).as_uri() if not img.startswith("http") else img
        body.append(f'<div class="attach"><img src="{src}"></div>')
    for c in p.get("components", []):
        body.append(_component(c, ctx))
    if msg.ephemeral:
        body.append(f'<div class="eph">{ICON_EYE}Only you can see this - <a>Dismiss message</a></div>')
    invoke = ""
    if msg.invoked:
        user, cmd = msg.invoked
        invoke = f'<div class="invoke"><span class="a"></span><b>{html.escape(user)}</b> used <span class="cmd">{html.escape(cmd)}</span></div>'
    avatar = msg.avatar or LOGO.as_uri()
    return (
        f'{invoke}<div class="msg"><div class="avatar" style="background-image:url(\'{avatar}\')"></div><div class="main">'
        f'<div class="head"><span class="name">{html.escape(msg.author)}</span><span class="tag">APP</span><span class="time">Today at 2:32 PM</span></div>'
        + "".join(body)
        + "</div></div>"
    )


def render_modal(title: str, inputs: list[tuple[str, str, bool, str]], submit: str = "Submit") -> str:
    """inputs are (label, placeholder_or_value, tall, hint)."""
    rows = []
    for label, text, tall, hint in inputs:
        cls = "inp" + (" tall" if tall else "") + ("" if text and not text.startswith("~") else " ph")
        shown = html.escape(text.lstrip("~"))
        rows.append(f"<label>{html.escape(label)}</label><div class=\"{cls}\">{shown}</div>" + (f'<div class="hint">{html.escape(hint)}</div>' if hint else ""))
    return f'<div class="modal"><h4>{html.escape(title)}</h4><div class="mb">{"".join(rows)}</div><div class="mf"><span class="btn" style="background:none">Cancel</span><span class="btn s1">{html.escape(submit)}</span></div></div>'


def page(inner: str, width: int = 580) -> str:
    return f"<!doctype html><meta charset=utf-8><style>{CSS.replace('__WIDTH__', str(width))}</style><body><div class='stage' id='stage'>{inner}</div>"


def screenshot(document: str, target: Path, scale: float = 2.0) -> None:
    """Write a PNG of the rendered document."""
    from playwright.sync_api import sync_playwright

    with tempfile.TemporaryDirectory() as tmp:
        source = Path(tmp) / "preview.html"
        source.write_text(document)
        with sync_playwright() as play:
            browser = play.chromium.launch()
            tab = browser.new_page(viewport={"width": 700, "height": 400}, device_scale_factor=scale)
            tab.goto(source.as_uri())
            tab.wait_for_load_state("networkidle")
            tab.locator("#stage").screenshot(path=str(target))
            browser.close()


def render(messages: list[Message], target: Path, ctx: Context | None = None, width: int = 580, scale: float = 2.0) -> None:
    ctx = ctx or Context()
    screenshot(page("".join(render_message(m, ctx) for m in messages), width), Path(target), scale)
