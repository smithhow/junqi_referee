# 验证"底色取文字框【外圈】"这个想法值不值得写进 Dart。
#
# 背景：区域级台架 25 条里 7 条错，其中 5 条是纯粹的底色/字色【互换】——
# 说明"分出两簇颜色"这步基本没问题，坏的是"哪一簇是底色"。
# 现在判"哪簇是底色"用的是框内像素的数量/亮度，而 OCR 框是紧贴文字的，
# 粗笔画文字在框内会占多数，所以互换。
#
# 物理事实：文字框【外面】那一圈（还在同一颗棋子的面上）只有底色，没有文字。
# 所以"框外一圈"是唯一无歧义的底色样本。
#
# 本脚本：对 25 条区域，采样 OCR 框外扩 k 像素的圆环，投票看能否得到真值底色。
import os
import sys
import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(__file__))
ROOTS = [r"D:\junqi_referee\camera_backup", r"D:\junqi_referee\debug_ocr"]
KNOWN = set("司令军长师长旅长团长营长连排工兵炸弹地雷旗")
EXPECT = {"司令": ("green", "yellow"), "营长": ("yellow", "green")}


def to_hsv(a):
    r = a[:, :, 0].astype(np.float64) / 255.0
    g = a[:, :, 1].astype(np.float64) / 255.0
    b = a[:, :, 2].astype(np.float64) / 255.0
    mx = np.maximum(np.maximum(r, g), b)
    mn = np.minimum(np.minimum(r, g), b)
    d = mx - mn
    s = np.where(mx > 0, d / np.maximum(mx, 1e-9), 0.0)
    v = mx
    h = np.zeros_like(mx)
    nz = d > 1e-9
    mr = nz & (mx == r); mg = nz & (mx == g) & ~mr; mb = nz & (mx == b) & ~mr & ~mg
    h[mr] = (60 * ((g - b) / np.maximum(d, 1e-9))[mr]) % 360
    h[mg] = 60 * ((b - r) / np.maximum(d, 1e-9))[mg] + 120
    h[mb] = 60 * ((r - g) / np.maximum(d, 1e-9))[mb] + 240
    return h, s, v, r, g, b


def vote(H, S, V, R, G, B):
    """复刻 ColorClassifier.classify 的逐像素投票。"""
    hg = (H >= 80) & (H < 190)
    hy = (H >= 15) & (H < 80) & ((R >= G * 1.12) | (G <= B))
    hb = (H >= 190) & (H < 270) & (B >= G * 1.10)
    hr = (((H >= 340) | (H < 15)) & (R > G * 2.0)) | ((H >= 320) & (S > 0.35))
    out = {"red": 0, "blue": 0, "green": 0, "yellow": 0, "black": 0, "white": 0}
    out["white"] = int(((V > 0.70) & (S < 0.25) & ~hg & ~hy & ~hb & ~hr).sum())
    keep = ~((V > 0.70) & (S < 0.25) & ~hg & ~hy & ~hb & ~hr)
    keep &= ~((V > 0.85) & (S < 0.15))
    keep &= ~(V > 0.92)
    out["black"] = int((keep & (V < 0.20) & (S < 0.25)).sum())
    keep &= ~((V < 0.20) & (S < 0.25))
    keep &= (S >= 0.12)
    H, S, R, G, B = H[keep], S[keep], R[keep], G[keep], B[keep]
    if len(H) == 0:
        return "unknown", out, 0
    out["red"] = int(((((H >= 340) | (H < 15)) & (R > G * 2.0)) | ((H >= 320) & (S > 0.35))).sum())
    out["blue"] = int(((H >= 190) & (H < 270) & (B > G * 1.10)).sum())
    green_h = (H >= 80) & (H < 190)
    out["green"] = int(green_h.sum())
    yz = H < 80
    if yz.any():
        out["yellow"] = int((R[yz] > G[yz] * 1.02).sum())
        out["green"] += int((G[yz] > R[yz] * 1.02).sum())
    tot = sum(out.values())
    if tot == 0:
        return "unknown", out, 0
    best = max(out, key=out.get)
    return (best if out[best] > tot * 0.3 else "unknown"), out, tot


def main():
    import re
    fixture = open(r"D:\junqi_referee\test\fixtures\color_regions.dart", encoding="utf-8").read()
    cases = re.findall(
        r"ColorRegionCase\(image: '([^']+)', x0: (\d+), y0: (\d+), x1: (\d+), y1: (\d+), "
        r"rank: '([^']+)', expectText: '([^']+)', expectBg: '([^']+)'\)", fixture)
    print("cases =", len(cases))
    for k in (4, 8, 12, 20, 30):
        ok = 0
        detail = []
        for name, x0, y0, x1, y1, rank, et, eb in cases:
            path = next((f"{r}\\{name}" for r in ROOTS if os.path.exists(f"{r}\\{name}")), None)
            if not path:
                continue
            a = np.array(Image.open(path).convert("RGB"))
            Hh, W = a.shape[0], a.shape[1]
            box = (max(0, int(x0)), max(0, int(y0)), min(W, int(x1)), min(Hh, int(y1)))
            # 圆环 = 外扩 k 的框 减去 原框
            o = (max(0, box[0] - k), max(0, box[1] - k),
                 min(W, box[2] + k), min(Hh, box[3] + k))
            mask = np.zeros((Hh, W), bool)
            mask[o[1]:o[3], o[0]:o[2]] = True
            inner = np.zeros((Hh, W), bool)
            inner[box[1]:box[3], box[0]:box[2]] = True
            mask &= ~inner
            if mask.sum() < 200:
                detail.append(f"    {name[:34]} {rank} 环太小({mask.sum()})")
                continue
            H, S, V, R, G, B = to_hsv(a)
            w, out, tot = vote(H[mask], S[mask], V[mask], R[mask], G[mask], B[mask])
            if w == eb:
                ok += 1
            else:
                detail.append(f"    {name[:34]} {rank} 环判={w} 期望={eb} votes={out}")
        print(f"外扩 {k:2d}px 圆环判底色正确: {ok}/{len(cases)}")
        for d in detail[:8]:
            print(d)


if __name__ == "__main__":
    main()
