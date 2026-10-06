# 量化 14 张 MISS 的共性：棋子文字的排版方向。
#
# 肉眼发现 07-09-43 两颗棋子的字都是【竖排】（阅读方向旋转了约 90°）。
# ML Kit 的中文识别器对旋转文字召回很差，而 OcrService 现在的 3 遍
# （原图 / 红通道 / gamma 0.4）里【没有旋转遍】。
#
# 本脚本对 46 张图：分割出棋子 -> 分出体色/字色 -> 对字色像素做 PCA，
# 得到"阅读方向"相对水平线的角度，看 MISS 组是否集中在竖排。
import os
import re
import glob
import numpy as np
from PIL import Image

CAM = r"D:\junqi_referee\camera_backup"
DBG = r"D:\junqi_referee\debug_ocr"

MISS = {
    "06-25-21-38-18-54", "06-25-21-40-43-34", "06-25-21-40-55-73", "06-25-21-41-11-78",
    "06-28-16-45-12-73", "06-28-16-46-41-61", "06-28-18-44-51-87", "06-28-18-45-05-40",
    "06-28-18-45-34-23", "06-28-18-46-48-92", "06-28-18-47-25-51", "06-28-18-47-52-50",
    "06-28-18-48-07-96", "06-29-07-09-43-99",
}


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


def skin(h, s, v, r, g, b):
    return (h >= 5) & (h <= 45) & (s >= 0.18) & (s <= 0.62) & (r > g) & (g > b)


def analyse(path):
    im = Image.open(path).convert("RGB")
    a = np.array(im)
    h, s, v, r, g, b = to_hsv(a)
    H, W = h.shape
    # 只看画面中央 80%（棋子在中间），去掉状态栏/相册UI/底部按钮
    m = np.zeros((H, W), bool)
    m[int(H * 0.10):int(H * 0.90), int(W * 0.10):int(W * 0.90)] = True
    piece = m & (s >= 0.35) & (v >= 0.30) & ~skin(h, s, v, r, g, b)
    if piece.sum() < 3000:
        return None
    # 在棋子掩码内按色相聚类：体色(多数) vs 字色(少数)
    yellow = piece & (h >= 15) & (h < 80) & (r > g * 1.02)
    green = piece & (h >= 80) & (h < 190) & (g > r * 1.02)
    n_y, n_g = int(yellow.sum()), int(green.sum())
    if n_y < 800 or n_g < 800:
        return None
    # 字色 = 数量较少的那一簇
    if n_y <= n_g:
        body, text, n_body, n_text = green, yellow, n_g, n_y
    else:
        body, text, n_body, n_text = yellow, green, n_y, n_g
    if n_text < 500:
        return None
    ys, xs = np.nonzero(text)
    if len(xs) < 500:
        return None
    x = xs.astype(np.float64); y = ys.astype(np.float64)
    x -= x.mean(); y -= y.mean()
    cov = np.array([[(x * x).mean(), (x * y).mean()], [(x * y).mean(), (y * y).mean()]])
    w, vec = np.linalg.eigh(cov)
    # 主轴 = 两字连线方向 = 阅读方向（eigh 的特征向量按列存放）
    dx, dy = vec[:, int(np.argmax(w))]
    ang = np.degrees(np.arctan2(dy, dx)) % 180.0
    if ang > 90:
        ang -= 180
    return dict(angle=ang, n_text=n_text, n_body=n_body,
                text_ratio=n_text / (n_text + n_body))


def main():
    files = sorted(glob.glob(os.path.join(CAM, "*.jpg"))) + \
            sorted(glob.glob(os.path.join(DBG, "*.jpg")))
    rows = []
    for p in files:
        # 文件名形如 Screenshot_2026-06-25-21-38-18-54_24284f75eb....jpg
        parts = os.path.basename(p).split('_')
        key = parts[1][5:] if len(parts) > 1 and len(parts[1]) > 5 else parts[0][:20]
        try:
            res = analyse(p)
        except Exception as e:
            res = None
        if res is None:
            continue
        tag = "MISS" if key in MISS else ("原图" if "debug_ocr" in p else "ok")
        rows.append((tag, key, res["angle"], res["n_text"], res["text_ratio"]))

    def ang_bucket(a):
        # 阅读方向：0~30 或 150~180 => 横排；60~120 => 竖排
        a = abs(a)
        return "横排" if (a <= 30 or a >= 150) else ("竖排" if 60 <= a <= 120 else "斜排")

    from collections import Counter
    for tag in ("MISS", "ok", "原图"):
        sel = [r for r in rows if r[0] == tag]
        if not sel:
            continue
        c = Counter(ang_bucket(r[2]) for r in sel)
        print(f"{tag}: n={len(sel)}  排版方向 {dict(c)}")
        for t, k, a, nt, tr in sorted(sel, key=lambda x: x[2])[:16]:
            print(f"    {t:4s} {k}  角度={a:6.1f}  字像素={nt:7d} 字占比={tr*100:.1f}%")


if __name__ == "__main__":
    main()
