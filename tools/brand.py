"""Build every logo, icon and image from the sources in brand/.

    python tools/brand.py

Needs: Pillow, fonttools, brotli and rsvg-convert (librsvg).
"""
import io
import subprocess
from pathlib import Path

from fontTools.ttLib import TTFont
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "brand"
BRAND = ROOT / "web/assets/brand"

# the only colours the brand uses, all taken from the logo
BLUE = (32, 103, 183)
INK = (29, 29, 30)
WHITE = (254, 254, 254)
YELLOW = (253, 206, 35)


def render(svg, width):
    out = subprocess.run(["rsvg-convert", str(svg), "-w", str(width)], check=True, capture_output=True).stdout
    return Image.open(io.BytesIO(out)).convert("RGBA")


def badge(x, y, w, h):
    svg = (SRC / "logo-circle.svg").read_text()
    body = svg[svg.index(">", svg.index("<svg")) + 1:svg.rindex("</svg>")]
    return f'<svg x="{x}" y="{y}" width="{w}" height="{h}" viewBox="30 18 1183 1183">{body}</svg>'


def from_template(name, geom):
    return (SRC / name).read_text().replace("@@BADGE@@", badge(*geom))


def font(path, size, weight=None):
    tf = TTFont(path)
    tf.flavor = None
    buf = io.BytesIO()
    tf.save(buf)
    buf.seek(0)
    f = ImageFont.truetype(buf, size)
    if weight:
        f.set_variation_by_axes([max(14, min(32, size)), weight])  # Inter's axes are opsz, then wght
    return f


def inter(size, weight=700):
    return font(ROOT / "web/assets/fonts/inter.woff2", size, weight)


def cover(img, w, h):
    s = max(w / img.width, h / img.height)
    img = img.resize((round(img.width * s), round(img.height * s)), Image.LANCZOS)
    left, top = (img.width - w) // 2, (img.height - h) // 2
    return img.crop((left, top, left + w, top + h))


def shade(img, amount):
    return Image.blend(img, Image.new("RGB", img.size, INK), amount)


def pixel_portrait():
    """The penguin from the logo as a 25 px tile, snapped to the logo's own colours."""
    full = render(SRC / "logo-circle.svg", 200)
    inner = full.crop((32, 32, 168, 168)).convert("RGB").resize((25, 25), Image.LANCZOS)
    palette = [BLUE, INK, WHITE, YELLOW, (251, 123, 76), (217, 29, 30)]
    px = inner.load()
    for y in range(25):
        for x in range(25):
            px[x, y] = min(palette, key=lambda c: sum((a - b) ** 2 for a, b in zip(c, px[x, y])))
    return inner


def pixel_text(d, xy, text, f, fill):
    """Draw one character at a time so the font cannot merge letters into ligatures."""
    x, y = xy
    for ch in text:
        d.text((round(x), y), ch, font=f, fill=fill)
        x += f.getlength(ch)


def badge_gif(path):
    """88x31 "powered by" button: shines once every few seconds, then rests."""
    face = font(SRC / "pixelify-sans-700.woff2", 12)
    small = font(SRC / "pixelify-sans-700.woff2", 8)
    portrait = pixel_portrait()
    frames = []
    total = 30
    for i in range(total):
        im = Image.new("RGB", (88, 31), INK)
        d = ImageDraw.Draw(im)
        d.fontmode = "1"
        d.rectangle((0, 0, 87, 30), outline=BLUE)
        im.paste(portrait, (3, 3))
        pixel_text(d, (31, 2), "powered by", small, WHITE)
        pixel_text(d, (30, 9), "fiordland", face, BLUE)
        pixel_text(d, (31, 21), "linux", small, WHITE)
        # a diagonal glint crosses the badge between frames 4 and 20
        pos = (i - 4) * 7 - 8
        if 0 <= i - 4 <= 16:
            px = im.load()
            for y in range(2, 29):
                for x in range(2, 86):
                    if abs((x + y) - pos) <= 1 and px[x, y] in (BLUE, YELLOW):
                        px[x, y] = YELLOW if px[x, y] == BLUE else WHITE
        frames.append(im.quantize(8, dither=Image.Dither.NONE))
    frames[0].save(path, save_all=True, append_images=frames[1:], duration=[90] * (total - 1) + [900],
                   loop=0, optimize=True, disposal=1)


def main():
    BRAND.mkdir(parents=True, exist_ok=True)
    circle_svg = (SRC / "logo-circle.svg").read_bytes()
    (BRAND / "mark.svg").write_bytes(circle_svg)
    (BRAND / "favicon.svg").write_bytes(circle_svg)
    circle = render(SRC / "logo-circle.svg", 512)
    circle.save(BRAND / "icon-512.png", optimize=True)
    circle.resize((192, 192), Image.LANCZOS).save(BRAND / "icon-192.png", optimize=True)
    circle.resize((256, 256), Image.LANCZOS).save(BRAND / "favicon.ico", sizes=[(16, 16), (32, 32), (48, 48), (64, 64)])
    tile = Image.new("RGBA", (180, 180), INK)
    tile.alpha_composite(render(SRC / "logo-square.svg", 180))
    tile.convert("RGB").save(BRAND / "apple-touch-icon.png", optimize=True)

    lock = (67.96, 0, 64, 64)
    (BRAND / "lockup-dark.svg").write_text(from_template("lockup-dark.template.svg", lock))
    (BRAND / "lockup.svg").write_text(from_template("lockup-light.template.svg", lock))
    banner = (223.95, 26.4, 177.1, 177.1)
    (ROOT / ".github/banner-dark.svg").write_text(from_template("banner-dark.template.svg", banner))
    (ROOT / ".github/banner-light.svg").write_text(from_template("banner-light.template.svg", banner))

    wall = Image.open(SRC / "wallpaper-source.png").convert("RGB")
    wall.resize((3840, 2160), Image.LANCZOS).save(ROOT / "packages/fiordland-desktop/files/wallpaper.png", optimize=True)
    wall.resize((1920, 1080), Image.LANCZOS).save(ROOT / "crest/assets/wallpaper.webp", quality=88)
    cover(shade(wall, 0.35), 640, 480).save(ROOT / "iso/syslinux/splash.png", optimize=True)

    og = shade(cover(wall, 1200, 630), 0.55)
    mark = render(SRC / "logo-circle.svg", 250)
    og.paste(mark, (475, 70), mark)
    d = ImageDraw.Draw(og)
    for text, f, y in (("Fiordland Linux", inter(88), 340),
                       ("Based on Arch, with its own installer, package manager and shell.", inter(30, 500), 470)):
        d.text(((1200 - d.textlength(text, font=f)) / 2, y), text, font=f, fill=WHITE)
    og.save(ROOT / "web/assets/og.png", optimize=True)

    badge_gif(ROOT / "web/assets/fiordland-88x31.gif")
    print("brand assets built")


if __name__ == "__main__":
    main()
