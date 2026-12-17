#!/usr/bin/env python3
"""Regenerate Yomi's macOS asset catalog from the Yomi design export.

Writes into Yomi/Resources/Assets.xcassets:
  AppIcon.appiconset  every macOS size, from assets/icon/yomi_icon.png
  Icons/              the 30 UI icons as template vector images (strokes outlined)
  Colors/             glass (Any) and glass-dark (Dark) colours from tokens.json
  AccentColor         the signal colour
and copies the fonts into Yomi/Resources/Fonts.

Needs Pillow and picosvg:  pip install pillow picosvg
Usage:  python3 scripts/generate_assets.py <path to yomi-design>
"""
import json
import re
import shutil
import sys
from pathlib import Path

from picosvg.svg import SVG
from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent.parent  # macos-native/
REPO = HERE.parent
RES = HERE / "Yomi" / "Resources"
XCASSETS = RES / "Assets.xcassets"
INFO = {"author": "xcode", "version": 1}

# The sprite's i-arrows is wrong; this is Tabler's arrows-left-right.
ARROWS_FIX = '<path d="M21 17l-18 0"/><path d="M6 10l-3 -3l3 -3"/><path d="M3 7l18 0"/><path d="M18 20l3 -3l-3 -3"/>'


def write_json(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(data, indent=2) + "\n")


def folder(path: Path) -> None:
    write_json(path / "Contents.json", {"info": INFO})


def icons(design: Path) -> list[str]:
    html = (design / "components" / "GlassMacLibrary" / "preview.html").read_text()
    symbols = re.findall(r'<symbol id="(i-[a-z-]+)" viewBox="0 0 24 24">(.*?)</symbol>', html, re.S)
    assert len(symbols) == 30, f"expected 30 icons, found {len(symbols)}"
    out = XCASSETS / "Icons"
    shutil.rmtree(out, ignore_errors=True)
    folder(out)
    names = []
    for name, body in symbols:
        if name == "i-arrows":
            body = ARROWS_FIX
        src = (
            '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
            '<g fill="none" stroke="#000" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round">'
            f"{body}</g></svg>"
        )
        outlined = SVG.fromstring(src).topicosvg().tostring(pretty_print=False)
        outlined = outlined.replace("<svg ", '<svg width="24" height="24" ', 1)
        imageset = out / f"{name}.imageset"
        imageset.mkdir(parents=True)
        (imageset / f"{name}.svg").write_text(outlined + "\n")
        write_json(imageset / "Contents.json", {
            "images": [{"filename": f"{name}.svg", "idiom": "universal"}],
            "info": INFO,
            "properties": {"preserves-vector-representation": True, "template-rendering-intent": "template"},
        })
        names.append(name)
    return names


def parse_color(value: str) -> tuple[float, float, float, float]:
    value = value.strip()
    if value.startswith("#"):
        h = value[1:]
        return tuple(int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)) + (1.0,)
    m = re.fullmatch(r"rgba?\(([^)]*)\)", value)
    assert m, f"unsupported colour {value!r}"
    parts = [float(p) for p in m.group(1).split(",")]
    return parts[0] / 255, parts[1] / 255, parts[2] / 255, parts[3] if len(parts) == 4 else 1.0


def colorset(path: Path, light: str, dark: str) -> None:
    def entry(value: str, dark_mode: bool) -> dict:
        r, g, b, a = parse_color(value)
        e = {"idiom": "universal", "color": {"color-space": "srgb", "components": {
            "red": f"{r:.3f}", "green": f"{g:.3f}", "blue": f"{b:.3f}", "alpha": f"{a:.3f}"}}}
        if dark_mode:
            e["appearances"] = [{"appearance": "luminosity", "value": "dark"}]
        return e
    write_json(path / "Contents.json", {"colors": [entry(light, False), entry(dark, True)], "info": INFO})


def colors(design: Path) -> list[str]:
    tokens = json.loads((design / "tokens.json").read_text())["color"]["tokens"]
    by_name = {t["name"]: t["value"] for t in tokens}

    def resolve(name: str, theme: str) -> str:
        v = by_name[name].get(theme) or by_name[name]["ink"]
        ref = re.fullmatch(r"\{([a-z0-9-]+)\}", v)
        return resolve(ref.group(1), theme) if ref else v

    out = XCASSETS / "Colors"
    shutil.rmtree(out, ignore_errors=True)
    folder(out)
    for name in by_name:
        colorset(out / f"{name}.colorset", resolve(name, "glass"), resolve(name, "glass-dark"))
    colorset(XCASSETS / "AccentColor.colorset", resolve("signal", "glass"), resolve("signal", "glass-dark"))
    return list(by_name)


def app_icon() -> None:
    """macOS icon grid: an 824pt rounded body centred on a 1024 canvas."""
    src = Image.open(REPO / "assets" / "icon" / "yomi_icon.png").convert("RGBA")
    ss = 4  # supersample the mask for smooth corners
    body = 824
    mask = Image.new("L", (body * ss, body * ss), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, body * ss - 1, body * ss - 1), radius=round(body * 0.2237) * ss, fill=255)
    mask = mask.resize((body, body), Image.LANCZOS)
    art = src.resize((body, body), Image.LANCZOS)
    art.putalpha(mask)
    master = Image.new("RGBA", (1024, 1024), (0, 0, 0, 0))
    master.paste(art, (100, 100), art)

    out = XCASSETS / "AppIcon.appiconset"
    shutil.rmtree(out, ignore_errors=True)
    out.mkdir(parents=True)
    images = []
    for pt in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            px = pt * scale
            fname = f"icon_{pt}x{pt}{'@2x' if scale == 2 else ''}.png"
            master.resize((px, px), Image.LANCZOS).save(out / fname, optimize=True)
            images.append({"filename": fname, "idiom": "mac", "scale": f"{scale}x", "size": f"{pt}x{pt}"})
    write_json(out / "Contents.json", {"images": images, "info": INFO})


def fonts(design: Path) -> None:
    out = RES / "Fonts"
    out.mkdir(parents=True, exist_ok=True)
    for f in ("HankenGrotesk.ttf", "SpaceMono-Regular.ttf", "SpaceMono-Bold.ttf"):
        shutil.copy2(design / "fonts" / f, out / f)


def main() -> None:
    design = Path(sys.argv[1]).expanduser().resolve()
    folder(XCASSETS)
    app_icon()
    print("icons:", len(icons(design)))
    print("colors:", len(colors(design)))
    fonts(design)


if __name__ == "__main__":
    main()
