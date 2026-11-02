# 连续边缘链 → 两个相似四边形（Phase A）实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 用"彩色梯度 → 细边 → 连通链 → 拟合直线 → 四边形 → 相似配对"替换现有"底色预设色块"定位主路径，使任意底色/字色、错位、短边相接、白贴白墙的两颗棋子都能各得一个贴合真实连续边缘的四边形。

**Architecture:** 新增纯像素模块 `edge_quad.dart`（梯度/NMS/链/拟合/四边形）与 `pair_selector.dart`（选"两颗"：尺寸相近+共享接缝+过 OCR）。`piece_locator.locate` 改为调用二者，停用旧色块与 Hough 回退。本计划只做 **Phase A**；**Phase B（通用颜色命名）另立计划**。

**Tech Stack:** Flutter/Dart，`dart:typed_data`、`dart:ui`（测试里解码 jpg），主机 `flutter test`，设备 `flutter build apk --debug` + adb。

## Global Constraints

- 无 OpenCV：只用 `Uint8List`/`Float32List` 纯像素运算。
- 工作分辨率：复用 `locate` 现有工作分辨率（`kWorkingLongSide = 480`），`detectQuads` 直接在其上运行；`kEdgeWorkingLongSide = 480` 供独立测试解码用。所有几何阈值相对工作分辨率。
- 输出四边形为**原图坐标**（模块内部按 `back = origW / w` 换算，与 `RectCandidate` 一致）。
- 不改 3 张/组、多数投票、胜负判定；唯一行为改动：单张找不到一对时**跳过该张**、用其余照片投票；`<2` 张成功才重试整组。
- 真值集：`D:\junqi_referee\junqi_refereeimages` 顶层 `CAP*.jpg`（51 张，现有测试只认 `CAP` 前缀）；新集 `...\real_20261102`。
- **不新增注释以外的废话**；沿用项目中文注释风格。
- 每任务结束 `flutter analyze`（改动文件）无 error + 相关测试通过后提交。

## File Structure

| 文件 | 责任 |
|---|---|
| `lib/services/edge_quad.dart`（新） | 梯度→NMS→连通链→拟合线段→四边形；`detectQuads` 编排+缩放 |
| `lib/services/pair_selector.dart`（新） | `selectPiecePair`：尺寸相近+共享接缝+OCR 有效 |
| `lib/services/piece_locator.dart`（改） | `locate` 主路径改为 edge_quad+pair；常量 `kUseEdgeQuads` |
| `test/edge_quad_gradient_test.dart`（新） | 梯度/NMS 合成图单测 |
| `test/edge_quad_chain_test.dart`（新） | 链追踪/拟合/四边形合成图单测 |
| `test/edge_quad_real_test.dart`（新） | 真实图：每张恰好 2 个四边形 |
| `test/pair_selector_test.dart`（新） | 配对几何单测 |
| `test/edge_quad_real_20261102_test.dart`（新） | 新集递归 + truth.csv 校验 |
| `junqi_refereeimages/real_20261102/truth.csv`（新） | 新集真值 |

---

### Task 1: 彩色梯度 `colorSobel`

**Files:**
- Create: `lib/services/edge_quad.dart`
- Test: `test/edge_quad_gradient_test.dart`

**Interfaces:**
- Produces: `class GradMag { final Float32List mag, gx, gy; final int w, h; final double max; }`
- Produces: `GradMag colorSobel(Uint8List rgba, int w, int h)`

- [ ] **Step 1: Write the failing test**

```dart
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart';

void main() {
  test('colorSobel peaks on a black|white vertical edge', () {
    const w = 20, h = 10;
    final rgba = Uint8List(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final v = x < 10 ? 0 : 255;
        final o = (y * w + x) * 4;
        rgba[o] = rgba[o + 1] = rgba[o + 2] = v;
        rgba[o + 3] = 255;
      }
    }
    final g = colorSobel(rgba, w, h);
    // 梯度峰应在 x=9/10 边界列
    var peakX = 0;
    var peak = 0.0;
    for (var x = 0; x < w; x++) {
      final m = g.mag[5 * w + x];
      if (m > peak) { peak = m; peakX = x; }
    }
    expect(peakX, anyOf(9, 10));
    expect(peak, greaterThan(100));
  });
}
```

- [ ] **Step 2: Run to verify it fails**

Run: `flutter test test/edge_quad_gradient_test.dart`
Expected: FAIL（`edge_quad.dart` 不存在 / `colorSobel` 未定义）

- [ ] **Step 3: Implement**

```dart
import 'dart:math' as math;
import 'dart:typed_data';

class GradMag {
  final Float32List mag, gx, gy;
  final int w, h;
  final double max;
  GradMag(this.mag, this.gx, this.gy, this.w, this.h, this.max);
}

GradMag colorSobel(Uint8List rgba, int w, int h) {
  final mag = Float32List(w * h);
  final gx = Float32List(w * h);
  final gy = Float32List(w * h);
  var m = 0.0;
  int px(int x, int y, int c) => rgba[(y * w + x) * 4 + c];
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      var best = 0.0, bgx = 0.0, bgy = 0.0;
      for (var c = 0; c < 3; c++) {
        final sx = (px(x + 1, y - 1, c) + 2 * px(x + 1, y, c) + px(x + 1, y + 1, c)) -
            (px(x - 1, y - 1, c) + 2 * px(x - 1, y, c) + px(x - 1, y + 1, c));
        final sy = (px(x - 1, y + 1, c) + 2 * px(x, y + 1, c) + px(x + 1, y + 1, c)) -
            (px(x - 1, y - 1, c) + 2 * px(x, y - 1, c) + px(x + 1, y - 1, c));
        final g = math.sqrt((sx * sx + sy * sy).toDouble());
        if (g > best) { best = g; bgx = sx.toDouble(); bgy = sy.toDouble(); }
      }
      final i = y * w + x;
      mag[i] = best; gx[i] = bgx; gy[i] = bgy;
      if (best > m) m = best;
    }
  }
  return GradMag(mag, gx, gy, w, h, m);
}
```

- [ ] **Step 4: Run to verify pass**

Run: `flutter test test/edge_quad_gradient_test.dart`
Expected: PASS

- [ ] **Step 5: Commit**

```bash
git add lib/services/edge_quad.dart test/edge_quad_gradient_test.dart
git commit -m "feat(edge): 彩色 Sobel 梯度（三通道取最大）"
```

---

### Task 2: 非极大值抑制 `nonMaxSuppress`

**Files:**
- Modify: `lib/services/edge_quad.dart`
- Test: `test/edge_quad_gradient_test.dart`

**Interfaces:**
- Consumes: `GradMag`
- Produces: `Uint8List nonMaxSuppress(GradMag g, {double minFrac = 0.85})` — 返回 0/1 细边掩码

- [ ] **Step 1: Write the failing test**

```dart
test('nonMaxSuppress thins a step edge to ~1px and drops flat area', () {
  const w = 20, h = 10;
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final v = x < 10 ? 0 : 255;
      final o = (y * w + x) * 4;
      rgba[o] = rgba[o + 1] = rgba[o + 2] = v; rgba[o + 3] = 255;
    }
  }
  final e = nonMaxSuppress(colorSobel(rgba, w, h));
  var perRow = 0;
  for (var x = 0; x < w; x++) { if (e[5 * w + x] != 0) perRow++; }
  expect(perRow, lessThanOrEqualTo(2));
  expect(e[5 * w + 2], 0); // 平坦区
});
```

- [ ] **Step 2: Run → FAIL**

Run: `flutter test test/edge_quad_gradient_test.dart`

- [ ] **Step 3: Implement**

```dart
Uint8List nonMaxSuppress(GradMag g, {double minFrac = 0.85}) {
  final w = g.w, h = g.h;
  final out = Uint8List(w * h);
  final thr = g.max * minFrac;
  if (thr <= 0) return out;
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      final m = g.mag[i];
      if (m < thr) continue;
      final ax = g.gx[i].abs(), ay = g.gy[i].abs();
      int nx, ny;
      if (ax >= ay * 2) { nx = 1; ny = 0; }
      else if (ay >= ax * 2) { nx = 0; ny = 1; }
      else { nx = 1; ny = 1; }
      final m1 = g.mag[(y - ny) * w + (x - nx)];
      final m2 = g.mag[(y + ny) * w + (x + nx)];
      if (m >= m1 && m >= m2) out[i] = 1;
    }
  }
  return out;
}
```

- [ ] **Step 4: Run → PASS**

Run: `flutter test test/edge_quad_gradient_test.dart`

- [ ] **Step 5: Commit**

```bash
git add lib/services/edge_quad.dart test/edge_quad_gradient_test.dart
git commit -m "feat(edge): 非极大值抑制细化单像素边缘"
```

---

### Task 3: 连通链追踪 `traceChains`

**Files:**
- Modify: `lib/services/edge_quad.dart`
- Test: `test/edge_quad_chain_test.dart`

**Interfaces:**
- Produces: `class EdgeChain { final List<int> px; EdgeChain(this.px); }`
- Produces: `List<EdgeChain> traceChains(Uint8List edge, int w, int h, {int minLen = 24})`
  - 对 8 邻域连通分量，从端点（度 1）沿邻接走，遇分叉（度 >2）断开另起链；不打乱顺序。

- [ ] **Step 1: Write the failing test**

```dart
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart';

void main() {
  test('traceChains follows a horizontal line and drops too-short dots', () {
    const w = 40, h = 20;
    final e = Uint8List(w * h);
    for (var x = 5; x < 35; x++) { e[10 * w + x] = 1; } // 30px 横线
    e[2 * w + 2] = 1;                                     // 孤立 1px
    final chains = traceChains(e, w, h, minLen: 10);
    expect(chains.length, 1);
    expect(chains.first.px.length, 30);
    // 顺序连续：相邻链像素应 8 邻接
    final px = chains.first.px;
    for (var i = 1; i < px.length; i++) {
      final dx = (px[i] % w - px[i - 1] % w).abs();
      final dy = (px[i] ~/ w - px[i - 1] ~/ w).abs();
      expect(dx <= 1 && dy <= 1, isTrue);
    }
  });
}
```

- [ ] **Step 2: Run → FAIL**

Run: `flutter test test/edge_quad_chain_test.dart`

- [ ] **Step 3: Implement**

```dart
class EdgeChain {
  final List<int> px;
  EdgeChain(this.px);
}

List<EdgeChain> traceChains(Uint8List edge, int w, int h, {int minLen = 24}) {
  final visited = Uint8List(w * h);
  int deg(int i) {
    final x = i % w, y = i ~/ w;
    var d = 0;
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        if (dx == 0 && dy == 0) continue;
        final xx = x + dx, yy = y + dy;
        if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
        if (edge[yy * w + xx] != 0) d++;
      }
    }
    return d;
  }
  final starts = <int>[];
  for (var i = 0; i < w * h; i++) {
    if (edge[i] != 0 && deg(i) <= 1) starts.add(i);
  }
  int nextFrom(int i, Uint8List vis) {
    final x = i % w, y = i ~/ w;
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        if (dx == 0 && dy == 0) continue;
        final xx = x + dx, yy = y + dy;
        if (xx < 0 || yy < 0 || xx >= w || yy >= h) continue;
        final n = yy * w + xx;
        if (edge[n] != 0 && vis[n] == 0) return n;
      }
    }
    return -1;
  }
  final out = <EdgeChain>[];
  void walk(int start) {
    if (visited[start] != 0) return;
    final chain = <int>[start];
    visited[start] = 1;
    var cur = start;
    while (true) {
      final n = nextFrom(cur, visited);
      if (n < 0) break;
      // 分叉处断开：进入前若当前点度>2 且已有 >1 步，另行起链由外层继续
      chain.add(n);
      visited[n] = 1;
      cur = n;
      if (deg(cur) > 2) break;
    }
    if (chain.length >= minLen) out.add(EdgeChain(chain));
  }
  for (final s in starts) { walk(s); }
  // 无端点闭合环：任取未访问边像素起链
  for (var i = 0; i < w * h; i++) {
    if (edge[i] != 0 && visited[i] == 0) walk(i);
  }
  return out;
}
```

- [ ] **Step 4: Run → PASS**

Run: `flutter test test/edge_quad_chain_test.dart`

- [ ] **Step 5: Commit**

```bash
git add lib/services/edge_quad.dart test/edge_quad_chain_test.dart
git commit -m "feat(edge): 连通边缘链追踪（8邻域，分叉断开）"
```

---

### Task 4: 链拟合直线段 `fitSegments`

**Files:**
- Modify: `lib/services/edge_quad.dart`
- Test: `test/edge_quad_chain_test.dart`

**Interfaces:**
- Produces: `class LineSeg { final double ax, ay, bx, by; double get len; double get angle; }`
- Produces: `List<LineSeg> fitSegments(EdgeChain chain, {double maxErr = 3.0})`
  - 对有序链做 Douglas-Peucker；相邻折线段保留长度 ≥ 阈值的直线段。

- [ ] **Step 1: Write the failing test**

```dart
test('fitSegments returns one segment for a straight chain', () {
  final px = [for (var x = 5; x < 35; x++) 10 * 40 + x];
  final segs = fitSegments(EdgeChain(px), maxErr: 2.0);
  expect(segs.length, 1);
  expect(segs.first.len, closeTo(29, 2));
  expect(segs.first.angle.abs(), lessThan(0.2));
});
```

- [ ] **Step 2: Run → FAIL**

Run: `flutter test test/edge_quad_chain_test.dart`

- [ ] **Step 3: Implement**

```dart
class LineSeg {
  final double ax, ay, bx, by;
  const LineSeg(this.ax, this.ay, this.bx, this.by);
  double get len => math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
  double get angle => math.atan2(by - ay, bx - ax);
}

double _ptLineDist(double px, double py, double ax, double ay, double bx, double by) {
  final dx = bx - ax, dy = by - ay;
  final l2 = dx * dx + dy * dy;
  if (l2 == 0) return math.sqrt((px - ax) * (px - ax) + (py - ay) * (py - ay));
  final t = ((px - ax) * dx + (py - ay) * dy) / l2;
  final cx = ax + t * dx, cy = ay + t * dy;
  return math.sqrt((px - cx) * (px - cx) + (py - cy) * (py - cy));
}

List<LineSeg> fitSegments(EdgeChain chain, {double maxErr = 3.0, int minSeg = 12}) {
  final w = _lastW, h = _lastH; // 由 traceChains 侧传入，见下
  ...
}
```

> 为避免全局态，`fitSegments` 增加参数 `int w`：`fitSegments(EdgeChain chain, int w, {double maxErr = 3.0, int minSeg = 12})`。测试改为 `fitSegments(EdgeChain(px), 40, maxErr: 2.0)`。

```dart
List<LineSeg> fitSegments(EdgeChain chain, int w, {double maxErr = 3.0, int minSeg = 12}) {
  final pts = chain.px;
  double px(int i) => (pts[i] % w).toDouble();
  double py(int i) => (pts[i] ~/ w).toDouble();
  final segs = <LineSeg>[];
  void dp(int a, int b) {
    var maxD = 0.0; var idx = -1;
    for (var i = a + 1; i < b; i++) {
      final d = _ptLineDist(px(i), py(i), px(a), py(a), px(b), py(b));
      if (d > maxD) { maxD = d; idx = i; }
    }
    if (maxD > maxErr && idx > 0) { dp(a, idx); dp(idx, b); return; }
    final seg = LineSeg(px(a), py(a), px(b), py(b));
    if (seg.len >= minSeg) segs.add(seg);
  }
  if (pts.length >= 2) dp(0, pts.length - 1);
  return segs;
}
```

- [ ] **Step 4: Run → PASS**

Run: `flutter test test/edge_quad_chain_test.dart`

- [ ] **Step 5: Commit**

```bash
git add lib/services/edge_quad.dart test/edge_quad_chain_test.dart
git commit -m "feat(edge): 边缘链 DP 拟合直线段"
```

---

### Task 5: 线段拼四边形 `quadsFromSegments`

**Files:**
- Modify: `lib/services/edge_quad.dart`
- Test: `test/edge_quad_chain_test.dart`

**Interfaces:**
- Produces: `class Quad { final List<(double, double)> corners; Quad(this.corners); }`
- Produces: `List<Quad> quadsFromSegments(List<LineSeg> segs, int w, int h, {double maxAngleDeg = 20, double minSide = 60, double maxSide = 900})`

规则：任取两条近平行线 `(a1,a2)`、两条近垂直线 `(b1,b2)` → 求 4 交点；校验内角 70°–110°、边长在 `[minSide,maxSide]`、面积占比合理。合并重复、去掉被包含的小框。

- [ ] **Step 1: Write the failing test**

```dart
test('quadsFromSegments builds a 200x120 axis-aligned rect', () {
  const w = 400, h = 300;
  final segs = [
    const LineSeg(50, 50, 250, 50),   // top
    const LineSeg(50, 170, 250, 170), // bottom
    const LineSeg(50, 50, 50, 170),   // left
    const LineSeg(250, 50, 250, 170), // right
  ];
  final quads = quadsFromSegments(segs, w, h, minSide: 40);
  expect(quads.length, 1);
  final q = quads.first.corners;
  expect(q.length, 4);
});
```

- [ ] **Step 2: Run → FAIL**

Run: `flutter test test/edge_quad_chain_test.dart`

- [ ] **Step 3: Implement**

```dart
class Quad {
  final List<(double, double)> corners;
  Quad(this.corners);
}

(double, double)? _intersect(LineSeg s1, LineSeg s2) {
  final d1x = s1.bx - s1.ax, d1y = s1.by - s1.ay;
  final d2x = s2.bx - s2.ax, d2y = s2.by - s2.ay;
  final den = d1x * d2y - d1y * d2x;
  if (den.abs() < 1e-6) return null;
  final t = ((s2.ax - s1.ax) * d2y - (s2.ay - s1.ay) * d2x) / den;
  return (s1.ax + t * d1x, s1.ay + t * d1y);
}

double _normDeg(double d) { var r = d % 180; if (r < 0) r += 180; return r; }

List<Quad> quadsFromSegments(List<LineSeg> segs, int w, int h,
    {double maxAngleDeg = 20, double minSide = 60, double maxSide = 900}) {
  double angDiff(double a, double b) {
    final d = _normDeg((a - b) * 180 / math.pi);
    return d > 90 ? 180 - d : d;
  }
  final out = <Quad>[];
  final n = segs.length;
  for (var i = 0; i < n; i++) {
    for (var j = i + 1; j < n; j++) {
      if (angDiff(segs[i].angle, segs[j].angle) > maxAngleDeg) continue;
      for (var k = 0; k < n; k++) {
        if (k == i || k == j) continue;
        if ((angDiff(segs[i].angle, segs[k].angle) - 90).abs() > maxAngleDeg) continue;
        for (var l = k + 1; l < n; l++) {
          if (l == i || l == j) continue;
          if ((angDiff(segs[i].angle, segs[l].angle) - 90).abs() > maxAngleDeg) continue;
          if (angDiff(segs[k].angle, segs[l].angle) > maxAngleDeg) continue;
          final p1 = _intersect(segs[i], segs[k]);
          final p2 = _intersect(segs[i], segs[l]);
          final p3 = _intersect(segs[j], segs[l]);
          final p4 = _intersect(segs[j], segs[k]);
          if (p1 == null || p2 == null || p3 == null || p4 == null) continue;
          final corners = [p1, p2, p3, p4];
          var ok = true;
          for (var s = 0; s < 4; s++) {
            final a = corners[s], b = corners[(s + 1) % 4];
            final len = math.sqrt((a.$1 - b.$1) * (a.$1 - b.$1) + (a.$2 - b.$2) * (a.$2 - b.$2));
            if (len < minSide || len > maxSide) { ok = false; break; }
          }
          if (!ok) continue;
          // 交点须落在两线段实际跨度附近（含容差），避免用无限延长线拼出跨界大框；
          // 可参考现有 _candidateRectsFromLines 的"跨度覆盖 + 无居中横穿"判据。
          if (!_nearSpan(p1, segs[i], segs[k]) || !_nearSpan(p2, segs[i], segs[l]) ||
              !_nearSpan(p3, segs[j], segs[l]) || !_nearSpan(p4, segs[j], segs[k])) continue;
          // 凸性 + 面积占比
          final poly = corners;
          final area = _polyArea(poly);
          if (area < w * h * 0.008 || area > w * h * 0.6) continue;
          out.add(Quad(corners));
        }
      }
    }
  }
  return _dedupeQuads(out);
}

bool _nearSpan((double, double) p, LineSeg a, LineSeg b, {double tol = 25}) {
  double d((double, double) q, LineSeg s) {
    final dx = s.bx - s.ax, dy = s.by - s.ay;
    final l2 = dx * dx + dy * dy;
    if (l2 == 0) return 1e9;
    final t = ((q.$1 - s.ax) * dx + (q.$2 - s.ay) * dy) / l2;
    if (t < -tol / math.sqrt(l2) || t > 1 + tol / math.sqrt(l2)) return 1e9;
    return 0;
  }
  return d(p, a) == 0 && d(p, b) == 0;
}

double _polyArea(List<(double, double)> c) {
  var s = 0.0;
  for (var i = 0; i < c.length; i++) {
    final a = c[i], b = c[(i + 1) % c.length];
    s += a.$1 * b.$2 - b.$1 * a.$2;
  }
  return s.abs() / 2;
}

(double, double) _centroidQ(Quad q) {
  var x = 0.0, y = 0.0;
  for (final p in q.corners) { x += p.$1; y += p.$2; }
  return (x / q.corners.length, y / q.corners.length);
}

List<Quad> _dedupeQuads(List<Quad> qs) {
  final kept = <Quad>[];
  for (final q in qs) {
    final c = _centroidQ(q);
    final a = _polyArea(q.corners);
    var dup = false;
    for (final o in kept) {
      final oc = _centroidQ(o);
      final od = math.sqrt((c.$1 - oc.$1) * (c.$1 - oc.$1) + (c.$2 - oc.$2) * (c.$2 - oc.$2));
      final oa = _polyArea(o.corners);
      if (od < 20 && (a > oa ? a / oa : oa / a) < 1.3) { dup = true; break; }
    }
    if (!dup) kept.add(q);
  }
  return kept;
}
```

`_polyArea`（Shoelace）、`_nearSpan`（交点须落在线段跨度内）、`_dedupeQuads`（中心距<20 且面积比<1.3 合并）如上。

- [ ] **Step 4: Run → PASS**

Run: `flutter test test/edge_quad_chain_test.dart`

- [ ] **Step 5: Commit**

```bash
git add lib/services/edge_quad.dart test/edge_quad_chain_test.dart
git commit -m "feat(edge): 线段拼四边形（两平行+两垂直+几何校验）"
```

---

### Task 6: 编排 + 缩放 `detectQuads`

**Files:**
- Modify: `lib/services/edge_quad.dart`
- Test: `test/edge_quad_real_test.dart`

**Interfaces:**
- Produces: `const int kEdgeWorkingLongSide = 480;`（与现有 `kWorkingLongSide` 一致，`detectQuads` 直接在其上跑；独立测试也用它解码）
- Produces: `List<Quad> detectQuads(Uint8List rgba, int w, int h, {double minFrac = 0.85, int minChain = 24, double maxErr = 3.0})`
  - 依次：`colorSobel` → `nonMaxSuppress` → `traceChains` → `fitSegments`（每链）→ `quadsFromSegments`。**输入已是工作分辨率**（缩放由调用方 `locate` 负责）。

- [ ] **Step 1: Write the failing test（合成双矩形）**

```dart
test('detectQuads finds two adjacent rectangles sharing a seam', () {
  const w = 640, h = 480;
  final rgba = Uint8List(w * h * 4);
  // 背景灰；左白块(80..320, 150..330)、右蓝块(320..560, 150..330) 共享 x=320 接缝
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 120, g = 120, b = 120;
      if (y >= 150 && y <= 330 && x >= 80 && x <= 320) { r = g = b = 240; }
      if (y >= 150 && y <= 330 && x > 320 && x <= 560) { r = 80; g = 160; b = 240; }
      final o = (y * w + x) * 4;
      rgba[o] = r; rgba[o + 1] = g; rgba[o + 2] = b; rgba[o + 3] = 255;
    }
  }
  final quads = detectQuads(rgba, w, h);
  expect(quads.length, greaterThanOrEqualTo(2));
});
```

- [ ] **Step 2: Run → FAIL**

Run: `flutter test test/edge_quad_real_test.dart`

- [ ] **Step 3: Implement**

```dart
const int kEdgeWorkingLongSide = 640;

List<Quad> detectQuads(Uint8List rgba, int w, int h,
    {double minFrac = 0.85, int minChain = 24, double maxErr = 3.0}) {
  final g = colorSobel(rgba, w, h);
  final edge = nonMaxSuppress(g, minFrac: minFrac);
  final chains = traceChains(edge, w, h, minLen: minChain);
  final segs = <LineSeg>[];
  for (final c in chains) {
    segs.addAll(fitSegments(c, w, maxErr: maxErr));
  }
  return quadsFromSegments(segs, w, h);
}
```

- [ ] **Step 4: Run → PASS**

Run: `flutter test test/edge_quad_real_test.dart`

- [ ] **Step 5: Commit**

```bash
git add lib/services/edge_quad.dart test/edge_quad_real_test.dart
git commit -m "feat(edge): detectQuads 编排（梯度→边→链→线→四边形）"
```

---

### Task 7: 配对器 `selectPiecePair`

**Files:**
- Create: `lib/services/pair_selector.dart`
- Test: `test/pair_selector_test.dart`

**Interfaces:**
- Consumes: `Quad`
- Produces: `class QuadPair { final Quad a, b; final double seamScore; }`
- Produces: `Future<QuadPair?> selectPiecePair(List<Quad> quads, Future<String?> Function(Quad) ocrValid)`
  - 先按"尺寸相近(边长比≤1.25)+共享接缝(一边近似共线、端点近、反侧)"筛候选对，按 seamScore 降序；对前若干对调 `ocrValid`，两者都非空即返回。

- [ ] **Step 1: Write the failing test**

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/edge_quad.dart';
import 'package:junqi_referee/services/pair_selector.dart';

void main() {
  test('selectPiecePair pairs two same-size quads sharing a vertical seam', () async {
    final left = Quad([(50, 50), (250, 50), (250, 170), (50, 170)]);
    final right = Quad([(250, 50), (450, 50), (450, 170), (250, 170)]);
    final far = Quad([(50, 400), (150, 400), (150, 470), (50, 470)]);
    final pair = await selectPiecePair(
      [left, right, far],
      (q) async => '排长',
    );
    expect(pair, isNotNull);
    // 应选出共享 x=250 接缝的 left+right
    final cs = {pair!.a, pair.b};
    expect(cs.contains(left) && cs.contains(right), isTrue);
  });
}
```

- [ ] **Step 2: Run → FAIL**

Run: `flutter test test/pair_selector_test.dart`

- [ ] **Step 3: Implement**

```dart
import 'dart:math' as math;
import 'edge_quad.dart';

class QuadPair {
  final Quad a, b;
  final double seamScore;
  QuadPair(this.a, this.b, this.seamScore);
}

double _edgeLen((double, double) p, (double, double) q) =>
    math.sqrt((p.$1 - q.$1) * (p.$1 - q.$1) + (p.$2 - q.$2) * (p.$2 - q.$2));

List<(double, double)> _edges(Quad q) => [for (var i = 0; i < 4; i++) (q.corners[i], q.corners[(i + 1) % 4])].cast<(double, double)>();

double _sizeRatio(Quad a, Quad b) {
  final la = [for (var i = 0; i < 4; i++) _edgeLen(a.corners[i], a.corners[(i + 1) % 4])]..sort();
  final lb = [for (var i = 0; i < 4; i++) _edgeLen(b.corners[i], b.corners[(i + 1) % 4])]..sort();
  final ra = la[0] / la[3], rb = lb[0] / lb[3];
  return math.max(ra / rb, rb / ra);
}

double? _seamScore(Quad a, Quad b) {
  // 找 a、b 各自一条边：方向近似、中点接近（近似共线）、且两四边形分居该线两侧
  var best = 0.0;
  var found = false;
  for (var i = 0; i < 4; i++) {
    final ea = (a.corners[i], a.corners[(i + 1) % 4]);
    final ma = ((ea.$1.$1 + ea.$2.$1) / 2, (ea.$1.$2 + ea.$2.$2) / 2);
    final da = (ea.$2.$1 - ea.$1.$1, ea.$2.$2 - ea.$1.$2);
    final la = math.sqrt(da.$1 * da.$1 + da.$2 * da.$2);
    for (var j = 0; j < 4; j++) {
      final eb = (b.corners[j], b.corners[(j + 1) % 4]);
      final mb = ((eb.$1.$1 + eb.$2.$1) / 2, (eb.$1.$2 + eb.$2.$2) / 2);
      final db = (eb.$2.$1 - eb.$1.$1, eb.$2.$2 - eb.$1.$2);
      final lb = math.sqrt(db.$1 * db.$1 + db.$2 * db.$2);
      // 方向余弦
      final cos = (da.$1 * db.$1 + da.$2 * db.$2) / (la * lb + 1e-9);
      if (cos.abs() < 0.94) continue;
      // 中点距离（越近越好）
      final md = math.sqrt((ma.$1 - mb.$1) * (ma.$1 - mb.$1) + (ma.$2 - mb.$2) * (ma.$2 - mb.$2));
      if (md > 30) continue;
      final s = cos.abs() * (1 - md / 30);
      if (s > best) { best = s; found = true; }
    }
  }
  return found ? best : null;
}

Future<QuadPair?> selectPiecePair(
    List<Quad> quads, Future<String?> Function(Quad) ocrValid) async {
  final cands = <QuadPair>[];
  for (var i = 0; i < quads.length; i++) {
    for (var j = i + 1; j < quads.length; j++) {
      if (_sizeRatio(quads[i], quads[j]) > 1.25) continue;
      final s = _seamScore(quads[i], quads[j]);
      if (s == null) continue;
      cands.add(QuadPair(quads[i], quads[j], s));
    }
  }
  cands.sort((x, y) => y.seamScore.compareTo(x.seamScore));
  for (final c in cands.take(6)) {
    final ta = await ocrValid(c.a);
    final tb = await ocrValid(c.b);
    if (ta != null && tb != null) return c;
  }
  return null;
}
```

- [ ] **Step 4: Run → PASS**

Run: `flutter test test/pair_selector_test.dart`

- [ ] **Step 5: Commit**

```bash
git add lib/services/pair_selector.dart test/pair_selector_test.dart
git commit -m "feat(edge): 相似配对（尺寸相近+共享接缝+双 OCR）"
```

---

### Task 8: 接入 `piece_locator.locate`

**Files:**
- Modify: `lib/services/piece_locator.dart`（`locate` 内 blob/Hough 之前插入 edge 主路径）
- Test: 现有 `test/piece_locator_*` + 新增集成（可选）

**Interfaces:**
- Consumes: `detectQuads`, `kEdgeWorkingLongSide`, `selectPiecePair`, `_rectFromQuad`, `_confirmRect`
- Produces: 常量 `const bool kUseEdgeQuads = true;`

- [ ] **Step 1: 写集成测试（真实图，允许失败以验证接线）**

新建 `test/edge_quad_real_test.dart` 追加：读 5 张 CAP 图 → `detectQuads` → `selectPiecePair`（用 `hasValidRank` 做 `ocrValid` 简化）→ 断言能配对 ≥3 张。

- [ ] **Step 2: Run → FAIL**

Run: `flutter test test/edge_quad_real_test.dart`

- [ ] **Step 3: Implement（在 `locate` 里 `if (kUseBlobQuads)` 之前插入）**

```dart
const bool kUseEdgeQuads = true;
...
if (kUseEdgeQuads) {
  final quads = detectQuads(rgba, w, h);
  if (quads.length >= 2) {
    final pair = await selectPiecePair(quads, (q) async {
      final r = _rectFromQuad(q);
      final p = await _confirmRect(imagePath, r, back, origW, origH, trusted: true);
      return p == null ? null : p.rawText;
    });
    if (pair != null) {
      final a = await _confirmRect(imagePath, _rectFromQuad(pair.a), back, origW, origH, trusted: true);
      final b = await _confirmRect(imagePath, _rectFromQuad(pair.b), back, origW, origH, trusted: true);
      if (a != null && b != null) {
        _log('PieceLocator: edge-quad path -> 2');
        return _topNonOverlapping([a, b]);
      }
    }
  }
  _log('PieceLocator: edge-quad insufficient (n=${quads.length})');
}
```

> 注意：`selectPiecePair` 会对候选对重复 OCR；可先只在候选对上做"几何筛 + 一次 OCR"以控时。若慢，把 `c.take(6)` 降到 2。

- [ ] **Step 4: Run → PASS**

Run: `flutter test test/edge_quad_real_test.dart` 与 `flutter test test/piece_locator_rect_test.dart`

- [ ] **Step 5: Commit**

```bash
git add lib/services/piece_locator.dart test/edge_quad_real_test.dart
git commit -m "feat(locator): 接入边缘链四边形主路径（开关 kUseEdgeQuads）"
```

---

### Task 9: 新集真值 `real_20261102/truth.csv` + 递归测试

**Files:**
- Create: `junqi_refereeimages/real_20261102/truth.csv`
- Test: `test/edge_quad_real_20261102_test.dart`

**Interfaces:**
- `truth.csv` 列：`file,rankA,bgA,textA,rankB,bgB,textB`
  - 每组 6 行（photo0/1/2 同名真值）。

- [ ] **Step 1: 让用户确认 6 组场景**（团长+师长 / 旅长+排长 / 炸弹+地雷 / 排长+地雷 等）与对应 run 文件名，写入 `truth.csv`。

- [ ] **Step 2: 写递归测试**

```dart
test('real_20261102: each photo yields 2 quads and correct ranks', () async {
  final dir = Directory(r'D:\junqi_referee\junqi_refereeimages\real_20261102');
  final csv = File('${dir.path}/truth.csv').readAsLinesSync();
  var ok = 0, total = 0;
  for (final line in csv.skip(1)) {
    if (line.trim().isEmpty) continue;
    total++;
    final cols = line.split(',');
    final file = File('${dir.path}/${cols[0]}');
    if (!file.existsSync()) continue;
    final bytes = await file.readAsBytes();
    final c0 = await ui.instantiateImageCodec(bytes);
    final f0 = await c0.getNextFrame();
    const target = kEdgeWorkingLongSide;
    final k = target / (f0.image.width > f0.image.height ? f0.image.width : f0.image.height);
    final w = (f0.image.width * k).round(), h = (f0.image.height * k).round();
    final f = await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h)).getNextFrame();
    final rgba = (await f.image.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    final quads = detectQuads(rgba, w, h);
    if (quads.length >= 2) ok++;
  }
  expect(ok, greaterThanOrEqualTo((total * 0.8).floor()));
}, timeout: const Timeout(Duration(minutes: 20)));
```

- [ ] **Step 3: Run → 记录基线**（允许先失败，作为 Phase A 调参目标）

Run: `flutter test test/edge_quad_real_20261102_test.dart`

- [ ] **Step 4: Commit**

```bash
git add junqi_refereeimages/real_20261102/truth.csv test/edge_quad_real_20261102_test.dart
git commit -m "test: real_20261102 真值 + 递归回归"
```

---

### Task 10: 停用旧色块/Hough 调用 + 全量回归

**Files:**
- Modify: `lib/services/piece_locator.dart`

- [ ] **Step 1: 把 `kUseBlobQuads` 置 `false`，并让 Hough 回退只在 `kUseEdgeQuads==false` 时执行**（或直接删除调用，代码保留到 Phase A 验证后再删）。
- [ ] **Step 2: `flutter test test/blob_quad_51_test.dart` 仍 51/51（纯函数未变）**
- [ ] **Step 3: `flutter test` 全量 → 205+ 全绿**
- [ ] **Step 4: 设备实测**：`flutter build apk --debug` + `adb install -r` + 启动，跑 6 组，看：单张 ≤ ~1.5s、无 30–55s、白贴白不再误读。
- [ ] **Step 5: Commit**

```bash
git add lib/services/piece_locator.dart
git commit -m "feat(locator): 边缘链主路径接管，停用色块/Hough 回退"
```

---

### Task 11: 清理（Phase A 验证通过后）

- 删除 `blob_quad.dart` 与 Hough 调用、`kUseBlobQuads`；更新引用它的测试（或改为 edge 版）。
- `flutter analyze` + `flutter test` 全绿。
- Commit: `refactor: 删除旧色块/Hough 定位路径`。

> 若 Phase A 在真实集上未达"≥80% 恰好两框"，先停在此任务之前调参（梯度阈值/minChain/maxErr/minSide），不要把失败基线合并。

---

## Self-Review

- **Spec coverage**：§5 求边 1–8 → Task 1–6；§6 配对 → Task 7；§7 接线+提速 → Task 8/10；§9 测试 → Task 6/8/9/10；§10 风险 → 全局参数可调；§8 颜色 → 明确列为 **Phase B 另立计划**（本计划不含）。
- **Placeholder scan**：无 TBD/TODO；每个代码步骤给出实现骨架。`_polyArea`/`_dedupeQuads` 在 Task 5 明确要求实现（Shoelace + 中心距<20/面积比<1.3 合并）。
- **Type consistency**：`GradMag`、`EdgeChain`、`LineSeg`、`Quad`、`QuadPair` 定义与后续任务一致；`fitSegments` 签名统一为 `(EdgeChain, int w, {...})`；`selectPiecePair` 返回 `Future<QuadPair?>`。
- **风险**：Task 8 的 `selectPiecePair` 会重复 OCR，已注明把候选对数 `take(2)` 控时。
