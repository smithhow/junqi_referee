import os
import cv2
import numpy as np
from pathlib import Path

def analyze_image(image_path):
    """分析单张图片"""
    print(f"\n{'='*60}")
    print(f"分析图片: {os.path.basename(image_path)}")
    print(f"{'='*60}")
    
    img = cv2.imread(image_path)
    if img is None:
        print("❌ 无法读取图片")
        return
    
    height, width = img.shape[:2]
    print(f"尺寸: {width}x{height}")
    
    # 1. 图像质量分析
    print("\n【1. 图像质量分析】")
    
    # 模糊度检测 (Laplacian variance)
    gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
    fm = cv2.Laplacian(gray, cv2.CV_64F).var()
    blur_status = "✅ 清晰" if fm > 100 else "⚠️ 模糊" if fm > 50 else "❌ 严重模糊"
    print(f"模糊度 (Laplacian): {fm:.2f} - {blur_status}")
    
    # 过曝/欠曝检测
    mean_brightness = np.mean(gray)
    brightness_status = "✅ 亮度适中" if 80 < mean_brightness < 180 else "⚠️ 偏暗" if mean_brightness <= 80 else "⚠️ 过曝"
    print(f"平均亮度: {mean_brightness:.2f} - {brightness_status}")
    
    # 反射检测 (高光区域)
    high_pixels = np.sum(gray > 220)
    high_ratio = high_pixels / (width * height)
    reflection_status = "✅ 无明显反射" if high_ratio < 0.1 else "⚠️ 有反射" if high_ratio < 0.3 else "❌ 严重反光"
    print(f"高光区域比例: {high_ratio*100:.2f}% - {reflection_status}")
    
    # 2. 识别框分析
    print("\n【2. 棋子识别框分析】")
    
    # 尝试检测识别框 (白色矩形框)
    # 转换到 HSV 检测白色区域
    hsv = cv2.cvtColor(img, cv2.COLOR_BGR2HSV)
    lower_white = np.array([0, 0, 200])
    upper_white = np.array([180, 30, 255])
    white_mask = cv2.inRange(hsv, lower_white, upper_white)
    
    # 寻找轮廓
    contours, _ = cv2.findContours(white_mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    
    boxes = []
    for cnt in contours:
        area = cv2.contourArea(cnt)
        if 100 < area < 50000:  # 过滤过小或过大的区域
            rect = cv2.minAreaRect(cnt)
            box = cv2.boxPoints(rect)
            box = np.array(box, dtype=np.int32)
            boxes.append(box)
    
    print(f"检测到白色框数量: {len(boxes)}")
    
    if len(boxes) > 0:
        # 分析每个框
        for i, box in enumerate(boxes):
            # 计算框的长宽比
            width1 = np.linalg.norm(box[0] - box[1])
            height1 = np.linalg.norm(box[1] - box[2])
            aspect_ratio = max(width1, height1) / min(width1, height1)
            
            print(f"  框 {i+1}:")
            print(f"    面积: {cv2.contourArea(box):.2f}")
            print(f"    长宽比: {aspect_ratio:.2f} {'✅ 正常' if aspect_ratio < 1.5 else '⚠️ 变形'}")
    
    # 3. 棋子区域分析
    print("\n【3. 棋子区域分析】")
    
    # 使用 Canny 边缘检测
    edges = cv2.Canny(gray, 50, 150)
    edge_contours, _ = cv2.findContours(edges, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    
    # 筛选出棋子大小的轮廓
    piece_contours = []
    for cnt in edge_contours:
        x, y, w, h = cv2.boundingRect(cnt)
        area = w * h
        if 500 < area < 20000:  # 棋子大致尺寸
            piece_contours.append((x, y, w, h))
    
    print(f"检测到棋子轮廓数量: {len(piece_contours)}")
    
    # 4. 翻转状态分析
    print("\n【4. 翻转状态分析】")
    
    # 检查棋子姿态
    # 如果棋子呈现倾斜或非正常姿态，可能正在翻转
    if len(piece_contours) > 0:
        for i, (x, y, w, h) in enumerate(piece_contours[:3]):  # 分析前3个棋子
            aspect = w / h if h > 0 else 0
            print(f"  棋子 {i+1}: 宽高比 {aspect:.2f}, 位置 ({x}, {y})")
    
    print("\n")


def main():
    images_dir = "D:\\junqi_referee\\images"
    
    print("=" * 60)
    print("军棋识别图像分析报告")
    print("=" * 60)
    
    for img_file in sorted(Path(images_dir).glob("*.png")):
        analyze_image(str(img_file))
    
    print("=" * 60)
    print("分析完成")
    print("=" * 60)


if __name__ == "__main__":
    main()
