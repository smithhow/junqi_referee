# 检验假设：截图里烙着的调试图线框是否真的干扰了 ML Kit 的 OCR。
#
# 背景：旋转遍在几张图上"认得出字、框定位偏了约 100px"。
# 我曾推测是 App 自己的绿/红线框干扰了识别 —— 但这只是目测的间接观察，
# **没有证据**。这里做直接 A/B 实验：
#   原图      : Screenshot_2026-06-28-18-45-05-40_...jpg
#   修补版    : WIRETEST_18-45-05-05-40_clean.jpg  （线框像素被邻近像素填掉）
# 两者一起丢进设备回放，比较 ML Kit 认字结果。
#
# 修补方法：线框是纯色细线（绿 g>200&r<80&b<80 / 红 r>200&g<80&b<80），
# 逐轮用 4 邻域非线框像素的均值填充，直到没有空洞。
import os
import re
import numpy as np
from PIL import Image

CAM = r"D:\junqi_referee\camera_backup"
STAGE = r"C:\Users\ADMINI~1\AppData\Local\Temp\opencode\replay_in"

# 旋转遍救回、但颜色判错的图（最有诊断价值）
TARGETS = [
    "Screenshot_2026-06-28-18-45-05-40_24284f75eb70577218a96e3354e9b7e4.jpg",
    "Screenshot_2026-06-28-18-45-34-23_24284f75eb70577218a96e3354e9b7e4.jpg",
    "Screenshot_2026-06-28-18-47-25-51_24284f75eb70577218a96e3354e9b7e4.jpg",
    # 对照组：一直判对的（若修补版反而变差，说明修补本身破坏了图像）
    "Screenshot_2026-06-25-21-35-40-77_24284f75eb70577218a96e3354e9b7e4.jpg",
    "Screenshot_2026-06-27-22-14-37-78_24284f75eb70577218a96e3354e9b7e4.jpg",
]


def overlay_mask(a):
    r = a[:, :, 0].astype(np.int16)
    g = a[:, :, 1].astype(np.int16)
    b = a[:, :, 2].astype(np.int16)
    green = (g > 190) & (r < 90) & (b < 90)
    red = (r > 190) & (g < 90) & (b < 90)
    return green | red


def inpaint(a, mask, iters=40):
    out = a.astype(np.float32).copy()
    m = mask.copy()
    H, W = m.shape
    # 用非线框像素的均值初始化空洞
    if (~m).sum() > 0:
        out[m] = out[~m].mean(axis=0)
    for _ in range(iters):
        if not m.any():
            break
        acc = np.zeros_like(out)
        cnt = np.zeros((H, W, 1), np.float32)
        for dy, dx in ((0, 1), (0, -1), (1, 0), (-1, 0)):
            shifted = np.roll(np.roll(out, dy, axis=0), dx, axis=1)
            sm = np.roll(np.roll(m, dy, axis=0), dx, axis=1)
            acc += shifted * (~sm)[..., None]
            cnt += (~sm)[..., None]
        filled = m & (cnt[..., 0] > 0)
        if not filled.any():
            break
        out[filled] = (acc[filled] / cnt[filled])
        m = m & ~filled
    return np.clip(out, 0, 255).astype(np.uint8)


def main():
    os.makedirs(STAGE, exist_ok=True)
    for name in TARGETS:
        src = os.path.join(CAM, name)
        if not os.path.exists(src):
            print("缺图", name)
            continue
        a = np.array(Image.open(src).convert("RGB"))
        m = overlay_mask(a)
        n = int(m.sum())
        cleaned = inpaint(a, m)
        # 文件名里带原图时间戳，这样 diag 的前缀过滤能一次选中"原图 + 修补版"
        ts = re.search(r"(\d{4}-\d{2}-\d{2}-\d{2}-\d{2}-\d{2})", name).group(1)
        out_name = f"WIRETEST_{ts}_clean.jpg"
        Image.fromarray(cleaned).save(os.path.join(STAGE, out_name), quality=95)
        print(f"{name[:34]:36s} 线框像素={n:6d} ({100*n/m.size:5.3f}%) -> {out_name}")


if __name__ == "__main__":
    main()
