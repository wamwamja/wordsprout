#!/usr/bin/env python3
"""Generate WordSprout launcher icons and the Android TV banner with Pillow."""

import argparse
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont, ImageOps

SIZE = 1024
# Draw at twice the design resolution to smooth edges at every output size.
SCALE = 2
CANVAS_SIZE = (SIZE * SCALE, SIZE * SCALE)
ROOT = Path(__file__).resolve().parents[2]
MAC_ICONS = ROOT / "app/macos/Runner/Assets.xcassets/AppIcon.appiconset"
ANDROID_RES = [ROOT / "app/android/app/src/main/res", ROOT / "tv/android/app/src/main/res"]
WINDOWS_ICON = ROOT / "app/windows/runner/resources/app_icon.ico"
TV_BANNER = ANDROID_RES[1] / "drawable/tv_banner.png"
ANDROID_DENSITIES = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}


def scaled(values):
    return tuple(round(value * SCALE) for value in values)


def rounded_rect(box, radius):
    mask = Image.new("L", CANVAS_SIZE)
    ImageDraw.Draw(mask).rounded_rectangle(scaled(box), radius * SCALE, fill=255)
    return mask


def paint(canvas, mask, top, bottom, y_range):
    """Composite a vertical color gradient clipped to a shape."""
    y_top, y_bottom = scaled(y_range)
    ramp = Image.linear_gradient("L").resize(
        (1, y_bottom - y_top), Image.Resampling.BILINEAR
    )
    lightness = Image.new("L", (1, CANVAS_SIZE[1]), 255)
    lightness.paste(0, (0, 0, 1, y_top))
    lightness.paste(ramp, (0, y_top))
    color = ImageOps.colorize(lightness, top, bottom).resize(CANVAS_SIZE)
    color.putalpha(mask)
    canvas.alpha_composite(color)


def shadow(canvas, mask, offset, blur, color, opacity, clip=None):
    alpha = Image.new("L", CANVAS_SIZE)
    alpha.paste(mask, scaled((0, offset)))
    alpha = alpha.filter(ImageFilter.GaussianBlur(blur * SCALE))
    alpha = alpha.point(lambda value: round(value * opacity))
    if clip is not None:
        alpha = Image.composite(alpha, Image.new("L", CANVAS_SIZE), clip)
    layer = Image.new("RGBA", CANVAS_SIZE, color)
    layer.putalpha(alpha)
    canvas.alpha_composite(layer)


def card(box, rim, top, bottom):
    layer = Image.new("RGBA", CANVAS_SIZE)
    left, top_y, right, bottom_y = box
    draw = ImageDraw.Draw(layer)
    draw.rounded_rectangle(scaled(box), 62 * SCALE, fill=rim)
    face = (left + 3, top_y + 2, right - 3, bottom_y - 13)
    paint(layer, rounded_rect(face, 59), top, bottom, (top_y, bottom_y))
    return layer


def leaf(draw, start, segments, color):
    """Fill a leaf silhouette defined by cubic Bézier segments."""
    points = [scaled(start)]
    for control_a, control_b, end in segments:
        for step in range(1, 25):
            t = step / 24
            u = 1 - t
            point = (
                u ** 3 * p0 + 3 * u ** 2 * t * p1 + 3 * u * t ** 2 * p2 + t ** 3 * p3
                for p0, p1, p2, p3 in zip(start, control_a, control_b, end)
            )
            points.append(scaled(point))
        start = end
    draw.polygon(points, fill=color)


def draw_flashcard(layer):
    draw = ImageDraw.Draw(layer)
    stem = "#237451"
    draw.rounded_rectangle(scaled((437, 443, 472, 565)), 17 * SCALE, fill=stem)

    leaf(
        draw,
        (455, 508),
        [
            ((379, 517), (318, 465), (318, 396)),
            ((395, 387), (459, 426), (455, 508)),
        ],
        "#39885E",
    )
    leaf(
        draw,
        (451, 473),
        [
            ((440, 393), (496, 334), (589, 330)),
            ((587, 416), (536, 476), (451, 473)),
        ],
        stem,
    )

    for box, color in [
        ((374, 604, 535, 625), "#8A9C74"),
        ((399, 644, 510, 663), "#B8BE95"),
    ]:
        draw.rounded_rectangle(scaled(box), 9 * SCALE, fill=color)


def make_icon():
    canvas = Image.new("RGBA", CANVAS_SIZE)
    plate = (92, 80, 932, 920)
    plate_mask = rounded_rect(plate, 191)
    shadow(canvas, plate_mask, 21, 24, "#112D26", 0.40)
    paint(canvas, plate_mask, "#6AA781", "#174D3D", (80, 920))

    face = (96, 84, 928, 913)
    face_mask = rounded_rect(face, 187)
    paint(canvas, face_mask, "#428B69", "#164636", (84, 913))

    back = card((355, 250, 763, 738), "#CC923B", "#FFE6A0", "#E6AF50")
    back = back.rotate(-14, Image.Resampling.BICUBIC, center=scaled((559, 494)))
    shadow(canvas, back.getchannel("A"), 18, 26, "#102E24", 0.48, face_mask)
    canvas.alpha_composite(back)

    front = card((245, 244, 665, 732), "#E3D9B3", "#FFFFF5", "#F7EDCD")
    draw_flashcard(front)
    front = front.rotate(8, Image.Resampling.BICUBIC, center=scaled((455, 488)))
    shadow(canvas, front.getchannel("A"), 14, 19, "#152D23", 0.48, face_mask)
    canvas.alpha_composite(front)
    return canvas


def make_tv_banner(master, font):
    banner = Image.new("RGBA", scaled((320, 180)), "#FFF3E2")
    icon = master.resize(scaled((160, 160)), Image.Resampling.LANCZOS)
    banner.alpha_composite(icon, scaled((8, 10)))
    draw = ImageDraw.Draw(banner)
    draw.text(scaled((233, 90)), "词芽", font=font, fill="#174D3D", anchor="mm")
    return banner.convert("RGB").resize((320, 180), Image.Resampling.LANCZOS)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--banner-font",
        default="/System/Library/Fonts/Hiragino Sans GB.ttc",
        help="Path to a font containing Simplified Chinese glyphs",
    )
    parser.add_argument("--font-index", type=int, default=2, help="Font index within a collection")
    args = parser.parse_args()
    font = ImageFont.truetype(args.banner_font, 46 * SCALE, index=args.font_index)

    canvas = make_icon()
    MAC_ICONS.mkdir(parents=True, exist_ok=True)
    for size in (16, 32, 64, 128, 256, 512, 1024):
        canvas.resize((size, size), Image.Resampling.LANCZOS).save(
            MAC_ICONS / f"app_icon_{size}.png", optimize=True
        )

    master = canvas.resize((SIZE, SIZE), Image.Resampling.LANCZOS)
    for directory in ANDROID_RES:
        for density, size in ANDROID_DENSITIES.items():
            output = directory / f"mipmap-{density}" / "ic_launcher.png"
            output.parent.mkdir(parents=True, exist_ok=True)
            master.resize((size, size), Image.Resampling.LANCZOS).save(output, optimize=True)

    master.save(WINDOWS_ICON, sizes=[(size, size) for size in (16, 32, 48, 64, 128, 256)])
    make_tv_banner(master, font).save(TV_BANNER, optimize=True)
    print("Wrote macOS, Windows, Android and Android TV application icons and TV banner.")


if __name__ == "__main__":
    main()
