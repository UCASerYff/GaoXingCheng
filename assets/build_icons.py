"""Build the GaoXingCheng desktop icon assets from the checked-in lettering mask."""

from __future__ import annotations

import argparse
from io import BytesIO
from pathlib import Path
import struct

from PIL import Image, ImageDraw, ImageFont


HERE = Path(__file__).resolve().parent
CANVAS = 1024
TILE_COLOR = "#F7E7B6"
WINDOWS_SIZES = (
    16, 20, 24, 28, 30, 32, 35, 36, 40, 42, 44, 48, 50, 56, 60, 64, 70, 72,
    80, 84, 96, 112, 128, 160, 192, 256,
)
MAC_VARIANTS = (
    (b"icp4", 16), (b"icp5", 32), (b"icp6", 64), (b"ic07", 128),
    (b"ic08", 256), (b"ic09", 512), (b"ic10", 1024), (b"ic11", 32),
    (b"ic12", 64), (b"ic13", 256), (b"ic14", 512),
)


def make_lettering(font_path: Path) -> Image.Image:
    font = ImageFont.truetype(str(font_path), 400)
    glyphs = []
    for character in "行程":
        left, top, right, bottom = font.getbbox(character)
        glyph = Image.new("L", (right - left + 8, bottom - top + 8))
        ImageDraw.Draw(glyph).text((4 - left, 4 - top), character, font=font, fill=255)
        glyphs.append(glyph.crop(glyph.getbbox()))

    gap = 50
    width = max(glyph.width for glyph in glyphs)
    height = sum(glyph.height for glyph in glyphs) + gap
    lettering = Image.new("L", (width, height))
    y = 0
    for glyph in glyphs:
        lettering.paste(glyph, ((width - glyph.width) // 2, y))
        y += glyph.height + gap
    return lettering.resize((round(width * 684 / height), 684), Image.Resampling.LANCZOS)


def compose(lettering: Image.Image, tile_width: int) -> Image.Image:
    oversample = 4
    margin = (CANVAS - tile_width) // 2
    alpha = Image.new("L", (CANVAS * oversample, CANVAS * oversample))
    ImageDraw.Draw(alpha).rounded_rectangle(
        (margin * oversample, margin * oversample,
         (CANVAS - margin) * oversample - 1, (CANVAS - margin) * oversample - 1),
        radius=round(tile_width * 0.21 * oversample),
        fill=255,
    )
    icon = Image.new("RGBA", (CANVAS, CANVAS), TILE_COLOR)
    icon.putalpha(alpha.resize(icon.size, Image.Resampling.LANCZOS))

    if tile_width != CANVAS:
        lettering = lettering.resize(
            (round(lettering.width * tile_width / CANVAS),
             round(lettering.height * tile_width / CANVAS)),
            Image.Resampling.LANCZOS,
        )
    ink = Image.new("RGBA", lettering.size, "black")
    ink.putalpha(lettering)
    position = ((CANVAS - ink.width) // 2, (CANVAS - ink.height) // 2 - 3)
    icon.alpha_composite(ink, position)
    return icon


def png_bytes(image: Image.Image) -> bytes:
    with BytesIO() as stream:
        image.save(stream, format="PNG", optimize=True)
        return stream.getvalue()


def resize_icon(icon: Image.Image, size: int) -> Image.Image:
    frame = icon.resize((size, size), Image.Resampling.LANCZOS)
    frame.putalpha(frame.getchannel("A").point(lambda alpha: 0 if alpha <= 2 else alpha))
    return frame


def windows_bitmap(frame: Image.Image) -> bytes:
    size = frame.width
    pixels = frame.tobytes("raw", "BGRA", 0, -1)
    mask_stride = (size + 31) // 32 * 4
    mask = bytearray(mask_stride * size)
    for index, alpha in enumerate(frame.getchannel("A").tobytes()):
        if not alpha:
            y, x = divmod(index, size)
            offset = (size - 1 - y) * mask_stride + x // 8
            mask[offset] |= 0x80 >> (x % 8)
    header = struct.pack("<IiiHHIIiiII", 40, size, size * 2, 1, 32, 0, len(pixels), 0, 0, 0, 0)
    return header + pixels + mask


def make_ico(icon: Image.Image) -> bytes:
    directory = bytearray(struct.pack("<HHH", 0, 1, len(WINDOWS_SIZES)))
    data = bytearray()
    offset = 6 + 16 * len(WINDOWS_SIZES)
    for size in WINDOWS_SIZES:
        frame = resize_icon(icon, size)
        # Desktop, window, and notification loaders share these native entries.
        payload = png_bytes(frame) if size == 256 else windows_bitmap(frame)
        directory.extend(struct.pack("<BBBBHHII", size % 256, size % 256, 0, 0,
                                     1, 32, len(payload), offset))
        data.extend(payload)
        offset += len(payload)
    return directory + data


def make_icns(icon: Image.Image) -> bytes:
    pngs = {size: png_bytes(resize_icon(icon, size)) for size in {size for _, size in MAC_VARIANTS}}
    data = bytearray()
    for tag, size in MAC_VARIANTS:
        payload = pngs[size]
        data.extend(struct.pack(">4sI", tag, len(payload) + 8))
        data.extend(payload)
    return struct.pack(">4sI", b"icns", len(data) + 8) + data


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--font", type=Path, help="Replace Lettering.png using the specified STXingkai font")
    arguments = parser.parse_args()
    lettering_path = HERE / "Lettering.png"
    if arguments.font:
        lettering_path.write_bytes(png_bytes(make_lettering(arguments.font)))

    with Image.open(lettering_path) as source:
        lettering = source.convert("L")
    windows_icon = compose(lettering, CANVAS)
    mac_icon = compose(lettering, 860)
    (HERE / "app.ico").write_bytes(make_ico(windows_icon))
    (HERE / "AppIcon.png").write_bytes(png_bytes(mac_icon))
    (HERE / "AppIcon.icns").write_bytes(make_icns(mac_icon))


if __name__ == "__main__":
    main()
