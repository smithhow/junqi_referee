# Side-Color Segment + Length-Width Pair Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 去掉内外圈舍弃原则，用段级两侧色差保留墙段并以长宽比配对，实现诊断青线闭合和真机CAP 51/51。

**Architecture:** SideColorSegmenter 做段级两侧色差判别，PolygonBuilder 用 keep 段重建多边形，PairSelector 只用长宽比配对。

**Tech Stack:** Dart/Flutter, existing edge_hough_fit, region_quad, color_detector.

## Global Constraints
- 不做内外圈偏好，不做环形剔除。
- 只用两侧颜色稳定且不同作为墙段保留条件。
- 配对仅用长宽比，不用面积比。
- 长宽取最长边与次短边/中间近似直角两边。
- 诊断输出必须保持 `analysis/sidecolor_*.png` 命名。

---

### Task 1: 段级两侧色差诊断原型

**Files:**
- Modify: `test/diag_side_color_test.dart`
- Test: `test/diag_side_color_test.dart`

**Interfaces:**
- Consumes: `colorSobel`, `otsuGradThreshold`, `nonMaxSuppressAbs`
- Produces: 段级 keep 标记，输出 `sidecolor_*_seg.png`

- [ ] **Step 1: Write failing test**
```dart
test('segment keep count > pixel keep', () {
  final counts = runSegmentDiag('test/data/CAP2009.png');
  expect(counts.keepSeg, greaterThan(400));
});
```

- [ ] **Step 2: Run test to verify it fails**
Run: `flutter test test/diag_side_color_test.dart -v`
Expected: FAIL

- [ ] **Step 3: Write minimal implementation**
在 `_run` 中加入连通链合并共线段 `_mergeCollinearSegs`，采样两侧颜色，稳定判别后生成段级 mark。
```dart
final segMark = _segmentSideColor(rgba, g, wall);
```

- [ ] **Step 4: Run test to verify it passes**
Run: `flutter test test/diag_side_color_test.dart -v`
Expected: PASS

- [ ] **Step 5: Commit**
```bash
git add test/diag_side_color_test.dart
git commit -m "feat(diag): segment side color keep"
```

### Task 2: edge_hough_fit 段级 keep 集成

**Files:**
- Modify: `lib/services/edge_hough_fit.dart:_wallPolygon`
- Test: `test/edge_polygon_test.dart`

**Interfaces:**
- Consumes: `SideColorSegmenter.keepSegments`
- Produces: `fitEdgePolygonsForSeeds` 返回 keep 段多边形

- [ ] **Step 1: Write failing test**
```dart
test('fitEdgePolygons uses keep segments', () {
  final polys = fitEdgePolygonsForSeeds(img, seeds);
  expect(polys.length, greaterThan(0));
});
```

- [ ] **Step 2: Run test to verify it fails**

- [ ] **Step 3: Implement**
在 `_wallPolygon` 中调用 `_segmentSideColor` 生成 keep 段，移除 radius 最近偏好。

- [ ] **Step 4: Run test**
Expected PASS

- [ ] **Step 5: Commit**
```bash
git add lib/services/edge_hough_fit.dart
git commit -m "feat(edge): segment side color keep"
```

### Task 3: 长宽比配对

**Files:**
- Modify: `lib/services/pair_regions.dart:selectRegionPair`
- Test: `test/pair_regions_test.dart`

**Interfaces:**
- Consumes: `RegionPolygon`
- Produces: `selectRegionPair` 返回长宽比评分

- [ ] **Step 1: Write failing test**
```dart
test('pair by length width ratio only', () {
  final pair = selectRegionPair([a,b,c,d]);
  expect(pair.score, isA<double>());
});
```

- [ ] **Step 2: Run test to verify it fails**

- [ ] **Step 3: Implement**
移除面积比，使用两端近似直角边作为长宽，通常最长边与两端直角边计算 w/h 比，打分。

- [ ] **Step 4: Run test**
Expected PASS

- [ ] **Step 5: Commit**
```bash
git add lib/services/pair_regions.dart
git commit -m "feat(pair): length-width ratio only"
```

### Task 4: 真机验证

**Files:**
- Modify: `integration_test/replay_polygon_cap_test.dart`
- Test: same

- [ ] **Step 1: Run CAP 51 张**
Run: `flutter test integration_test/replay_polygon_cap_test.dart`
Expected: 51/51 PASS

- [ ] **Step 2: Commit**
```bash
git commit -m "test(cap): 51/51 pass"
```
