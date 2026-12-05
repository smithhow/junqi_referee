# 识别鲁棒性 + 可移植准确率闸门 实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 为现行主链路（WallPieceLocator + 单棋子独立 OCR + 2 可信门禁）建立可 CI 运行的准确率闸门，并加固审计2 中三条真问题：C6 过度分割假平局、C2 单棋子平移回退、C8 投票不加权置信度。

**Architecture:** 先建"仓库相对路径 + 提交进 git 的小样本真值集"，把离线准确率测试从旧 `edgeRegions` 迁到现行 `WallPieceLocator + trustedTightQuad` 主链路（颜色/几何可主机测，军衔 OCR 仍走设备回放）；再对 `WallPieceLocator._solve` 增加"两枚其实是一枚的两半"的几何复核；提高平移回退门槛；最后给 `voteRankFromTexts` 增加按 confidence/收缩比加权的重载并接入。

**Tech Stack:** Dart / Flutter、flutter_test、`dart:ui`(instantiateImageCodec)、google_mlkit_text_recognition（仅设备）、自研 CV（`wall_piece_locator.dart`/`color_detector.dart`）。

## Global Constraints

- 不新增第三方依赖（保持 `pubspec.yaml` 依赖不变）。
- 每个改动先写**会失败的测试**再看它失败（TDD），实现后必须通过；一次一个变量。
- **不得回归**：`test/wall_piece_locator_test.dart` 的 CAP51 51/51、REAL18 18/18；真机 CAP 51/51、REAL 18/18；`test/color_white_red_test.dart`、`test/pair_regions_test.dart` 全绿。
- **不得**删除 `rank_mapping.dart` 的单字/乱码模糊键（真机 garble 容错依赖它，如"旅阅"→"旅"→旅长）。
- **不得**把 `selectRegionPair` 的 `gap≥10` 约束加回 `piece_locator.dart` 的 wall 直通路径（与定位器 `gap≤45` 冲突，会误杀有效对）。
- 测试数据一律走**仓库相对路径**（`test/fixtures/...`，相对 `Directory.current`），禁止再写 `D:\...` 绝对路径。
- 提交信息用仓库既有风格（`feat/fix/perf/test(scope): ...`）。

---

## Phase 1 — 可移植准确率闸门（覆盖现行主链路）

### Task 1.1: 建立仓库相对 fixture 目录 + 解析器

**Files:**
- Create: `test/fixtures/recognition/`（放置小样本真值图 + `truth.csv`）
- Create: `test/fixtures/fixture_paths.dart`
- Test: `test/fixture_paths_test.dart`

**Interfaces:**
- Produces: `String fixturesRecognitionDir()` → 返回 `test/fixtures/recognition` 的绝对路径（基于 `Directory.current`，flutter test 的 cwd 即包根）。
- Produces: `List<FixtureCase> loadRecognitionTruth(String dir)`，`FixtureCase{ String file; List<(String rank,String bg,String text)> pieces; }`。

- [ ] **Step 1: 写失败测试**

```dart
// test/fixture_paths_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'fixtures/fixture_paths.dart' as fp;
void main() {
  test('fixtures dir exists and has truth', () {
    final dir = fp.fixturesRecognitionDir();
    expect(dir, isNotEmpty);
    final cases = fp.loadRecognitionTruth(dir);
    expect(cases.length, greaterThanOrEqualTo(6));
    for (final c in cases) {
      expect(c.pieces.length, 2);
    }
  });
}
```

- [ ] **Step 2: 运行确认失败**

Run: `flutter test test/fixture_paths_test.dart`
Expected: FAIL（`fixture_paths.dart` 尚不存在 / 编译错误）。

- [ ] **Step 3: 实现解析器**

```dart
// test/fixtures/fixture_paths.dart
import 'dart:io';

String fixturesRecognitionDir() {
  // flutter test 的 cwd = 包根
  return File('test/fixtures/recognition/truth.csv').parent.path;
}

class FixtureCase {
  final String file;
  final List<(String, String, String)> pieces; // (rank,bg,text)
  FixtureCase(this.file, this.pieces);
}

List<FixtureCase> loadRecognitionTruth(String dir) {
  final f = File('$dir/truth.csv');
  if (!f.existsSync()) return const [];
  final out = <FixtureCase>[];
  for (final line in f.readAsLinesSync().skip(1)) {
    if (line.trim().isEmpty) continue;
    // 格式: file,rankA,bgA,textA,rankB,bgB,textB
    final c = line.split(',');
    if (c.length < 7) continue;
    out.add(FixtureCase(c[0].trim(), [
      (c[1].trim(), c[2].trim(), c[3].trim()),
      (c[4].trim(), c[5].trim(), c[6].trim()),
    ]));
  }
  return out;
}
```

- [ ] **Step 4: 创建 fixture 子集（一次性，提交进 git）**

从 `junqi_refereeimages` 选 8 张 CAP + 6 张 REAL 代表样本（含白底红字 144537/144559、黄底绿字 144436、蓝底等），拷入 `test/fixtures/recognition/`，并手写 `truth.csv`（列：`file,rankA,bgA,textA,rankB,bgB,textB`，黄底子字色用 `green`）。

```powershell
# 在仓库根执行（示例选取，实际按 CAP/REAL 清单挑选后逐个 copy）
New-Item -ItemType Directory -Force -Path test/fixtures/recognition | Out-Null
# Copy-Item "<某CAP>.jpg" test/fixtures/recognition/
# Copy-Item "junqi_refereeimages\real_20261102\20261102_144537_107_photo0.jpg" test/fixtures/recognition/
# ... 共 14 张
```
写入 `test/fixtures/recognition/truth.csv`（14 行 + 表头）。确认 `test/fixtures` **不在** `.gitignore`（`junqi_refereeimages` 被忽略，但 `test/fixtures` 不被忽略）。

- [ ] **Step 5: 运行确认通过**

Run: `flutter test test/fixture_paths_test.dart`
Expected: PASS。

- [ ] **Step 6: Commit**

```bash
git add test/fixtures/fixture_paths.dart test/fixtures/recognition/ test/fixture_paths_test.dart
git commit -m "test(fixtures): repo-relative recognition truth subset for CI-runnable gate"
```

### Task 1.2: 现行主链路离线闸门（WallLocator + trustedTightQuad 颜色）

**Files:**
- Create: `test/mainpath_accuracy_test.dart`
- Consumes: `WallPieceLocator.locate`、`ColorDetector().analyzeColor(..., trustedTightQuad:true)`、`fixturesRecognitionDir()`、`loadRecognitionTruth()`。

**Interfaces:**
- Consumes: Task 1.1 的 `fixturesRecognitionDir()` / `loadRecognitionTruth()`。
- Produces: 一个 `flutter test` 可跑、无本地绝对路径依赖、断言"几何两块命中 + 底色正确率 ≥ 阈值"的闸门。

- [ ] **Step 1: 写失败测试**

```dart
// test/mainpath_accuracy_test.dart
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/wall_piece_locator.dart';
import 'package:junqi_referee/services/color_detector.dart';
import 'fixtures/fixture_paths.dart' as fp;

Future<(Uint8List, int, int, double)> _dec(String path) async {
  final bytes = await File(path).readAsBytes();
  final f0 = await (await ui.instantiateImageCodec(bytes)).getNextFrame();
  final ow = f0.image.width, oh = f0.image.height;
  const target = 480;
  final k = target / (ow > oh ? ow : oh);
  final w = (ow * k).round(), h = (oh * k).round();
  final fr = await (await ui.instantiateImageCodec(bytes, targetWidth: w, targetHeight: h)).getNextFrame();
  final bd = await fr.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (bd!.buffer.asUint8List(), w, h, ow / w);
}

void main() {
  test('主链路: 两块命中 + 底色正确率闸门', () async {
    final dir = fp.fixturesRecognitionDir();
    final cases = fp.loadRecognitionTruth(dir);
    final det = ColorDetector()..saveDebugImages = false;
    var twoHit = 0, bgOk = 0, total = 0;
    for (final c in cases) {
      final path = '$dir/${c.file}';
      if (!File(path).existsSync()) continue;
      total++;
      final (rgba, w, h, back) = await _dec(path);
      final boxes = WallPieceLocator.locate(rgba, w, h);
      if (boxes.length == 2) twoHit++;
      final gotBg = <String>{};
      for (final b in boxes) {
        final q = [for (final p in b.rect) ui.Offset(p.$1 * back, p.$2 * back)];
        var x0=q[0].dx,x1=q[0].dx,y0=q[0].dy,y1=q[0].dy;
        for (final p in q){ if(p.dx<x0)x0=p.dx; if(p.dx>x1)x1=p.dx; if(p.dy<y0)y0=p.dy; if(p.dy>y1)y1=p.dy; }
        final a = await det.analyzeColor(path, ui.Rect.fromLTRB(x0,y0,x1,y1), cornerPoints: q, trustedTightQuad: true);
        gotBg.add(a.bgColor.name);
      }
      // 两块底色集合 == 真值底色集合（顺序无关）
      final wantBg = {c.pieces[0].$2, c.pieces[1].$2};
      if (gotBg.length == 2 && gotBg.containsAll(wantBg) && wantBg.containsAll(gotBg)) bgOk++;
    }
    expect(total, greaterThanOrEqualTo(6));
    expect(twoHit / total, greaterThanOrEqualTo(0.9));   // 几何闸门
    expect(bgOk / total, greaterThanOrEqualTo(0.8));     // 底色闸门
  }, timeout: const Timeout(Duration(minutes: 10)));
}
```

- [ ] **Step 2: 运行确认失败/基线**

Run: `flutter test test/mainpath_accuracy_test.dart`
Expected: 若 fixture 齐全应接近通过；若某阈值定太高会 FAIL（据此校准阈值到真实基线，阈值取"当前实测值略低"作为回归防线，例如当前 14/14 则设 ≥0.9/≥0.8）。

- [ ] **Step 3: 校准阈值并提交**

把阈值定为"当前主链路实测 − 一个小裕度"（防回归而非追高）。

```bash
git add test/mainpath_accuracy_test.dart
git commit -m "test(gate): CI-runnable main-path (WallLocator+trustedTightQuad) accuracy gate"
```

### Task 1.3: 去硬编码 `wall_piece_locator_test.dart` 的绝对路径

**Files:**
- Modify: `test/wall_piece_locator_test.dart:32-35`

- [ ] **Step 1: 改为优先用 fixture 子集、可选全量**

把 `Directory(r'D:\junqi_referee\junqi_refereeimages')` 改为：默认读 `test/fixtures/recognition`（CI 可跑）；若环境变量 `JUNQI_FULL_IMAGES` 指向全量目录则用全量（本机深度验证）。断言 `capOk == caps.length`（子集全命中）。

- [ ] **Step 2: 运行**

Run: `flutter test test/wall_piece_locator_test.dart`
Expected: PASS（子集全 n=2）。

- [ ] **Step 3: Commit**

```bash
git add test/wall_piece_locator_test.dart
git commit -m "test(wall_locator): drop absolute paths; use fixtures subset with optional full set"
```

---

## Phase 2 — C6：过度分割→假平局 防护

### Task 2.1: 复现"一枚被笔画切成两半"→ 定位器误出 2 框

**Files:**
- Test: `test/wall_overseg_test.dart`
- Modify: `lib/services/wall_piece_locator.dart`（`_solve` 内新增复核）

**Interfaces:**
- Produces: 合成一张 RGBA（480 帧）：一个棋子大小的闭合矩形轮廓（高梯度边），内部一条竖直高梯度"接缝"把非墙面分成左右两半；`WallPieceLocator.locate` 应返回 **≤1**（不应把这半当两枚配对）。

- [ ] **Step 1: 写失败测试**

```dart
// test/wall_overseg_test.dart
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/services/wall_piece_locator.dart';

// 构造：中心一块 piece，外圈是"墙"(高梯度)，内部一条竖线把它分成左右两半。
(Uint8List, int, int) _syntheticSplitPiece() {
  const w = 480, h = 480;
  final rgba = Uint8List(w * h * 4);
  void setPx(int x, int y, int v) {
    final i = (y * w + x) * 4;
    rgba[i] = v; rgba[i+1] = v; rgba[i+2] = v; rgba[i+3] = 255;
  }
  // 背景灰 128
  for (var y = 0; y < h; y++) for (var x = 0; x < w; x++) setPx(x, y, 128);
  // piece 面：亮 220，区域 x[180..300], y[150..330]（约 120x180，单枚尺寸）
  for (var y = 150; y <= 330; y++) for (var x = 180; x <= 300; x++) setPx(x, y, 220);
  // 轮廓"墙"：边缘一圈画黑 0（形成闭合高梯度边）
  for (var x = 180; x <= 300; x++) { setPx(x, 150, 0); setPx(x, 330, 0); }
  for (var y = 150; y <= 330; y++) { setPx(180, y, 0); setPx(300, y, 0); }
  // 内部竖直接缝（笔画）：x=240 一列黑，把面切成左右两半
  for (var y = 150; y <= 330; y++) setPx(240, y, 0);
  return (rgba, w, h);
}

void main() {
  test('一枚被竖缝切成两半不应被当作两枚配对', () {
    final (rgba, w, h) = _syntheticSplitPiece();
    final boxes = WallPieceLocator.locate(rgba, w, h);
    // 期望：不把两半当两枚（返回 0 或 1，绝不能是"恰好2枚"）
    expect(boxes.length, isNot(2),
        reason: '两半被误配成两枚 -> 假平局风险');
  });
}
```

- [ ] **Step 2: 运行确认失败**

Run: `flutter test test/wall_overseg_test.dart`
Expected: FAIL（当前 `boxes.length == 2`，两半被配对）。

- [ ] **Step 3: 实现 `_solve` 复核（拒绝"两半=一枚"）**

在 `wall_piece_locator.dart` `_solve` 的 independent-pair 循环里，`gap` 检查之后、`return [a,b]` 之前插入：

```dart
        // C6 复核：两枚若拼成"单枚长宽比"的矩形且密铺之，则其实是一枚被切成两半。
        final unionPts = <(double, double)>[...a.rect, ...b.rect];
        final uRect = _minAreaRect(_convexHull(unionPts));
        final uLens = _sideLens(uRect);
        final uLong = uLens.reduce(math.max), uShort = uLens.reduce(math.min);
        final uAspect = uShort <= 0 ? 999.0 : uLong / uShort;
        final uArea = uLong * uShort;
        final fillFrac = uArea <= 0 ? 0.0
            : (a.longSide * a.shortSide + b.longSide * b.shortSide) / uArea;
        // 真两枚并排 -> 拼合长宽比 ~0.7 或 ~2.8；一枚切两半 -> ~1.1..1.9 且密铺
        if (uAspect >= 1.1 && uAspect <= 1.9 && fillFrac >= 0.75) continue;
```

- [ ] **Step 4: 运行确认通过 + 无回归**

Run: `flutter test test/wall_overseg_test.dart test/wall_piece_locator_test.dart test/mainpath_accuracy_test.dart`
Expected: 全部 PASS（overseg 现在返回 ≤1；CAP/REAL 与主链路闸门不降）。

- [ ] **Step 5: Commit**

```bash
git add lib/services/wall_piece_locator.dart test/wall_overseg_test.dart
git commit -m "fix(wall_locator): reject pairing two halves of one piece (C6 false-tie guard)"
```

### Task 2.2: 门禁纵深——两 trusted 框高重叠视为非两枚

**Files:**
- Modify: `lib/services/piece_locator.dart`（`hasTwoTrustedPieces` 或直通确认处）
- Test: `test/piece_locator_overlap_gate_test.dart`

- [ ] **Step 1: 写失败测试**（构造两个高度重叠的 trusted quad，断言 `hasTwoTrustedPieces` 为 false）

```dart
// 断言：当两枚 tightTrusted 框 IoU > 0.5（近乎同一枚）时，不算"两颗"。
```

- [ ] **Step 2: 运行确认失败** → Expected FAIL（当前只数 `tightTrusted==true` 个数）。

- [ ] **Step 3: 实现**：`hasTwoTrustedPieces` 里，取两个 trusted 框的 bbox，若 IoU>0.5 视为同一枚 → 返回 false。（放在 `piece_locator.dart` 静态方法内。）

- [ ] **Step 4: 运行通过 + 回归**：`flutter test test/piece_locator_overlap_gate_test.dart test/wall_piece_locator_test.dart`，PASS。

- [ ] **Step 5: Commit**：`git commit -m "fix(locator): two heavily-overlapping trusted boxes are not two pieces"`

---

## Phase 3 — C2：单棋子平移回退加固

### Task 3.1: 提高平移回退门槛并复核第2枚有效性

**Files:**
- Modify: `lib/services/wall_piece_locator.dart:38`（`translateMinCov`）、`_solve` 平移分支
- Test: `test/wall_translate_guard_test.dart`

- [ ] **Step 1: 写失败测试**：合成"只有 1 枚真棋子 + 周边一些高梯度噪声"，断言 `locate` 不凭空造出第 2 枚（返回 1，而非 2）。

```dart
// 单枚闭合 piece + 远处几段孤立高梯度线（噪声），期望不被平移配成 2 枚。
```

- [ ] **Step 2: 运行确认失败** → 若当前 `translateMinCov=0.5` 能被噪声凑出第2枚 → FAIL（返回2）。若本就返回1，则把噪声调强到能骗过 0.5，使其 FAIL。

- [ ] **Step 3: 实现**：`translateMinCov` 0.5→0.7；并在平移分支要求第2枚 `bestRect` 与 `f.rect` **不重叠**（union 面积 ≈ 2×单枚，即 `uAspect` 落在 0.7 或 2.8 区间，与 Task 2.1 同一复核复用）。

- [ ] **Step 4: 运行通过 + 回归**：`flutter test test/wall_translate_guard_test.dart test/wall_overseg_test.dart test/wall_piece_locator_test.dart test/mainpath_accuracy_test.dart`，PASS。

- [ ] **Step 5: Commit**：`git commit -m "fix(wall_locator): harden single-piece translate fallback (raise cov gate, reject overlapping second)"`

---

## Phase 4 — C8：加权投票（confidence + 收缩比）

### Task 4.1: 新增加权投票重载并接入

**Files:**
- Modify: `lib/utils/rank_voting.dart`（新增 `voteRankFromCandidates`，保留 `voteRankFromTexts` 委托）
- Modify: `lib/services/piece_locator.dart`（`_confirmRect` 收集带 confidence/收缩比的候选）
- Test: `test/rank_voting_weighted_test.dart`

**Interfaces:**
- Produces: `Rank voteRankFromCandidates(List<RankVote> votes)`，`RankVote{ String text; double confidence; double shrinkRatio; }`。权重：`exact(cleaned==label ?3:1) × (0.5+0.5*confidence) × (1.0 - 0.5*shrinkRatio)`，取分高者、平局取先出现。

- [ ] **Step 1: 写失败测试**

```dart
// test/rank_voting_weighted_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:junqi_referee/utils/rank_voting.dart';
void main() {
  test('高置信 exact 压过低置信噪声', () {
    final votes = [
      RankVote('营长', confidence: 0.9, shrinkRatio: 0.0),
      RankVote('营长', confidence: 0.9, shrinkRatio: 0.0),
      RankVote('连长', confidence: 0.2, shrinkRatio: 0.25),
    ];
    expect(voteRankFromCandidates(votes).name, 'battalionCommander');
  });
}
```

- [ ] **Step 2: 运行确认失败** → Expected FAIL（`RankVote`/`voteRankFromCandidates` 未定义）。

- [ ] **Step 3: 实现** `rank_voting.dart`：

```dart
class RankVote {
  final String text; final double confidence; final double shrinkRatio;
  const RankVote(this.text, {this.confidence = 1.0, this.shrinkRatio = 0.0});
}

Rank voteRankFromCandidates(List<RankVote> votes) {
  final score = <Rank, double>{};
  for (final v in votes) {
    final cleaned = CharDeduction.filterToKnownChars(v.text);
    if (cleaned.isEmpty || !CharDeduction.isValidTextForAnyRank(cleaned)) continue;
    final rk = RankMapping.fromText(cleaned);
    if (rk == Rank.unknown) continue;
    final base = cleaned == rk.label ? 3.0 : 1.0;
    final w = base * (0.5 + 0.5 * v.confidence) * (1.0 - 0.5 * v.shrinkRatio);
    score[rk] = (score[rk] ?? 0) + w;
  }
  Rank? best; var bestS = 0.0;
  for (final e in score.entries) { if (e.value > bestS) { bestS = e.value; best = e.key; } }
  return best ?? Rank.unknown;
}

// 旧签名保留：委托给加权版（confidence=1,shrink=0）
Rank voteRankFromTexts(Iterable<String> rawTexts) => voteRankFromCandidates(
    [for (final t in rawTexts) RankVote(t)]);
```

- [ ] **Step 4: 接入 `_confirmRect`**：把 `collect()` 从只存 `rawTexts` 改为同时记录每个候选的 `RecognizedText.confidence` 与本次 `shrinkRatio`，最终用 `voteRankFromCandidates` 定 `rk`。（`processPolygonRegion/processQuadRegion/processImageRegion` 返回的 `RecognizedText` 带 confidence；收缩比在调用处已知。）

- [ ] **Step 5: 运行通过 + 回归**：`flutter test test/rank_voting_weighted_test.dart test/pair_regions_test.dart test/color_white_red_test.dart`，PASS。

- [ ] **Step 6: 真机复验**：`tools/replay_run.ps1`（或本会话用的 install+inject+`flutter test replay_locator_proc_test/replay_real_proc_test`）跑 CAP 与 REAL，确认仍 51/51、18/18。

- [ ] **Step 7: Commit**：`git commit -m "perf(recognize): confidence/shrink-weighted rank voting (C8)"`

---

## 验收总清单

- [ ] `flutter test`（主机）全绿：`fixture_paths_test`、`mainpath_accuracy_test`、`wall_piece_locator_test`、`wall_overseg_test`、`wall_translate_guard_test`、`piece_locator_overlap_gate_test`、`rank_voting_weighted_test`、`color_white_red_test`、`pair_regions_test`。
- [ ] 真机：CAP 51/51、REAL 18/18 保持；实时叫杀仍"多数 2 张、全对"。
- [ ] 无 `D:\` 绝对路径残留在测试里（`grep -R "D:\\\\" test`）。
- [ ] 未删除单字模糊键；未给 wall 直通加 `gap≥10`。

## Self-Review 备注
- C6 复核（Task 2.1/2.2）与 C2（Task 3.1）共用"拼合长宽比"判据，注意签名一致（`_minAreaRect/_convexHull/_sideLens` 均为 `wall_piece_locator.dart` 私有静态）。
- 闸门阈值（Task 1.2）以"当前实测 − 裕度"为准，先跑基线再定，勿拍脑袋 0.9/0.8 卡死；本计划给的 0.9/0.8 是占位，Step 2 需据实校准。
- OCR 军衔准确率无法主机测（ML Kit 仅设备），故主机闸门覆盖"几何+颜色"，军衔仍靠真机回放；这已在 Phase 4 Step 6 显式要求设备复验。
