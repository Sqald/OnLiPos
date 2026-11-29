#!/usr/bin/env python3
"""OnLiPosOS の起動画面の画像を作る（Logo/Logo_1000x1000.png から）。

python3 OS/artwork/make-artwork.py で、次のファイルを作り直す。
- rootfs/usr/share/plymouth/themes/onliposos/watermark.png  起動中のロゴ（Plymouth）
- iso/boot/grub/theme/background.png, select_c.png           USB 起動メニューの背景・選択中の行（GRUB）
"""
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
LOGO = ROOT.parent / "Logo" / "Logo_1000x1000.png"
FONT = "/usr/share/fonts/truetype/noto/NotoSans-Bold.ttf"
BACKGROUND = (22, 28, 105)  # ロゴの地の色
ACCENT = (124, 194, 255)


def wordmark(draw, center_x, top, size):
    font = ImageFont.truetype(FONT, size)
    parts = [("OnLiPos", (255, 255, 255)), ("OS", ACCENT)]
    widths = [draw.textlength(text, font=font) for text, _ in parts]
    x = center_x - sum(widths) / 2
    for (text, color), width in zip(parts, widths):
        draw.text((x, top), text, font=font, fill=color)
        x += width


def splash():
    logo = Image.open(LOGO).convert("RGBA").resize((240, 240), Image.LANCZOS)
    image = Image.new("RGBA", (480, 360), (0, 0, 0, 0))
    image.alpha_composite(logo, (120, 0))
    wordmark(ImageDraw.Draw(image), 240, 262, 64)
    out = ROOT / "rootfs/usr/share/plymouth/themes/onliposos/watermark.png"
    out.parent.mkdir(parents=True, exist_ok=True)
    image.save(out, optimize=True)


def grub_background():
    image = Image.new("RGB", (1280, 800), BACKGROUND)
    logo = Image.open(LOGO).convert("RGBA").resize((180, 180), Image.LANCZOS)
    image.paste(logo, (550, 90), logo)
    draw = ImageDraw.Draw(image)
    wordmark(draw, 640, 290, 56)
    out = ROOT / "iso/boot/grub/theme/background.png"
    out.parent.mkdir(parents=True, exist_ok=True)
    image.save(out, optimize=True)


def grub_selection():
    # 起動メニューで選んでいる行の背景（GRUB のテーマ部品）
    out = ROOT / "iso/boot/grub/theme/select_c.png"
    out.parent.mkdir(parents=True, exist_ok=True)
    Image.new("RGBA", (8, 8), (124, 194, 255, 70)).save(out)


if __name__ == "__main__":
    splash()
    grub_background()
    grub_selection()
