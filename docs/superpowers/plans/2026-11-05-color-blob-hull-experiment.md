# 色块 → 凸包 → 近似四边形（对照实验）实现计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 `experiment/color-blob-hull` 分支上实现“无预设颜色的色块 → 凸包 → DP 4~6 顶点 → 成对唯一性过滤”的区域来源，并与现有边缘矩形路径做离线和真机 A/B；不改变主线默认行为，不合并。

**Architecture:** 新增 `color_blob_region.dart` 负责颜色聚类、连通域、轮廓、近似四边形和成对过滤，输出 `BlobRegion`；`piece_locator.locate` 只增加一个默认 false 的开关，把 `BlobRegion.minAreaRect` 转回现有 `RegionQuad`/`RectCandidate` 下游。多边形仅用于调试图和指标，OCR/取色/配对/胜负逻辑完全复用。

**Tech Stack:** Flutter/Dart，`dart:typed_data`，`dart:ui`（测试解码），`flutter test`，adb。

## Global Constraints

- 无 OpenCV；纯 `Uint8List`/`Float32List`/Dart 数学。
- 工作分辨率长边 480；输出坐标仍由现有 `_rectFromQuad` + `_confirmRect(back,...)` 换算回原图。
- 主线默认路径保持不变：`debugUseColorBlobHull` 默认取 `kUseColorBlobHull`，而 `kUseColorBlobHull = bool.fromEnvironment('USE_COLOR_BLOB_HULL', defaultValue: false)`。
- 不改 3 张/组、多数投票、胜负、OCR、取色、`region_quad.dart`、`pair_regions.dart` 的生产逻辑。
- 分支只做实验，不合并 `master`。
- 中文注释风格；`flutter analyze` 改动文件无 error。
- 真值集：`junqi_refereeimages` 顶层 `CAP*.jpg`（51）与 `real_20261102/*_photo*.jpg`（18）。
- 实验报告写到 `.superpowers/sdd/2026-11-05-color-blob-hull/`（gitignore 除外），不写入生产代码。

## File Structure

| 文件 | 责任 |
|---|---|
| `lib/services/color_blob_region.dart`（新） | `BlobRegion`、无预设颜色聚类、连通域、凸包/DP、成对唯一性过滤 |
| `lib/services/piece_locator.dart`（改） | `debugUseColorBlobHull` 开关；`BlobRegion.minAreaRect` → `RegionQuad` |
| `test/color_blob_region_test.dart`（新） | 非预设色合成图、唯一块/面积差/间距剔除 |
| `test/piece_locator_color_blob_test.dart`（新） | 真机路径等价：合成图 + FakeOcr 走完整 `locate` |
| `test/color_blob_region_real_test.dart`（新） | 51+18 候选数基线 + `BlobRegion` 不变量 |
| `test/color_blob_region_compare_test.dart`（新，需显式启用） | 两种区域来源的候选/成对/取色指标与报告 |

---

### Task 1: `color_blob_region.dart` 颜色聚类 + 连通域 + 轮廓

**Files:**
- Create: `lib/services/color_blob_region.dart`
- Test: `test/color_blob_region_test.dart`

**Interfaces:**
- Produces:
```dart
class BlobRegion {
  final List<(double, double)> polygon;      // 4~6 顶点，工作坐标
  final List<(double, double)> minAreaRect; // 4 顶点，工作坐标
  final int area;                            // 连通域像素数
  final double aspect;                       // minAreaRect 长边/短边
  final int minX, minY, maxX, maxY;
  final int colorCluster;
  BlobRegion(this.polygon, this.minAreaRect, this.area, this.aspect,
      this.minX, this.minY, this.maxX, this.maxY, this.colorCluster);
  int get vertexCount => polygon.length;
}

List<BlobRegion> colorBlobRegions(
  Uint8List rgba,
  int w,
  int h, {
  int k = 6,
  double minAreaFrac = 0.008,
  double maxAreaFrac = 0.20,
  double maxAspect = 2.6,
  double simplifyFrac = 0.04,
  double minQuadAreaRatio = 0.85,
  int maxCandidates = 5,
});
```
- 本任务先返回所有通过几何门槛的块，**暂不做成对过滤**（Task 2 加）。

**实现要点（按顺序）：**
1. 确定性 k-means（RGB，k=6）：
   - 首个质心：全图像素最接近均值颜色的像素；
   - 后续质心：取“到已选质心最小距离”最大的像素（farthest-point），距离为 0 时提前停止；
   - 迭代上限 12 次，质心移动 <1.5 灰阶提前停止。
2. 合并质心欧氏距离 <12 的簇（用 `remap`，标签取较小簇 id）。
3. 每个簇：`mask[i]=labels[i]==c`；做一次 3×3 闭运算（膨胀后腐蚀，边界外按 0）；8 邻域 BFS 连通域。
4. 面积 `[minAreaFrac,maxAreaFrac]×n`；收集边界像素（8 邻域有不属于本连通域的像素或画面边）。
5. `_convexHull` → `_simplifyClosed(hull, simplifyFrac*_perimeter(hull))`；顶点数 4~6 才保留。
6. `minAreaRect = _minAreaRect(hull)`；`polygonArea/minRectArea >= minQuadAreaRatio`；`aspect = maxSide/minSide`，`1.0 <= aspect <= maxAspect`。
7. 质心必须落在 `[0.05w,0.95w]×[0.05h,0.95h]`。
8. 辅助函数 `_convexHull`/`_minAreaRect`/`_perimeter`/`_area`/`_d2`/`_centroid`/`_pointInPoly`/`_simplifyClosed`/`_dp`/`_dpRec` 从 `region_quad.dart` 的私有实现复制到本文件（实验分支不改主线；文件头注释说明复制来源）。

- [ ] **Step 1: 写失败测试（非预设色，两块相邻）**

```dart
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/color_blob_region.dart';

Uint8List _twoBlobs({int w = 640, int h = 480}) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 120, g = 120, b = 120; // 灰底
      if (y >= 150 && y <= 330 && x >= 80 && x <= 320) {
        r = 230; g = 140; b = 20; // 橙色（旧 4 色之外）
      }
      if (y >= 150 && y <= 330 && x > 320 && x <= 560) {
        r = 110; g = 60; b = 200; // 紫色（旧 4 色之外）
      }
      final o = (y * w + x) * 4;
      rgba[o] = r; rgba[o + 1] = g; rgba[o + 2] = b; rgba[o + 3] = 255;
    }
  }
  return rgba;
}

void main() {
  test('无预设颜色：两块相邻橙/紫块 → 2 个近似四边形', () {
    const w = 640, h = 480;
    final regions = colorBlobRegions(_twoBlobs(w: w, h: h), w, h);
    expect(regions.length, 2);
    for (final r in regions) {
      expect(r.vertexCount, inInclusiveRange(4, 6));
      expect(r.aspect, inInclusiveRange(1.0, 2.6));
      expect(r.minAreaRect.length, 4);
      expect(r.area, greaterThan((w * h * 0.008).round()));
    }
  });
}
```

- [ ] **Step 2: 跑失败** `flutter test test/color_blob_region_test.dart` → FAIL（文件/函数不存在）
- [ ] **Step 3: 实现** `color_blob_region.dart`（按上面 1–8；`BlobRegion` 与函数签名照抄 Interfaces）
- [ ] **Step 4: 跑通** 同上 → PASS
- [ ] **Step 5: 提交**

```bash
git add lib/services/color_blob_region.dart test/color_blob_region_test.dart
git commit -m "feat(blob): 无预设颜色色块+凸包+近似四边形"
```

---

### Task 2: 成对唯一性过滤（剔除手指/背景/孤立块）

**Files:**
- Modify: `lib/services/color_blob_region.dart`
- Modify: `test/color_blob_region_test.dart`

**Interfaces:**
- Consumes: Task 1 的 `colorBlobRegions` 原始结果。
- Produces: 同一个 `colorBlobRegions` 签名；返回前增加过滤与 `maxCandidates` 截断。

**实现要点：**
1. `_bboxGap(a,b)`：每轴区间间距 `dx=max(0, a.minX-b.maxX, b.minX-a.maxX)`，`dy` 同理，返回 `sqrt(dx²+dy²)`。
2. `_hasPartner(i, all)`：存在 `j != i` 满足
   - `min(area_i,area_j)/max(...) >= 1/1.3`
   - `(aspect_i - aspect_j).abs() <= 0.4`
   - `_bboxGap < 10`
   - `colorCluster !=`
   - `(vertexCount_i - vertexCount_j).abs() <= 2`
3. 删除所有 `!_hasPartner` 的块。
4. 按 `area` 降序，最多保留 `maxCandidates`（5）。

- [ ] **Step 1: 追加失败测试（三个场景）**

```dart
// 在 test/color_blob_region_test.dart 追加：

Uint8List _withIsolatedBlob({int w = 640, int h = 480}) {
  final rgba = _twoBlobs(w: w, h: h);
  // 左下角一个 100x100 肤色方块：面积在带内、近似四边形，但没有同伴
  for (var y = 360; y < 460; y++) {
    for (var x = 20; x < 120; x++) {
      final o = (y * w + x) * 4;
      rgba[o] = 200; rgba[o + 1] = 150; rgba[o + 2] = 120; rgba[o + 3] = 255;
    }
  }
  return rgba;
}

Uint8List _twoDifferentArea({int w = 640, int h = 480}) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 120, g = 120, b = 120;
      if (y >= 150 && y <= 330 && x >= 80 && x <= 320) {
        r = 230; g = 140; b = 20; // 240x180
      }
      if (y >= 150 && y <= 250 && x > 320 && x <= 560) {
        r = 110; g = 60; b = 200; // 240x100，面积比 1.8
      }
      final o = (y * w + x) * 4;
      rgba[o] = r; rgba[o + 1] = g; rgba[o + 2] = b; rgba[o + 3] = 255;
    }
  }
  return rgba;
}

test('孤立块（手指）被剔除，只留成对的两块', () {
  const w = 640, h = 480;
  final regions = colorBlobRegions(_withIsolatedBlob(w: w, h: h), w, h);
  expect(regions.length, 2);
});

test('面积比 >1.3 的两块不配对 -> 空', () {
  const w = 640, h = 480;
  final regions = colorBlobRegions(_twoDifferentArea(w: w, h: h), w, h);
  expect(regions, isEmpty);
});

test('间距 50px 的两块不配对 -> 空', () {
  const w = 640, h = 480;
  final rgba = _twoBlobs(w: w, h: h);
  // 把右块整体右移 50px（先清空再重画）
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final o = (y * w + x) * 4;
      if (x > 320 && y >= 150 && y <= 330) {
        rgba[o] = 120; rgba[o + 1] = 120; rgba[o + 2] = 120;
      }
      if (y >= 150 && y <= 330 && x >= 371 && x <= 611) {
        rgba[o] = 110; rgba[o + 1] = 60; rgba[o + 2] = 200;
      }
    }
  }
  final regions = colorBlobRegions(rgba, w, h);
  expect(regions, isEmpty);
});
```

- [ ] **Step 2: 跑失败** `flutter test test/color_blob_region_test.dart` → 新用例 FAIL（孤立块仍返回/面积差仍配对）
- [ ] **Step 3: 实现** `_hasPartner` + `_bboxGap` + 降序截断
- [ ] **Step 4: 跑通** 同上 → PASS
- [ ] **Step 5: 提交**

```bash
git add lib/services/color_blob_region.dart test/color_blob_region_test.dart
git commit -m "feat(blob): 成对唯一性过滤，剔除手指/孤立块"
```

---

### Task 3: 接入 `piece_locator.locate`（默认关闭）

**Files:**
- Modify: `lib/services/piece_locator.dart`
- Test: `test/piece_locator_color_blob_test.dart`

**Interfaces:**
- Consumes: `colorBlobRegions`、`BlobRegion.minAreaRect`。
- Produces:
```dart
const bool kUseColorBlobHull = bool.fromEnvironment('USE_COLOR_BLOB_HULL');
bool debugUseColorBlobHull = kUseColorBlobHull;
```
- `locate` 内当 `debugUseColorBlobHull` 为 true 时：
```dart
final regions = colorBlobRegions(rgba, w, h)
    .map((b) => RegionQuad(
          b.minAreaRect, b.area, b.aspect, b.minX, b.minY, b.maxX, b.maxY))
    .toList();
```
否则仍 `edgeRegions(rgba, w, h)`。

- [ ] **Step 1: 写失败测试（合成橙/紫 + FakeOcr）**

复制 `test/piece_locator_region_test.dart` 的 `_writePng`/`FakeOcr`，新建
`test/piece_locator_color_blob_test.dart`：

```dart
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';

Uint8List _twoAdjacentNonPreset(int w, int h) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      var r = 120, g = 120, b = 120;
      if (y >= 150 && y <= 330 && x >= 80 && x <= 320) {
        r = 230; g = 140; b = 20;
      }
      if (y >= 150 && y <= 330 && x > 320 && x <= 560) {
        r = 110; g = 60; b = 200;
      }
      final o = (y * w + x) * 4;
      rgba[o] = r; rgba[o + 1] = g; rgba[o + 2] = b; rgba[o + 3] = 255;
    }
  }
  return rgba;
}

Future<String> _writePng(Uint8List rgba, int w, int h) async {
  final completer = Completer<Image>();
  decodeImageFromPixels(
      rgba, w, h, PixelFormat.rgba8888, (Image im) => completer.complete(im));
  final image = await completer.future;
  final png = await image.toByteData(format: ImageByteFormat.png);
  final dir = Directory.systemTemp.createTempSync('locator_blob_');
  final file = File('${dir.path}${Platform.pathSeparator}two.png');
  await file.writeAsBytes(png!.buffer.asUint8List(), flush: true);
  return file.path;
}

class FakeOcr extends OcrService {
  final List<List<Offset>> quadScans = [];
  @override
  Future<List<RecognizedText>> processQuadRegion(
    String imagePath,
    List<Offset> quad, {
    double padRatio = 0.0,
    double minShortSide = 360.0,
  }) async {
    quadScans.add(quad);
    return const [
      RecognizedText(
        text: '排长',
        boundingBox: Rect.fromLTWH(0, 0, 50, 50),
        confidence: 1.0,
      ),
    ];
  }

  @override
  Future<List<RecognizedText>> processImageRegion(
    String imagePath,
    Rect region, {
    double shrinkRatio = 0,
    List<double> rotations = const [],
  }) async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('色块分支：非预设色两块能被 locate 选为两颗', () async {
    debugUseColorBlobHull = true;
    addTearDown(() => debugUseColorBlobHull = false);
    const w = 640, h = 480;
    final path = await _writePng(_twoAdjacentNonPreset(w, h), w, h);
    addTearDown(() => File(path).deleteSync());

    final ocr = FakeOcr();
    final out = await PieceLocator(ocr: ocr, log: (_) {}).locate(
      path,
      workingLongSide: 640,
    );

    expect(out.length, 2);
    expect(out.every((p) => p.rank == Rank.platoonCommander), isTrue);
    expect(ocr.quadScans.length, lessThanOrEqualTo(4));
  });
}
```

- [ ] **Step 2: 跑失败** `flutter test test/piece_locator_color_blob_test.dart` → FAIL（`debugUseColorBlobHull` 未定义/仍走边缘路径）
- [ ] **Step 3: 实现** `piece_locator.dart` 开关与 `RegionQuad` 映射（只改 `locate` 的区域来源分支）
- [ ] **Step 4: 跑通** 同上 → PASS；再跑 `flutter test test/region_quad_real_test.dart test/piece_locator_region_test.dart` → PASS（默认 false 不回归）
- [ ] **Step 5: 提交**

```bash
git add lib/services/piece_locator.dart test/piece_locator_color_blob_test.dart
git commit -m "feat(blob): locator 增加色块凸包实验开关"
```

---

### Task 4: 51+18 基线与两方案对比报告

**Files:**
- Create: `test/color_blob_region_real_test.dart`
- Create: `test/color_blob_region_compare_test.dart`

**Interfaces:**
- Consumes: `colorBlobRegions`、`edgeRegions`、`ColorDetector.analyzeColor`。
- Produces: 控制台指标 + `.superpowers/sdd/2026-11-05-color-blob-hull/compare.md`（由 compare test 写入）。

**实现要点：**
1. 真实图解码辅助（481 长边 480，`back=origW/w`）与 `test/region_quad_real_test.dart` 相同。
2. `color_blob_region_real_test.dart`：
   - 51 张顶层 `CAP*.jpg`：`BLOB51 total=... twoPlus=...`；每张返回的 `BlobRegion` 断言 `vertexCount 4..6`、`minAreaRect.length==4`、`aspect 1..2.6`；
   - 18 张 `real_20261102/*_photo*.jpg`：`BLOB18 ...`；同样断言；
   - 目录缺失时 `return`（沿用真机数据集约定），但存在时断言文件数 51/18。
3. `color_blob_region_compare_test.dart`：
   - 用 `Platform.environment['JUNQI_BLOB_COMPARE'] == '1'` 控制；默认 `skip`，避免拖慢日常 `flutter test`。
   - 对每张图跑 `edgeRegions` 与 `colorBlobRegions`，记录：候选数、是否 >=2、是否可成对（用 `selectRegionPair` 的几何条件，不调用 OCR；可复制其过滤条件或用一个返回空字符串的 `ocrValid`）。
   - 取色：对每种方法取前两个候选，`minAreaRect`/`quad` 按 `back` 放大，`ColorDetector().analyzeColor(path, bbox, cornerPoints: corners, trustedTightQuad: false)`；统计两块都 `bgColor != unknown && textColor != unknown` 的图片数。
   - 贴合度：记录 `polygonArea / minAreaRectArea` 的均值（色块法），矩形法固定为 1.0。
   - 调试图：每张图把原图解码到 `ui.Image`，用 `PictureRecorder` 叠加：色块多边形（蓝）、`minAreaRect`（红）；保存到 `.superpowers/sdd/2026-11-05-color-blob-hull/overlays/<图片名>.png`。
   - 输出 markdown 表到 `.superpowers/sdd/2026-11-05-color-blob-hull/compare.md`，并 `print` 路径。

- [ ] **Step 1: 写 `color_blob_region_real_test.dart`（先跑基线，断言不变量）**
- [ ] **Step 2: 跑** `flutter test test/color_blob_region_real_test.dart` → PASS 并打印 `BLOB51/BLOB18`
- [ ] **Step 3: 写 `color_blob_region_compare_test.dart`（默认 skip）**
- [ ] **Step 4: 显式跑对比**：

```powershell
$env:JUNQI_BLOB_COMPARE='1'; flutter test test/color_blob_region_compare_test.dart
```

Expected: PASS，生成 `compare.md`

- [ ] **Step 5: 提交**

```bash
git add test/color_blob_region_real_test.dart test/color_blob_region_compare_test.dart
git commit -m "test(blob): 51+18 基线与两方案对比报告"
```

---

### Task 5: 双 APK 构建与 A/B 安装

**Files:**
- 无源码改动。
- Artifacts: `build/app/outputs/flutter-apk/app-edge.apk`, `build/app/outputs/flutter-apk/app-blob.apk`

- [ ] **Step 1: 全量测试与静态检查**

```powershell
flutter test
flutter analyze lib/services/color_blob_region.dart lib/services/piece_locator.dart test/color_blob_region_test.dart test/piece_locator_color_blob_test.dart
```

Expected: 全部通过；改动文件无 error（仓库既有 info/warning 不计）。

- [ ] **Step 2: 构建两个 APK（同版本、不同开关）**

```powershell
$env:FLUTTER_STORAGE_BASE_URL='https://storage.flutter-io.cn'
flutter build apk --release --dart-define=USE_COLOR_BLOB_HULL=false
Copy-Item build/app/outputs/flutter-apk/app-release.apk build/app/outputs/flutter-apk/app-edge.apk -Force
flutter build apk --release --dart-define=USE_COLOR_BLOB_HULL=true
Copy-Item build/app/outputs/flutter-apk/app-release.apk build/app/outputs/flutter-apk/app-blob.apk -Force
Get-ChildItem build/app/outputs/flutter-apk/app-edge.apk, build/app/outputs/flutter-apk/app-blob.apk | Select-Object Name,Length
```

- [ ] **Step 3: 安装色块版到手机**

```powershell
$adb='C:\Users\Administrator\AppData\Local\Android\Sdk\platform-tools\adb.exe'
& $adb -s be83d2fd install -r build/app/outputs/flutter-apk/app-blob.apk
```

- [ ] **Step 4: 记录 A/B 结论**
   - 三种场景各测 3 组：正常长边相贴、圆角/遮挡、出框；
   - 记录 `DetectionController`/`PieceLocator` 日志、取色是否 unknown、识别耗时；
   - 结论写入实验报告，不合并。

---

## Self-Review

- **Spec coverage：** 颜色分组 → Task 1；凸包/DP/近似四边形 → Task 1；手指/背景成对剔除 → Task 2；接入 locator → Task 3；51+18 对比 → Task 4；双 APK → Task 5。
- **Placeholder scan：** 无 TBD/TODO；测试代码与命令均给出；实现步骤给出常量、公式和函数名。
- **Type consistency：** `BlobRegion`、`colorBlobRegions`、`debugUseColorBlobHull`、`kUseColorBlobHull` 全计划统一；`minAreaRect` 长度 4，多边形 4~6。
- **主线隔离：** 默认 `USE_COLOR_BLOB_HULL=false`；分支不合并；下游文件不改。
