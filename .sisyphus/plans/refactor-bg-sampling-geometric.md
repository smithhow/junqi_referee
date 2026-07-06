# Refactor: 基于几何定位的文字周边底色采样

## TL;DR

> **Quick Summary**: 彻底重写底色采样方法。移除 `_findPieceBounds` 雷达扫描算法，改为基于文字几何关系的邻域采样法——紧贴文字框外侧采集底色像素，排除字迹色和反光白点。引入"两字合井"预处理，解决 ML Kit 将"司令"拆为"司""令"时棋子被跳过的问题。
>
> **Deliverables**:
> - 重写 `lib/services/color_detector.dart`（去雷达扫描 + 加邻域采样）
> - 新增 `lib/utils/text_region_utils.dart` 几何辅助函数
> - 修改 `lib/screens/home_screen.dart` OCR 预处理（空间合井）
>
> **Estimated Effort**: Medium
> **Parallel Execution**: YES — 3 waves, Wave 1 parallel

---

## 背景

### 当前方法的根本问题

`_findPieceBounds` 从文字框边缘向外逐像素扫描，找亮度/色差突变定位棋子边界。但这套方法有两个无法修复的缺陷：

1. **同底色相邻棋子**：两棋子接缝处底色完全相同，闪光灯消除阴影 → 无突变可检测 → 雷达扫过接缝进入邻棋
2. **雷达扫描方向与棋子几何不对齐**：四方向（上下左右）扫描，遇到偏移的文字框时误判边界
3. **tight rect 从文字边界启动**：状态机需要 ≥5px 稳定区 → tight rect 边缘无缓冲区 → 无法建立基线

### 新方法：文字邻域采样

核心洞察（来自用户）：

- **底色 = 文字外第一个非反光、非字迹的颜色**
- 不需要知道棋子边界在哪里
- 只需要知道文字框在哪里 → 框的紧邻外侧就是棋子表面
- 两个字的几何中心连线 = 棋子长轴方向 → 中点是棋子中心
- 两个棋子的中心连线的中点在接缝线上 → 用于隔离采样

### 新方法优势

- **不依赖棋子边缘检测** → 不关心接缝是否可见
- **不依赖亮度/色差突变** → 不分底色相同 / 不同
- **几何约束天然隔离邻棋** → 不会踩到邻棋
- **代码减少 ~100 行** → 雷达扫描逻辑全部移除

---

## 工作目标

### 三个核心改动

#### 改动 A：OCR 预处理 — 空间邻近合井（home_screen.dart）

**问题**：ML Kit 把"司令"拆成两条 TextLine（"司""令"），各自通过 `isValidTextForAnyRank` → false → `RankMapping.fromText` → unknown → **都被跳过**。

**解决**：在 OCR 循环顶端，先按空间邻近分组合井：

```dart
// 伪代码逻辑
for (final block in ocrResults) {
  // 收集所有 TextLine 到列表
}

// 空间分组：y 范围重叠 + x 间距 < 阈值 → 同一棋子
groups = spatialCluster(ocrResults, 
  yOverlapRequired: true,
  xGapThreshold: textBoxHeight * 1.5);

for (final group in groups) {
  if (group.length == 1) {
    // 单字处理（一字 / 正常识别）
    processSingle(text, box, cornerPoints);
  } else {
    // 多字：合并文本 + 合并 boundingBox + 传递所有 cornerPoints
    mergedText = concat(group.texts);
    mergedBox = union(group.boxes);
    allCornerPoints = merge(group.cornerPoints);
    processMerged(mergedText, mergedBox, allCornerPoints);
  }
}
```

**阈值**：
- `xGapThreshold = min(box1.height, box2.height) * 1.5` — 约一个字高
- `yOverlap: box1.top < box2.bottom && box1.bottom > box2.top` — y 方向有重叠
- 始终只合井**同一照片内**的结果

#### 改动 B：底色采样 = 文字邻域法（color_detector.dart）

移除 `_findPieceBounds`（~160 行），替换为：

```
┌──────────────────────┐
│  采样环（向外扩展30-50%） │
│  ┌──────────────┐   │
│  │   文字框      │   │
│  │   (司/令)     │   │
│  └──────────────┘   │
│  在这圈采样：          │
│  ① 跳过字迹色          │
│  ② 跳过反光白点         │
│  ③ 投票 → 底色         │
└──────────────────────┘
```

**采样步骤**：

1. 从文字框向外扩展：
   - 水平扩展：`textBox.width * 0.4`（单侧 20%）
   - 垂直扩展：`textBox.height * 0.4`（单侧 20%）
   - 限制不越界图像边界

2. 在扩展区域（减去原文字框）内采样：
   - 步长 2px（保持性能）
   - 跳过字迹色：`hsvDiff(pixel, textColor) < 30`
   - 跳过反光：`v > 0.80 && s < 0.25`
   - 跳过过曝：`v > 0.90`
   - 跳过纯黑（背景）：`brightness < 70 && s < 0.20`
   - 剩余像素 → `_classifyColors` → 底色

3. 如果有**同棋子的第二个 TextLine**（如含井后的"司令"的原始 cornerPoints 组）：
   - 在两个文字的**缝隙区域**额外采样（两框之间的矩形区域）
   - 这个区域一定是棋子表面，且远离文字凹槽

4. 如果**已知相邻棋子**的方向（从 home_screen 传入）：
   - 只在接缝线自身一侧采样（几何约束）

#### 改动 C：几何辅助函数（text_region_utils.dart）

新增：

```dart
/// 计算文字框的扩展采样区域（向外扩展 ratio 比例）
Rect expandSamplingRegion(Rect textBox, double ratio, {Size? imageSize});

/// 计算两个文字框之间的缝隙区域（确保在同棋子上）
Rect gapBetween(Rect a, Rect b);

/// 计算几何中心
Offset centerOfRect(Rect r);

/// 用接缝线分割采样区域：只返回 [center] 自己这一侧的半区
/// [seamPoint] = 两个棋子的中心连线中点
Rect clipToOwnSide(Rect samplingRegion, Offset ourCenter, Offset seamPoint,
    {Size? imageSize});

/// 判断两个 Rect 是否在同一棋子（y 重叠 + x 间距小）
bool isOnSamePiece(Rect a, Rect b, {double xGapThreshold});
```

---

## 验证策略

### 测试
- **现有测试必须全过**（char_knowledge_test, text_region_utils_test）
- 新增 text_region_utils 的单元测试
- `flutter analyze` — 0 errors

### 调试验证
- 主要依赖真实设备的 debug 图片
- 调试图黄色扫描射线 → **移除**（不再需要）
- 红色框（文字框）+ 绿色框（采样区域） → **保留**
- 用户运行 `flutter run` 后观察调试图确认：
  - 绿色框紧贴文字框外侧（不是远离）
  - 绿色框不跨越接缝

---

## 执行策略

### 并行波次

```
Wave 1 (3 parallel):
├── A1: text_region_utils.dart — 新增几何辅助函数
├── A2: color_detector.dart — 重写底色采样（移除 _findPieceBounds）
└── A3: home_screen.dart — OCR 预处理（空间合井）

Wave 2 (验证):
├── V1: flutter analyze + flutter test
├── V2: flutter run 真实设备测试
└── V3: 查看调试图确认绿框位置正确

Wave FINAL:
├── F1: Plan compliance audit
├── F2: Code quality review
└── F3: Scope fidelity check
```

---

## TODOs

- [ ] 1. text_region_utils.dart — 新增几何辅助函数

  **What to do**:
  在 `lib/utils/text_region_utils.dart` 末尾新增以下函数：

  ```dart
  /// 向外扩展矩形区域，用于文字邻域底色采样。
  /// [ratio] 扩展比例（0.2 = 每侧扩展 20%）。
  /// [imageSize] 非空时裁剪到图像范围。
  Rect expandRect(Rect rect, double ratio, {Size? imageSize}) {
    final dw = rect.width * ratio;
    final dh = rect.height * ratio;
    final expanded = Rect.fromLTRB(
      rect.left - dw, rect.top - dh,
      rect.right + dw, rect.bottom + dh,
    );
    if (imageSize == null) return expanded;
    return expanded.intersect(Rect.fromLTWH(0, 0, imageSize.width, imageSize.height));
  }

  /// 两个文字框之间的缝隙区域（交集 y 范围内的 x 间隙）。
  /// 用于两字合井后，在文字之间采样底色（纯棋子表面）。
  /// 返回 null 如果两框在 y 方向不重叠。
  Rect? gapBetweenRects(Rect left, Rect right) {
    // 确保 left 在右、right 在左
    if (left.center.dx > right.center.dx) {
      final t = left; left = right; right = t;
    }
    // y 方向必须有重叠
    final yTop = max(left.top, right.top);
    final yBot = min(left.bottom, right.bottom);
    if (yTop >= yBot) return null;
    // x 方向：left 右边界 → right 左边界
    final xL = min(left.right, right.right);
    final xR = max(left.right, right.right);
    if (xL >= xR) return null;
    return Rect.fromLTRB(xL, yTop, xR, yBot);
  }

  /// 计算两个矩形的几何中心连线中点。
  Offset midpointBetween(Rect a, Rect b) {
    return Offset(
      (a.center.dx + b.center.dx) / 2,
      (a.center.dy + b.center.dy) / 2,
    );
  }

  /// 判断两个文字框是否可能在同一棋子上。
  /// y 方向有重叠 + x 间距不超过阈值。
  bool likelySamePiece(Rect a, Rect b, {double xGapMultiplier = 2.0}) {
    // y 必须有重叠
    if (a.top >= b.bottom || a.bottom <= b.top) return false;
    // x 间距不能太大
    final gap = (a.center.dx - b.center.dx).abs() - (a.width + b.width) / 2;
    final threshold = min(a.height, b.height) * xGapMultiplier;
    return gap < threshold;
  }

  /// 从接缝线分割采样区域：只返回 [ourCenter] 自己这一侧。
  /// 用于两棋子相邻时，防止采样跨过接缝。
  Rect clipToOwnSide(Rect region, Offset ourCenter, Offset seamPoint,
      {Size? imageSize}) {
    // 接缝线垂直于两中心连线
    final dx = seamPoint.dx - ourCenter.dx;
    final dy = seamPoint.dy - ourCenter.dy;
    if (dx.abs() < 1 && dy.abs() < 1) return region;
    
    // 简化：水平方向分割（默认棋子左右排列）
    if (dx.abs() > dy.abs()) {
      // 左右排列 → 在接缝处垂直切割
      if (ourCenter.dx < seamPoint.dx) {
        // 我们在左边 → 只取接缝左侧
        return region.intersect(Rect.fromLTRB(
          region.left, region.top, seamPoint.dx, region.bottom));
      } else {
        return region.intersect(Rect.fromLTRB(
          seamPoint.dx, region.top, region.right, region.bottom));
      }
    } else {
      // 上下排列 → 水平切割
      if (ourCenter.dy < seamPoint.dy) {
        return region.intersect(Rect.fromLTRB(
          region.left, region.top, region.right, seamPoint.dy));
      } else {
        return region.intersect(Rect.fromLTRB(
          region.left, seamPoint.dy, region.right, region.bottom));
      }
    }
  }
  ```

  **Acceptance Criteria**:
  - [ ] `flutter analyze lib/utils/text_region_utils.dart` — 0 errors
  - [ ] `flutter test` — all passing

  **Commit**: YES (groups with Task 2, 3)

- [ ] 2. color_detector.dart — 重写底色采样

  **What to do**:
  重写 `analyzeColor` 方法的第 2 部分（底色采样），移除 `_findPieceBounds` 及其所有相关逻辑。

  **具体修改**：

  **(a) 修改 `analyzeColor` 签名**：新增 `siblingTextRegions` 参数
  ```dart
  Future<PieceColorAnalysis> analyzeColor(
    String imagePath,
    Rect textRegion, {
    List<Offset>? cornerPoints,
    List<Rect>? siblingTextRegions,  // NEW: 同棋子其他文字框
    Offset? adjacentPieceCenter,     // NEW: 相邻棋子的几何中心
    Offset? thisPieceCenter,         // NEW: 本棋子的几何中心
  }) async {
  ```

  **(b) 移除 `_findPieceBounds` 方法**、`_debugScanLeft/Right/Top/Bottom` 字段、`scanStartRect` 相关代码

  **(c) 替换为 `_sampleBgPixels` 方法**：
  ```dart
  /// 在文字框邻域采样底色像素。
  /// 不找棋子边缘，只依赖"文字框外侧 = 棋子表面"这一物理事实。
  List<_ColorSample> _sampleBgPixels(
    Uint8List buffer, int width, int height,
    Rect textRegion, PieceColor textColor, {
    List<Rect>? siblingTextRegions,
    Offset? adjacentPieceCenter,
    Offset? thisPieceCenter,
  }) {
    final samples = <_ColorSample>[];
    
    // 1. 基础扩展区域：文字框外扩 40%
    final baseRegion = expandRect(textRegion, 0.4, 
        imageSize: Size(width.toDouble(), height.toDouble()));
    
    // 2. 如果有兄弟文字框（同棋子另一字），加入缝隙区域
    List<Rect> samplingZones = [baseRegion];
    if (siblingTextRegions != null) {
      for (final sibling in siblingTextRegions) {
        final gap = gapBetweenRects(textRegion, sibling);
        if (gap != null) samplingZones.add(gap);
      }
    }
    
    // 3. 如果有相邻棋子方向，裁剪到自身一侧
    if (adjacentPieceCenter != null && thisPieceCenter != null) {
      final seamPoint = midpointBetween(textRegion, 
          Rect.fromCircle(center: adjacentPieceCenter, radius: 1));
      for (int i = 0; i < samplingZones.length; i++) {
        samplingZones[i] = clipToOwnSide(
          samplingZones[i], thisPieceCenter, seamPoint,
          imageSize: Size(width.toDouble(), height.toDouble()));
      }
    }
    
    // 4. 在每个采样区内收集像素
    final textHsv = _hsvCache[textColor]; // 简化：用已知文字色的 HSV
    for (final zone in samplingZones) {
      final zx = zone.left.clamp(0, width-1).toInt();
      final zy = zone.top.clamp(0, height-1).toInt();
      final zw = zone.width.clamp(1, width-zx).toInt();
      final zh = zone.height.clamp(1, height-zy).toInt();
      
      for (int py = zy; py < zy + zh; py += 2) {
        for (int px = zx; px < zx + zw; px += 2) {
          final idx = (py * width + px) * 4;
          if (idx + 3 >= buffer.length) continue;
          
          final r = buffer[idx];
          final g = buffer[idx + 1];
          final b = buffer[idx + 2];
          final brightness = (r + g + b) / 3;
          final hsv = HSVColor.fromColor(Color.fromRGBO(r, g, b, 1.0));
          
          // 跳过反光
          if (hsv.value > 0.80 && hsv.saturation < 0.25) continue;
          if (hsv.value > 0.90) continue;
          if (brightness > 220 && hsv.saturation < 0.10) continue;
          
          // 跳过纯黑背景
          if (brightness < 70 && hsv.saturation < 0.15) continue;
          
          // 跳过字迹色（与已知文字色接近的像素）
          if (textColor != PieceColor.unknown && 
              _isCloseToTextColor(hsv, textColor)) continue;
          
          samples.add(_ColorSample(hsv: hsv, r: r, g: g, b: b));
        }
      }
    }
    
    return samples;
  }
  
  /// 判断像素 HSV 是否接近已知文字色
  bool _isCloseToTextColor(HSVColor pixel, PieceColor textColor) {
    // 根据 textColor 查标准色相范围
    // 如果像素色相在文字色的色相 ±30° 内 → 可能是字迹残留
    // 具体色相范围从 _classifyColors 的逻辑映射
    switch (textColor) {
      case PieceColor.red:
        return (pixel.hue >= 340 || pixel.hue < 30);
      case PieceColor.blue:
        return pixel.hue >= 200 && pixel.hue < 270;
      case PieceColor.green:
        return pixel.hue >= 80 && pixel.hue < 200;
      case PieceColor.yellow:
        return pixel.hue >= 15 && pixel.hue < 80;
      default:
        return false;
    }
  }
  ```

  **(d) 去掉雷达扫描相关的字段和 `_saveDebugImage` 中的黄线绘制**

  **(e) 修改 `_saveDebugImage`**：保留红色框（文字区）+ 绿色框（采样区），移除黄色射线绘制

  **(f) 确保 `clampedBounds` 不再需要**：采样区直接在 `_sampleBgPixels` 中确定，不需要 `_findPieceBounds` 的返回值

  **注意**：
  - `textColor` 的计虽然要放在 `_sampleBgPixels` 之前（因为采样时需要已知文字色来排除字迹像素），但 `textColor` 本身就是 `analyzeColor` 中第一步计算的结果，所以顺序天然是对的
  - `_classifyColors` 方法保持不变

  **Must NOT do**:
  - 不改动文字色提取逻辑（OCR 框内取最暗 25%）
  - 不改动 `_classifyColors` 方法
  - 不改动 `PieceColorAnalysis` 结构

  **Acceptance Criteria**:
  - [ ] `flutter analyze lib/services/color_detector.dart` — 0 errors
  - [ ] `flutter test` — all passing

  **Commit**: YES (groups with 1, 3)

- [ ] 3. home_screen.dart — OCR 预处理：空间邻近合井

  **What to do**:
  在 OCR 结果循环之前，加入空间邻近合井逻辑。合井后的 RecognizedText 传给后续处理。

  **具体修改位置**：在 OCR 结果收集之后、`for (final block in ocrResults)` 循环之前

  ```dart
  // === OCR 空间邻近合井 ===
  // ML Kit 可能把同一棋子的"司令"拆成"司""令"两条 TextLine。
  // 如果它们 y 方向重叠且 x 间距 < 阈值，合并为一个。
  
  List<RecognizedText> mergedResults = [];
  final used = List<bool>.filled(ocrResults.length, false);
  
  for (int i = 0; i < ocrResults.length; i++) {
    if (used[i]) continue;
    final ri = ocrResults[i];
    final boxI = ri.boundingBox;
    
    // 找 j > i 中与 i 同棋子的 TextLine
    double bestDist = double.infinity;
    int bestJ = -1;
    for (int j = i + 1; j < ocrResults.length; j++) {
      if (used[j]) continue;
      final rj = ocrResults[j];
      if (!likelySamePiece(boxI, rj.boundingBox)) continue;
      final dist = (boxI.center.dx - rj.boundingBox.center.dx).abs();
      if (dist < bestDist) {
        bestDist = dist;
        bestJ = j;
      }
    }
    
    if (bestJ >= 0) {
      // 合井 i 和 bestJ
      final rj = ocrResults[bestJ];
      final combinedText = ri.text + rj.text; // 保持顺序
      final combinedBox = ri.boundingBox.expandToInclude(rj.boundingBox);
      final allCorners = <Offset>[];
      if (ri.cornerPoints != null) allCorners.addAll(ri.cornerPoints!);
      if (rj.cornerPoints != null) allCorners.addAll(rj.cornerPoints!);
      
      mergedResults.add(RecognizedText(
        text: combinedText,
        boundingBox: combinedBox,
        cornerPoints: allCorners.isNotEmpty ? allCorners : null,
        confidence: max(ri.confidence, rj.confidence),
      ));
      used[i] = true;
      used[bestJ] = true;
    } else {
      used[i] = true;
      mergedResults.add(ri);
    }
  }
  
  // 用 mergedResults 替换原来的 ocrResults 继续处理
  final ocrResults = mergedResults;
  ```

  **同时**：在 `analyzeColor` 调用时，传入 `siblingTextRegions`、`adjacentPieceCenter`、`thisPieceCenter` 参数。

  在 OCR 循环中，当处理一个识别结果时，检查其他识别结果：
  - 如果两个文本的 boundingBox 距离足够近（小于某阈值 × 两框尺寸）→ 它们是同棋子
  - 如果两个文本的距离远 → 它们是不同棋子 → 计算接缝中点

  ```dart
  // 在 for (final block in ocrResults) 循环中：
  // 收集同棋子兄弟 TextLine（用于两字合井过的采缝隙样）
  final siblingRects = <Rect>[];
  for (final other in ocrResults) {
    if (other == block) continue;
    if (likelySamePiece(block.boundingBox, other.boundingBox)) {
      siblingRects.add(other.boundingBox);
    }
  }
  
  // 找相邻棋子（用于接缝约束）
  Offset? adjCenter;
  Offset? myCenter;
  for (final other in ocrResults) {
    if (other == block) continue;
    if (!likelySamePiece(block.boundingBox, other.boundingBox)) {
      // 不同棋子 → 用其中点约束采样区域
      adjCenter = other.boundingBox.center;
      myCenter = block.boundingBox.center;
      break; // 只取第一个
    }
  }
  
  final colorAnalysis = await _colorDetector.analyzeColor(
    imagePath, tightBox,
    cornerPoints: cornerPoints,
    siblingTextRegions: siblingRects.isNotEmpty ? siblingRects : null,
    adjacentPieceCenter: adjCenter,
    thisPieceCenter: myCenter,
  );
  ```

  **Must NOT do**:
  - 不改动跨棋子合并检测（T4）逻辑
  - 不改动尺寸验证（T5）逻辑
  - 不改动 `_callReferee` / `isolatePieces` / `_onFlipDetected` 等已有功能
  - 不改动 `filterToKnownChars` 和 `CharDeduction` 逻辑

  **Acceptance Criteria**:
  - [ ] `flutter analyze lib/screens/home_screen.dart` — 0 errors
  - [ ] `flutter test` — all passing

  **Commit**: YES (groups with 1, 2)

---

## 最终验证

- [ ] F1. **Plan Compliance Audit** — `oracle`
  验证：
  - color_detector.dart: `_findPieceBounds` 已移除，新 `_sampleBgPixels` 存在
  - text_region_utils.dart: 5 个新函数存在
  - home_screen.dart: 空间合井 + siblingTextRegions 参数传递
  - 文字色提取部分不变
  - `_classifyColors` 不变
  Output: `APPROVE/REJECT`

- [ ] F2. **Code Quality Review** — `unspecified-high`
  `flutter analyze` + `flutter test` — 全部通过
  Output: `Analyze [PASS/FAIL] | Tests [PASS/FAIL] | VERDICT`

- [ ] F3. **Scope Fidelity Check** — `deep`
  只改动了三份文件，没有超出范围
  Output: `Tasks [3/3] | Contamination [CLEAN] | VERDICT`

---

## 提交策略

- **1+2+3**: `refactor(color-detector): replace radar scan with text-adjacent bg sampling`

---

## 成功标准

```bash
cd D:\junqi_referee
flutter analyze          # No issues found
flutter test             # All tests pass
```
