# 边缘墙 → 封闭区域 → 相似相邻配对（Phase A 修订）实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans. Steps use checkbox (`- [ ]`).

**Goal:** 用"彩色梯度 → NMS 细边 →（膨胀补断口）→ 在非边缘像素上连通填充成**封闭区域** → 区域最小外接旋转矩形 + 面积/长宽比 → 相似相邻区域配对"替代"拟合直线拼四边形"。棋子=封闭区域，**不要求是四边形**；支持圆角/错位/短边/任意底色。

**Architecture:** 新增 `lib/services/region_quad.dart`（梯度→NMS→膨胀→BFS 区域→每区域轮廓→最小外接旋转矩形 + 面积/长宽比）与 `lib/services/pair_regions.dart`（面积/长宽比相近 + 相邻 + 双 OCR）。`piece_locator.locate` 改为调用二者。**复用** 已实现的 `colorSobel`/`nonMaxSuppress`；`blob_quad.dart` 的 BFS/凸包/DP/最小外接矩形逻辑可复制到 `region_quad.dart`（旧文件随后删除）。

**Tech Stack:** Flutter/Dart，`dart:typed_data`，`dart:ui`（测试解码），`flutter test`，adb。

## Global Constraints

- 无 OpenCV；纯 `Uint8List`/`Float32List`。
- 工作分辨率 480（复用 `kWorkingLongSide`）。
- 输出四边形为**原图坐标**（`back = origW/w` 换算，同 `RectCandidate`）。
- 不改 3 张/组、多数投票、胜负；单张找不到一对则跳过往下，`<2` 张成功才重试。
- 真值集：`junqi_refereeimages` 顶层 `CAP*.jpg`（51）；新集 `...\real_20261102`。
- 中文注释风格；`flutter analyze` 改动文件无 error。
- 依赖已完成：`lib/services/edge_quad.dart` 的 `colorSobel`, `nonMaxSuppress`, `kEdgeWorkingLongSide=480`。

## File Structure

| 文件 | 责任 |
|---|---|
| `lib/services/region_quad.dart`（新） | `RegionQuad` + `edgeRegions(rgba,w,h,...)` |
| `lib/services/pair_regions.dart`（新） | `RegionPair` + `selectRegionPair(regions, ocrValid)` |
| `lib/services/piece_locator.dart`（改） | `locate` 主路径改区域法 |
| `test/region_quad_test.dart`（新） | 合成双矩形 → 2 区域、面积相近 |
| `test/pair_regions_test.dart`（新） | 相邻相似区域配对；不相邻/尺寸差大不配 |
| `test/region_quad_real_test.dart`（新） | 51 张 + real_20261102 每张 ≥2 区域 |

---

### Task R1: `region_quad.dart`

**Files:** Create `lib/services/region_quad.dart`; Test `test/region_quad_test.dart`.

**Interfaces:**
- Produces: `class RegionQuad { final List<(double,double)> quad; final int area; final double aspect; final int minX,minY,maxX,maxY; }`
- Produces: `List<RegionQuad> edgeRegions(Uint8List rgba, int w, int h, {double minFrac=0.5, int dilate=1, double minAreaFrac=0.008, double maxAreaFrac=0.20, double maxAspect=2.6})`

实现要点（可复制 `blob_quad.dart` 的 `_convexHull`/`_simplifyClosed`/`_minAreaRect`/`_perimeter`/`_area`）：
1. `g = colorSobel(rgba,w,h)`；`edge = nonMaxSuppress(g, minFrac: minFrac)`。
2. `dilate>0`：把 `edge` 膨胀 `dilate` 次（8 邻域），补断口成封闭墙。
3. BFS **非 edge** 像素（8 邻域）→ 连通块；只收集**边界像素**（相邻有 edge 或画面边）供轮廓；`compSize` 统计面积。
4. 面积 `[minAreaFrac,maxAreaFrac]·n` 才要；`touchBorder` → `_minAreaRect`，否则 `_simplifyClosed`。
5. 长宽比 `> maxAspect` 丢弃；被更大区域包含者丢弃（同 blob 的 contained 过滤）。

- [ ] **Step 1: 写失败测试**（合成图：灰背景 + 左白块 + 右蓝块共享接缝 → 2 区域、面积相近）

```dart
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/region_quad.dart';

void main() {
  test('edgeRegions finds two similar adjacent regions', () {
    const w = 640, h = 480;
    final rgba = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        var r = 120, g = 120, b = 120;
        if (y >= 150 && y <= 330 && x >= 80 && x <= 320) { r = g = b = 240; }
        if (y >= 150 && y <= 330 && x > 320 && x <= 560) { r = 80; g = 160; b = 240; }
        final o = (y * w + x) * 4;
        rgba[o] = r; rgba[o + 1] = g; rgba[o + 2] = b; rgba[o + 3] = 255;
      }
    }
    final regions = edgeRegions(rgba, w, h);
    // 两个棋子区域（背景区域更大、被面积上限或长宽比排除）
    final pieces = regions.where((r) => r.area > w * h * 0.02 && r.area < w * h * 0.15).toList();
    expect(pieces.length, greaterThanOrEqualTo(2));
    final a = pieces[0].area, b = pieces[1].area;
    expect((a > b ? a / b : b / a), lessThan(1.3));
  });
}
```

- [ ] **Step 2: 跑失败** `flutter test test/region_quad_test.dart` → FAIL（未定义）
- [ ] **Step 3: 实现** `region_quad.dart`（按上面 5 点）
- [ ] **Step 4: 跑通** 同上 → PASS
- [ ] **Step 5: 提交** `git add lib/services/region_quad.dart test/region_quad_test.dart && git commit -m "feat(region): 边缘墙→封闭区域→旋转矩形"`

---

### Task R2: `pair_regions.dart`

**Files:** Create `lib/services/pair_regions.dart`; Test `test/pair_regions_test.dart`.

**Interfaces:**
- Consumes: `RegionQuad`
- Produces: `class RegionPair { final RegionQuad a, b; final double score; }`
- Produces: `Future<RegionPair?> selectRegionPair(List<RegionQuad> regions, Future<String?> Function(RegionQuad) ocrValid)`
  - 面积比 ≤1.3、长宽比相近（差值 ≤0.4）、两区域 bbox 最小间距 <10px（相邻）；按 score 降序，对前几对调 `ocrValid`，两者都非空即返回。

- [ ] **Step 1: 写失败测试**（两个相邻相似区域 → 选中；一个远处区域不配）
- [ ] **Step 2: 跑失败**
- [ ] **Step 3: 实现**
- [ ] **Step 4: 跑通**
- [ ] **Step 5: 提交** `git commit -m "feat(region): 相似相邻区域配对"`

---

### Task R3: 接入 `piece_locator.locate`

**Files:** Modify `lib/services/piece_locator.dart`.

- [ ] **Step 1:** 加常量 `const bool kUseRegionQuads = true;`
- [ ] **Step 2:** 在 `locate` 里（现 `kUseBlobQuads` 块之前）插入：`edgeRegions(rgba,w,h)` → `selectRegionPair(..., (r) async => (await _confirmRect(imagePath,_rectFromQuad(r.quad),back,origW,origH,trusted:true))?.rawText)` → 两次 `_confirmRect` → `_topNonOverlapping`。
- [ ] **Step 3:** 跑 `test/region_quad_real_test.dart`（51 张）：每张恰好/≥2 区域；记录基线。
- [ ] **Step 4:** `flutter test` 全量。
- [ ] **Step 5:** 提交 `git commit -m "feat(locator): 接入区域四边形主路径"`

---

### Task R4: 真实集回归 + 真值

**Files:** `test/region_quad_real_test.dart`（追加 real_20261102 递归 + truth.csv）、`junqi_refereeimages/real_20261102/truth.csv`（需用户确认 6 组场景）。

- [ ] **Step 1:** 用户确认真值，写 truth.csv（列：`file,rankA,bgA,textA,rankB,bgB,textB`，每组 3 张）。
- [ ] **Step 2:** 递归测试：每张 ≥2 区域；记录通过率基线。
- [ ] **Step 3:** 参数微调（`dilate`/`minFrac`/`minAreaFrac`）直到 51+新集达标；每次改动重跑。
- [ ] **Step 4:** 提交。

---

### Task R5: 清理

- [ ] 停用/删除 `blob_quad.dart` 与 Hough 回退调用、`kUseBlobQuads`；`edge_quad.dart` 中已不用的 `traceChains/fitSegments/quadsFromSegments` 删除（保留 `colorSobel`/`nonMaxSuppress`）。
- [ ] `flutter analyze` + `flutter test` 全绿。
- [ ] 提交 `git commit -m "refactor: 删除旧色块/Hough/线段拼框路径"`

---

## Self-Review

- **Spec coverage**：§5 区域分割 → R1；§6 配对 → R2；§7 接线+提速 → R3；§9 测试 → R1/R3/R4；§8 颜色 → Phase B 另立。
- **Placeholder scan**：无 TBD；R1 给出实现要点与测试；R2–R5 给接口与验证命令。
- **Type consistency**：`RegionQuad`、`RegionPair`、`edgeRegions`、`selectRegionPair` 全计划统一。
- **复用**：`colorSobel`/`nonMaxSuppress` 直接复用；`blob_quad` 的几何助手复制进 `region_quad.dart`。
