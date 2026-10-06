# 白底红字的安全性取证。
#
# 用户用的配色包含【白底 + 红色字体】。而"红色"和"黄色"在通道序上都是暖的
# (R>G)，所以只看"R>G 占比"的判据A 会把"白底红字"误判成"黄底被闪光冲淡"。
#
# 本脚本量：把 chromatic 群拆成暖子群/冷子群，看暖子群的平均色相落在哪个色相带。
#   黄底被冲淡  -> 暖子群色相应在 15~80（黄带）
#   白底红字    -> 暖子群色相应在 340~15（红带）
# 若两者可用色相带分开，就能把判据A 收紧成"只认黄带"，红字就伤不到了。
import os
import numpy as np
from PIL import Image

CASES = [
    ("18-45-22(黄底错判白)", r"D:\junqi_referee\camera_backup\Screenshot_2026-06-28-18-45-22-62_24284f75eb70577218a96e3354e9b7e4.jpg", (378, 1845, 623, 2062)),
    ("18-45-47(黄底错判白)", r"D:\junqi_referee\camera_backup\Screenshot_2026-06-28-18-45-47-56_24284f75eb70577218a96e3354e9b7e4.jpg", (299, 1861, 545, 2094)),
    ("18-46-00(黄底错判白)", r"D:\junqi_referee\camera_backup\Screenshot_2026-06-28-18-46-00-88_24284f75eb70577218a96e3354e9b7e4.jpg", (273, 1839, 589, 2121)),
    ("IMG408-ok(黄底已对)", r"D:\junqi_referee\debug_ocr\IMG20261001160408.jpg", (490, 1562, 940, 2004)),
    ("IMG408-营长(绿底已对)", r"D:\junqi_referee\debug_ocr\IMG20261001160408.jpg", (422, 868, 1374, 1392)),
]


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


def circ_mean(hs):
    if len(hs) == 0:
        return -1
    rad = np.radians(hs)
    return float((np.degrees(np.arctan2(np.sin(rad).mean(), np.cos(rad).mean())) + 360) % 360)


def report(label, path, rect, chromatic_filter):
    a = np.array(Image.open(path).convert("RGB"))
    h, s, v, r, g, b = to_hsv(a[rect[1]:rect[3], rect[0]:rect[2]])
    m = chromatic_filter(v, s)
    H, S, V, R, G, B = h[m], s[m], v[m], r[m], g[m], b[m]
    warm = (R > G * 1.02)
    cool = (G > R * 1.02)
    hw, hc = H[warm], H[cool]
    print(f"{label}:")
    print(f"   chromatic n={m.sum()}  暖={warm.sum()}({100*warm.mean():.1f}%)  冷={cool.sum()}({100*cool.mean():.1f}%)")
    if len(hw):
        print(f"   暖子群 平均色相={circ_mean(hw):.1f}  "
              f"落在黄带15~80 的比例={100*np.mean((hw>=15)&(hw<80)):.1f}%  "
              f"落在红带(>=340或<15)的比例={100*np.mean((hw>=340)|(hw<15)):.1f}%")
    if len(hc):
        print(f"   冷子群 平均色相={circ_mean(hc):.1f}")


def main():
    for label, path, rect in CASES:
        if not os.path.exists(path):
            print(f"{label}: 缺图")
            continue
        report(label, path, rect, lambda v, s: (v <= 0.92) & (s >= 0.50))

    # 合成参照：白底红字
    print("\n=== 合成参照：白底 + 红字（模拟红字像素与中性白底）===")
    red = np.array([[[190, 40, 35], [205, 50, 42], [175, 35, 30], [200, 45, 38]] * 4] * 4, dtype=np.uint8)
    h, s, v, r, g, b = to_hsv(red)
    print(f"   红字像素 平均色相={circ_mean(h.ravel()):.1f} S均值={s.mean():.2f} "
          f"R/G={(r.mean()/g.mean()):.2f} 暖占比={100*(h.ravel()>=0).mean()*0+100*np.mean(r.ravel()>g.ravel()*1.02):.1f}%")


if __name__ == "__main__":
    main()
