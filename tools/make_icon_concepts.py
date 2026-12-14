#!/usr/bin/env python3
"""三个候选图标：同一套色调（近黑底板 + 灰白主体 + 一颗绿），元素各不相同。
只用来比稿，选定后把几何参数搬回 make_icon.py。
输出 dist/concepts/<名字>.png 和一张并排对比图 dist/concepts/_compare.png
"""
import os
from PIL import Image, ImageDraw

S, K = 1024, 4
BG = (15, 18, 22, 255)
EDGE = (30, 36, 44, 255)
LIGHT = (233, 237, 242, 255)
MID = (122, 133, 147, 255)
DARK = (73, 83, 97, 255)
GREEN = (36, 198, 106, 255)

OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "dist", "concepts")


def plate():
    n = S * K
    img = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    u = n / 1024.0
    d.rounded_rectangle([0, 0, n - 1, n - 1], radius=int(225 * u), fill=BG)
    d.rounded_rectangle([6 * u, 6 * u, n - 7 * u, n - 7 * u], radius=int(219 * u),
                        outline=EDGE, width=int(3 * u))
    return img, d, u


def finish(img):
    return img.resize((S, S), Image.LANCZOS)


def a_ring():
    """系泊环：粗环 + 环上一颗绿点"""
    img, d, u = plate()
    cx, cy, r, w = 480 * u, 512 * u, 232 * u, 62 * u
    d.ellipse([cx - r, cy - r, cx + r, cy + r], outline=MID, width=int(w))
    # 环的左上段提亮，做出"主体"层次
    d.arc([cx - r, cy - r, cx + r, cy + r], start=200, end=330, fill=LIGHT, width=int(w))
    dr = 52 * u
    px, py = cx + r * 0.707, cy + r * 0.707
    d.ellipse([px - dr, py - dr, px + dr, py + dr], fill=GREEN)
    return finish(img)


def b_anchor():
    """几何锚：顶环 + 竖杆 + 横销 + 底部两爪"""
    img, d, u = plate()
    ink = LIGHT
    lw = 46 * u
    # 顶部环（用绿色，代表"已系上"）
    ring_r, ring_w = 74 * u, 40 * u
    ry = 250 * u
    d.ellipse([480 * u - ring_r, ry - ring_r, 480 * u + ring_r, ry + ring_r],
              outline=GREEN, width=int(ring_w))
    # 竖杆
    d.rounded_rectangle([480 * u - lw / 2, 330 * u, 480 * u + lw / 2, 800 * u],
                        radius=lw / 2, fill=ink)
    # 横销
    d.rounded_rectangle([300 * u, 430 * u, 660 * u, 430 * u + lw], radius=lw / 2, fill=MID)
    # 底部两爪（用圆弧的弦近似）
    arc_box = [480 * u - 210 * u, 620 * u, 480 * u + 210 * u, 620 * u + 300 * u]
    d.arc(arc_box, start=20, end=160, fill=ink, width=int(lw))
    # 爪尖
    for sx in (-1, 1):
        cxp = 480 * u + sx * 205 * u
        cyp = 760 * u
        d.polygon([(cxp, cyp - 46 * u), (cxp + sx * 62 * u, cyp + 8 * u), (cxp, cyp + 8 * u)],
                  fill=ink)
    return finish(img)


def c_bays():
    """泊位格：外框 + 三个泊位，一个已占用（绿）"""
    img, d, u = plate()
    x0, y0, x1, y1 = 236 * u, 236 * u, 788 * u, 788 * u
    d.rounded_rectangle([x0, y0, x1, y1], radius=64 * u, outline=DARK, width=int(14 * u))
    pad = 44 * u
    bw = (x1 - x0) - pad * 2
    slots = 3
    gap = 30 * u
    sh = ((y1 - y0) - pad * 2 - gap * (slots - 1)) / slots
    fills = [MID, GREEN, DARK]
    for i, f in enumerate(fills):
        sy = y0 + pad + i * (sh + gap)
        d.rounded_rectangle([x0 + pad, sy, x0 + pad + bw, sy + sh], radius=sh / 2, fill=f)
    return finish(img)


CONCEPTS = {"a-ring": a_ring, "b-anchor": b_anchor, "c-bays": c_bays}

if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    made = {}
    for name, fn in CONCEPTS.items():
        im = fn()
        im.save(os.path.join(OUT, name + ".png"), optimize=True)
        made[name] = im
    # 并排对比（缩小）
    tw = 360
    sheet = Image.new("RGB", (tw * len(made) + 20 * (len(made) + 1), tw + 40), (245, 246, 248))
    x = 20
    for name, im in made.items():
        sheet.paste(im.convert("RGB").resize((tw, tw), Image.LANCZOS), (x, 20))
        x += tw + 20
    sheet.save(os.path.join(OUT, "_compare.png"), optimize=True)
    print("候选：", ", ".join(made))
