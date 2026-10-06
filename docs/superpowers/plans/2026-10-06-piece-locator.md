# 结构化棋子定位器 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 用「直线段 → 矩形」的构造式方法实现一个通用棋子定位器，把"正确的那两颗棋子"送进候选，突破现有 16~33% 的准确率上限。

**Architecture:** 新增独立服务 `PieceLocator`，走与现有 `PieceDetector`（色相 k-means 连通域）**完全不同的技术路线**：灰度 Sobel → 方向分桶 → 投影直方图取峰得直线 → 两平行+两垂直组矩形 → 纯几何打分 → OCR 确认 → 配对。全部核心判定写成**纯静态函数**便于单测，沿用仓库既有约定（见 `test/region_override_guard_test.dart`）。定位器先以**开关控制**接入回放台架做 A/B，达标后才上位为默认路径。

**Tech Stack:** Flutter 3.x / Dart、ML Kit 中文 OCR、`flutter test`。**无 OpenCV**，梯度/连通域/投影全部手写。

## 依据（详见 `docs/superpowers/specs/2026-10-06-piece-recognition-diagnosis-and-direction.md`）

- 现有准确率：PASS 5/51（单档）；**候选含正确两颗的上限只有 8/51（16%）**，即 2/3 的照片里正确的那颗根本没进候选。
- 瓶颈是**文字检测**：25/51 张整图 OCR 只返回 1 个文本框。
- 但**给一张干净的裁剪图 ML Kit 就能读对**（区域裁剪 OCR 都读出 `"排长"`/`"排"`）。
- 已证伪 6 条路线（旋转、换裁剪、PieceDetector 当定位器、多尺度合并、glare 门控、splitValue 裁剪），**不要重走**。

## Global Constraints

- **真值（已由用户逐维确认）**：`D:\junqi_referee\junqi_refereeimages\replay_truth_real.csv`，51 张实拍：39 张 `platoonCommander`×2、**12 张 `commander`(黄底绿字) + `battalionCommander`(绿底黄字)`**。
- **不得预设颜色**：判断"是不是棋子"**不许**使用任何颜色类别、色相区间、亮度阈值作为**必要条件**。允许把颜色用于**配对阶段**的"两颗底色不同"，但不许用它筛选候选。
- **不得预设尺寸**：市面棋子尺寸无规范。所有几何阈值必须是**相对量**（相对工作分辨率长边、或相对候选自身边长）。
- **不得预设字体/军衔**：军衔判定沿用开放逻辑 `CharDeduction.filterToKnownChars` + `RankMapping.fromText`，**不得**对任何军衔（尤其排长）特殊化。
- **不用排除法**：主线索是"找像"（两条平行线 + 垂直的两条平行线围成的区域），不是"排除手/椅子/桌面"。
- **不要求颜色均匀**：棋子面上有文字、可能有反光，判据里**禁止**出现"颜色均匀"类条件。
- **不回归**：定位器接入必须由开关控制，默认关闭时生产行为与此前**逐字节一致**。
- 测试命令：`flutter test`（全量）、`flutter analyze`（改动文件须 0 error）。
- 提交信息用中文，风格对齐仓库既有提交。
- **注意**：`color_detector.dart` / `ocr_processor.dart` / `piece_detector.dart` 存在 GBK/UTF-8 混写乱码注释，改动时**不要**顺手修复无关乱码，也不要整行覆盖含乱码的行。

---

### Task 0: 提交当前基线

工作区有大量未提交改动（`lib/` 15 个文件 + `pubspec.*` + 若干新文档与实验文件）。本计划每一步都要能单独回滚，必须先落基线。

**Files:**（无代码改动）

- [ ] **Step 1: 看清改动范围**

```bash
git -C "D:\junqi_referee" status --short
git -C "D:\junqi_referee" diff --stat
```

预期：`lib/` 下 15 个 `M`；根目录有 `FINAL_REPORT.md`、`HANDOFF_20261001.md`、`修改记录_20260706.md` 等；另有 `android/.kotlin/sessions/*.salive` 与 `*.pt.part` 临时文件。

- [ ] **Step 2: 忽略临时文件**

```bash
cd /d D:\junqi_referee
echo android/.kotlin/sessions/>> .gitignore
echo *.pt.part>> .gitignore
echo .yolo11n-pose.pt.*.part>> .gitignore
git add .gitignore
git commit -m "chore: 忽略 Kotlin 会话文件与模型分片下载临时文件"
```

- [ ] **Step 3: 提交 lib/ 与 pubspec 的既有改动**

```bash
git -C "D:\junqi_referee" add lib pubspec.yaml pubspec.lock
git -C "D:\junqi_referee" commit -m "快照: 底字互换修复+门禁+旋转梯+日志埋点（诊断基线）"
```

- [ ] **Step 4: 提交本次新增的 spec 文档**

```bash
git -C "D:\junqi_referee" add docs
git -C "D:\junqi_referee" commit -m "docs: 识别诊断与下一步方向（含 6 条已证伪假设）"
```

- [ ] **Step 5: 确认工作区仅剩预期的未跟踪文件**

```bash
git -C "D:\junqi_referee" status --short
```

预期：只剩根目录几个 `??` 文档（`FINAL_REPORT.md` 等）。**若有 `lib/` 下的 `M`，先查清再继续。**

---

### Task 1: 归档实验文件，移除生产代码上的测试开关

**Files:**
- Create: `integration_test/experiments/README.md`
- Move: `integration_test/replay_force_rot_test.dart` → `integration_test/experiments/`
- Move: `integration_test/probe_block_reocr_test.dart` → `integration_test/experiments/`
- Move: `integration_test/probe_detect_then_ocr_test.dart` → `integration_test/experiments/`
- Move: `integration_test/replay_multiscale_test.dart` → `integration_test/experiments/`
- Move: `integration_test/probe_resolution_test.dart` → `integration_test/experiments/`
- Modify: `lib/services/ocr_service.dart`（移除测试开关，恢复原始门控）

**为什么归档而不删除**：这 5 个文件是**反面教材**——它们各自对应一条已证伪的路线，留着可复现。路径放在 `experiments/` 下以免污染正式测试。

- [ ] **Step 1: 归档文件**

```bash
cd /d D:\junqi_referee
mkdir integration_test\experiments
move integration_test\replay_force_rot_test.dart integration_test\experiments\
move integration_test\probe_block_reocr_test.dart integration_test\experiments\
move integration_test\probe_detect_then_ocr_test.dart integration_test\experiments\
move integration_test\replay_multiscale_test.dart integration_test\experiments\
move integration_test\probe_resolution_test.dart integration_test\experiments\
```

- [ ] **Step 2: 写归档说明**

创建 `integration_test/experiments/README.md`：

```markdown
# 已证伪路线的实验台架（反面教材，勿重走）

这些文件是一次定向诊断留下的可复现实验。结论已固化在
`docs/superpowers/specs/2026-10-06-piece-recognition-diagnosis-and-direction.md` §3。

| 文件 | 验证的假设 | 结论 |
|---|---|---|
| `replay_force_rot_test.dart` | 强制打开旋转梯能否救回第二颗 | 证伪：104 张输出逐行完全相同，45° 补出 0 块 |
| `probe_block_reocr_test.dart` | 对已有文本框换裁剪能否救回 | 基本证伪：13 框只救回 3；25/51 张无框可裁 |
| `probe_detect_then_ocr_test.dart` | 用现有 PieceDetector 当定位器 | 证伪：0/51 恢复出 2 个军衔 |
| `replay_multiscale_test.dart` | 多尺度 OCR 合并 | 负收益：召回↑但过检暴涨，PASS 仅 10%→14% |
| `probe_resolution_test.dart` | 工作分辨率 vs 军衔召回 | **有效**：单档最高 21/51，全档并集 47/51 |

运行方式与正式测试一致：

    powershell -File tools\replay_run.ps1 -Label <标签> -Test integration_test/experiments/<文件>

注意 `replay_force_rot_test.dart` 依赖 `OcrService.debugForceRotationLadder`，
该开关已随生产代码清理（见下）。重跑前需临时加回两行。
```

- [ ] **Step 3: 移除生产测试开关**

打开 `lib/services/ocr_service.dart`，**删除** `debugForceRotationLadder` 的声明（形如）：

```dart
  /// 测试钩子，**默认 false = 生产行为完全不变**。
  /// ...（整段注释）...
  static bool debugForceRotationLadder = false;
```

并把门控**恢复为原始形态**（把 `if (debugForceRotationLadder || !_containsRankPair(merged)) {` 及其上方的 debugPrint 改回）：

```dart
      if (!_containsRankPair(merged)) {
        debugPrint('OcrService: no rank char in $width x $height after 3 passes, '
            'trying rotations $kRotationLadder');
```

- [ ] **Step 4: 确认生产行为回到改动前**

```bash
cd /d D:\junqi_referee
git diff lib/services/ocr_service.dart
```

预期：与 `git show HEAD~2:lib/services/ocr_service.dart` 相比**无差异**（即完全回到 Task 0 提交的状态）。

```bash
git diff --stat HEAD~2 -- lib/services/ocr_service.dart
```

预期：无输出（无差异）。

- [ ] **Step 5: 跑全量测试与静态检查**

```bash
cd /d D:\junqi_referee
flutter test
flutter analyze lib integration_test
```

预期：`flutter test` 全 PASS；`flutter analyze` 无 error。

- [ ] **Step 6: 提交**

```bash
git -C "D:\junqi_referee" add integration_test lib/services/ocr_service.dart
git -C "D:\junqi_referee" commit -m "chore: 归档已证伪路线台架，移除生产代码上的测试开关"
```

---

### Task 2: 抽出共享的二值图连通域工具

新定位器需要连通域（把边缘图连成片段），而 `PieceDetector` 里已有一份**私有**实现。抽成共享工具，避免复制两份。

**Files:**
- Create: `lib/utils/binary_image.dart`
- Modify: `lib/services/piece_detector.dart`（改用自己的私有实现为共享实现）
- Test: `test/utils/binary_image_test.dart`（新建）

**Interfaces:**
- Produces:
  - `class Component { final int x, y, w, h, area; const Component({required this.x, required this.y, required this.w, required this.h, required this.area}); }`
  - `List<Component> connectedComponents(Uint8List mask, int w, int h)` —— 4 邻域，`mask[i]==1` 视为前景。

- [ ] **Step 1: 写失败测试**

创建 `test/utils/binary_image_test.dart`：

```dart
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/utils/binary_image.dart';

/// 连通域工具从 PieceDetector 的私有实现抽出，行为必须逐位一致
/// （PieceDetector 的既有测试是行为基线）。
void main() {
  Uint8List mask(int w, int h, List<List<int>> rows) {
    final m = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        m[y * w + x] = rows[y][x];
      }
    }
    return m;
  }

  group('connectedComponents', () {
    test('空掩码返回空', () {
      expect(connectedComponents(Uint8List(12), 4, 3), isEmpty);
    });

    test('单个方块 -> 一个分量，包围盒与面积正确', () {
      final m = mask(4, 4, [
        [0, 0, 0, 0],
        [0, 1, 1, 0],
        [0, 1, 1, 0],
        [0, 0, 0, 0],
      ]);
      final c = connectedComponents(m, 4, 4);
      expect(c.length, 1);
      expect(c.first.x, 1);
      expect(c.first.y, 1);
      expect(c.first.w, 2);
      expect(c.first.h, 2);
      expect(c.first.area, 4);
    });

    test('对角相邻不算连通（4 邻域）', () {
      final m = mask(3, 3, [
        [1, 0, 0],
        [0, 1, 0],
        [0, 0, 1],
      ]);
      expect(connectedComponents(m, 3, 3).length, 3);
    });

    test('两块分离各成一个分量', () {
      final m = mask(6, 1, [
        [1, 1, 0, 0, 1, 1],
      ]);
      final c = connectedComponents(m, 6, 1);
      expect(c.length, 2);
      expect(c.map((e) => e.area).toList()..sort(), [2, 2]);
    });

    test('L 形是一个分量且包围盒是外接矩形', () {
      final m = mask(3, 3, [
        [1, 0, 0],
        [1, 0, 0],
        [1, 1, 1],
      ]);
      final c = connectedComponents(m, 3, 3);
      expect(c.length, 1);
      expect(c.first.area, 5);
      expect(c.first.w, 3);
      expect(c.first.h, 3);
    });
  });
}
```

- [ ] **Step 2: 运行确认失败**

```bash
cd D:\junqi_referee
flutter test test/utils/binary_image_test.dart
```

预期：编译失败，`binary_image.dart` 不存在。

- [ ] **Step 3: 实现共享工具**

创建 `lib/utils/binary_image.dart`：

```dart
import 'dart:typed_data';

/// 二值图上的一个连通分量（4 邻域）及其外接矩形。
class Component {
  final int x, y, w, h, area;
  const Component({
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.area,
  });
}

/// 找出 [mask] 中所有 4 邻域连通分量。`mask[i] == 1` 视为前景。
///
/// 从 `PieceDetector` 的私有实现抽出——那份实现已被既有测试锁定行为，
/// 这里保持逐位一致，并让新定位器与 PieceDetector 共用一份。
List<Component> connectedComponents(Uint8List mask, int w, int h) {
  final visited = Uint8List(w * h);
  final out = <Component>[];
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (mask[i] == 1 && visited[i] == 0) {
        final c = _floodFill(mask, visited, w, h, x, y);
        if (c.area > 0) out.add(c);
      }
    }
  }
  return out;
}

Component _floodFill(
    Uint8List mask, Uint8List visited, int w, int h, int sx, int sy) {
  var minX = sx, maxX = sx, minY = sy, maxY = sy, area = 0;
  final qx = <int>[sx];
  final qy = <int>[sy];
  visited[sy * w + sx] = 1;
  while (qx.isNotEmpty) {
    final x = qx.removeLast();
    final y = qy.removeLast();
    area++;
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
    const dx = [1, -1, 0, 0];
    const dy = [0, 0, 1, -1];
    for (var k = 0; k < 4; k++) {
      final nx = x + dx[k];
      final ny = y + dy[k];
      if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
      final ni = ny * w + nx;
      if (mask[ni] == 1 && visited[ni] == 0) {
        visited[ni] = 1;
        qx.add(nx);
        qy.add(ny);
      }
    }
  }
  return Component(x: minX, y: minY, w: maxX - minX + 1, h: maxY - minY + 1, area: area);
}
```

- [ ] **Step 4: 运行确认通过**

```bash
cd D:\junqi_referee
flutter test test/utils/binary_image_test.dart
```

预期：5 个测试全 PASS。

- [ ] **Step 5: 让 PieceDetector 改用共享实现**

在 `lib/services/piece_detector.dart` 顶部加：

```dart
import '../utils/binary_image.dart';
```

把类内私有的 `_connectedComponents` 与 `_floodFill` 的**方法体**替换为转发（保留方法名以免改动调用点）：

```dart
  List<Component> _connectedComponents(Uint8List mask, int w, int h) =>
      connectedComponents(mask, w, h);
```

并**删除**私有的 `_Component` 类（`piece_detector.dart` 末尾处），把调用点从 `_Component` 改为 `Component`。用编辑器全局替换 `_Component` → `Component` 即可（该类只在 `piece_detector.dart` 内使用）。

> 若 `_floodFill` 在别处被单独调用，保留一个转发版本：
> ```dart
>   Component _floodFill(Uint8List mask, Uint8List visited, int w, int h, int sx, int sy) {
>     throw UnimplementedError('改用 connectedComponents');
>   }
> ```
> 但**优先**是删掉它并改调用点——`throw` 版只是防漏的网。

- [ ] **Step 6: 跑既有测试，确认行为未变（§关键回归门）**

```bash
cd D:\junqi_referee
flutter test test/piece_detector_color_test.dart test/piece_region_gate_test.dart
flutter test
flutter analyze lib
```

预期：全 PASS，`flutter analyze lib` 无 error。**这是抽取代价是否可接受的判据**——`piece_region_gate_test.dart` 里有基于 51 张照片的断言，行为若有偏移会立刻暴露。

- [ ] **Step 7: 提交**

```bash
git -C "D:\junqi_referee" add lib/utils/binary_image.dart lib/services/piece_detector.dart test/utils/binary_image_test.dart
git -C "D:\junqi_referee" commit -m "refactor: 抽出共享二值图连通域工具，PieceDetector 改用它"
```

---

### Task 3: 灰度化 + Sobel 梯度方向

定位器的第一步。纯函数，可在主机上单测，无需图片 IO。

**Files:**
- Create: `lib/services/line_detector.dart`
- Test: `test/line_detector_gradient_test.dart`（新建）

**Interfaces:**
- Produces:
  - `class Gradients { final Float32List mag; final Float32List lineAngleDeg; }` —— 与图同尺寸；`lineAngleDeg` 取值 `[0,180)`
  - `Gradients sobelGradients(Uint8List gray, int w, int h)`
  - `Float32List toGray(Uint8List rgba, int w, int h)` —— RGBA(4 字节/像素) 转灰度，`gray = 0.299R+0.587G+0.114B`

- [ ] **Step 1: 写失败测试**

创建 `test/line_detector_gradient_test.dart`：

```dart
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';

void main() {
  group('toGray', () {
    test('纯白 -> 255，纯黑 -> 0，中灰 -> 约 128', () {
      final rgba = Uint8List.fromList([
        255, 255, 255, 255,
        0, 0, 0, 255,
        128, 128, 128, 255,
      ]);
      final g = toGray(rgba, 3, 1);
      expect(g[0], closeTo(255, 0.5));
      expect(g[1], closeTo(0, 0.5));
      expect(g[2], closeTo(128, 1.0));
    });

    test('按亮度加权（绿最重）', () {
      final rgba = Uint8List.fromList([
        255, 0, 0, 255, // 红
        0, 255, 0, 255, // 绿
        0, 0, 255, 255, // 蓝
      ]);
      final g = toGray(rgba, 3, 1);
      expect(g[1], greaterThan(g[0])); // 绿 > 红
      expect(g[0], greaterThan(g[2])); // 红 > 蓝
    });
  });

  group('sobelGradients', () {
    test('竖直边缘 -> 梯度幅值在边缘处最大', () {
      // 4x4：左半黑、右半白，形成一条竖直边缘
      const w = 4, h = 4;
      final gray = Float32List(w * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          gray[y * w + x] = x < 2 ? 0 : 255;
        }
      }
      final g = sobelGradients(gray, w, h);
      // 边缘在 x=1|2 之间，内部列具有大梯度
      expect(g.mag[1 * w + 1], greaterThan(500));
      expect(g.mag[1 * w + 2], greaterThan(500));
      // 远离边缘的列梯度小
      expect(g.mag[1 * w + 0], lessThan(1));
    });

    test('竖直线段的 lineAngle 接近 90 度（边缘方向沿竖直）', () {
      const w = 5, h = 5;
      final gray = Float32List(w * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          gray[y * w + x] = x < 2 ? 0 : 255;
        }
      }
      final g = sobelGradients(gray, w, h);
      final a = g.lineAngleDeg[2 * w + 2];
      // 允许 90 或 90 附近；取模到 [0,180)
      expect(a, closeTo(90, 5));
    });

    test('水平边缘的 lineAngle 接近 0（或 180 等价）', () {
      const w = 5, h = 5;
      final gray = Float32List(w * h);
      for (var y = 0; y < h; y++) {
        for (var x = 0; x < w; x++) {
          gray[y * w + x] = y < 2 ? 0 : 255;
        }
      }
      final g = sobelGradients(gray, w, h);
      final a = g.lineAngleDeg[2 * w + 2] % 180;
      expect(a < 5 || a > 175, isTrue, reason: '实际 $a');
    });
  });
}
```

- [ ] **Step 2: 运行确认失败**

```bash
cd D:\junqi_referee
flutter test test/line_detector_gradient_test.dart
```

预期：编译失败，`line_detector.dart` 不存在。

- [ ] **Step 3: 实现**

创建 `lib/services/line_detector.dart`：

```dart
import 'dart:math' as math;
import 'dart:typed_data';

/// 灰度图上的梯度场。
///
/// [lineAngleDeg] 是**边缘/线段自身的方向**（不是梯度方向），取值 [0,180)。
/// 惯例：梯度方向 = atan2(gy,gx)；线段方向 = 梯度方向 + 90°。
/// 之所以存线段方向，是因为后续"找平行线"关心的是线本身的方向。
class Gradients {
  final Float32List mag;
  final Float32List lineAngleDeg;
  const Gradients(this.mag, this.lineAngleDeg);
}

/// RGBA -> 灰度（0.299R + 0.587G + 0.114B）。
Float32List toGray(Uint8List rgba, int w, int h) {
  final g = Float32List(w * h);
  for (var i = 0; i < w * h; i++) {
    final o = i * 4;
    g[i] = 0.299 * rgba[o] + 0.587 * rgba[o + 1] + 0.114 * rgba[o + 2];
  }
  return g;
}

/// Sobel 梯度。边界一圈留 0（不参与后续统计）。
Gradients sobelGradients(Float32List gray, int w, int h) {
  final mag = Float32List(w * h);
  final ang = Float32List(w * h);
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      final i = y * w + x;
      final gx = -gray[i - w - 1] - 2 * gray[i - 1] - gray[i + w - 1] +
          gray[i - w + 1] + 2 * gray[i + 1] + gray[i + w + 1];
      final gy = -gray[i - w - 1] - 2 * gray[i - w] - gray[i - w + 1] +
          gray[i + w - 1] + 2 * gray[i + w] + gray[i + w + 1];
      mag[i] = math.sqrt(gx * gx + gy * gy).toDouble();
      // 线段方向 = 梯度方向 + 90°
      var a = math.atan2(gy, gx) * 180.0 / math.pi + 90.0;
      a = a % 180.0;
      if (a < 0) a += 180.0;
      ang[i] = a;
    }
  }
  return Gradients(mag, ang);
}
```

- [ ] **Step 4: 运行确认通过**

```bash
cd D:\junqi_referee
flutter test test/line_detector_gradient_test.dart
```

预期：5 个测试全 PASS。

- [ ] **Step 5: 提交**

```bash
git -C "D:\junqi_referee" add lib/services/line_detector.dart test/line_detector_gradient_test.dart
git -C "D:\junqi_referee" commit -m "feat: 灰度化与 Sobel 梯度方向（定位器第一步）"
```

---

### Task 4: 方向分桶 + 投影直方图取峰 → 直线段

把梯度场变成一组直线。每条线用 **Hesse 法式** `(angleDeg, rho)` 表示：
`rho = x·cosθ + y·sinθ`，θ 取 `[0,180)`。同一方向上的两条平行线就是两个不同的 rho。

**Files:**
- Modify: `lib/services/line_detector.dart`
- Test: `test/line_detector_peaks_test.dart`（新建）

**Interfaces:**
- Consumes: `Gradients`（Task 3）
- Produces:
  - `class LineSegment { final double angleDeg; final double rho; final int support; const LineSegment(...); }`
  - `List<LineSegment> detectLines(Gradients g, int w, int h, {int orientBins = 36, double magThreshold = 64, int rhoBinPx = 3, int minSupport = 24})`

> **参数为何是这三个值（不是拍脑袋）**：
> 角度粒度 5°（`orientBins=36`）——若用 10°，一条 40px 长的边在 rho 上会摊开
> `40·sin(5°)≈3.5px`，跨两个桶后每桶都低于 `minSupport`，**线会检不出来**。
> rho 桶 3px 与 5° 的残余展宽匹配。`minSupport=24` 对应约 24 像素长的边。

- [ ] **Step 1: 写失败测试**

创建 `test/line_detector_peaks_test.dart`：

```dart
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';

/// 构造一张只有一条竖直白线的图，验证能取到一条 angle≈90 的线。
Gradients verticalBar(int w, int h, int barX) {
  final gray = Float32List(w * h);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      gray[y * w + x] = (x == barX || x == barX + 1) ? 255 : 0;
    }
  }
  return sobelGradients(gray, w, h);
}

void main() {
  group('detectLines', () {
    test('一条竖直条 -> 至少一条 angle≈90 的线', () {
      final g = verticalBar(40, 40, 20);
      final lines = detectLines(g, 40, 40);
      expect(lines, isNotEmpty);
      final v = lines.where((l) => (l.angleDeg - 90).abs() < 12);
      expect(v, isNotEmpty, reason: '应检出竖直方向的线');
      // rho 应靠近 x=20（rho = x·cos90 + y·sin90 = y，但竖直线的法线是 x 方向，
      // 故 rho 体现的是 x 位置）
    });

    test('平行双线 -> 同一方向上有两个不同的 rho 峰', () {
      final gray = Float32List(60 * 60);
      for (var y = 0; y < 60; y++) {
        for (var x = 0; x < 60; x++) {
          final onBar = (x >= 10 && x <= 11) || (x >= 40 && x <= 41);
          gray[y * 60 + x] = onBar ? 255 : 0;
        }
      }
      final g = sobelGradients(gray, 60, 60);
      final lines = detectLines(g, 60, 60);
      final v = lines.where((l) => (l.angleDeg - 90).abs() < 12).toList()
        ..sort((a, b) => a.rho.compareTo(b.rho));
      expect(v.length, greaterThanOrEqualTo(2),
          reason: '两条竖线应产生至少两个 rho 峰，实际 ${v.map((e) => e.rho).toList()}');
    });

    test('全黑图 -> 无线', () {
      final g = sobelGradients(Float32List(40 * 40), 40, 40);
      expect(detectLines(g, 40, 40), isEmpty);
    });

    test('support 随线长增长（长线 support 更大）', () {
      final short = detectLines(verticalBar(40, 40, 20), 40, 40);
      final long = detectLines(verticalBar(40, 120, 20), 40, 120);
      final sMax = short.isEmpty ? 0 : short.map((e) => e.support).reduce((a, b) => a > b ? a : b);
      final lMax = long.isEmpty ? 0 : long.map((e) => e.support).reduce((a, b) => a > b ? a : b);
      expect(lMax, greaterThan(sMax));
    });
  });
}
```

- [ ] **Step 2: 运行确认失败**

```bash
cd D:\junqi_referee
flutter test test/line_detector_peaks_test.dart
```

预期：编译失败，`detectLines` 未定义。

- [ ] **Step 3: 实现**

在 `lib/services/line_detector.dart` 追加：

```dart
/// 一条直线（Hesse 法式）：`rho = x·cos(angleDeg) + y·sin(angleDeg)`。
///
/// 之所以用法式而非"两点式"：**平行性**在这里是"角度相同、rho 不同"，
/// 判断与分组都极简，正好对应"两条平行线"这个判据。
class LineSegment {
  final double angleDeg;
  final double rho;
  final int support;
  const LineSegment({required this.angleDeg, required this.rho, required this.support});

  @override
  String toString() =>
      'Line(θ=${angleDeg.toStringAsFixed(0)}°, ρ=${rho.toStringAsFixed(0)}, n=$support)';
}

/// 从梯度场提取直线段。
///
/// 算法：把梯度像素按**线段方向**分到 [orientBins] 个角度桶；
/// 每个桶内以法线方向做 rho 投影直方图（桶宽 [rhoBinPx]）；
/// 直方图中高于 [minSupport] 的局部极大值即一条线。
///
/// 说明：这是"按方向分桶的 Hough"，比通用 Hough 简单得多，且天然给出
/// 平行线分组（同桶 = 同方向）。
List<LineSegment> detectLines(
  Gradients g,
  int w,
  int h, {
  int orientBins = 36,
  double magThreshold = 64,
  int rhoBinPx = 3,
  int minSupport = 24,
}) {
  final binDeg = 180.0 / orientBins;
  // 每桶：rho -> 计数。rho 范围 [-(w+h), w+h]
  final rhoOffset = w + h;
  final rhoBins = 2 * (w + h) ~/ rhoBinPx + 2;
  final hist = List<Int32List>.generate(
      orientBins, (_) => Int32List(rhoBins), growable: false);

  final cosT = List<double>.generate(orientBins, (b) {
    final t = (b + 0.5) * binDeg * math.pi / 180.0;
    return math.cos(t);
  });
  final sinT = List<double>.generate(orientBins, (b) {
    final t = (b + 0.5) * binDeg * math.pi / 180.0;
    return math.sin(t);
  });

  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = y * w + x;
      if (g.mag[i] < magThreshold) continue;
      final b = (g.lineAngleDeg[i] / binDeg).floor().clamp(0, orientBins - 1);
      final rho = x * cosT[b] + y * sinT[b];
      final ri = (rho + rhoOffset) ~/ rhoBinPx;
      if (ri < 0 || ri >= rhoBins) continue;
      hist[b][ri] += 1;
    }
  }

  final out = <LineSegment>[];
  for (var b = 0; b < orientBins; b++) {
    final hb = hist[b];
    for (var r = 1; r < hb.length - 1; r++) {
      final c = hb[r];
      if (c < minSupport) continue;
      // 局部极大（允许平台：只在严格大于右邻居时取，避免同峰多点）
      if (c >= hb[r - 1] && c > hb[r + 1]) {
        // 抛物线插值求亚像素峰位
        final y0 = hb[r - 1].toDouble();
        final y1 = c.toDouble();
        final y2 = hb[r + 1].toDouble();
        final denom = (y0 - 2 * y1 + y2);
        final delta = denom.abs() < 1e-9 ? 0.0 : 0.5 * (y0 - y2) / denom;
        final rho = (r + delta) * rhoBinPx - rhoOffset;
        out.add(LineSegment(
          angleDeg: (b + 0.5) * binDeg,
          rho: rho,
          support: c,
        ));
      }
    }
  }
  return out;
}
```

- [ ] **Step 4: 运行确认通过**

```bash
cd D:\junqi_referee
flutter test test/line_detector_peaks_test.dart
```

预期：4 个测试全 PASS。

- [ ] **Step 5: 回归全量**

```bash
cd D:\junqi_referee
flutter test
flutter analyze lib/services/line_detector.dart
```

预期：全 PASS，无 error。

- [ ] **Step 6: 提交**

```bash
git -C "D:\junqi_referee" add lib/services/line_detector.dart test/line_detector_peaks_test.dart
git -C "D:\junqi_referee" commit -m "feat: 方向分桶+投影取峰提取直线段"
```

---

### Task 5: 由两平行 + 两垂直构造矩形，并做纯几何打分

**这一步就是用户口述的"找像"**：棋子 = 两条平行线 + 垂直的两条平行线围成的区域。

**Files:**
- Create: `lib/services/piece_locator.dart`
- Test: `test/piece_locator_rect_test.dart`（新建）

**Interfaces:**
- Consumes: `LineSegment`、`Gradients`（Task 3/4）
- Produces:
  - `class RectCandidate { final double cx, cy, sideA, sideB; final double angleDeg; final double score; final double edgeSupport; }`
  - `List<RectCandidate> candidateRects(List<LineSegment> lines, {double angleTolDeg = 12, double minSidePx = 40, double maxSidePx = 1e9})` —— 只用几何，构造矩形角点
  - `List<LineSegment> selectLinesForRects(List<LineSegment> lines, {int maxLines = 40})` —— 按 support 限制线数，控制 `candidateRects` 的 O(n⁴) 代价（非排除法）
  - `RectCandidate` 含 `List<(double,double)> corners()`、`double get area`、`RectCandidate copyWith({double? score, double? edgeSupport})`
  - `double edgeSupport(RectCandidate r, Gradients g, int w, int h, {double magThreshold = 48, double angleTolDeg = 20})` —— 四边落在强边缘且方向一致的采样比例
  - `RectCandidate scoreRect(RectCandidate r, Gradients g, int w, int h)` —— 返回带 `score` 的副本（`score = edgeSupport`）

- [ ] **Step 1: 写失败测试**

创建 `test/piece_locator_rect_test.dart`：

```dart
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/line_detector.dart';
import 'package:junqi_referee/services/piece_locator.dart';

/// 画一个实心白方块（圆角不参与这一层测试），验证能构造出对应矩形。
Gradients solidSquare(int w, int h, int x0, int y0, int x1, int y1) {
  final gray = Float32List(w * h);
  for (var y = y0; y <= y1; y++) {
    for (var x = x0; x <= x1; x++) {
      gray[y * w + x] = 255;
    }
  }
  return sobelGradients(gray, w, h);
}

void main() {
  group('candidateRects', () {
    test('一个方形 -> 至少一个接近该尺寸的候选', () {
      final g = solidSquare(120, 120, 30, 30, 90, 90);
      final lines = detectLines(g, 120, 120);
      final rects = candidateRects(lines);
      expect(rects, isNotEmpty, reason: '应能从 4 条边线构造出矩形');
      final hit = rects.where((r) =>
          (r.sideA - 60).abs() < 25 && (r.sideB - 60).abs() < 25);
      expect(hit, isNotEmpty,
          reason: '存在的候选边长应接近 60，实际 ${rects.map((e) => '${e.sideA.toStringAsFixed(0)}x${e.sideB.toStringAsFixed(0)}').toList()}');
    });

    test('平行线不足 -> 空', () {
      // 只有一条线
      final g = solidSquare(80, 80, 40, 40, 41, 79);
      final lines = detectLines(g, 80, 80);
      expect(candidateRects([if (lines.isNotEmpty) lines.first]),
          isEmpty);
    });

    test('边长过小被过滤', () {
      // 50px 方块：边缘足够长（能通过 detectLines 的 minSupport=24），
      // 但把 minSidePx 提到 80 后应被过滤 —— 这条才真正测到过滤逻辑。
      final g = solidSquare(200, 200, 60, 60, 110, 110);
      final lines = detectLines(g, 200, 200);
      expect(lines, isNotEmpty, reason: '前置：50px 边应能检出线，否则本测试空跑');
      final rects = candidateRects(lines, minSidePx: 80);
      expect(rects, isEmpty, reason: '边长 50 < minSidePx 80，应被过滤');
    });
  });

  group('selectLinesForRects', () {
    test('线数不超上限时原样返回', () {
      final ls = [
        const LineSegment(angleDeg: 0, rho: 0, support: 5),
        const LineSegment(angleDeg: 90, rho: 0, support: 5),
      ];
      expect(selectLinesForRects(ls, maxLines: 10).length, 2);
    });

    test('超上限时保留 support 最高的那批', () {
      final ls = List<LineSegment>.generate(
          10, (i) => LineSegment(angleDeg: 0, rho: i.toDouble(), support: i));
      final picked = selectLinesForRects(ls, maxLines: 3);
      expect(picked.length, 3);
      expect(picked.map((e) => e.support).toList()..sort(), [7, 8, 9]);
    });
  });

  group('edgeSupport', () {
    test('真方块的边支持率高', () {
      final g = solidSquare(120, 120, 30, 30, 90, 90);
      final rects = candidateRects(detectLines(g, 120, 120));
      final hit = rects.firstWhere(
          (r) => (r.sideA - 60).abs() < 25 && (r.sideB - 60).abs() < 25);
      final s = edgeSupport(hit, g, 120, 120);
      expect(s, greaterThan(0.5), reason: '真方块的边应大多落在强边缘上，实际 $s');
    });

    test('空图上的矩形边支持率为 0', () {
      final r = RectCandidate(
          cx: 60, cy: 60, sideA: 40, sideB: 40, angleDeg: 0, score: 0, edgeSupport: 0);
      final s = edgeSupport(r, sobelGradients(Float32List(120 * 120), 120, 120), 120, 120);
      expect(s, lessThan(0.2));
    });
  });
}
```

- [ ] **Step 2: 运行确认失败**

```bash
cd D:\junqi_referee
flutter test test/piece_locator_rect_test.dart
```

预期：编译失败，`piece_locator.dart` 不存在。

- [ ] **Step 3: 实现**

创建 `lib/services/piece_locator.dart`：

```dart
import 'dart:math' as math;

import 'line_detector.dart';

/// 一个矩形候选。
///
/// 表示成"中心 + 两条边长 + 朝向"，而不是四个角点——因为构造它的两条
/// 平行线本身就是轴，边长/朝向更贴近来源，打分时也更好算。
class RectCandidate {
  final double cx, cy;
  final double sideA, sideB; // 分别沿 angleDeg 方向与其法向
  final double angleDeg;
  final double score;
  final double edgeSupport;

  const RectCandidate({
    required this.cx,
    required this.cy,
    required this.sideA,
    required this.sideB,
    required this.angleDeg,
    required this.score,
    required this.edgeSupport,
  });

  RectCandidate copyWith({double? score, double? edgeSupport}) => RectCandidate(
        cx: cx,
        cy: cy,
        sideA: sideA,
        sideB: sideB,
        angleDeg: angleDeg,
        score: score ?? this.score,
        edgeSupport: edgeSupport ?? this.edgeSupport,
      );

  /// 四角点，顺序 左上→右上→右下→左下（相对 angleDeg 的局部坐标）。
  List<(double, double)> corners() {
    final t = angleDeg * math.pi / 180.0;
    final ux = math.cos(t), uy = math.sin(t); // 沿 sideA
    final vx = -uy, vy = ux; // 法向，沿 sideB
    final ha = sideA / 2, hb = sideB / 2;
    return [
      (cx - ux * ha - vx * hb, cy - uy * ha - vy * hb),
      (cx + ux * ha - vx * hb, cy + uy * ha - vy * hb),
      (cx + ux * ha + vx * hb, cy + uy * ha + vy * hb),
      (cx - ux * ha + vx * hb, cy - uy * ha + vy * hb),
    ];
  }

  double get area => sideA * sideB;

  @override
  String toString() => 'Rect(θ=${angleDeg.toStringAsFixed(0)}° '
      '${sideA.toStringAsFixed(0)}x${sideB.toStringAsFixed(0)} '
      '@(${cx.toStringAsFixed(0)},${cy.toStringAsFixed(0)}) '
      'support=${edgeSupport.toStringAsFixed(2)})';
}

/// 由直线段构造矩形候选。
///
/// 判据（用户口述的"找像"）：两条平行线 + 垂直的两条平行线。
/// 这里在 [LineSegment] 的角度上做：任取两组线 `(a1,a2)` 与 `(b1,b2)`，
/// 若 a 组方向与 b 组方向近似垂直，且各自两条线近似平行，则四线围成一矩形。
///
/// 纯几何，**不涉及颜色**。所有长度阈值为绝对像素（调用方按工作分辨率给）。
///
/// **复杂度**：本实现是四重循环（O(n⁴)），故**调用前必须先限制线数**
/// —— 见 [selectLinesForRects]。直接喂几十条线会产出上百万候选。
List<RectCandidate> candidateRects(
  List<LineSegment> lines, {
  double angleTolDeg = 12,
  double minSidePx = 40,
  double maxSidePx = 1e9,
}) {
  final out = <RectCandidate>[];
  for (var i = 0; i < lines.length; i++) {
    for (var j = i + 1; j < lines.length; j++) {
      final a1 = lines[i], a2 = lines[j];
      if (_angDiff(a1.angleDeg, a2.angleDeg) > angleTolDeg) continue; // 需平行
      final sideA = (a1.rho - a2.rho).abs();
      if (sideA < minSidePx || sideA > maxSidePx) continue;

      for (var k = 0; k < lines.length; k++) {
        for (var l = k + 1; l < lines.length; l++) {
          final b1 = lines[k], b2 = lines[l];
          if (_angDiff(b1.angleDeg, b2.angleDeg) > angleTolDeg) continue;
          // b 组须与 a 组垂直
          if ((_angDiff(b1.angleDeg, a1.angleDeg) - 90).abs() > angleTolDeg) {
            continue;
          }
          final sideB = (b1.rho - b2.rho).abs();
          if (sideB < minSidePx || sideB > maxSidePx) continue;

          final c = _intersectCenter(a1, a2, b1, b2);
          if (c == null) continue;
          out.add(RectCandidate(
            cx: c.$1,
            cy: c.$2,
            sideA: sideA,
            sideB: sideB,
            angleDeg: a1.angleDeg,
            score: 0,
            edgeSupport: 0,
          ));
        }
      }
    }
  }
  return out;
}

double _angDiff(double a, double b) {
  var d = (a - b).abs() % 180.0;
  if (d > 90) d = 180 - d;
  return d;
}

/// 限制参与组矩形的线数，控制 [candidateRects] 的 O(n⁴) 代价。
///
/// 做法：先按 support（落在该线上的梯度像素数）取前 [maxLines] 条。
/// 这**不是**"排除法"——它不按任何类别筛掉东西，只是限制计算量；
/// support 低本就是弱边（不构成"强边界"，与用户判据一致）。
List<LineSegment> selectLinesForRects(List<LineSegment> lines, {int maxLines = 40}) {
  if (lines.length <= maxLines) return lines;
  final sorted = [...lines]..sort((a, b) => b.support.compareTo(a.support));
  return sorted.take(maxLines).toList();
}

/// 四条线围成的矩形中心：两组的交点取平均。
(double, double)? _intersectCenter(
    LineSegment a1, LineSegment a2, LineSegment b1, LineSegment b2) {
  double sx = 0, sy = 0;
  var n = 0;
  for (final a in [a1, a2]) {
    for (final b in [b1, b2]) {
      final p = _intersect(a, b);
      if (p == null) continue;
      sx += p.$1;
      sy += p.$2;
      n++;
    }
  }
  if (n == 0) return null;
  return (sx / n, sy / n);
}

/// 两条法式直线的交点：`x·cosθ + y·sinθ = ρ`。
(double, double)? _intersect(LineSegment l1, LineSegment l2) {
  final t1 = l1.angleDeg * math.pi / 180.0;
  final t2 = l2.angleDeg * math.pi / 180.0;
  final det = math.cos(t1) * math.sin(t2) - math.sin(t1) * math.cos(t2);
  if (det.abs() < 1e-6) return null; // 平行
  final x = (l1.rho * math.sin(t2) - l2.rho * math.sin(t1)) / det;
  final y = (l2.rho * math.cos(t1) - l1.rho * math.cos(t2)) / det;
  return (x, y);
}

/// 四条边落在**强边缘且方向一致**的采样比例 —— 即用户说的"强边界"。
///
/// 沿每条边等距采样，在每个采样点取最近的梯度像素，若
/// `mag >= magThreshold` 且该像素的线段方向与这条边的方向差在
/// [angleTolDeg] 内，记为命中。返回四边命中的总比例。
double edgeSupport(
  RectCandidate r,
  Gradients g,
  int w,
  int h, {
  double magThreshold = 48,
  double angleTolDeg = 20,
}) {
  final cs = r.corners();
  var hit = 0, total = 0;
  for (var e = 0; e < 4; e++) {
    final p0 = cs[e];
    final p1 = cs[(e + 1) % 4];
    final dx = p1.$1 - p0.$1;
    final dy = p1.$2 - p0.$2;
    final len = math.sqrt(dx * dx + dy * dy);
    final steps = math.max(8, len ~/ 3);
    // 该边方向（模 180）
    var edgeAng = math.atan2(dy, dx) * 180.0 / math.pi % 180.0;
    if (edgeAng < 0) edgeAng += 180.0;
    for (var s = 0; s < steps; s++) {
      final t = s / (steps - 1);
      final x = (p0.$1 + dx * t).round().clamp(0, w - 1);
      final y = (p0.$2 + dy * t).round().clamp(0, h - 1);
      final i = y * w + x;
      total++;
      if (g.mag[i] < magThreshold) continue;
      if (_angDiff(g.lineAngleDeg[i], edgeAng) <= angleTolDeg) hit++;
    }
  }
  return total == 0 ? 0 : hit / total;
}

/// 给候选打分（当前 `score = edgeSupport`）。
RectCandidate scoreRect(RectCandidate r, Gradients g, int w, int h) {
  final s = edgeSupport(r, g, w, h);
  return r.copyWith(edgeSupport: s, score: s);
}
```

- [ ] **Step 4: 运行确认通过**

```bash
cd D:\junqi_referee
flutter test test/piece_locator_rect_test.dart
```

预期：全 PASS。若 `candidateRects` 组合数爆炸导致超时，把测试图缩小到 120×120 即可（已在测试里）。

- [ ] **Step 5: 提交**

```bash
git -C "D:\junqi_referee" add lib/services/piece_locator.dart test/piece_locator_rect_test.dart
git -C "D:\junqi_referee" commit -m "feat: 两平行+两垂直构造矩形候选与几何打分"
```

---

### Task 6: 候选去重与配对

同一颗棋子会被多处重叠的矩形重复表达；两颗棋子要选出一对。

**Files:**
- Modify: `lib/services/piece_locator.dart`
- Test: `test/piece_locator_pair_test.dart`（新建）

**Interfaces:**
- Consumes: `RectCandidate`
- Produces:
  - `List<RectCandidate> suppressOverlaps(List<RectCandidate> rs, {double iouThreshold = 0.5})` —— 同类重叠只留分高者
  - `(RectCandidate, RectCandidate)? bestPair(List<RectCandidate> rs, {double maxAreaRatio = 2.0, double maxCenterDistFactor = 3.0})` —— 面积相近 + 距离近 + 不重叠

> **尺度无关的根据**：同一副棋子的两颗**必然尺寸相近**（同一产品）。这是本设计中唯一与"棋子长什么样"无关的强约束。
> 面积比与中心距都以"候选自身边长"为单位，故不依赖绝对尺寸。

- [ ] **Step 1: 写失败测试**

创建 `test/piece_locator_pair_test.dart`：

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/piece_locator.dart';

RectCandidate rect(double cx, double cy, double a, {double score = 1.0}) =>
    RectCandidate(
        cx: cx, cy: cy, sideA: a, sideB: a, angleDeg: 0, score: score, edgeSupport: score);

void main() {
  group('suppressOverlaps', () {
    test('近乎重合的两个候选只留分高者', () {
      final rs = [rect(50, 50, 40, score: 0.8), rect(52, 51, 40, score: 0.9)];
      final out = suppressOverlaps(rs);
      expect(out.length, 1);
      expect(out.first.score, 0.9);
    });

    test('分离的两个候选都保留', () {
      final rs = [rect(50, 50, 40), rect(200, 200, 40)];
      expect(suppressOverlaps(rs).length, 2);
    });
  });

  group('bestPair', () {
    test('尺寸相近且相邻的两颗 -> 选出一对', () {
      final rs = [rect(100, 100, 40), rect(140, 100, 42), rect(400, 400, 120)];
      final p = bestPair(rs);
      expect(p, isNotNull);
      expect({p!.$1.cx, p.$2.cx}, {100.0, 140.0});
    });

    test('尺寸差异大 -> 不配对', () {
      final rs = [rect(100, 100, 40), rect(140, 100, 160)];
      expect(bestPair(rs), isNull);
    });

    test('距离过远 -> 不配对', () {
      final rs = [rect(100, 100, 40), rect(900, 900, 40)];
      expect(bestPair(rs), isNull);
    });

    test('只有一个候选 -> null', () {
      expect(bestPair([rect(10, 10, 40)]), isNull);
    });

    test('三个尺寸相近的 -> 取分最高的一对', () {
      final rs = [
        rect(100, 100, 40, score: 0.5),
        rect(140, 100, 40, score: 0.9),
        rect(100, 140, 40, score: 0.9),
      ];
      final p = bestPair(rs);
      expect(p, isNotNull);
      final s = p!.$1.score + p.$2.score;
      expect(s, closeTo(1.8, 1e-6));
    });
  });
}
```

- [ ] **Step 2: 运行确认失败**

```bash
cd D:\junqi_referee
flutter test test/piece_locator_pair_test.dart
```

预期：编译失败，`suppressOverlaps` / `bestPair` 未定义。

- [ ] **Step 3: 实现**

在 `lib/services/piece_locator.dart` 追加：

```dart
double _rectIou(RectCandidate a, RectCandidate b) {
  // 用轴对齐包围盒近似（候选可旋转，但 IoU 只用于去重，近似足够）
  List<double> bbox(RectCandidate r) {
    final cs = r.corners();
    var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
    for (final c in cs) {
      if (c.$1 < x0) x0 = c.$1;
      if (c.$1 > x1) x1 = c.$1;
      if (c.$2 < y0) y0 = c.$2;
      if (c.$2 > y1) y1 = c.$2;
    }
    return [x0, y0, x1, y1];
  }

  final A = bbox(a), B = bbox(b);
  final l = math.max(A[0], B[0]);
  final t = math.max(A[1], B[1]);
  final r = math.min(A[2], B[2]);
  final bo = math.min(A[3], B[3]);
  if (r <= l || bo <= t) return 0;
  final inter = (r - l) * (bo - t);
  final ua = (A[2] - A[0]) * (A[3] - A[1]);
  final ub = (B[2] - B[0]) * (B[3] - B[1]);
  return inter / (ua + ub - inter);
}

/// 重叠候选去重：IoU 超阈者只留分高者（打分相同则留先出现的）。
List<RectCandidate> suppressOverlaps(
  List<RectCandidate> rs, {
  double iouThreshold = 0.5,
}) {
  final sorted = [...rs]..sort((a, b) => b.score.compareTo(a.score));
  final kept = <RectCandidate>[];
  for (final r in sorted) {
    if (kept.any((k) => _rectIou(k, r) > iouThreshold)) continue;
    kept.add(r);
  }
  return kept;
}

/// 从候选里选一对：面积相近 + 中心距不过远 + 不重叠，取分数和最大者。
///
/// 面积比以两候选自身边长为尺度（`max(A,B)/min(A,B)`），
/// 中心距以较大者的对角线为尺度（[maxCenterDistFactor] 倍），
/// **两者都与绝对像素尺寸无关** —— 对应"棋子尺寸无规范"这一约束。
(RectCandidate, RectCandidate)? bestPair(
  List<RectCandidate> rs, {
  double maxAreaRatio = 2.0,
  double maxCenterDistFactor = 3.0,
}) {
  (RectCandidate, RectCandidate)? best;
  var bestScore = -1.0;
  for (var i = 0; i < rs.length; i++) {
    for (var j = i + 1; j < rs.length; j++) {
      final a = rs[i], b = rs[j];
      final areaA = a.area, areaB = b.area;
      if (areaA <= 0 || areaB <= 0) continue;
      final ratio = math.max(areaA, areaB) / math.min(areaA, areaB);
      if (ratio > maxAreaRatio) continue;

      final dist = math.sqrt(math.pow(a.cx - b.cx, 2) + math.pow(a.cy - b.cy, 2));
      final diagA = math.sqrt(a.sideA * a.sideA + a.sideB * a.sideB);
      final diagB = math.sqrt(b.sideA * b.sideA + b.sideB * b.sideB);
      if (dist > maxCenterDistFactor * math.max(diagA, diagB)) continue;

      if (_rectIou(a, b) > 0.2) continue; // 重叠的不算两颗

      final s = a.score + b.score;
      if (s > bestScore) {
        bestScore = s;
        best = (a, b);
      }
    }
  }
  return best;
}
```

- [ ] **Step 4: 运行确认通过**

```bash
cd D:\junqi_referee
flutter test test/piece_locator_pair_test.dart
```

预期：7 个测试全 PASS。

- [ ] **Step 5: 提交**

```bash
git -C "D:\junqi_referee" add lib/services/piece_locator.dart test/piece_locator_pair_test.dart
git -C "D:\junqi_referee" commit -m "feat: 候选去重与尺度无关的配对"
```

---

### Task 7: `PieceLocator` 服务（读图 → 定位 → OCR 确认 → 输出两颗）

把 Task 3–6 串起来，加上图片解码与 OCR 确认。

**Files:**
- Modify: `lib/services/piece_locator.dart`
- Test: `test/piece_locator_ocr_test.dart`（新建，**纯函数部分**）
- 设备测试：`integration_test/experiments/probe_locator_test.dart`（新建）

**Interfaces:**
- Consumes: `sobelGradients`、`detectLines`、`candidateRects`、`scoreRect`、`suppressOverlaps`、`bestPair`、`OcrService.processImageRegion`
- Produces:
  - `class LocatedPiece { final RectCandidate rect; final String rawText; final Rank rank; }`
  - `static bool hasValidRank(String raw)` —— 用 `CharDeduction.filterToKnownChars` + `RankMapping.fromText`，与生产同口径
  - `Future<List<LocatedPiece>> locate(String imagePath, {required int workingLongSide})`

- [ ] **Step 1: 写纯函数测试**

创建 `test/piece_locator_ocr_test.dart`：

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/services/piece_locator.dart';

/// 军衔判定必须与生产同口径、且**不对任何军衔特殊化**。
void main() {
  group('PieceLocator.hasValidRank', () {
    test('完整军衔 -> 有效', () {
      expect(PieceLocator.hasValidRank('排长'), isTrue);
      expect(PieceLocator.hasValidRank('司令'), isTrue);
      expect(PieceLocator.hasValidRank('营长'), isTrue);
      expect(PieceLocator.hasValidRank('工兵'), isTrue);
      expect(PieceLocator.hasValidRank('地雷'), isTrue);
      expect(PieceLocator.hasValidRank('军旗'), isTrue);
    });

    test('带噪但可清洗 -> 有效', () {
      expect(PieceLocator.hasValidRank('1营长'), isTrue);
      expect(PieceLocator.hasValidRank('军长!'), isTrue);
      expect(PieceLocator.hasValidRank('|师长'), isTrue);
    });

    test('空/纯噪 -> 无效', () {
      expect(PieceLocator.hasValidRank(''), isFalse);
      expect(PieceLocator.hasValidRank('X'), isFalse);
      expect(PieceLocator.hasValidRank('三'), isFalse);
      expect(PieceLocator.hasValidRank('口'), isFalse);
    });

    test('二义单字 -> 无效（不猜）', () {
      expect(PieceLocator.hasValidRank('长'), isFalse);
      expect(PieceLocator.hasValidRank('军'), isFalse);
    });
  });
}
```

- [ ] **Step 2: 运行确认失败**

```bash
cd D:\junqi_referee
flutter test test/piece_locator_ocr_test.dart
```

预期：编译失败，`PieceLocator` 未定义。

- [ ] **Step 3: 实现服务**

在 `lib/services/piece_locator.dart` 追加（顶部补 import）：

```dart
// 顶部新增：
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter/foundation.dart';
import '../models/rank.dart';
import '../utils/char_knowledge.dart';
import '../utils/rank_mapping.dart';
import 'ocr_service.dart';

/// 一颗被定位并确认了军衔的棋子。
class LocatedPiece {
  final RectCandidate rect;
  final String rawText;
  final Rank rank;
  const LocatedPiece({required this.rect, required this.rawText, required this.rank});
}

/// 工作分辨率长边（像素）。所有几何阈值相对它，故与棋子绝对尺寸无关。
///
/// **初值 640 是占位**，必须由 Task 9 用
/// `integration_test/experiments/probe_locator_test.dart` 在 51 张实拍上
/// 遍历多档实测后替换。**不得凭直觉改这个值。**
const int kWorkingLongSide = 640;

class PieceLocator {
  PieceLocator({required OcrService ocr, required void Function(String) log})
      : _ocr = ocr,
        _log = log;

  final OcrService _ocr;
  final void Function(String) _log;

  /// 军衔判定：与生产同口径，覆盖全部合法军衔，不做任何特殊化。
  static bool hasValidRank(String raw) {
    final cleaned = CharDeduction.filterToKnownChars(raw);
    if (cleaned.isEmpty) return false;
    return RankMapping.fromText(cleaned) != Rank.unknown;
  }

  /// 定位两颗棋子。
  ///
  /// **坐标空间（关键）**：线段/矩形检测在**缩放后**的工作分辨率下进行（快），
  /// 但**返回值统一换算回原图像素坐标**。这样下游的 `processImageRegion`
  /// 与 `processPhoto(imagePath: 原图)` 始终在同一个坐标系里，不会错位。
  ///
  /// [workingLongSide]：所有几何阈值都相对它，故与棋子绝对尺寸无关。
  /// 传 `<= 0` 表示"用原图长边"（不缩放）。
  Future<List<LocatedPiece>> locate(
    String imagePath, {
    int workingLongSide = kWorkingLongSide,
  }) async {
    final file = File(imagePath);
    if (!await file.exists()) return [];
    final bytes = await file.readAsBytes();
    final codec = await instantiateImageCodec(bytes);
    final frame0 = await codec.getNextFrame();
    final origW = frame0.image.width, origH = frame0.image.height;
    final origLong = origW > origH ? origW : origH;

    // 工作分辨率
    final target = workingLongSide <= 0 ? origLong : workingLongSide;
    var w = origW, h = origH;
    var frame = frame0;
    if (origLong != target) {
      final k = target / origLong;
      w = (origW * k).round();
      h = (origH * k).round();
      frame = await (await instantiateImageCodec(bytes,
              targetWidth: w, targetHeight: h))
          .getNextFrame();
    }
    // 工作坐标 -> 原图坐标的倍率（用于把结果换算回去）
    final back = origW / w;

    final bd = await frame.image.toByteData(format: ImageByteFormat.rawRgba);
    if (bd == null) return [];
    final rgba = bd.buffer.asUint8List();

    final gray = toGray(rgba, w, h);
    final grad = sobelGradients(gray, w, h);

    final lines = detectLines(grad, w, h);
    _log('PieceLocator: ${lines.length} lines @${w}x$h');

    // 限制线数，控制组矩形的 O(n⁴) 代价（不是排除法，只是限计算量）
    final picked = selectLinesForRects(lines);

    // 边长阈值相对工作分辨率：0.04 ~ 0.6 长边（覆盖大范围尺寸，不锁死）
    final minSide = w * 0.04;
    final maxSide = w * 0.60;

    var rects = candidateRects(picked, minSidePx: minSide, maxSidePx: maxSide);
    rects = rects.map((r) => scoreRect(r, grad, w, h)).toList();
    // 去掉"强边界"不成立的（支持率阈值与分辨率无关，是比例）
    rects = rects.where((r) => r.score >= 0.35).toList();
    rects = suppressOverlaps(rects);
    _log('PieceLocator: ${rects.length} rects after score+suppress');

    // 按分数取前若干（限制 OCR 次数：每次 OCR 都要 IO + ML Kit）
    rects.sort((a, b) => b.score.compareTo(a.score));
    final top = rects.take(12).toList();

    // OCR 确认：**在原图坐标下**裁剪 + 识别
    final confirmed = <LocatedPiece>[];
    for (final r in top) {
      final box = _bboxScaled(r, back);
      if (box.width < 8 || box.height < 8) continue;
      // 外扩 12%（相对自身边长），把棋子完整边缘纳入
      final pad = 0.12 * math.max(r.sideA, r.sideB) * back;
      final scan = Rect.fromLTRB(
        (box.left - pad).clamp(0, origW.toDouble()),
        (box.top - pad).clamp(0, origH.toDouble()),
        (box.right + pad).clamp(0, origW.toDouble()),
        (box.bottom + pad).clamp(0, origH.toDouble()),
      );
      List<RecognizedText> out;
      try {
        out = await _ocr.processImageRegion(imagePath, scan);
      } catch (_) {
        continue;
      }
      for (final o in out) {
        final cleaned = CharDeduction.filterToKnownChars(o.text);
        if (cleaned.isEmpty) continue;
        final rk = RankMapping.fromText(cleaned);
        if (rk == Rank.unknown) continue;
        // 返回的 rect 也换算回原图坐标，与原图同系
        confirmed.add(LocatedPiece(
            rect: _rectScaled(r, back), rawText: o.text, rank: rk));
        break;
      }
    }
    _log('PieceLocator: ${confirmed.length} confirmed pieces');

    final cand = confirmed.map((e) => e.rect).toList();
    final pair = bestPair(cand);
    if (pair == null) return confirmed;
    return confirmed
        .where((e) => identical(e.rect, pair.$1) || identical(e.rect, pair.$2))
        .toList();
  }
}

/// 把候选的包围盒按 [k] 缩放到目标坐标空间。
Rect _bboxScaled(RectCandidate r, double k) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final c in cs) {
    if (c.$1 < x0) x0 = c.$1;
    if (c.$1 > x1) x1 = c.$1;
    if (c.$2 < y0) y0 = c.$2;
    if (c.$2 > y1) y1 = c.$2;
  }
  return Rect.fromLTRB(x0 * k, y0 * k, x1 * k, y1 * k);
}

/// 把候选（中心/边长/朝向）按 [k] 缩放到目标坐标空间。
RectCandidate _rectScaled(RectCandidate r, double k) => RectCandidate(
      cx: r.cx * k,
      cy: r.cy * k,
      sideA: r.sideA * k,
      sideB: r.sideB * k,
      angleDeg: r.angleDeg,
      score: r.score,
      edgeSupport: r.edgeSupport,
    );
```

> **注意**：原实现里那个 `framePathFor` 是错的（把工作分辨率的框喂给原图会错位），
> 已删除。现在统一为——**检测在工作分辨率，坐标换算回原图，OCR 与颜色分析都在原图坐标系**。

- [ ] **Step 4: 写设备端探针（决定上面的做法）**

创建 `integration_test/experiments/probe_locator_test.dart`：

```dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';
import 'package:junqi_referee/services/line_detector.dart';

/// 探针：量定位器在 51 张实拍照上的表现（只报数，不判对错）。
///
/// 输出 LOC|photo|lines=..|rects=..|confirmed=..|pair=..|ranks=..
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('探针：定位器产出量', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    final files = inDir
        .listSync()
        .whereType<File>()
        .where((f) => f.uri.pathSegments.last.startsWith('CAP'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    final ocr = OcrService();
    for (final f in files) {
      final name = f.uri.pathSegments.last;
      try {
        // 三种做法都量：临时落盘(720) / 不缩放 / 坐标回放大
        final loc = PieceLocator(ocr: ocr, log: (_) {});
        final res = await loc.locate(f.path, workingLongSide: 720);
        final ranks = res.map((e) => e.rank.label).join(',');
        // ignore: avoid_print
        print('LOC|$name|pieces=${res.length}|ranks=$ranks');
      } catch (e) {
        // ignore: avoid_print
        print('LOC|$name|ERROR|$e');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 90)));
}
```

- [ ] **Step 5: 跑设备探针**

```bash
cd /d D:\junqi_referee
powershell -ExecutionPolicy Bypass -File tools\replay_run.ps1 -Label loc -Test integration_test/experiments/probe_locator_test.dart
```

预期：产出 `replay_loc.log`。用 `Select-String -Pattern 'LOC\|'` 统计：
- `pieces=2` 的照片数（**主指标**）
- 报错数（应为 0）

> 若 `pieces=2` 的照片数**低于**当前基线（单档 8/51 的"候选含正确两颗"），
> 说明定位器还不可用，**回到 Task 4/5 调参**，不要继续 Task 8。
> 这是本计划的第一个硬门槛。

- [ ] **Step 6: 提交**

```bash
git -C "D:\junqi_referee" add lib/services/piece_locator.dart test/piece_locator_ocr_test.dart integration_test/experiments/probe_locator_test.dart
git -C "D:\junqi_referee" commit -m "feat: 定位器服务（直线→矩形→OCR确认→配对）与设备探针"
```

---

### Task 8: 接入回放台架做端到端 A/B

**Files:**
- Create: `integration_test/experiments/replay_locator_test.dart`

**Interfaces:**
- Consumes: `PieceLocator.locate`

> **本任务不改生产代码。** A/B 测试直接调用 `PieceLocator`，不经过任何开关——
> 开关只在"决定上位"时才需要（Task 10 Step 4）。此处**不预先声明**它，
> 免得留下一个在 Task 8–9 都无人使用的死字段。

- [ ] **Step 1: 写 A/B 回放测试**

创建 `integration_test/experiments/replay_locator_test.dart`（与 `replay_all_test.dart` 同结构，仅在取块处改走定位器）：

```dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/ocr_processor.dart';
import 'package:junqi_referee/services/piece_locator.dart';

/// A/B 实验组：用定位器给出的两颗棋子，替代整图 OCR 的分割结果。
///
/// 输出与 replay_all_test.dart 同格式（REPLAY|name|n=..|rank/bg/text,...），
/// 以便直接用 tools/replay_verify.ps1 核验。
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('回放（定位器路径）', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    final files = inDir
        .listSync()
        .whereType<File>()
        .where((f) => f.uri.pathSegments.last.startsWith('CAP'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    final ocr = OcrService();
    final color = ColorDetector()..saveDebugImages = false;
    final proc = OcrProcessor(colorDetector: color, ocrService: ocr, log: (_) {});
    final locator = PieceLocator(ocr: ocr, log: (_) {});

    for (final f in files) {
      final name = f.uri.pathSegments.last;
      try {
        final codec = await ui.instantiateImageCodec(await f.readAsBytes());
        final frame = await codec.getNextFrame();
        final w = frame.image.width, h = frame.image.height;

        final located = await locator.locate(f.path, workingLongSide: 720);

        // 把定位出的两颗交给现有的"颜色 + 裁决"逻辑：
        // 用定位框作为 OCR 结果喂进 processPhoto，可复用既有颜色分析。
        final blocks = located
            .map((p) => RecognizedText(
                  text: p.rawText,
                  boundingBox: _bbox(p.rect),
                  confidence: 1.0,
                ))
            .toList();

        final res = await proc.processPhoto(
          imagePath: f.path,
          photoIdx: 0,
          ocrResults: blocks,
          imageWidth: w,
          imageHeight: h,
        );
        final desc = res.pieces
            .map((p) =>
                '${p.rank.name}/${p.colorAnalysis.bgColor.name}/${p.colorAnalysis.textColor.name}')
            .join(',');
        // ignore: avoid_print
        print('REPLAY|$name|n=${res.pieces.length}|$desc');
      } catch (e) {
        // ignore: avoid_print
        print('REPLAY|$name|ERROR|$e');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 90)));
}

ui.Rect _bbox(RectCandidate r) {
  final cs = r.corners();
  var x0 = cs[0].$1, x1 = cs[0].$1, y0 = cs[0].$2, y1 = cs[0].$2;
  for (final c in cs) {
    if (c.$1 < x0) x0 = c.$1;
    if (c.$1 > x1) x1 = c.$1;
    if (c.$2 < y0) y0 = c.$2;
    if (c.$2 > y1) y1 = c.$2;
  }
  return ui.Rect.fromLTRB(x0, y0, x1, y1);
}
```

> 顶部需 `import 'dart:ui' show Rect;` 与 `import 'package:junqi_referee/services/piece_locator.dart';`。

- [ ] **Step 2: 跑 A/B**

```bash
cd /d D:\junqi_referee
powershell -ExecutionPolicy Bypass -File tools\replay_run.ps1 -Label locator -Test integration_test/experiments/replay_locator_test.dart
powershell -ExecutionPolicy Bypass -File tools\replay_verify.ps1 -Replay "C:\Users\Administrator\junqi_phone_pull_20260904\replay\replay_locator.txt" -Label locator -Truth "D:\junqi_referee\junqi_refereeimages\replay_truth_real.csv"
```

- [ ] **Step 3: 与基线对比，写进结论**

对照基线（`replay_real.txt`，修正真值后）：PASS 5/51、少子 32、过检 5、仅颜色错 9、上限 8/51。

```bash
cd /d D:\junqi_referee
powershell -ExecutionPolicy Bypass -File tools\replay_verify.ps1 -Replay "C:\Users\Administrator\junqi_phone_pull_20260904\replay\replay_locator.txt" -Label locator -Baseline "C:\Users\Administrator\junqi_phone_pull_20260904\replay\verdict_real.txt" -Truth "D:\junqi_referee\junqi_refereeimages\replay_truth_real.csv"
```

**判据（硬门槛）**：定位器组必须 **PASS ↑ 且 少子 ↓ 且 过检不显著上升**。
- 若 PASS 未上升 → **不要上位**，把结论写回 spec §6，回到 Task 4/5 改进。
- 若成立 → 继续 Task 9。

- [ ] **Step 4: 提交（提交信息里填入 Step 3 的实测数字）**

先把 Step 3 得到的四个数字（基线 PASS、定位器 PASS、少子、过检）抄进提交信息，
再执行：

```bash
git -C "D:\junqi_referee" add integration_test/experiments/replay_locator_test.dart
git -C "D:\junqi_referee" commit -m "feat: 定位器 A/B 回放台架"
```

提交信息正文里写明实测对照（照抄 Step 4 的两个 `summary_*.json` 即可），
例如：

```
实测（51 张实拍，真值已确认）：
  基线   PASS <基线值>/51  少子 <值>  过检 <值>
  定位器 PASS <实验值>/51  少子 <值>  过检 <值>
  产物：replay_real.txt / replay_locator.txt / summary_*.json
```

> 这里不预填数字，是因为它们**只能由 Step 4 的实跑得出**；预填会变成假数据。

---

### Task 9: 工作分辨率标定

Task 7 里 `workingLongSide: 720` 是占位。依据 spec §4.3，分辨率对 ML Kit 是**非单调**的，
必须实测选定，而不是拍脑袋。

**Files:**
- Modify: `integration_test/experiments/probe_locator_test.dart`
- Modify: `lib/services/piece_locator.dart`（把选定值写成命名常量）

- [ ] **Step 1: 探针改为遍历多个分辨率**

把 `probe_locator_test.dart` 里的 `locate(f.path, workingLongSide: 720)` 改为循环：

```dart
        for (final ls in [0, 480, 640, 720, 960, 1280, 1600]) {
          final side = ls == 0 ? w : ls; // 0 = 原图长边
          final res = await loc.locate(f.path, workingLongSide: side);
          final ranks = res.map((e) => e.rank.label).join(',');
          // ignore: avoid_print
          print('LOC|$name|side=$ls|pieces=${res.length}|ranks=$ranks');
        }
```

并在 `locate` 里支持 `workingLongSide <= 0` 表示"用原图长边"——
Task 7 的实现已支持（`target = workingLongSide <= 0 ? origLong : workingLongSide`），
此处**无需再改**。

- [ ] **Step 2: 跑并统计**

```bash
cd /d D:\junqi_referee
powershell -ExecutionPolicy Bypass -File tools\replay_run.ps1 -Label locside -Test integration_test/experiments/probe_locator_test.dart
```

统计每档 `pieces==2` 的照片数：

```powershell
Select-String -Path "C:\Users\Administrator\junqi_phone_pull_20260904\replay\replay_locside.log" -Pattern 'LOC\|CAP[^|]+\|side=(\d+)\|pieces=2' |
  ForEach-Object { $_.Matches[0].Groups[1].Value } | Group-Object | Sort-Object Name
```

- [ ] **Step 3: 把实测最优值写回常量**

`kWorkingLongSide` 已在 Task 7 定义（初值 640）。把它的值改为 Step 2 实测最优值，
并把注释里的依据改成实测出处：

```dart
/// 工作分辨率长边（像素）。所有几何阈值相对它，故与棋子绝对尺寸无关。
///
/// 取值依据：integration_test/experiments/probe_locator_test.dart 在 51 张实拍
/// 上遍历 [0,480,640,720,960,1280,1600] 的实测结果（见提交信息）。
/// **不得凭直觉改这个值。**
const int kWorkingLongSide = 640;
```

把上面的 `640` 换成 Step 2 实测最优值。`locate` 的默认参数已引用该常量，无需再改。

- [ ] **Step 4: 回归**

```bash
cd /d D:\junqi_referee
flutter test
flutter analyze lib
```

预期：全 PASS，无 error。

- [ ] **Step 5: 提交**

```bash
git -C "D:\junqi_referee" add lib/services/piece_locator.dart integration_test/experiments/probe_locator_test.dart
git -C "D:\junqi_referee" commit -m "feat: 工作分辨率实测标定为常量（含依据）"
```

---

### Task 10: 留出验证 + 决定是否上位

**Files:**
- Create: `tools/verify_locator_holdout.ps1`
- Modify: `docs/superpowers/specs/2026-10-06-piece-recognition-diagnosis-and-direction.md`（回填结论）

- [ ] **Step 1: 写按配色组留出的核验脚本**

创建 `tools/verify_locator_holdout.ps1`：

```powershell
# 按配色组留出验证：把 4 组配色各自单独统计 PASS/少子/过检。
# 目的：确认定位器的收益不是过拟合到某一组配色。
param(
  [Parameter(Mandatory=$true)][string]$Replay,
  [string]$Truth = 'D:\junqi_referee\junqi_refereeimages\replay_truth_real.csv'
)
$ErrorActionPreference = 'Stop'
$truth = @{}
foreach ($l in [System.IO.File]::ReadAllLines($Truth)) {
  if ($l -eq '' -or $l.StartsWith('image,')) { continue }
  $c = $l -split ','
  if ($c.Count -lt 2) { continue }
  $bgs = @($c[1] -split ';' | ForEach-Object { ($_ -split '/')[1] } | Sort-Object)
  $truth[$c[0].Trim()] = @{
    Exp  = @($c[1] -split ';' | ForEach-Object { $_.Trim() })
    Group = ($bgs -join '+')
  }
}
$stat = @{}
foreach ($l in [System.IO.File]::ReadAllLines($Replay)) {
  if ($l -notmatch '^REPLAY\|([^|]+)\|n=(\d+)\|(.*)$') { continue }
  $name = $Matches[1]; $desc = $Matches[3].Trim()
  if (-not $truth.ContainsKey($name)) { continue }
  $exp = $truth[$name].Exp
  $act = @()
  if ($desc -ne '' -and $desc -ne 'ERROR') {
    $act = @($desc -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
  }
  $g = $truth[$name].Group
  if (-not $stat.ContainsKey($g)) { $stat[$g] = @{ n = 0; pass = 0; short = 0; over = 0 } }
  $s = $stat[$g]; $s.n++
  if ((Compare-Object @($act | Sort-Object) @($exp | Sort-Object)).Count -eq 0) { $s.pass++ }
  if ($act.Count -lt $exp.Count) { $s.short++ }
  if ($act.Count -gt $exp.Count) { $s.over++ }
}
'{0,-16} {1,5} {2,7} {3,7} {4,7}' -f '配色组', '张数', 'PASS', '少子', '过检'
'-' * 50
foreach ($g in ($stat.Keys | Sort-Object)) {
  $s = $stat[$g]
  '{0,-16} {1,5} {2,7} {3,7} {4,7}' -f $g, $s.n, $s.pass, $s.short, $s.over
}
```

- [ ] **Step 2: 跑留出验证**

```bash
cd /d D:\junqi_referee
powershell -ExecutionPolicy Bypass -File tools\verify_locator_holdout.ps1 -Replay "C:\Users\Administrator\junqi_phone_pull_20260904\replay\replay_locator.txt"
```

**判据**：任何一组配色的 PASS 都**不应为 0**。若某组 PASS=0，说明定位器在该配色上失效，
先把该组的失败样本拿出来分析，**不要上位**。

> **本节的局限（如实说明）**：这只是**分组报告**，不是严格的"留出一组不参与调参"。
> 严格留出要求先把某一组完全隔离、只在其余三组上调参、最后才在该组上评估。
> 本定位器的可调参数基本是**结构性**的（角度容差、线数上限、支持率阈值），
> 且它们都**不含颜色/军衔/尺寸先验**，过拟合到某一组配色的通路很窄；
> 但如果 Task 9 之后还要继续调参，**那时**必须改成严格留出。
> 此处不假装它是严格留出。

- [ ] **Step 3: 回填 spec 结论**

在 `docs/superpowers/specs/2026-10-06-piece-recognition-diagnosis-and-direction.md`
的 §6 末尾追加一节（**表格数值照抄 Task 8 Step 3 与 Task 10 Step 2 的实测结果**，
不要预填）：

```markdown
### 6.5 定位器实测结论（<实测日期>）

| 指标 | 基线（单档） | 定位器 |
|---|---|---|
| PASS | <基线值>/51 | <实验值>/51 |
| 少子 | <值> | <值> |
| 过检 | <值> | <值> |
| 仅颜色错 | <值> | <值> |
| 候选含正确两颗 | <值>/51 | <值>/51 |

按配色组留出（`tools/verify_locator_holdout.ps1`）：

<粘贴 Step 2 的表格>

结论：<上位 / 不上位，及原因>
```

- [ ] **Step 4: 若达标则声明开关并上位**

前提：Task 8 Step 3 与 Task 10 Step 2 的判据**都**通过。未达标则**本节整节跳过**
（不要留下无人使用的开关）。

先在 `lib/services/ocr_processor.dart` 的 `OcrProcessor` 类内**声明**开关
（默认 `false` = 生产行为不变）：

```dart
  /// 用结构化定位器（直线→矩形）替换"整图 OCR → 分割"的取块步骤。
  ///
  /// 默认 false = 生产行为完全不变。取值依据见
  /// docs/superpowers/specs/2026-10-06-piece-recognition-diagnosis-and-direction.md §6.5
  /// （51 张实拍 A/B 实测）。**不得在没有新实测的情况下改动。**
  static bool debugUsePieceLocator = false;
```

在该开关控制的分支里接入 `PieceLocator`：把 `processPhoto` 前的取块步骤
（现在是 `ocrService.processImage` + `mergeSpatial`）改为定位器输出。
**默认分支必须保持原路径原样**，开关打开时才走定位器。

然后在 A/B 判据通过的前提下，把默认值改为 `true`：

```dart
  static bool debugUsePieceLocator = true;
```

- [ ] **Step 5: 全量回归 + 提交**

```bash
cd /d D:\junqi_referee
flutter test
flutter analyze lib integration_test
git add -A
git commit -m "feat: 结构化定位器留出验证与上位结论"
```

---

## 交付判据（本计划完成时）

1. `flutter test` 全 PASS，`flutter analyze` 无 error。
2. 定位器与基线的 A/B 数字**写进 spec §6.5**，含按配色组留出。
3. 无论上位与否，结论都有实测数字支撑，不以"看起来更好"为准。
4. 默认关闭时生产行为与此前一致（Task 10 Step 4 的开关约束）。

## 明确不在本计划内

- 蓝底白字棋子为何几乎全灭（spec §5 未解线索）——需**定向插桩**另立任务，
  本计划只负责"让正确的那颗进入候选"，不负责修颜色判定。
- 多尺度合并（已证伪为负收益）。
- 任何颜色门禁 / 排除法 / 军衔特殊化。
