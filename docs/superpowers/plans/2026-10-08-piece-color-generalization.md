# 棋子颜色通用化 + 51/51 全对 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 修掉 51 张实拍里剩下的 30~31 张仅颜色错、6 张军衔错、1 张少子，使定位器 A/B 达到 PASS=51/51，同时为"任意颜色配对（橙紫粉棕…）"铺好漂移模型接口。

**Architecture:** 三块并行工作：**A1 颜色漂移**——先用 51 张真值独立测 6 个已知颜色的 torch 漂移量，拟合"拍摄= 每通道线性·真实+偏置"的仿射模型，把采样像素反漂移到近似 D65 空间后再走既有分类器；**A2 军衔 OCR**——给 `PieceLocator.locate` 的 crop OCR 加"多裁剪×多通道投票"（抽公共 helper，`OcrProcessor` 一并复用，消除重复）；**A3 少子**——定向修 CAP8283（480 档 n=0）。

**Tech Stack:** Flutter 3.x / Dart、ML Kit 中文 OCR、`flutter test`、Python（测量脚本）、真机 A/B 台架 `tools/replay_run.ps1` / `replay_verify.ps1`。

## Global Constraints

- 真值（已由用户逐维确认）：`D:\junqi_referee\junqi_refereeimages\replay_truth_real.csv`，51 张实拍。
- **不得用颜色类别/色相/亮度作为"是不是棋子"的必要条件**——本计划只改进"已定位棋子"的底色/字色命名，不触碰定位/候选生成（定位器禁色不变）。
- **不得预设尺寸/字体/军衔**；不用排除法；不要求颜色均匀；**不许对任何军衔/配色特殊化**（尤其不得特判营长/司令、白底红字等）。
- 参数一律来自**漂移表/相对量**，不写绝对颜色硬编码；无颜色均匀性条件。
- 准确率优先；配色必须通用；开放式辨识。
- 回归：`flutter test` 全量须全绿（现有 132 个）；`flutter analyze` 改动文件 0 error；整图 OCR 生产路径（`debugUsePieceLocator==false`）不得回归。
- 提交信息用中文；不改无关乱码（`color_detector.dart`/`ocr_processor.dart` 等既有 GBK/UTF-8 混写注释不动）。
- 设备 A/B：`be83d2fd` 在线，`adb` 在 `C:\Users\Administrator\AppData\Local\Android\Sdk\platform-tools\adb.exe`（不在 PATH）。
- 真值预览（`_truth/regions.json` 的 `predBg/predText` 是**预测值**，不得当真值用）。

---

### Task 1: 漂移测量（设备探针 + 漂移表/参数）

测量 6 个已知颜色类（黄/绿/蓝/红/白/黑，底色与字色分开）在 torch 下的"真实→拍摄"漂移量，产出 `drift_table.json` 与拟合的仿射参数 Dart 常量文件。**采样独立于"底色+字色搭配"**：底色=棋子矩形边缘环带，字色=内部亮度离群簇；按真值（rank 匹配）逐色聚合。

**Files:**
- Create: `integration_test/experiments/probe_drift_test.dart`
- Create: `lib/services/piece_drift.dart`（先放 `DriftParams` 数据类；Task 2 加 `ColorDrift`）
- Create: `tools/build_drift_table.py`（解析/配对/分桶/拟合，带 `--self-test`）
- Create: `lib/services/piece_drift_params.dart`（Step 4 由 `build_drift_table.py` 生成：实测拟合的仿射常量）

**Interfaces:**
- Produces:
  - `class DriftParams { final double ar, br, ag, bg, ab, bb; }`（每通道线性：`cap = a·true + b`）
  - `lib/services/piece_drift_params.dart` 的 `const kDriftParams = DriftParams(...)`（实测拟合值，Task 1 生成）
  - `tools/build_drift_table.py`：解析 `PCD|` 行 → 与真值配对 → 按色分桶 → `fit_linear`(LS) → 写参数文件/表/摘要；自带 `--self-test`

- [ ] **Step 1: 创建 `DriftParams` 数据类**

创建 `lib/services/piece_drift.dart`：

```dart
/// 颜色漂移模型：拍摄 RGB = 每通道线性 · 真实 RGB + 偏置。
///
///   cap_c = a_c * true_c + b_c   （c ∈ {r,g,b}）
///
/// 物理依据（与 color_classifier.dart 一致）：常亮 torch 对三个通道近似等量加白，
/// 把比值推向 1、通道大小序不变；再加白平衡暖移（通道间斜率不同）。
/// 反漂移 = 求逆后 clamp 到 [0,255]（见 ColorDrift）。
class DriftParams {
  final double ar, br;
  final double ag, bg;
  final double ab, bb;

  const DriftParams({
    required this.ar,
    required this.br,
    required this.ag,
    required this.bg,
    required this.ab,
    required this.bb,
  });
}
```

参数的真实值由 `tools/build_drift_table.py` 从 51 张实测拟合生成到
`lib/services/piece_drift_params.dart`（本任务 Step 3）。

- [ ] **Step 2: 写 Python 拟合器 + 自测（TDD）**

创建 `tools/build_drift_table.py`（本任务先实现 `fit_linear` 与自测，解析/配对在 Step 3 补齐）：

```python
# -*- coding: utf-8 -*-
"""解析 PCD| 行 -> 按真值配对 -> 逐色分桶 -> 拟合仿射漂移参数 -> 生成
lib/services/piece_drift_params.dart、tools/drift_table.json、tools/drift_summary.md。
用法：python tools/build_drift_table.py [--self-test]
"""
import sys, json, statistics

PRIOR = {  # 材料先验（D65）——build_drift_table 顶部按需调整
    'white': (245, 245, 245), 'yellow': (220, 190, 40), 'green': (0, 130, 70),
    'blue': (20, 60, 200), 'red': (190, 30, 30), 'black': (30, 30, 30),
}

def fit_linear(pts):
    """最小二乘 y = a*x + b。pts: list[(x, y)]；空返回 (0,0)。"""
    if not pts:
        return (0.0, 0.0)
    sx = sum(x for x, _ in pts); sy = sum(y for _, y in pts)
    sxx = sum(x * x for x, _ in pts); sxy = sum(x * y for x, y in pts)
    n = len(pts); den = n * sxx - sx * sx
    if abs(den) < 1e-12:
        return (0.0, sy / n)
    a = (n * sxy - sx * sy) / den
    return (a, (sy - a * sx) / n)

def _self_test():
    for (a, b, pts) in [
        (0.6, 120.0, [(20, 0.6*20+120), (60, 0.6*60+120), (100, 0.6*100+120),
                      (140, 0.6*140+120), (180, 0.6*180+120)]),
        (0.5, 100.0, [(30, 0.5*30+100), (70, 0.5*70+100), (150, 0.5*150+100)]),
    ]:
        fa, fb = fit_linear(pts)
        assert abs(fa - a) < 1e-9 and abs(fb - b) < 1e-9, (fa, fb)
    assert fit_linear([]) == (0.0, 0.0)
    print("self-test OK")

if __name__ == '__main__':
    if '--self-test' in sys.argv:
        _self_test()
```

运行 `python tools/build_drift_table.py --self-test`
预期：输出 `self-test OK`（先 0 断言失败 → 补 `fit_linear` → 通过）。

- [ ] **Step 3: 跑设备探针（采样 + 输出 PCD）**

创建 `integration_test/experiments/probe_drift_test.dart`：

```dart
// 注明：探针不内嵌真值——只输出"每颗棋子的 rank + ring/core 簇"，配对交给 host 脚本
// （tools/build_drift_table.py 读取 replay_truth_real.csv）。见 Step 4。
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:junqi_referee/services/ocr_service.dart';
import 'package:junqi_referee/services/piece_locator.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('漂移测量', (WidgetTester tester) async {
    final dir = await getApplicationDocumentsDirectory();
    final inDir = Directory('${dir.path}/replay_in');
    final files = inDir
        .listSync()
        .whereType<File>()
        .where((f) => f.uri.pathSegments.last.startsWith('CAP'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    final ocr = OcrService();
    final locator = PieceLocator(ocr: ocr, log: (_) {});

    for (final f in files) {
      final name = f.uri.pathSegments.last;
      try {
        final located = await locator.locate(f.path);
        if (located.length != 2) continue; // 只测"找对两颗"的照片，避免配对歧义
        for (final p in located) {
          final raw = await _samplePiece(f.path, p.rect);
          if (raw == null) continue;
          // ignore: avoid_print
          print('PCD|$name|rank=${p.rank.label}'
              '|ring=${raw.bgMedR},${raw.bgMedG},${raw.bgMedB}'
              '|core=${raw.txtMedR},${raw.txtMedG},${raw.txtMedB}'
              '|nRing=${raw.nBg}|nCore=${raw.nTxt}');
        }
      } catch (_) {}
    }
  }, timeout: const Timeout(Duration(minutes: 90)));
}

// ——— 采样助理（独立于 color_detector 内部实现，仅用定位 rect 四角）———

class _SampleRow {
  final int bgMedR, bgMedG, bgMedB, txtMedR, txtMedG, txtMedB, nBg, nTxt;
  const _SampleRow(this.bgMedR, this.bgMedG, this.bgMedB,
      this.txtMedR, this.txtMedG, this.txtMedB, this.nBg, this.nTxt);
}

Future<_SampleRow?> _samplePiece(String imagePath, ui.Rect rect) async {
  final bytes = await File(imagePath).readAsBytes();
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null) return null;
  final px = data.buffer.asUint8List();
  final w = frame.image.width, h = frame.image.height;

  final r0 = math.min(rect.left, rect.right).round().clamp(0, w - 1);
  final r1 = math.max(rect.left, rect.right).round().clamp(0, w - 1);
  final c0 = math.min(rect.top, rect.bottom).round().clamp(0, h - 1);
  final c1 = math.max(rect.top, rect.bottom).round().clamp(0, h - 1);
  final cxs = (rect.left + rect.right) / 2, cys = (rect.top + rect.bottom) / 2;

  final bx = <int>[], bgpix = <int>[], core = <int>[], coreB = <int>[];
  for (var y = c0; y <= c1; y++) {
    for (var x = r0; x <= r1; x++) {
      final i = (y * w + x) * 4;
      final r = px[i].toInt(), g = px[i + 1].toInt(), b = px[i + 2].toInt();
      final bright = (r + g + b) ~/ 3;
      final dx = (x - cxs).abs() / ((r1 - r0) + 1), dy = (y - cys).abs() / ((c1 - c0) + 1);
      final inRing = dx > 0.3 || dy > 0.3; // 边缘 30% 环带≈底色（无文字）
      if (inRing && bright < 250) { bgpix.addAll([r, g, b]); bx.add(bright); }
      else { core.add(bright); coreB.addAll([r, g, b]); }
    }
  }
  if (bx.length < 20) return null;
  // 底色样本：边缘环带所有像素的 RGB 中位
  final bgMed = _medianRgb(bgpix);
  // 字色样本：core 里亮度离群（与 bg 亮度差 ≥40 或饱和度更高的簇）中位
  final bgLum = bx.reduce((a, b) => a + b) ~/ bx.length;
  final txtPix = <int>[];
  for (var i = 0; i < core.length; i++) {
    if ((core[i] - bgLum).abs() >= 40) {
      txtPix.addAll([coreB[i * 3], coreB[i * 3 + 1], coreB[i * 3 + 2]]);
    }
  }
  final txtMed = txtPix.length >= 10 ? _medianRgb(txtPix) : (0, 0, 0);
  return _SampleRow(bgMed.$1, bgMed.$2, bgMed.$3, txtMed.$1, txtMed.$2, txtMed.$3,
      bx.length, txtPix.length);
}

(int, int, int) _medianRgb(List<int> rgbs) {
  final r = <int>[], g = <int>[], b = <int>[];
  for (var i = 0; i < rgbs.length; i += 3) { r.add(rgbs[i]); g.add(rgbs[i + 1]); b.add(rgbs[i + 2]); }
  r.sort(); g.sort(); b.sort();
  int mid(List<int> a) => a[(a.length - 1) ~/ 2];
  return (mid(r), mid(g), mid(b));
}
```

- [ ] **Step 4: 跑探针 + host 脚本生成漂移表与参数**

```bash
cd /d D:\junqi_referee
powershell -ExecutionPolicy Bypass -File tools\replay_run.ps1 -Label drift -Test integration_test/experiments/probe_drift_test.dart
python tools\build_drift_table.py --self-test
python tools\build_drift_table.py
```

`build_drift_table.py` 的重点实现（在 Step 2 的 `fit_linear` 基础上补齐）：
- 解析 `C:\Users\Administrator\junqi_phone_pull_20260904\replay\replay_drift.log` 的 `PCD|` 行；
- 读取真实值 `D:\junqi_referee\junqi_refereeimages\replay_truth_real.csv`；**逐张按 rank 配对**：
  - rank 唯一（司令/营长等）→ 直接按 rank 名匹配真值条目；
  - rank 并列（排长×2）→ 用每颗的 **ring 主色相**就近分配到该照片的 2 个真值底色（只用于"这条样本属于哪个颜色"，不参与漂移统计本身）；
  - 无法配对（rank 对不上真值）的照片**整张跳过**；
- 配对后：`ring` → 底色样本、`core` → 字色样本，按 `(part=bg|txt, color)` 分桶；
- 每桶（样本数 ≥5 才采信）输出：样本数、RGB 中位、`R/G`、`B/G`、色相中位、亮度中位、**过曝占比**；
- 用各色类通道中位 `(真实先验, 拍摄)` 做 `fit_linear`，把三通道 a,b 写成 `lib/services/piece_drift_params.dart`：

```dart
// 生成自 tools/build_drift_table.py，勿手改。见 docs/superpowers/specs/2026-10-08-piece-color-generalization-design.md
import 'piece_drift.dart';

const kDriftParams = DriftParams(
  ar: <R_a>, br: <R_b>, ag: <G_a>, bg: <G_b>, ab: <B_a>, bb: <B_b>,
);
```

- 输出 `tools/drift_table.json`、`tools/drift_summary.md`（含"白→黄 / 绿→蓝 是夹断还是暖移"的判读：夹断=某色类样本过曝/夹断占比高；暖移=同亮度下 R/G>1 的比例）。
- 颜色类先验 RGB（D65 材料色）以脚本顶部 `PRIOR` 常量给出：白(245,245,245) 黄(220,190,40) 绿(0,130,70) 蓝(20,60,200) 红(190,30,30) 黑(30,30,30)。

- [ ] **Step 5: 提交**

```bash
git -C "D:\junqi_referee" add lib/services/piece_drift.dart lib/services/piece_drift_params.dart integration_test/experiments/probe_drift_test.dart tools/build_drift_table.py tools/drift_table.json tools/drift_summary.md
git -C "D:\junqi_referee" commit -m "feat: 颜色漂移测量（探针+拟合+参数常量）"
```

---

### Task 2: 反漂移变换（de-drift）纯函数 + 单元测试

把 `DriftParams` 变成可用的逆变换，并把反漂移接入分类器输入。核心是纯函数，可完全单测。

**Files:**
- Modify: `lib/services/piece_drift.dart`
- Modify: `lib/services/color_classifier.dart`
- Test: `test/piece_drift_de_test.dart`（新建）

**Interfaces:**
- Consumes: `DriftParams`、`kDriftParams`（Task 1）
- Produces:
  - `static HSVColor ColorDrift.deDrift(HSVColor src, {DriftParams? params})` —— 反漂移到近似 D65 空间
  - `static bool ColorDrift.isSaturatedOrClipped(HSVColor p)` —— 过曝(v>0.92)/夹断(任一通道=255) 判定

- [ ] **Step 1: 写失败测试**

创建 `test/piece_drift_de_test.dart`：

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/color_classifier.dart';
import 'package:junqi_referee/services/piece_drift.dart';

void main() {
  const p = DriftParams(ar: 0.6, br: 120.0, ag: 0.6, bg: 120.0, ab: 0.6, bb: 120.0);

  HSVColor forward(int r, int g, int b) {
    int f(int v, double a, double bb) => (a * v + bb).round().clamp(0, 255);
    return HSVColor.fromRgb(f(r, p.ar, p.br), f(g, p.ag, p.bg), f(b, p.ab, p.bb));
  }

  group('deDrift', () {
    test('反漂移 = 正漂移的逆（闭环还原）', () {
      expect(ColorDrift.deDrift(forward(20, 20, 20), params: p).r, closeTo(20, 6));
      expect(ColorDrift.deDrift(forward(0, 130, 70), params: p).g, closeTo(130, 8));
    });

    test('真绿经正漂移+反漂移回到绿带（绿→蓝偏移被抵消）', () {
      final back = ColorDrift.deDrift(forward(0, 130, 70), params: p);
      expect(back.h, inInclusiveRange(80, 190), reason: '实际 h=${back.h}');
    });

    test('真白经正漂移+反漂移回中性（高亮、低饱和）', () {
      final back = ColorDrift.deDrift(forward(245, 245, 245), params: p);
      expect(back.v, greaterThan(0.7));
      expect(back.s, lessThan(0.1));
    });
  });

  group('isSaturatedOrClipped', () {
    test('带色相且夹断的像素被标出（疑反光/脏污，不能可靠反漂移）', () {
      expect(ColorDrift.isSaturatedOrClipped(HSVColor.fromRgb(255, 230, 120)), isTrue);
      expect(ColorDrift.isSaturatedOrClipped(HSVColor.fromRgb(255, 250, 200)), isTrue);
    });
    test('中性亮像素不标出（白字/白底必须保留）', () {
      expect(ColorDrift.isSaturatedOrClipped(HSVColor.fromRgb(250, 250, 250)), isFalse);
    });
    test('正常彩色不标出', () {
      expect(ColorDrift.isSaturatedOrClipped(HSVColor.fromRgb(200, 180, 100)), isFalse);
    });
  });
}
```

> 若拟合参数在 Task 1 与上述合成参数方向相反（实际是"拍摄暗于真实"等），反漂移测试以**实际拟合方向**为准——实现者在拿到 `kDriftParams` 后**调整本测试的合成参数为实测量级再跑**；属性断言（绿回绿带、白回中性高亮）不得删。

- [ ] **Step 2: 运行确认失败**

`flutter test test/piece_drift_de_test.dart`
预期：编译失败 `ColorDrift` 不存在。

- [ ] **Step 3: 实现**

在 `lib/services/piece_drift.dart` 追加：

```dart
import 'color_classifier.dart'; // HSVColor

/// 反漂移：把 torch 拍摄的 HSVColor 反推回近似 D65 空间。
///
/// 对每通道求 `true = (cap - b) / a` 后 clamp 到 [0,255]；带色相且夹断的像素由调用方先剔除。
class ColorDrift {
  static HSVColor deDrift(HSVColor src, {DriftParams? params}) {
    final p = params ?? kDriftParams;
    double inv(double cap, double a, double b) {
      if (a.abs() < 1e-9) return 0;
      return (cap - b) / a;
    }

    final r = inv(src.r.toDouble(), p.ar, p.br).clamp(0, 255);
    final g = inv(src.g.toDouble(), p.ag, p.bg).clamp(0, 255);
    final b = inv(src.b.toDouble(), p.ab, p.bb).clamp(0, 255);
    return HSVColor.fromRgb(r.round(), g.round(), b.round());
  }

  /// 需要剔除的像素：**带色相且任一通道夹断为 255**（疑反光/脏污，无法可靠反漂移）。
  /// 中性白（s≈0）即使 v 高也**保留**——白字/白底正是要靠它判">
  static bool isSaturatedOrClipped(HSVColor p) {
    if ((p.r >= 255 || p.g >= 255 || p.b >= 255) && p.s > 0.15) return true;
    return false;
  }
}
```

> `HSVColor` 字段：`r/g/b` 0-255、`h` 0-360、`s`/`v` 0-1（见 `color_classifier.dart:9-56`）。`kDriftParams` 来自 Task 1；实现者须确认 `lib/services/piece_drift_params.dart` 已存在（Task 1 已提交），缺失则报告 BLOCKED 而非用恒等占位糊过去。

- [ ] **Step 4: 跑绿**

`flutter test test/piece_drift_de_test.dart`
预期：PASS（合成参数下）。

- [ ] **Step 5: 提交**

```bash
git -C "D:\junqi_referee" add lib/services/piece_drift.dart lib/services/color_classifier.dart test/piece_drift_de_test.dart
git -C "D:\junqi_referee" commit -m "feat: 颜色反漂移变换（纯函数）"
```

---

### Task 3: 反漂移接入 `color_detector.dart` 采样链

在 `analyzeColor` 的两个采样点（quad 路径与 k-means 兜底路径）把采集的 `HSVColor.fromRgb` 换成"剔过曝/夹断 → `ColorDrift.deDrift`"后的值，再进入 k-means/分离/分类。

**Files:**
- Modify: `lib/services/color_detector.dart`
- Test: `test/color_detector_quad_test.dart`（既有，回归）；新增 `test/color_drift_detector_test.dart`

**Interfaces:**
- Consumes: `ColorDrift.deDrift`, `ColorDrift.isSaturatedOrClipped`, `kDriftParams`
- Produces: 无新接口（`analyzeColor` 签名不变）

- [ ] **Step 1: 写失败测试（反漂移后分类一致性，集成级验证）**

创建 `test/color_drift_detector_test.dart`——用真实色簇做"正向漂移 → 反漂移 → `ColorClassifier.classify`"闭环，断言回到真实色：

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/piece_color.dart';
import 'package:junqi_referee/services/color_classifier.dart';
import 'package:junqi_referee/services/piece_drift.dart';

void main() {
  const p = DriftParams(ar: 0.6, br: 120.0, ag: 0.6, bg: 120.0, ab: 0.6, bb: 120.0);

  HSVColor forward(int r, int g, int b) {
    int f(int v, double a, double bb) => (a * v + bb).round().clamp(0, 255);
    return HSVColor.fromRgb(f(r, p.ar, p.br), f(g, p.ag, p.bg), f(b, p.ab, p.bb));
  }

  test('反漂移后 classify 回到真实色（接入 color_detector 的预期行为）', () {
    final cases = <(int, int, int, PieceColor)>[
      (245, 245, 245, PieceColor.white),
      (220, 190, 40, PieceColor.yellow),
      (0, 130, 70, PieceColor.green),
      (20, 60, 200, PieceColor.blue),
      (190, 30, 30, PieceColor.red),
      (30, 30, 30, PieceColor.black),
    ];
    for (final (r, g, b, want) in cases) {
      final cap = forward(r, g, b);
      if (ColorDrift.isSaturatedOrClipped(cap)) continue; // 反光类样本不在本测试范围
      final back = ColorDrift.deDrift(cap, params: p);
      final winner = ColorClassifier.classify([back]).winner;
      expect(winner, want, reason: '真实($r,$g,$b)→漂移→反漂移后应归 $want，实际 $winner');
    }
  });
}
```

> 说明：真实样本的偏差大、`classify([单个像素])` 只验证颜色归属一致；最终一致性仍以 Task 6 的 51 张 A/B 为准。

- [ ] **Step 2: 实现接入（在"分类命名"收口处，不改采样/分离）**

> **设计修订（2026-10-08，控制端）**：反漂移的本质是修**颜色命名**，不应改动"底/字分离"。
> 先前把反漂移加在采样→k-means 之前，会改变分离 → 既有 `color_bg_text_swap_test.dart`
> 蓝/白互换 6→8 回归。**改法**：只在分类收口 `_classifyColors(...)` 处对输入反漂移，
> 采样与 k-means 分离保持基线不变。这样两条路径统一覆盖，且不回归分离质量。

打开 `lib/services/color_detector.dart`：

1. 顶部引入：`import 'piece_drift.dart';`（相对 `lib/services/` 同目录）。
2. 找到私有的分类包装器 `_classifyColors(List<HSVColor> colors)`（约 `:1142-1146`，它内部调用
   `ColorClassifier.classify`）。把它改为**先剔带色相夹断像素、再反漂移、再分类**：

```dart
  _ColorVoteResult _classifyColors(List<HSVColor> colors) {
    // 反漂移只作用于"颜色命名"，不改动底/字分离（分离在 k-means，用原始像素）。
    final de = <HSVColor>[];
    for (final c in colors) {
      if (ColorDrift.isSaturatedOrClipped(c)) continue; // 带色相且夹断，不可靠反漂移，剔出投票
      de.add(ColorDrift.deDrift(c));
    }
    final r = ColorClassifier.classify(de); // 原实现即调此；保持返回类型转换不变
    return ...; // 保持该包装器原有的 _ColorVoteResult 返回构造
  }
```

> 保持该包装器原有的返回结构与字段（`_ColorVoteResult`）。若它内部还做别的转换，只插入
> "过滤+反漂移"到传给 `ColorClassifier.classify` 的参数上，其余不动。

3. **不要**改动采样循环（quad 路径的 `HSVColor.fromRgb`、`_collectPixelsInRect`/`_kMeansPixelRgb2`）、
   `_isGlare`、`glarePixelCount`、`textHSV`/`bgHSV` 的构建与任何日志字符串。分离与聚类保持基线。

4. 说明：`_classifyColors` 被 quad 路径与 k-means 兜底路径共同调用 → 一处改动覆盖两条路径；
   分类输入已是近似 D65，`ColorClassifier` 原色带阈值语义不变。

- [ ] **Step 3: 回归 + 完成测试**

`flutter test test/color_bg_text_swap_test.dart test/color_detector_quad_test.dart test/color_classifier_test.dart test/color_drift_detector_test.dart && flutter test`
预期：新测试绿；既有全绿——**尤其 `color_bg_text_swap_test.dart` 必须保持基线通过**（分离未改）。
若个别既有颜色测试的命名断言随反漂移变化，逐条核实是"命名变对"还是"误伤"并记录在报告，不得悄悄改断言。

- [ ] **Step 4: 提交**

```bash
git -C "D:\junqi_referee" add lib/services/color_detector.dart test/color_drift_detector_test.dart
git -C "D:\junqi_referee" commit -m "feat: 颜色分类收口处接入反漂移（不改底/字分离）"
```

---

### Task 4: 军衔 OCR 投票（共享 helper + 接入 locate 与 ocr_processor）

把"多裁剪×多通道投票"抽成纯函数 helper，`PieceLocator.locate` 用它确认军衔，`OcrProcessor` 的区域绑定改为调用同一 helper（消除重复实现）。

**Files:**
- Create: `lib/utils/rank_voting.dart`
- Modify: `lib/services/piece_locator.dart`（confirm 循环改为多试次投票）
- Modify: `lib/services/ocr_processor.dart`（区域绑定投票改用 helper）
- Test: `test/rank_voting_test.dart`（新建）

**Interfaces:**
- Produces:
  - `Rank? voteRankFromTexts(Iterable<String> rawTexts)` —— 精确匹配权重 3、含噪权重 1、取分高者；平局取先出现
  - `String bestRawFromTexts(Iterable<String> rawTexts)` —— 返回"得票最多且已确认有效"的那个原始文本（用于 LocatedPiece.rawText）

- [ ] **Step 1: 写失败测试**

创建 `test/rank_voting_test.dart`：

```dart
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/models/rank.dart';
import 'package:junqi_referee/utils/rank_voting.dart';

void main() {
  group('voteRankFromTexts', () {
    test('精确匹配权重更高', () {
      // 3 次试次：1 次精确"营长"，2 次含噪"司长"(=军长)
      final votes = voteRankFromTexts(['营长', '司长', '司长']);
      expect(votes, Rank.battalionCommander,
          reason: '营长精确(weight3) 应胜过 司长×2(weight2×?见语义)');
    });

    test('多试次一致 -> 采纳', () {
      expect(voteRankFromTexts(['司令', '司令', '司令']), Rank.commander);
    });

    test('全是含噪且各不相同 -> 取票数最多者', () {
      expect(voteRankFromTexts(['营', '营', '排']), Rank.platoonCommander); // 营=营长 keyword
    });

    test('空/全无效 -> unknown', () {
      expect(voteRankFromTexts([]), Rank.unknown);
      expect(voteRankFromTexts(['', 'xx']), Rank.unknown);
    });
  });
}
```

> 语义以 `ocr_processor.dart:408-420` 为准：对每个试次里每个 candidate 文本，`cleaned = filterToKnownChars`，`rk = fromText`（非 unknown 才投票）；`cleaned == rk.label` 记 3 分，否则记 1 分。若实现后语义与此说明不一致，以"精确>含噪、票多>票少"的直觉为准并在报告注明。

- [ ] **Step 2: 运行确认失败**

`flutter test test/rank_voting_test.dart`
预期：编译失败 `rank_voting.dart` 不存在。

- [ ] **Step 3: 实现 helper**

创建 `lib/utils/rank_voting.dart`：

```dart
import '../models/rank.dart';
import 'char_knowledge.dart';
import 'rank_mapping.dart';

/// 从多次 OCR 试次的候选文本中投票出一个军衔（与 ocr_processor 区域绑定同口径）。
Rank voteRankFromTexts(Iterable<String> rawTexts) {
  final score = <Rank, int>{};
  for (final raw in rawTexts) {
    final cleaned = CharDeduction.filterToKnownChars(raw);
    if (cleaned.isEmpty) continue;
    if (!CharDeduction.isValidTextForAnyRank(cleaned)) continue;
    final rk = RankMapping.fromText(cleaned);
    if (rk == Rank.unknown) continue;
    score[rk] = (score[rk] ?? 0) + (cleaned == rk.label ? 3 : 1);
  }
  Rank? best;
  var bestScore = 0;
  for (final e in score.entries) {
    if (e.value > bestScore) { bestScore = e.value; best = e.key; }
  }
  return best ?? Rank.unknown;
}

/// 返回"投票胜出军衔"对应的最优原始文本（供 LocatedPiece.rawText 使用）。
String bestRawFromTexts(Iterable<String> rawTexts, Rank winner) {
  final preferExact = rawTexts
      .where((t) => CharDeduction.filterToKnownChars(t) == winner.label)
      .toList();
  return (preferExact.isEmpty ? rawTexts : preferExact).first;
}
```

- [ ] **Step 4: 接入 `PieceLocator.locate` 的 confirm 循环**

把 `piece_locator.dart:467-498` 的 confirm 循环改为：对每个候选 `r` 跑 3 试次（full/s15/s25，shrinkRatio 0/0.15/0.25），把每次 `processImageRegion` 的文本全部丢给 `voteRankFromTexts`；投票胜出且 `bestRawFromTexts(...)` 有效时，以胜出 rank + 最优 rawText 构造 `LocatedPiece`：

```dart
// 每候选：3 试次 OCR，投票
final trials = [0.0, 0.15, 0.25];
final rawTexts = <String>[];
for (final sh in trials) {
  List<RecognizedText> out;
  try {
    out = await _ocr.processImageRegion(imagePath, scan, shrinkRatio: sh);
  } catch (_) {
    continue;
  }
  for (final o in out) {
    if (hasValidRank(o.text)) rawTexts.add(o.text);
  }
}
final rk = voteRankFromTexts(rawTexts);
if (rk == Rank.unknown) continue;
confirmed.add(LocatedPiece(
    rect: _rectScaled(r, back),
    rawText: bestRawFromTexts(rawTexts, rk),
    rank: rk));
```

顶部加 `import '../utils/rank_voting.dart';`。`hasValidRank` 保留（与生产三重门一致）。

- [ ] **Step 5: 让 `OcrProcessor` 区域绑定复用 helper**

在 `ocr_processor.dart` 区域绑定投票处（`:405-420` 左右），把 `rankVotes/rankScore` 手工投票替换为 `voteRankFromTexts(allTrialTexts)`（把 3 试次收集到的文本合成一个列表），`votedRank` = helper 返回值，并保留原日志的输出内容。

- [ ] **Step 6: 回归 + 跑 A/B 验 6 张军衔**

```bash
cd /d D:\junqi_referee
flutter test
flutter analyze lib/services/piece_locator.dart lib/utils/rank_voting.dart lib/services/ocr_processor.dart
powershell -ExecutionPolicy Bypass -File tools\replay_run.ps1 -Label locator2b -Test integration_test/experiments/replay_locator_test.dart
powershell -ExecutionPolicy Bypass -File tools\replay_verify.ps1 -Replay "C:\Users\Administrator\junqi_phone_pull_20260904\replay\replay_locator2b.txt" -Label locator2b -Truth "D:\junqi_referee\junqi_refereeimages\replay_truth_real.csv"
```

报告：军衔错 6 张是否清零；若个别仍错，把该 photo 的三试次 rawTexts 记录在报告里（不特判军衔）。

- [ ] **Step 7: 提交**

```bash
git -C "D:\junqi_referee" add lib/utils/rank_voting.dart test/rank_voting_test.dart lib/services/piece_locator.dart lib/services/ocr_processor.dart
git -C "D:\junqi_referee" commit -m "feat: 军衔 OCR 多裁试试次投票（locate 与 ocr_processor 复用）"
```

---

### Task 5: 少子定向修复（CAP8283183200780695640，480 档 n=0）

**Files:**
- Modify: `lib/services/piece_locator.dart`（按诊断定点修）
- Test: `test/piece_locator_ocr_test.dart` 或新增聚焦用例

- [ ] **Step 1: 诊断（只读数据）**

证据（已存在）：
- `replay_locdiag.log:1516`：`CAP8283 … lines=53|picked=40|cand=2018|score=516|suppress=19|top=12|confirmed=1|pair=N` → 只确认了 1 颗（`confirmed=1`），于是 `pair=N`、兜底 `_topNonOverlapping([单颗])` 只能返回 1。
- `replay_locside.log`：同图 480/960/1280 档 `pieces=0`，640/720 `pieces=1`，0/1600 `pieces=2` → **分辨率敏感的几何召回**。

在 480 档再加一次定向探针（临时，打印该图的 `LOCDIAG|`/`LOC|`），确认 480 档 `confirmed` 是 0 还是 1、`top` 候选 OCR 各读成什么。

- [ ] **Step 2: 写失败测试（先钉住"该图在 480 档应能确认 ≥2 颗"）**

> 该断言跑设备（`probe_locator_test.dart` 的 `side=480` 行）。在 `replay_locside.log` 期望建立后，写一个 host 侧断言脚本 `tools/assert_locside.py`：解析 `replay_locside.log`，断言 `CAP8283183200780695640.jpg|side=480|pieces=2`。先运行让它在当前日志上 FAIL（当前是 0）。

- [ ] **Step 3: 定点修（按诊断结果从下列选最小改法）**

候选（按证据选一或组合，**以数据为准**）：
- 若 `confirmed` 少因 OCR 读不出 → Task 4 投票通常已救回；确认 480 档已恢复则本步跳过。
- 若候选几何分低 → 调整 `score` 门（`locate` 内 `>=0.35` 的 local 常量改为来自 `kPieceScoreGate`，并调低/分级），或 `take(12)` 放宽到 16。
- 若边长过滤误伤 → 核对 `minSidePx = w*0.04` 对该图是否排除；必要时按"长边更小值"分类。

**任何改动不得引入颜色/军衔先验**；改动需有该图证据支撑并在报告写明。

- [ ] **Step 4: 回归 + 设备确认**

```bash
cd /d D:\junqi_referee
flutter test
powershell -ExecutionPolicy Bypass -File tools\replay_run.ps1 -Label locside -Test integration_test/experiments/probe_locator_test.dart
python tools\assert_locside.py   # 期望 CAP8283 side=480 pieces=2
```

- [ ] **Step 5: 提交**

```bash
git -C "D:\junqi_referee" add lib/services/piece_locator.dart tools/assert_locside.py
git -C "D:\junqi_referee" commit -m "fix: 少子 CAP8283 在 480 档恢复两颗"
```

---

### Task 6: 51 张全量验收 + 回填 + 收尾

**Files:**
- Modify: `docs/superpowers/specs/2026-10-08-piece-color-generalization-design.md`（或诊断 spec §6.6，追加实测结论）
- 无生产代码改动（除非 A/B 暴露新问题）

- [ ] **Step 1: 全量 A/B + 留出**

```bash
cd /d D:\junqi_referee
powershell -ExecutionPolicy Bypass -File tools\replay_run.ps1 -Label locator2b -Test integration_test/experiments/replay_locator_test.dart
powershell -ExecutionPolicy Bypass -File tools\replay_verify.ps1 -Replay "C:\Users\Administrator\junqi_phone_pull_20260904\replay\replay_locator2b.txt" -Label locator2b -Truth "D:\junqi_referee\junqi_refereeimages\replay_truth_real.csv"
powershell -ExecutionPolicy Bypass -File tools\verify_locator_holdout.ps1 -Replay "C:\Users\Administrator\junqi_phone_pull_20260904\replay\replay_locator2b.txt"
```

期望：`PASS=51/51`、少子 0、过检 0；留出四组 PASS 均 >0（尤其 `blue+yellow` 不再是 0）。
若未达：对新暴露的失败样本做一次"逐张诊断→定点修"（本计划只允许再最多 2 轮，超出则如实停在上位前状态并报告）。

- [ ] **Step 2: 回归**

`flutter test` 全绿；`flutter analyze` 改动文件 0 error。

- [ ] **Step 3: 回填 spec**

在 `docs/superpowers/specs/2026-10-08-piece-color-generalization-design.md`（或诊断 spec）追加 6.6：
表格照抄本轮实测（PASS/少子/过检/仅颜色错/军衔错/上限 + 留出四组），附 `drift_table.json` 摘要与"白→黄/绿→蓝 判定"结论；如实写明仍失败项（无则写"已达 51/51"）。

- [ ] **Step 4: 提交**

```bash
git -C "D:\junqi_referee" add docs/superpowers/specs/2026-10-08-piece-color-generalization-design.md
git -C "D:\junqi_referee" commit -m "feat: 颜色通用化与 51/51 实测结论"
```

---

## 交付判据（本计划完成时）

1. `flutter test` 全绿；`flutter analyze` 改动文件 0 error。
2. 定位器 A/B `PASS=51/51`、少子 0、过检 0；留出四组配色 PASS 均 >0。
3. 漂移模型（`piece_drift.dart` + `piece_drift_params.dart` + `drift_table.json`）与 OCR 投票 helper（`rank_voting.dart`）实现并单测。
4. 结论回填 spec；若未达 51/51，如实报告停在何状态、还差哪几张、可能原因。
5. 未引入任何绝对颜色/尺寸/军衔先验硬编码（参数一律来自漂移表/相对量）。

## 明确不在本计划内

- 任意色扩展（B 阶段：色卡标定）——本计划只建模型与接口，不实际拍色卡。
- 通用色恒常/整图白平衡、神经网络分类、重写定位器/检测器。
- 生产默认识别路径上未经验证的开关改动（`debugUsePieceLocator` 维持现状）。