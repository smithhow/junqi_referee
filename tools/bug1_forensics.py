# Bug-1 续：复刻 _classifyColors 的完整过滤链，统计司令块 k-means 暗簇里
# 每个像素最终投给什么、或者为什么不投票。
# 设备/主机日志：bg cluster 27146px -> 绿1497 黄459 白312（92% 不投票）
import numpy as np
from PIL import Image

IMG = r"D:\junqi_referee\debug_ocr\IMG20261001160408.jpg"
RECT = (490, 1562, 940, 2004)   # 主机测试用的 OCR 文字框
CTEXT, CBG = 222.0, 159.7       # 设备/主机日志里的 k-means 亮度质心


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
    mr = nz & (mx == r)
    mg = nz & (mx == g) & ~mr
    mb = nz & (mx == b) & ~mr & ~mg
    h[mr] = (60 * ((g - b) / np.maximum(d, 1e-9))[mr]) % 360
    h[mg] = 60 * ((b - r) / np.maximum(d, 1e-9))[mg] + 120
    h[mb] = 60 * ((r - g) / np.maximum(d, 1e-9))[mb] + 240
    return h, s, v, r, g, b


def main():
    a = np.array(Image.open(IMG).convert("RGB"))
    crop = a[RECT[1]:RECT[3], RECT[0]:RECT[2]]
    h, s, v, r, g, b = to_hsv(crop)
    # k-means 亮度二分：质心已知，用中点近似分割点
    cut = (CTEXT + CBG) / 2.0 / 255.0
    bg = ((r + g + b) / 3.0) < cut
    print(f"暗簇像素数={bg.sum()}")

    H, S, V, R, G, B = h[bg], s[bg], v[bg], r[bg], g[bg], b[bg]
    has_green_hue = (H >= 80) & (H < 190)
    has_yellow_hue = (H >= 15) & (H < 80) & ((R >= G * 1.12) | (G <= B))
    has_blue_hue = (H >= 190) & (H < 270) & (B >= G * 1.10)
    has_red_hue = (((H >= 340) | (H < 15)) & (R > G * 2.0)) | ((H >= 320) & (S > 0.35))
    is_white = (V > 0.70) & (S < 0.25) & ~has_green_hue & ~has_yellow_hue & ~has_blue_hue & ~has_red_hue
    glare = (V > 0.85) & (S < 0.15) & ~is_white
    over = V > 0.92
    black = (V < 0.20) & (S < 0.25) & ~is_white
    low_s = S < 0.12

    print(f"  投 white      = {is_white.sum()}")
    print(f"  _isGlare 跳过 = {glare.sum()}")
    print(f"  过曝跳过      = {(over & ~is_white & ~glare).sum()}")
    print(f"  投 black      = {black.sum()}")
    print(f"  s<0.12 跳过   = {low_s.sum()}")
    rest = ~(is_white | glare | over | black | low_s)
    print(f"  进入色相分支  = {rest.sum()}")

    RH, RS, RV, RR, RG, RB = H[rest], S[rest], V[rest], R[rest], G[rest], B[rest]
    red = (((RH >= 340) | (RH < 15)) & (RR > RG * 2.0)) | ((RH >= 320) & (RS > 0.35))
    blue = (RH >= 190) & (RH < 270) & (RB > RG * 1.10)
    green_h = (RH >= 80) & (RH < 190)
    yellow_zone = RH < 80
    print(f"    红色分支 = {red.sum()}")
    print(f"    蓝色分支 = {blue.sum()}")
    print(f"    绿区间(80-190) = {green_h.sum()}")
    print(f"    黄绿重叠区(h<80) = {yellow_zone.sum()}")

    YR, YG, YB = RR[yellow_zone], RG[yellow_zone], RB[yellow_zone]
    print(f"      其中 r > g*1.02 (投黄) = {(YR > YG * 1.02).sum()}")
    print(f"      其中 g > r*1.02 (投绿) = {(YG > YR * 1.02).sum()}")
    print(f"      其中 |r-g| 死区内(弃权) = {((YR <= YG * 1.02) & (YG <= YR * 1.02)).sum()}")
    rg_ratio = YR / np.maximum(YG, 1e-9)
    q = lambda p: np.percentile(rg_ratio, p)
    print(f"      R/G 分布 P5={q(5):.4f} P25={q(25):.4f} P50={q(50):.4f} "
          f"P75={q(75):.4f} P95={q(95):.4f}")
    for thr in (1.000, 1.005, 1.01, 1.02, 1.03):
        print(f"      阈值 r>g*{thr:.3f} -> 投黄 {(YR > YG * thr).sum():6d}   "
              f"死区 {((YR <= YG * thr) & (YG <= YR * thr)).sum():6d}")
    print(f"      该群平均 RGB={RR[yellow_zone].mean()*255:.0f}/"
          f"{RG[yellow_zone].mean()*255:.0f}/{RB[yellow_zone].mean()*255:.0f} "
          f"H均值={RH[yellow_zone].mean():.1f} S均值={RS[yellow_zone].mean():.3f}")


if __name__ == "__main__":
    main()
