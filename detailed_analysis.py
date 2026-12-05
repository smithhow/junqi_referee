import os
import cv2
import numpy as np
from pathlib import Path

def detailed_analysis(image_path):
    """详细分析图片"""
    print(f"\n{'='*60}")
    print(f"详细分析: {os.path.basename(image_path)}")
    print(f"{'='*60}")
    
    img = cv2.imread(image_path)
    if img is None:
        print("❌ 无法读取图片")
        return
    
    height, width = img.shape[:2]
    gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
    
    # 1. 图像质量
    print("\n【图像质量】")
    fm = cv2.Laplacian(gray, cv2.CV_64F).var()
    print(f"  模糊度: {fm:.2f}")
    
    # 2. 检测识别框（基于棋子颜色特征）
    print("\n【识别框分析】")
    
    hsv = cv2.cvtColor(img, cv2.COLOR_BGR2HSV)
    
    # 检测绿色区域（棋子正面）
    lower_green = np.array([35, 40, 40])
    upper_green = np.array([85, 255, 255])
    green_mask = cv2.inRange(hsv, lower_green, upper_green)
    
    # 寻找绿色轮廓
    contours, _ = cv2.findContours(green_mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    
    # 筛选可能是棋子的轮廓
    chess_contours = []
    for cnt in contours:
        area = cv2.contourArea(cnt)
        if 500 < area < 50000:
            x, y, w, h = cv2.boundingRect(cnt)
            aspect = w / h if h > 0 else 0
            if 0.8 < aspect < 1.5:
                chess_contours.append((x, y, w, h, area))
    
    print(f"  检测到绿色棋子: {len(chess_contours)} 个")
    
    # 3. 白色框检测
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
    
    print(f"  检测到白色框: {len(white_boxes)} 个")
    
    print(f"\n  棋子轮廓: {len(chess_contours)}")
    print(f"  白色框: {len(white_boxes)}")


def main():
    images_dir = "D:\\junqi_referee\\images"
    
    for img_file in sorted(Path(images_dir).glob("*.png")):
        detailed_analysis(str(img_file))
    
    print("\n" + "="*60)
    print("分析完成")
    print("="*60)


if __name__ == "__main__":
    main()
