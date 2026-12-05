import os
import cv2
import numpy as np
from pathlib import Path

def comprehensive_analysis(image_path):
    """全面分析图片"""
    print(f"\n{'='*60}")
    print(f"全面分析: {os.path.basename(image_path)}")
    print(f"{'='*60}")
    
    img = cv2.imread(image_path)
    if img is None:
        print("❌ 无法读取图片")
        return
    
    height, width = img.shape[:2]
    gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
    hsv = cv2.cvtColor(img, cv2.COLOR_BGR2HSV)
    
    # 详细数据
    print("\n【详细数据】")
    print(f"  尺寸: {width}x{height}")
    
    # 模糊度
    fm = cv2.Laplacian(gray, cv2.CV_64F).var()
    blur_status = "✅ 清晰" if fm > 100 else "⚠️ 模糊" if fm > 50 else "❌ 严重模糊"
    print(f"  模糊度 (Laplacian): {fm:.2f} - {blur_status}")
    
    # 亮度
    mean_br = np.mean(gray)
    brightness_status = "✅ 适中" if 80 < mean_br < 180 else "⚠️ 暗" if mean_br <= 80 else "⚠️ 过曝"
    print(f"  平均亮度: {mean_br:.2f} - {brightness_status}")
    
    # 反射（高光比例）
    high_pixels = np.sum(gray > 220)
    high_ratio = high_pixels / (width * height)
    reflection_status = "✅ 无反射" if high_ratio < 0.1 else "⚠️ 有反射" if high_ratio < 0.3 else "❌ 严重反光"
    print(f"  高光比例: {high_ratio*100:.2f}% - {reflection_status}")
    
    # 检测白色框
    lower_white = np.array([0, 0, 200])
    upper_white = np.array([180, 30, 255])
    white_mask = cv2.inRange(hsv, lower_white, upper_white)
    white_contours, _ = cv2.findContours(white_mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    
    white_boxes = []
    for cnt in white_contours:
        area = cv2.contourArea(cnt)
        if 500 < area < 100000:
            rect = cv2.minAreaRect(cnt)
            box = cv2.boxPoints(rect)
            box = np.array(box, dtype=np.int32)
            white_boxes.append(box)
    print(f"  白色框数量: {len(white_boxes)}")
    
    # 检测绿色棋子
    lower_green = np.array([35, 40, 40])
    upper_green = np.array([85, 255, 255])
    green_mask = cv2.inRange(hsv, lower_green, upper_green)
    green_contours, _ = cv2.findContours(green_mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    valid_green = [c for c in green_contours if 500 < cv2.contourArea(c) < 50000]
    print(f"  绿色棋子: {len(valid_green)} 个")
    
    # 检测红色棋子（底面）
    lower_red1 = np.array([0, 40, 40])
    upper_red1 = np.array([10, 255, 255])
    red_mask1 = cv2.inRange(hsv, lower_red1, upper_red1)
    red_contours1, _ = cv2.findContours(red_mask1, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    valid_red1 = [c for c in red_contours1 if 500 < cv2.contourArea(c) < 50000]
    print(f"  红色区域: {len(valid_red1)} 个")
    
    # 检测蓝色棋子
    lower_blue = np.array([90, 40, 40])
    upper_blue = np.array([130, 255, 255])
    blue_mask = cv2.inRange(hsv, lower_blue, upper_blue)
    blue_contours, _ = cv2.findContours(blue_mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    valid_blue = [c for c in blue_contours if 500 < cv2.contourArea(c) < 50000]
    print(f"  蓝色区域: {len(valid_blue)} 个")
    
    # 频谱分析（模糊检测）
    f_transform = np.fft.fft2(gray)
    f_shift = np.fft.fftshift(f_transform)
    magnitude = 20 * np.log(np.abs(f_shift) + 1)
    high_freq_ratio = np.sum(magnitude > 25) / magnitude.size
    print(f"  高频成分比例: {high_freq_ratio*100:.2f}%")
    
    # 边缘统计
    edges = cv2.Canny(gray, 50, 150)
    edge_density = np.sum(edges > 0) / edges.size
    print(f"  边缘密度: {edge_density*100:.2f}%")


def main():
    images_dir = "D:\\junqi_referee\\images"
    
    for img_file in sorted(Path(images_dir).glob("*.png")):
        comprehensive_analysis(str(img_file))
    
    print("\n" + "="*60)
    print("分析完成")
    print("="*60)


if __name__ == "__main__":
    main()
