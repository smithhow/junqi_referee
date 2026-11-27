import os
import cv2
import numpy as np
from pathlib import Path
from datetime import datetime

def analyze_image_full(image_path):
    """全面分析单张图片"""
    result = {
        'filename': os.path.basename(image_path),
        'timestamp': None,
        'shape': None,
        'blur': None,
        'brightness': None,
        'reflection': None,
        'white_boxes': [],
        'chess_contours': [],
        'issues': []
    }
    
    # 提取时间戳
    base = os.path.basename(image_path)
    if base.startswith('ocr_') and base.endswith('.png'):
        ts_str = base[4:-4]
        if ts_str.isdigit():
            result['timestamp'] = int(ts_str)
    
    img = cv2.imread(image_path)
    if img is None:
        result['issues'].append('无法读取图片')
        return result
    
    result['shape'] = img.shape
    
    gray = cv2.cvtColor(img, cv2.COLOR_BGR2GRAY)
    hsv = cv2.cvtColor(img, cv2.COLOR_BGR2HSV)
    
    # 图像质量
    fm = cv2.Laplacian(gray, cv2.CV_64F).var()
    result['blur'] = {
        'value': fm,
        'status': '清晰' if fm > 100 else '模糊' if fm > 50 else '严重模糊',
        '严重程度': '低' if fm > 100 else '中' if fm > 50 else '高'
    }
    
    mean_br = np.mean(gray)
    result['brightness'] = {
        'value': mean_br,
        'status': '适中' if 80 < mean_br < 180 else '偏暗' if mean_br <= 80 else '过曝',
        '严重程度': '低'
    }
    
    high_pixels = np.sum(gray > 220)
    high_ratio = high_pixels / (img.shape[0] * img.shape[1])
    result['reflection'] = {
        'value': high_ratio * 100,
        'status': '无' if high_ratio < 0.1 else '有' if high_ratio < 0.3 else '严重',
        '严重程度': '低' if high_ratio < 0.1 else '中' if high_ratio < 0.3 else '高'
    }
    
    # 白色框检测
    lower_white = np.array([0, 0, 200])
    upper_white = np.array([180, 30, 255])
    white_mask = cv2.inRange(hsv, lower_white, upper_white)
    white_contours, _ = cv2.findContours(white_mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
    
    for cnt in white_contours:
        area = cv2.contourArea(cnt)
        if 500 < area < 100000:
            rect = cv2.minAreaRect(cnt)
            box = cv2.boxPoints(rect)
            box = np.array(box, dtype=np.int32)
            width1 = np.linalg.norm(box[0] - box[1])
            height1 = np.linalg.norm(box[1] - box[2])
            aspect_ratio = max(width1, height1) / min(width1, height1)
            
            result['white_boxes'].append({
                'area': area,
                'aspect_ratio': aspect_ratio,
                'deformed': aspect_ratio > 1.5,
                'vertices': box.tolist()
            })
    
    # 棋子轮廓检测
    colors_to_detect = [
        ("绿色", np.array([35, 40, 40]), np.array([85, 255, 255])),
        ("红色", np.array([0, 40, 40]), np.array([10, 255, 255])),
        ("蓝色", np.array([90, 40, 40]), np.array([130, 255, 255])),
    ]
    
    for name, lower, upper in colors_to_detect:
        mask = cv2.inRange(hsv, lower, upper)
        contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        for cnt in contours:
            area = cv2.contourArea(cnt)
            if 500 < area < 50000:
                x, y, w, h = cv2.boundingRect(cnt)
                aspect = w / h if h > 0 else 0
                result['chess_contours'].append({
                    'color': name,
                    'area': area,
                    'x': x,
                    'y': y,
                    'width': w,
                    'height': h,
                    'aspect_ratio': aspect
                })
    
    # 问题检测
    if result['blur']['严重程度'] != '低':
        result['issues'].append(f"图像模糊: {result['blur']['status']} (Laplacian: {result['blur']['value']:.2f})")
    
    if result['reflection']['严重程度'] != '低':
        result['issues'].append(f"图像反光: {result['reflection']['status']} (高光比例: {result['reflection']['value']:.2f}%)")
    
    # 检测框变形
    if any(box['deformed'] for box in result['white_boxes']):
        result['issues'].append(f"识别框变形: 检测到{sum(1 for b in result['white_boxes'] if b['deformed'])}个变形框")
    
    # 检测框过多或过少
    if len(result['white_boxes']) > 10:
        result['issues'].append(f"识别框过多: {len(result['white_boxes'])}个（可能误检）")
    
    return result


def generate_report(results, output_path):
    """生成分析报告"""
    report = []
    report.append("=" * 80)
    report.append("军棋识别图像分析报告")
    report.append(f"生成时间: {datetime.now().strftime('%Y-%m-%d %H:%M:%S')}")
    report.append(f"分析图片数: {len(results)}")
    report.append("=" * 80)
    
    # 问题汇总
    all_issues = []
    for r in results:
        all_issues.extend(r['issues'])
    
    report.append(f"\n问题汇总:")
    report.append(f"  涉及图片: {len([r for r in results if r['issues']])} / {len(results)}")
    report.append(f"  总问题数: {len(all_issues)}")
    
    # 图像质量汇总
    blur_values = [r['blur']['value'] for r in results]
    bright_values = [r['brightness']['value'] for r in results]
    reflection_values = [r['reflection']['value'] for r in results]
    
    report.append(f"\n图像质量统计:")
    report.append(f"  模糊度范围: {min(blur_values):.2f} - {max(blur_values):.2f}")
    report.append(f"  亮度范围: {min(bright_values):.2f} - {max(bright_values):.2f}")
    report.append(f"  反光比例范围: {min(reflection_values):.2f}% - {max(reflection_values):.2f}%")
    
    # 详细分析
    for r in results:
        report.append(f"\n{'='*80}")
        report.append(f"图片: {r['filename']}")
        report.append(f"{'='*80}")
        report.append(f"  尺寸: {r['shape'][1]}x{r['shape'][0]}")
        report.append(f"  时间戳: {r['timestamp']}")
        
        report.append(f"\n  图像质量:")
        report.append(f"    模糊度: {r['blur']['value']:.2f} ({r['blur']['status']})")
        report.append(f"    亮度: {r['brightness']['value']:.2f} ({r['brightness']['status']})")
        report.append(f"    反光: {r['reflection']['value']:.2f}% ({r['reflection']['status']})")
        
        report.append(f"\n  识别框统计:")
        report.append(f"    白色框数量: {len(r['white_boxes'])}")
        if r['white_boxes']:
            deform_count = sum(1 for b in r['white_boxes'] if b['deformed'])
            report.append(f"    变形框数量: {deform_count}")
            report.append(f"    框面积范围: {min(b['area'] for b in r['white_boxes']):.0f} - {max(b['area'] for b in r['white_boxes']):.0f}")
        
        report.append(f"\n  棋子轮廓:")
        report.append(f"    检测数量: {len(r['chess_contours'])}")
        if r['chess_contours']:
            color_counts = {}
            for c in r['chess_contours']:
                color_counts[c['color']] = color_counts.get(c['color'], 0) + 1
            report.append(f"    各颜色数量: {color_counts}")
        
        if r['issues']:
            report.append(f"\n  检测到的问题:")
            for issue in r['issues']:
                report.append(f"    - {issue}")
    
    # 总结和建议
    report.append(f"\n{'='*80}")
    report.append("问题分析与改进建议")
    report.append(f"{'='*80}")
    
    # 1. 识别框准确性
    report.append(f"\n【1. 棋子识别框准确性】")
    total_boxes = sum(len(r['white_boxes']) for r in results)
    deformed_boxes = sum(sum(1 for b in r['white_boxes'] if b['deformed']) for r in results)
    report.append(f"  总检测框数: {total_boxes}")
    report.append(f"  变形框数: {deformed_boxes}")
    report.append(f"  变形率: {deformed_boxes/total_boxes*100:.1f}% if total_boxes > 0 else 0")
    
    report.append(f"\n  问题原因:")
    report.append(f"    - 识别框算法可能基于颜色阈值，受到光照影响")
    report.append(f"    - 棋盘网格线可能被误检为识别框")
    report.append(f"    - 图像透视变换未正确校正")
    
    report.append(f"\n  改进建议:")
    report.append(f"    - 使用形态学操作过滤小区域")
    report.append(f"    - 基于棋盘网格线特征过滤")
    report.append(f"    - 增加识别框长宽比约束")
    
    # 2. 图像质量
    report.append(f"\n【2. 图像质量问题】")
    blur_count = sum(1 for r in results if r['blur']['严重程度'] != '低')
    reflection_count = sum(1 for r in results if r['reflection']['严重程度'] != '低')
    
    report.append(f"  模糊图片数: {blur_count}")
    report.append(f"  反光图片数: {reflection_count}")
    
    report.append(f"\n  问题原因:")
    report.append(f"    - 手机摄像头自动对焦未完成")
    report.append(f"    - 手持拍照有抖动")
    
    report.append(f"\n  改进建议:")
    report.append(f"    - 增加拍照前对焦提示")
    report.append(f"    - 增加防抖机制（快门延迟）")
    report.append(f"    - 使用VOF光学防抖")
    
    # 3. 翻转感应
    report.append(f"\n【3. 翻转感应】")
    report.append(f"  分析: 用户提到翻转感应逻辑不要改动，仅分析图像")
    
    # 读取代码
    report.append(f"\n{'='*80}")
    report.append("详细数据")
    report.append(f"{'='*80}")
    
    for r in results:
        report.append(f"\n{r['filename']}:")
        report.append(f"  棋子轮廓详细数据:")
        for i, c in enumerate(r['chess_contours'][:5]):
            report.append(f"    {i+1}. {c['color']}: area={c['area']:.0f}, pos=({c['x']},{c['y']}), aspect={c['aspect_ratio']:.2f}")
    
    return '\n'.join(report)


def main():
    images_dir = "D:\\junqi_referee\\images"
    
    results = []
    for img_file in sorted(Path(images_dir).glob("*.png")):
        results.append(analyze_image_full(str(img_file)))
    
    report = generate_report(results, "report.txt")
    
    # 保存报告
    with open("D:\\junqi_referee\\analysis_report.txt", "w", encoding='utf-8') as f:
        f.write(report)
    
    print(report)
    print(f"\n报告已保存至: D:\\junqi_referee\\analysis_report.txt")


if __name__ == "__main__":
    main()
