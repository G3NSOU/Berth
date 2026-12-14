#!/usr/bin/env python3
"""第二轮比稿：色调沿用 Regisseur（近黑底 + 灰白主体 + 一颗绿），元素全部重画。
这一轮的重点是把形状画对，而不是拿基本图形凑。
"""
import math, os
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


def cap_line(d, p0, p1, w, fill):
    """两端圆头的粗线段"""
    d.line([p0, p1], fill=fill, width=int(w))
    r = w / 2
    for (x, y) in (p0, p1):
        d.ellipse([x - r, y - r, x + r, y + r], fill=fill)


def d_anchor():
    """真锚轮廓：环 + 杆 + 横销 + 两只向上收的口臂，一次画准"""
    img, d, u = plate()
    cx = 512 * u
    lw = 52 * u

    # 顶部环（绿色 = 已系牢）
    R, r = 84 * u, 40 * u
    ry = 232 * u
    d.ellipse([cx - R, ry - R, cx + R, ry + R], fill=GREEN)
    d.ellipse([cx - R + 2 * r, ry - R + 2 * r, cx + R - 2 * r, ry + R - 2 * r], fill=BG)

    # 杆
    d.rounded_rectangle([cx - lw / 2, 300 * u, cx + lw / 2, 792 * u], radius=lw / 2, fill=LIGHT)
    # 横销
    d.rounded_rectangle([316 * u, 400 * u, 708 * u, 400 * u + lw], radius=lw / 2, fill=MID)

    # 口臂：左右各一条从杆底向外上扬的弧，末端收成口
    arm_w = 50 * u
    for sgn in (-1, 1):
        pts = []
        for t in range(0, 41):
            a = math.radians(18 + t * (94 - 18) / 40)          # 18°→94°
            rr = 232 * u
            x = cx + sgn * rr * math.cos(a)
            y = 604 * u + rr * math.sin(a) * 0.86
            pts.append((x, y))
        d.line(pts, fill=LIGHT, width=int(arm_w), joint="curve")
        for p in (pts[0], pts[-1]):
            d.ellipse([p[0] - arm_w / 2, p[1] - arm_w / 2, p[0] + arm_w / 2, p[1] + arm_w / 2], fill=LIGHT)
        # 口（尖端）朝外上
        tx, ty = pts[-1]
        tip = (tx + sgn * 74 * u, ty - 92 * u)
        base_a = (tx - sgn * 6 * u, ty - 30 * u)
        base_b = (tx + sgn * 34 * u, ty + 34 * u)
        d.polygon([tip, base_a, base_b], fill=LIGHT)
    return finish(img)


def e_mount():
    """挂载：向下的粗箭头压进一条泊位线，线下一颗绿点表示已就位"""
    img, d, u = plate()
    cx = 512 * u
    w = 56 * u
    # 箭杆
    d.rounded_rectangle([cx - w / 2, 208 * u, cx + w / 2, 470 * u], radius=w / 2, fill=MID)
    # 箭头（V 形两条粗线，端点圆头）
    cap_line(d, (cx - 176 * u, 452 * u), (cx, 616 * u), w, LIGHT)
    cap_line(d, (cx + 176 * u, 452 * u), (cx, 616 * u), w, LIGHT)
    # 泊位线
    d.rounded_rectangle([236 * u, 692 * u, 788 * u, 692 * u + 56 * u], radius=28 * u, fill=DARK)
    # 绿点落在线正下方居中
    dr = 48 * u
    d.ellipse([cx - dr, 812 * u - dr, cx + dr, 812 * u + dr], fill=GREEN)
    return finish(img)


def f_pier():
    """栈桥：一条岸线 + 一个贴岸的舱体（半圆角矩形）+ 一颗绿点"""
    img, d, u = plate()
    # 岸线（左上到右下的水平线，画成粗圆头条）
    d.rounded_rectangle([196 * u, 372 * u, 828 * u, 372 * u + 54 * u], radius=27 * u, fill=MID)
    # 舱体：上边平、下边圆的块
    bx0, bx1, by, br = 300 * u, 724 * u, 426 * u, 150 * u
    d.rounded_rectangle([bx0, by, bx1, by + 300 * u], radius=br, fill=LIGHT)
    d.rectangle([bx0, by, bx1, by + br], fill=LIGHT)
    # 舱体上的暗色舱口
    d.rounded_rectangle([bx0 + 120 * u, by + 120 * u, bx1 - 120 * u, by + 190 * u],
                        radius=35 * u, fill=DARK)
    # 绿点：岸线右端
    dr = 50 * u
    d.ellipse([828 * u - dr, 399 * u - dr, 828 * u + dr, 399 * u + dr], fill=GREEN)
    return finish(img)


CONCEPTS = {"d-anchor": d_anchor, "e-mount": e_mount, "f-pier": f_pier}

if __name__ == "__main__":
    os.makedirs(OUT, exist_ok=True)
    made = {}
    for name, fn in CONCEPTS.items():
        im = fn()
        im.save(os.path.join(OUT, name + ".png"), optimize=True)
        made[name] = im
    tw = 360
    sheet = Image.new("RGB", (tw * len(made) + 20 * (len(made) + 1), tw + 40), (245, 246, 248))
    x = 20
    for name, im in made.items():
        sheet.paste(im.convert("RGB").resize((tw, tw), Image.LANCZOS), (x, 20))
        x += tw + 20
    sheet.save(os.path.join(OUT, "_compare2.png"), optimize=True)
    print("候选：", ", ".join(made))
