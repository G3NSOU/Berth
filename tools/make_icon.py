#!/usr/bin/env python3
# Berth 图标：与 Regisseur 面板图标同一套视觉语法（近黑圆角方块 + 灰白横条 + 一颗绿点）。
# 差异靠构图，不靠加东西：Regisseur 是"横条左上、点在右中"，Berth 把它转 180°——
# 点落在左上，三条横条右对齐沉到右下（右对齐本身就有"靠岸归位"的意思）。
# 输出：dist/icon/icon-1024.png、dist/icon/Berth.icns
import os, subprocess, sys
from PIL import Image, ImageDraw

S = 1024          # 目标尺寸
K = 4             # 超采样倍数，画完缩下来消锯齿
BG = (15, 18, 22, 255)
EDGE = (30, 36, 44, 255)
BAR = [(233, 237, 242, 255), (122, 133, 147, 255), (73, 83, 97, 255)]
LIGHT, MID, DARK = BAR[0], BAR[1], BAR[2]
GREEN = (36, 196, 106, 255)

OUT = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "dist", "icon")


def canvas(n):
    img = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    return img, ImageDraw.Draw(img)


def rounded(d, box, r, fill=None, outline=None, width=1):
    d.rounded_rectangle(box, radius=r, fill=fill, outline=outline, width=width)


def draw_master():
    """落位：V 形箭头压向一条泊位线，线上嵌一颗绿点表示已连上。
    箭头做得宽而浅，避免像"下载"；线比箭头宽，读作码头而不是分隔线。"""
    n = S * K
    img, d = canvas(n)
    u = n / 1024.0

    # 底板
    rounded(d, [0, 0, n - 1, n - 1], int(225 * u), fill=BG)
    rounded(d, [int(6 * u), int(6 * u), n - int(7 * u), n - int(7 * u)], int(219 * u),
            outline=EDGE, width=int(3 * u))

    # 缆桩（箭杆）：中灰，短
    stem_w = 58 * u
    rounded(d, [512 * u - stem_w / 2, 208 * u, 512 * u + stem_w / 2, 424 * u],
            stem_w / 2, fill=MID)

    # 宽而浅的 V：两端圆头粗线
    w = 62 * u
    for sgn in (-1, 1):
        p0 = (512 * u + sgn * 232 * u, 452 * u)
        p1 = (512 * u, 640 * u)
        d.line([p0, p1], fill=LIGHT, width=int(w))
        for (x, y) in (p0, p1):
            d.ellipse([x - w / 2, y - w / 2, x + w / 2, y + w / 2], fill=LIGHT)

    # 泊位线：比 V 更宽，暗一档，两端圆头
    bar_h = 56 * u
    rounded(d, [196 * u, 736 * u, 828 * u, 736 * u + bar_h], bar_h / 2, fill=DARK)

    # 绿点嵌在线中央 = 已就位（沿用面板的颜色约定：绿=在跑）
    dr = 44 * u
    d.ellipse([512 * u - dr, 764 * u - dr, 512 * u + dr, 764 * u + dr], fill=GREEN)

    return img.resize((S, S), Image.LANCZOS)


def build_icns(master):
    os.makedirs(OUT, exist_ok=True)
    setdir = os.path.join(OUT, "Berth.iconset")
    os.makedirs(setdir, exist_ok=True)
    sizes = [16, 32, 128, 256, 512]
    for s in sizes:
        master.resize((s, s), Image.LANCZOS).save(os.path.join(setdir, f"icon_{s}x{s}.png"))
        master.resize((s * 2, s * 2), Image.LANCZOS).save(os.path.join(setdir, f"icon_{s}x{s}@2x.png"))
    subprocess.run(["iconutil", "-c", "icns", setdir, "-o", os.path.join(OUT, "Berth.icns")], check=True)
    master.save(os.path.join(OUT, "icon-1024.png"), optimize=True)
    # 菜单栏那枚不在这里出图：程序里用 NSBezierPath 现画（读位图实测更占内存）
    for stale in ("menubarTemplate.png", "menubarTemplate@2x.png"):
        q = os.path.join(OUT, stale)
        if os.path.exists(q):
            os.remove(q)


if __name__ == "__main__":
    m = draw_master()
    build_icns(m)
    print("写出：", ", ".join(sorted(os.listdir(OUT))))
