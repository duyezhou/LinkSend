#!/usr/bin/env python3
"""
Generates the complete multi-platform icon suite for LinkSend (传控).
Refined with Visual QA:
  - Clean 6.5% squircle margin with subtle inner rim highlight
  - Parallel dilated-silhouette cutout where the dart exits the screen frame (rounded caps, uniform gap)
  - Pure two-tone facet contrast on the paper-plane/cursor dart (zero tip sliver artifacts)
  - Dedicated bold, full-frame (27x27 active area) monochrome glyph for 32px tray & QuickTile legibility
"""

from pathlib import Path
import math
from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(r"D:\UniDesk")
ASSETS_IMG = ROOT / "app" / "assets" / "img"
WIN_RES = ROOT / "app" / "windows" / "runner" / "resources"
ANDROID_MAIN = ROOT / "app" / "android" / "app" / "src" / "main"
ANDROID_RES = ANDROID_MAIN / "res"
RELEASES = ROOT / "releases"


def lerp(a: float, b: float, t: float) -> float:
    return a + (b - a) * max(0.0, min(1.0, t))


def make_gradient_bg(size: int) -> Image.Image:
    gsize = 256
    img = Image.new("RGBA", (gsize, gsize))
    px = img.load()
    c0 = (7, 28, 52)
    c1 = (10, 92, 145)
    c2 = (12, 182, 166)
    for y in range(gsize):
        fy = y / (gsize - 1)
        for x in range(gsize):
            fx = x / (gsize - 1)
            t = 0.58 * fx + 0.42 * fy
            if t < 0.52:
                u = t / 0.52
                r = int(lerp(c0[0], c1[0], u))
                g = int(lerp(c0[1], c1[1], u))
                b = int(lerp(c0[2], c1[2], u))
            else:
                u = (t - 0.52) / 0.48
                r = int(lerp(c1[0], c2[0], u))
                g = int(lerp(c1[1], c2[1], u))
                b = int(lerp(c1[2], c2[2], u))
            dx = fx - 0.70
            dy = fy - 0.30
            dist = math.sqrt(dx * dx + dy * dy)
            glow = max(0.0, 1.0 - dist / 0.55) ** 2 * 0.22
            r = min(255, int(r + (120 - r) * glow))
            g = min(255, int(g + (245 - g) * glow))
            b = min(255, int(b + (255 - b) * glow))
            px[x, y] = (r, g, b, 255)
    return img.resize((size, size), Image.Resampling.BICUBIC)


def make_squircle_mask(size: int, margin_ratio: float = 0.065) -> Image.Image:
    ss = size * 2
    mask = Image.new("L", (ss, ss), 0)
    px = mask.load()
    half = (ss - 1) / 2.0
    radius = half * (1.0 - margin_ratio)
    exp = 4.5
    for y in range(ss):
        ny = abs((y - half) / radius)
        if ny > 1.0:
            continue
        max_nx = (max(0.0, 1.0 - (ny ** exp))) ** (1.0 / exp)
        x_left = int(math.ceil(half - max_nx * radius))
        x_right = int(math.floor(half + max_nx * radius))
        for x in range(max(0, x_left), min(ss, x_right + 1)):
            px[x, y] = 255
    return mask.resize((size, size), Image.Resampling.LANCZOS)


def draw_emblem_layers(
    size: int,
    scale: float = 1.0,
    monochrome_color: tuple[int, int, int, int] | None = None,
    simplified_small: bool = False,
) -> Image.Image:
    ss = size * 2
    canvas = Image.new("RGBA", (ss, ss), (0, 0, 0, 0))
    cx, cy = ss / 2.0, ss / 2.0
    u = (ss * 0.5) * scale

    def pt(nx: float, ny: float) -> tuple[float, float]:
        return (cx + nx * u, cy + ny * u)

    is_mono = monochrome_color is not None
    fg_main = monochrome_color if is_mono else (255, 255, 255, 255)
    fg_accent = monochrome_color if is_mono else (125, 211, 252, 255)  # crisp sky-cyan lower wing
    fg_screen = monochrome_color if is_mono else (224, 247, 250, 245)
    fg_link = monochrome_color if is_mono else (110, 231, 183, 255)

    tip = pt(0.66, -0.58)
    left_wing = pt(-0.18, -0.11)
    notch = pt(0.06, 0.02)
    right_wing = pt(0.19, 0.29)

    # Soft ambient drop shadow in full-color mode
    if not is_mono:
        shadow_layer = Image.new("RGBA", (ss, ss), (0, 0, 0, 0))
        sdraw = ImageDraw.Draw(shadow_layer)
        sh_off = 0.032 * u

        def spt(nx: float, ny: float) -> tuple[float, float]:
            return (cx + nx * u, cy + ny * u + sh_off)

        sdraw.rounded_rectangle(
            [spt(-0.62, -0.44), spt(0.46, 0.40)],
            radius=int(0.15 * u),
            outline=(3, 15, 30, 110),
            width=max(2, int(0.088 * u)),
        )
        sdraw.polygon(
            [spt(0.66, -0.58), spt(-0.18, -0.11), spt(0.06, 0.02), spt(0.19, 0.29)],
            fill=(3, 15, 30, 125),
        )
        shadow_layer = shadow_layer.filter(ImageFilter.GaussianBlur(radius=max(2, int(0.038 * u))))
        canvas = Image.alpha_composite(canvas, shadow_layer)

    # 1. Screen Frame with parallel contour cutout around the dart
    screen_layer = Image.new("RGBA", (ss, ss), (0, 0, 0, 0))
    sc_draw = ImageDraw.Draw(screen_layer)
    stroke_w = max(4, int((0.105 if simplified_small else 0.088) * u))
    sc_draw.rounded_rectangle(
        [pt(-0.62, -0.44), pt(0.46, 0.40)],
        radius=int(0.15 * u),
        outline=fg_screen,
        width=stroke_w,
    )
    # Monitor stand pill
    stand_w = max(3, int((0.085 if simplified_small else 0.070) * u))
    sc_draw.line([pt(-0.27, 0.55), pt(0.11, 0.55)], fill=fg_screen, width=stand_w)
    cap_r = stand_w / 2.0
    for sx in (-0.27, 0.11):
        px_c, py_c = pt(sx, 0.55)
        sc_draw.ellipse([px_c - cap_r, py_c - cap_r, px_c + cap_r, py_c + cap_r], fill=fg_screen)

    # Subtract a dilated outline of the dart itself so the gap around both wings is 100% parallel & uniform!
    cut_mask = Image.new("L", (ss, ss), 255)
    cdraw = ImageDraw.Draw(cut_mask)
    gap_w = max(4, int((0.15 if simplified_small else 0.125) * u))
    dart_poly = [tip, left_wing, notch, right_wing]
    cdraw.polygon(dart_poly, fill=0)
    for i in range(len(dart_poly)):
        a_pt = dart_poly[i]
        b_pt = dart_poly[(i + 1) % len(dart_poly)]
        cdraw.line([a_pt, b_pt], fill=0, width=gap_w)
        r_joint = gap_w / 2.0
        cdraw.ellipse([a_pt[0] - r_joint, a_pt[1] - r_joint, a_pt[0] + r_joint, a_pt[1] + r_joint], fill=0)

    r_ch, g_ch, b_ch, a_ch = screen_layer.split()
    a_ch = Image.composite(a_ch, Image.new("L", (ss, ss), 0), cut_mask)
    screen_layer = Image.merge("RGBA", (r_ch, g_ch, b_ch, a_ch))
    canvas = Image.alpha_composite(canvas, screen_layer)

    draw = ImageDraw.Draw(canvas)

    # 2. Link Node & Curved Trail (skip thin trail on ultra-tiny 32px tray icon for crispness, keep bold node)
    if not simplified_small:
        link_w = max(2, int(0.068 * u))
        p0 = pt(-0.34, 0.15)
        p1 = pt(-0.18, 0.18)
        p2 = pt(0.04, 0.00)
        bez_pts = []
        for i in range(25):
            t = i / 24.0
            bx = (1 - t) ** 2 * p0[0] + 2 * (1 - t) * t * p1[0] + t ** 2 * p2[0]
            by = (1 - t) ** 2 * p0[1] + 2 * (1 - t) * t * p1[1] + t ** 2 * p2[1]
            bez_pts.append((bx, by))
        draw.line(bez_pts, fill=fg_link, width=link_w, joint="curve")

        node_r = 0.086 * u
        nx_c, ny_c = p0
        draw.ellipse([nx_c - node_r, ny_c - node_r, nx_c + node_r, ny_c + node_r], fill=fg_link)
        if not is_mono:
            inner_r = node_r * 0.42
            draw.ellipse([nx_c - inner_r, ny_c - inner_r, nx_c + inner_r, ny_c + inner_r], fill=(255, 255, 255, 255))
    else:
        # Clean bold link dot inside bottom-left of screen with ample breathing space
        nx_c, ny_c = pt(-0.30, 0.12)
        node_r = 0.095 * u
        draw.ellipse([nx_c - node_r, ny_c - node_r, nx_c + node_r, ny_c + node_r], fill=fg_link)

    # 3. Paper-Plane / Remote Cursor Dart (pure two-facet contrast, needle-sharp tip, zero dark tip stroke!)
    draw.polygon([tip, left_wing, notch], fill=fg_main)
    draw.polygon([tip, notch, right_wing], fill=fg_accent)

    return canvas.resize((size, size), Image.Resampling.LANCZOS)


def make_full_squircle_icon(size: int) -> Image.Image:
    bg = make_gradient_bg(size)
    emblem = draw_emblem_layers(size, scale=0.72, monochrome_color=None)
    merged = Image.alpha_composite(bg, emblem)
    mask = make_squircle_mask(size, margin_ratio=0.065)
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    out.paste(merged, (0, 0), mask)
    return out


def make_round_icon(size: int) -> Image.Image:
    bg = make_gradient_bg(size)
    emblem = draw_emblem_layers(size, scale=0.70, monochrome_color=None)
    merged = Image.alpha_composite(bg, emblem)
    ss = size * 2
    mask = Image.new("L", (ss, ss), 0)
    mdraw = ImageDraw.Draw(mask)
    pad = int(ss * 0.04)
    mdraw.ellipse([pad, pad, ss - pad - 1, ss - pad - 1], fill=255)
    mask = mask.resize((size, size), Image.Resampling.LANCZOS)
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    out.paste(merged, (0, 0), mask)
    return out


def make_playstore_icon(size: int = 512) -> Image.Image:
    bg = make_gradient_bg(size)
    emblem = draw_emblem_layers(size, scale=0.72, monochrome_color=None)
    return Image.alpha_composite(bg, emblem)


def make_tv_banner() -> Image.Image:
    w, h = 320, 180
    bg = make_gradient_bg(max(w, h)).crop((0, 70, w, 70 + h))
    icon = draw_emblem_layers(120, scale=0.80, monochrome_color=None)
    bg.alpha_composite(icon, (24, (h - 120) // 2))
    draw = ImageDraw.Draw(bg)
    try:
        font_big = ImageFont.truetype(r"C:\Windows\Fonts\msyhbd.ttc", 28)
        font_sub = ImageFont.truetype(r"C:\Windows\Fonts\msyh.ttc", 15)
    except Exception:
        font_big = ImageFont.load_default()
        font_sub = ImageFont.load_default()
    draw.text((156, 54), "传控 LinkSend", fill=(255, 255, 255, 255), font=font_big)
    draw.text((158, 96), "局域网极速互传与一键远控", fill=(186, 230, 253, 240), font=font_sub)
    return bg


def main() -> None:
    ASSETS_IMG.mkdir(parents=True, exist_ok=True)
    WIN_RES.mkdir(parents=True, exist_ok=True)
    RELEASES.mkdir(parents=True, exist_ok=True)

    master_1024 = make_full_squircle_icon(1024)
    master_1024.save(RELEASES / "LinkSend-传控-Icon-1024.png", format="PNG")

    for sz in (512, 256, 128, 32):
        master_1024.resize((sz, sz), Image.Resampling.LANCZOS).save(ASSETS_IMG / f"logo-{sz}.png", format="PNG")

    # High-res 512 white silhouette & bold full-frame 32px tray silhouettes
    white_512 = draw_emblem_layers(512, scale=0.92, monochrome_color=(255, 255, 255, 255), simplified_small=False)
    white_512.save(ASSETS_IMG / "logo-512-white.png", format="PNG")

    tray_white_32 = draw_emblem_layers(128, scale=1.18, monochrome_color=(255, 255, 255, 255), simplified_small=True)
    tray_white_32.resize((32, 32), Image.Resampling.LANCZOS).save(ASSETS_IMG / "logo-32-white.png", format="PNG")

    tray_black_32 = draw_emblem_layers(128, scale=1.18, monochrome_color=(20, 24, 31, 255), simplified_small=True)
    tray_black_32.resize((32, 32), Image.Resampling.LANCZOS).save(ASSETS_IMG / "logo-32-black.png", format="PNG")

    # Multi-size Windows .ico (16..256)
    ico_base = make_full_squircle_icon(256)
    ico_sizes = [(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)]
    ico_base.save(ASSETS_IMG / "logo.ico", format="ICO", sizes=ico_sizes)
    ico_base.save(WIN_RES / "app_icon.ico", format="ICO", sizes=ico_sizes)

    # Android adaptive, monochrome, quicktile, round & legacy icons
    densities = {
        "mipmap-mdpi": (48, 108, 24),
        "mipmap-hdpi": (72, 162, 36),
        "mipmap-xhdpi": (96, 216, 48),
        "mipmap-xxhdpi": (144, 324, 72),
        "mipmap-xxxhdpi": (192, 432, 96),
    }

    adaptive_fg_master = draw_emblem_layers(432, scale=0.54, monochrome_color=None)
    adaptive_mono_master = draw_emblem_layers(432, scale=0.56, monochrome_color=(255, 255, 255, 255), simplified_small=True)
    quicktile_master = draw_emblem_layers(192, scale=1.12, monochrome_color=(255, 255, 255, 255), simplified_small=True)
    round_master = make_round_icon(512)

    for folder, (legacy_px, fg_px, tile_px) in densities.items():
        out_dir = ANDROID_RES / folder
        out_dir.mkdir(parents=True, exist_ok=True)
        master_1024.resize((legacy_px, legacy_px), Image.Resampling.LANCZOS).save(out_dir / "ic_launcher.png", format="PNG")
        adaptive_fg_master.resize((fg_px, fg_px), Image.Resampling.LANCZOS).save(out_dir / "ic_launcher_foreground.png", format="PNG")
        adaptive_mono_master.resize((fg_px, fg_px), Image.Resampling.LANCZOS).save(out_dir / "ic_launcher_monochrome.png", format="PNG")
        quicktile_master.resize((tile_px, tile_px), Image.Resampling.LANCZOS).save(out_dir / "ic_launcher_quicktile_foreground.png", format="PNG")
        round_master.resize((legacy_px, legacy_px), Image.Resampling.LANCZOS).save(out_dir / "ic_launcher_round.png", format="PNG")

    make_playstore_icon(512).save(ANDROID_MAIN / "ic_launcher-playstore.png", format="PNG")
    make_tv_banner().save(ANDROID_RES / "drawable" / "banner.png", format="PNG")
    print("Regenerated refined LinkSend (传控) icons successfully!")


if __name__ == "__main__":
    main()
