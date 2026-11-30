#!/usr/bin/env python3
"""起動中の画面（Plymouth）で日本語を出すための小さいフォントを作る。

起動のごく初期（initramfs）には日本語のフォントがないので、Noto Sans CJK JP から、
起動中に出すメッセージに使う文字（と英数字）だけを抜き出し、「OnLiPosOS Boot」という名前にする。
Client などが使うフォントと名前が重ならないよう、名前を変える。

    make-boot-font.py <NotoSansCJK-Regular.ttc> <出力 .otf> <文字を集めるファイル...>
"""
import sys

from fontTools import subset
from fontTools.ttLib import TTFont

FAMILY = "OnLiPosOS Boot"


def main() -> None:
    source, output, *text_files = sys.argv[1:]
    chars = {chr(c) for c in range(0x20, 0x7F)}
    chars |= set("…・「」（）、。ー")
    for path in text_files:
        with open(path, encoding="utf-8") as f:
            chars |= {c for c in f.read() if ord(c) >= 0x20}

    # Noto Sans CJK の .ttc の 0 番目が日本語（JP）
    font = TTFont(source, fontNumber=0, lazy=False)
    options = subset.Options()
    options.layout_features = ["*"]
    options.name_IDs = ["*"]
    options.notdef_outline = True
    subsetter = subset.Subsetter(options)
    subsetter.populate(text="".join(sorted(chars)))
    subsetter.subset(font)

    names = font["name"]
    for record in list(names.names):
        if record.nameID in (1, 16):
            record.string = FAMILY
        elif record.nameID in (2, 17):
            record.string = "Regular"
        elif record.nameID == 4:
            record.string = FAMILY
        elif record.nameID == 6:
            record.string = FAMILY.replace(" ", "") + "-Regular"
    font.save(output)
    print(f"{output}: {len(chars)} 文字")


if __name__ == "__main__":
    main()
