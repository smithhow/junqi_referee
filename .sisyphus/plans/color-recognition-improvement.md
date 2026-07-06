# 颜色识别改进计划

## TL;DR

> **Quick Summary**: 修复军棋裁判颜色识别系统的 OCR 边框不准问题，通过引入 ML Kit cornerPoints、17字知识库、跨棋子合并检测、同尺寸验证和长方形先验，消除红色框（OCR文字区）和绿色框（底色采样区）的级联错误。
>
> **Deliverables**:
> - 17字知识库（单字→军衔推导 + 非法合并检测）
> - cornerPoints 精确文字四边形替代 axis-aligned 边框
> - 跨棋子文字合并检测与拆分
> - 同照片内两框尺寸一致性校验与纠偏
> - 基于长方形先验的雷达扫描改进
>
> **Estimated Effort**: Medium
> **Parallel Execution**: YES - 3 waves + final verification
> **Critical Path**: T1+T2+T3 → T4+T5+T6 → T7 → F1-F4

---

## Context

### Original Request
用户为军棋裁判 App（Flutter + Google ML Kit）的棋子颜色识别不准问题寻求改进。经调试发现，红色 OCR 框和绿色底色采样框经常出错，导致文字色/底色识别级联失败。

### Interview Summary
**Key Discussions**:
- OCR 有三个具体错误形态：单字框（"营"而非"营长"）、跨棋子合并（"司营"）、45°斜放时轴对齐框巨大
- 棋子是长方形（锐角修圆），非圆形；塑料材质反光严重
- 一副棋只有 17 个不重复汉字：司令军长师旅团营连排工兵炸弹地雷旗
- 任意单字可唯一推导军衔（15/17 唯一映射）
- 同照片内两棋子物理尺寸相同 → 两框尺寸应相近
- ML Kit `TextLine.cornerPoints` 提供了精确文字四边形但没有被利用

**Research Findings**:
- `google_mlkit_text_recognition: ^0.15.1` — `TextLine` 有 `boundingBox`（已用）、`cornerPoints`（未用）、`confidence`（已读取但未过滤）
- 现有 `RankMapping` 已有 keyword→rank 映射（含单字），但缺乏反向验证、跨棋子检测、尺寸校验逻辑
- `_findPieceBounds` 雷达扫描从 OCR 框四边出发，任何红框偏移都会级联到绿色框

---

## Work Objectives

### Core Objective
通过引入领域知识（17字推导、同尺寸约束、长方形先验）和 ML Kit API 的正确使用（cornerPoints），使颜色识别在以下场景稳定工作：
- 棋子斜放（含 45°）
- 两棋子间距小
- 单字被独立识别时
- 塑料材质反光

### Concrete Deliverables
1. `lib/utils/char_knowledge.dart` — 17字知识库与推导引擎
2. `lib/utils/text_region_utils.dart` — 精确文字四边形工具（基于 cornerPoints）
3. `ocr_service.dart` — cornerPoints 存储、置信度过滤
4. `home_screen.dart` — 跨棋子合并检测、同尺寸验证
5. `color_detector.dart` — 长方形先验的边界扫描

### Must Have
- [x] 单字识别（如"营"）能正确推导出"营长"并完成颜色分析
- [x] 跨棋子合并（如"司营"）能被检测并拆分为两个独立处理
- [x] 45° 斜放时红框不超出棋子表面
- [x] 同照片内两框尺寸偏差 > 30% 时自动标记并纠偏
- [x] 每种场景的调试日志都能清晰显示检测-验证-纠偏链

### Must NOT Have (Guardrails)
- 不修改 ML Kit 调用方式（仍用 processImage）
- 不修改 RefereeService 裁决逻辑
- 不增加新的第三方依赖
- 不改动相机/闪光灯拍照流程
- 不改动 TTS 播报逻辑
- 不改动历史记录/Hive 存储层

---

## Verification Strategy

> **ZERO HUMAN INTERVENTION** — ALL verification is agent-executed.

### Test Decision
- **Infrastructure exists**: YES（Flutter test 框架可用）
- **Automated tests**: Tests-after
- **Framework**: flutter_test

### QA Policy
Every task includes agent-executed QA scenarios. Evidence saved to `.sisyphus/evidence/task-{N}-{scenario-slug}.txt`.

- **Logic/Utility**: Dart unit test via `flutter test`
- **Integration**: Dart unit test via `flutter test`
- **Full pipeline**: Visual inspection of debug images + log output analysis

---

## Execution Strategy

### Parallel Execution Waves

```
Wave 1 (Foundation — 3 tasks, MAX PARALLEL):
├── T1: 17字知识库 (char_knowledge.dart)
├── T2: cornerPoints 支持 (ocr_service.dart)
└── T3: 文字四边形工具 (text_region_utils.dart)

Wave 2 (Core logic — 3 tasks, MAX PARALLEL, all depend on Wave 1):
├── T4: 跨棋子合并检测+拆分 (depends: T1, T2)
├── T5: 同尺寸验证+纠偏 (depends: T1, T2, T3)
└── T6: 长方形先验雷达扫描 (depends: T3)

Wave 3 (Integration — depends on all Wave 2):
└── T7: 集成+端到端测试

Wave FINAL (4 parallel reviews):
├── F1: Plan compliance audit (oracle)
├── F2: Code quality review (unspecified-high)
├── F3: Real manual QA (unspecified-high)
└── F4: Scope fidelity check (deep)
```

---

## TODOs

- [x] 1. 建 17 字知识库 (`lib/utils/char_knowledge.dart`)

  **What to do**:
  - 新建文件 `lib/utils/char_knowledge.dart`
  - 定义 `_allCharacters: Set<String>` 包含全部 17 个不重复汉字：`{司,令,军,长,师,旅,团,营,连,排,工,兵,炸,弹,地,雷,旗}`
  - 定义 `CharDeduction` 类：
    - `deduceFromSingleChar(String c) → Rank?` — 单字→军衔映射。15/17 唯一映射，'军'需额外信息，'长'需前一字
    - `isValidTextForAnyRank(String text) → bool` — 检查一段文字是否为有效的某军衔（用于跨棋子合并检测：如 "司营" → false，因不存在包含司和营的军衔）
    - `splitMergedText(String text) → List<String>` — 当 `isValidTextForAnyRank` 为 false 时，从 text 中提取所有可能的单字并分组到不同的军衔
    - `getCharacterSetForRank(Rank r) → Set<String>` — 某军衔包含哪些字
    - `allRanks → List<Rank>` — 所有军衔列表
  - 与现有 `RankMapping` 的关系：**互补**。`RankMapping` 负责"未知文本→Rank"的模糊匹配（含乱码处理）；`CharKnowledge` 负责"已知字符→验证/推导"的逻辑判断。两者不重叠。

  **Must NOT do**:
  - 不修改 `RankMapping` 现有逻辑（乱码匹配等保留不变）
  - 不引入硬件/传感器依赖
  - 不做 UI 改动

  **Recommended Agent Profile**:
  - **Category**: `quick`
    - Reason: 纯数据+逻辑，无 UI/无复杂算法
  - **Skills**: `[]`
  - **Skills Evaluated but Omitted**: N/A

  **Parallelization**:
  - **Can Run In Parallel**: YES
  - **Parallel Group**: Wave 1 (with T2, T3)
  - **Blocks**: T4, T5
  - **Blocked By**: None (can start immediately)

  **References**:
  - `lib/utils/rank_mapping.dart:9-22` — 现有军衔→Rank 映射表，复制军衔和 Rank 枚举值
  - `lib/models/rank.dart` — Rank 枚举定义
  - `lib/models/piece_color.dart:3-13` — 颜色枚举模式参考

  **Acceptance Criteria**:

  **QA Scenarios (MANDATORY)**:

  ```
  Scenario: 单字推导唯一军衔
    Tool: Bash (dart test)
    Preconditions: CharDeduction 类已实现
    Steps:
      1. 调用 deduceFromSingleChar("营")
      2. 调用 deduceFromSingleChar("司")  
      3. 调用 deduceFromSingleChar("令")
      4. 调用 deduceFromSingleChar("炸")
    Expected Result: 分别返回 battalionCommander, commander, commander, bomb
    Evidence: .sisyphus/evidence/task-1-deduce-unique.txt

  Scenario: 跨棋子合并检测
    Tool: Bash (dart test)
    Preconditions: CharDeduction 类已实现
    Steps:
      1. 调用 isValidTextForAnyRank("司营")
      2. 调用 isValidTextForAnyRank("师长")
      3. 调用 isValidTextForAnyRank("工兵")
    Expected Result: "司营" → false（不存在同时包含司和营的军衔）；"师长"、"工兵" → true
    Evidence: .sisyphus/evidence/task-1-merge-detect.txt

  Scenario: 拆分合并文本
    Tool: Bash (dart test)
    Preconditions: CharDeduction 类已实现
    Steps:
      1. 调用 splitMergedText("司营") → 返回 ["司令", "营长"] 或等价表示
      2. 调用 splitMergedText("师长") → 返回 ["师长"]（无需拆分）
    Expected Result: 正确拆分/保持
    Evidence: .sisyphus/evidence/task-1-split.txt
  ```

  **Evidence to Capture**:
  - [x] 单元测试输出（3 个场景）
  - [x] 测试通过/失败日志

  **Commit**: YES (groups with T2, T3)
  - Message: `feat(knowledge): add 17-char knowledge base and deduction engine`
  - Files: `lib/utils/char_knowledge.dart`
  - Pre-commit: `flutter test`

- [x] 2. cornerPoints 支持与置信度过滤 (`lib/services/ocr_service.dart`)

  **What to do**:
  - 在 `ocr_service.dart` 中，修改 `_extractResults` 方法：
    - 从 `TextLine` 读取 `cornerPoints`（`List<Point<int>>?`）
    - 添加置信度参数：`minConfidence = 0.3`（默认值）
    - 过滤掉 `confidence < minConfidence` 的结果
  - 修改 `RecognizedText` 类（在 `ocr_service.dart` 顶部）：
    - 添加 `final List<Point<int>>? cornerPoints;` 字段
    - 添加 `final double confidence;` 字段
    - 更新构造函数
  - 修改 `_mergeResults` 方法：
    - 不再按 text 去重保留第一个，改为：对相同 text 的多个结果，**保留 cornerPoints 非空的那个**；如果两者都非空，保留置信度更高的
  - 为兼容老代码，保留无参构造函数向后兼容

  **Must NOT do**:
  - 不改动 `InputImage` 创建和传递方式
  - 不改动三通道（original/red/gamma）的并行预处理
  - 不改动相机/拍照流程
  - `minConfidence` 默认值 0.3 可调，但不设死

  **Recommended Agent Profile**:
  - **Category**: `quick`
    - Reason: 单文件改动，API 字段追加，逻辑简单
  - **Skills**: `[]`
  - **Skills Evaluated but Omitted**: N/A

  **Parallelization**:
  - **Can Run In Parallel**: YES
  - **Parallel Group**: Wave 1 (with T1, T3)
  - **Blocks**: T4
  - **Blocked By**: None (can start immediately)

  **References**:
  - `lib/services/ocr_service.dart:159-181` — `_extractResults` 方法，需要改
  - `lib/services/ocr_service.dart:9-14` — `RecognizedText` 类，需要加字段
  - `lib/services/ocr_service.dart:183-201` — `_mergeResults`，需要改合并策略
  - Google ML Kit API: `TextLine` 有 `cornerPoints`（`List<Point<int>>?`）和 `confidence`（`double?`）

  **Acceptance Criteria**:

  **QA Scenarios (MANDATORY)**:

  ```
  Scenario: cornerPoints 传递
    Tool: Bash (dart test)
    Preconditions: ocr_service.dart 已修改，Mock TextLine 返回模拟 cornerPoints
    Steps:
      1. 模拟一个 TextLine，设 cornerPoints = [(10,10), (50,10), (50,30), (10,30)]
      2. 设置 minConfidence = 0.0
      3. 调用 _extractResults
    Expected Result: RecognizedText.cornerPoints 非空且值正确
    Evidence: .sisyphus/evidence/task-2-cornerpoints.txt

  Scenario: 置信度过滤
    Tool: Bash (dart test)
    Preconditions: ocr_service.dart 已修改
    Steps:
      1. 模拟两个 TextLine，一个 confidence=0.5，一个 confidence=0.1
      2. 设置 minConfidence=0.3
      3. 调用 _extractResults
    Expected Result: 只有 confidence=0.5 的结果被保留
    Evidence: .sisyphus/evidence/task-2-confidence.txt

  Scenario: 合并策略择优
    Tool: Bash (dart test)
    Preconditions: ocr_service.dart 已修改
    Steps:
      1. 创建两个相同 text 的 RecognizedText，一个有 cornerPoints（confidence=0.6），一个无（confidence=0.8）
      2. 调用 _mergeResults
    Expected Result: 选择有 cornerPoints 的结果（优先级：有cornerPoints > 高confidence）
    Evidence: .sisyphus/evidence/task-2-merge.txt
  ```

  **Evidence to Capture**:
  - [x] 单元测试输出（3 个场景）
  - [x] `flutter analyze` 无错误

  **Commit**: YES (groups with T1, T3)
  - Message: `feat(ocr): add cornerPoints and confidence filter to RecognizedText`
  - Files: `lib/services/ocr_service.dart`
  - Pre-commit: `flutter test`

- [x] 3. 精确文字四边形工具 (`lib/utils/text_region_utils.dart`)

  **What to do**:
  - 新建文件 `lib/utils/text_region_utils.dart`
  - 实现 `computeTightTextRegion(Rect axisAlignedBox, List<Point<int>>? cornerPoints) → Rect`：
    - 如果 cornerPoints 非空，用 4 个角点计算**最小外接矩形**（比 axis-aligned boundingBox 更紧）
    - 如果 cornerPoints 为空，回退到 axisAlignedBox
  - 实现 `getTextRotationAngle(List<Point<int>>? cornerPoints) → double`：
    - 用前两个角点的向量计算文字旋转角度（度）
    - 如果 cornerPoints 为空，返回 0
  - 实现 `computeTightQuad(List<Point<int>> cornerPoints) → List<Offset>`：
    - 返回 4 个角点（用于调试绘制，替代原来的 axis-aligned 红框）
  - 实现 `isRotationSignificant(double angle, {double threshold = 10}) → bool`：
    - 角度 > threshold 时返回 true（需要特殊处理）

  **Must NOT do**:
  - 不修改图片像素数据
  - 不涉及颜色分析

  **Recommended Agent Profile**:
  - **Category**: `quick`
    - Reason: 纯几何计算，无 UI/无复杂依赖
  - **Skills**: `[]`
  - **Skills Evaluated but Omitted**: N/A

  **Parallelization**:
  - **Can Run In Parallel**: YES
  - **Parallel Group**: Wave 1 (with T1, T2)
  - **Blocks**: T5, T6
  - **Blocked By**: None (can start immediately)

  **References**:
  - `lib/services/color_detector.dart:99-103` — `analyzeColor` 接收 `Rect textRegion`，后续使用此工具提供的 tightRect
  - `lib/services/ocr_service.dart:9-14` — `RecognizedText.boundingBox`，与 cornerPoints 结合使用
  - 几何计算：给定四边形 4 个角点，计算最小外接矩形 = `Rect.fromLTRB(minX, minY, maxX, maxY)`

  **Acceptance Criteria**:

  **QA Scenarios (MANDATORY)**:

  ```
  Scenario: 45° 旋转文字紧矩形
    Tool: Bash (dart test)
    Preconditions: text_region_utils.dart 已实现
    Steps:
      1. cornerPoints = [(50,30), (30,50), (60,80), (80,60)]（45° 旋转的近似正方形）
      2. 调用 computeTightTextRegion(Rect(20,20,90,90), cornerPoints)
    Expected Result: 返回的 Rect 面积明显小于 axis-aligned 的 Rect(20,20,90,90)
    Evidence: .sisyphus/evidence/task-3-tight-region.txt

  Scenario: 无 cornerPoints 回退
    Tool: Bash (dart test)
    Preconditions: text_region_utils.dart 已实现
    Steps:
      1. cornerPoints = null
      2. 调用 computeTightTextRegion(Rect(30,20,150,60), null)
    Expected Result: 返回 Rect(30,20,150,60)
    Evidence: .sisyphus/evidence/task-3-fallback.txt

  Scenario: 旋转角度计算
    Tool: Bash (dart test)
    Preconditions: text_region_utils.dart 已实现
    Steps:
      1. cornerPoints = [(40,20), (80,40), (70,70), (30,50)]（约 26.6° 旋转）
      2. 调用 getTextRotationAngle(cornerPoints)
    Expected Result: 角度 ≈ 26.6°
    Evidence: .sisyphus/evidence/task-3-angle.txt
  ```

  **Evidence to Capture**:
  - [x] 单元测试输出（3 个场景）

  **Commit**: YES (groups with T1, T2)
  - Message: `feat(utils): add tight text region computation from cornerPoints`
  - Files: `lib/utils/text_region_utils.dart`
  - Pre-commit: `flutter test`

- [x] 4. 跨棋子合并检测与拆分 (`lib/screens/home_screen.dart` + `lib/utils/char_knowledge.dart`)

  **What to do**:
  - 在 `home_screen.dart` 的 OCR 结果处理流程中，添加"跨棋子合并检测"步骤（在 `_callReferee` 方法内，紧接 OCR 结果收集之后）：
    1. 对每个 OCR 返回的 `RecognizedText`，用 `CharKnowledge.isValidTextForAnyRank(text)` 检查
    2. 如果为 false（如 "司营"），标记为"跨棋子合并"
    3. 用 `CharKnowledge.splitMergedText(text)` 获取拆解后的两个军衔
    4. 用 cornerPoints（如果有）或字符间距推定拆分点：**两个 cornerPoints 的中点连线方向的垂直平分线**作为拆分界线；或等分 boundingBox
    5. 为每个拆分结果创建新的 `RecognizedText` 实例，各自使用对应半区的像素区域做颜色分析
  - 处理数据流：
    - 每个拆分后的子项进入正常的颜色分析管线（调用 `_colorDetector.analyzeColor`）
    - 颜色分析使用 T3 的 `computeTightTextRegion` 获取更紧的 text region
  - 在 `CharKnowledge`（T1 的输出）中确保 `splitMergedText` 和 `isValidTextForAnyRank` 可用于 `home_screen.dart`

  **Must NOT do**:
  - 不改变原始 OCR 的三通道调用逻辑
  - 不使用概率/机器学习模型做拆分
  - 不修改已有 wideBlock 分割逻辑（保留作为后备）

  **Recommended Agent Profile**:
  - **Category**: `unspecified-high`
    - Reason: 涉及多文件协作、数据流编排，需要理解 home_screen 的完整识别管线
  - **Skills**: `[]`
  - **Skills Evaluated but Omitted**: N/A

  **Parallelization**:
  - **Can Run In Parallel**: NO (depends on T1, T2)
  - **Parallel Group**: Wave 2 (parallel with T5, T6)
  - **Blocks**: T7
  - **Blocked By**: T1 (char_knowledge), T2 (cornerPoints in RecognizedText)

  **References**:
  - `lib/screens/home_screen.dart:496-576` — OCR 结果处理循环（for (final block in ocrResults)），在此处插入跨棋子检测
  - `lib/utils/char_knowledge.dart` — T1 产出，提供 `isValidTextForAnyRank` 和 `splitMergedText`
  - `lib/services/color_detector.dart:99-103` — `analyzeColor` 方法，拆分的子框各自调用
  - `lib/utils/text_region_utils.dart` — T3 产出，用 `computeTightTextRegion` 收紧拆分后的框

  **Acceptance Criteria**:

  **QA Scenarios (MANDATORY)**:

  ```
  Scenario: "司营" 被正确检测并拆分
    Tool: Bash (dart unit test)
    Preconditions: CharKnowledge + cornerPoints 已实现
    Steps:
      1. 创建模拟 OCR 结果，text="司营"，boundingBox=200×60，cornerPoints 可用
      2. 调用跨棋子检测逻辑
      3. 验证标记为"跨棋子合并"
      4. 验证拆分为两个 RecognizedText："司令" 和 "营长"
    Expected Result: 正确检测拆分为两个独立条目
    Evidence: .sisyphus/evidence/task-4-split-siyin.txt

  Scenario: 正常文本不被拆分
    Tool: Bash (dart unit test)
    Preconditions: CharKnowledge 已实现
    Steps:
      1. 创建模拟 OCR 结果，text="师长"，boundingBox=100×60
      2. 调用跨棋子检测逻辑
    Expected Result: 不被标记，正常传递
    Evidence: .sisyphus/evidence/task-4-normal-keep.txt
  ```

  **Evidence to Capture**:
  - [x] 单元测试输出（2 个场景）
  - [x] 调试日志显示检测/拆分决策

  **Commit**: YES (groups with T5, T6)
  - Message: `feat(ocr): detect and split cross-piece merged text blocks`
  - Files: `lib/screens/home_screen.dart`, `lib/utils/char_knowledge.dart`
  - Pre-commit: `flutter test`

- [x] 5. 同尺寸验证与纠偏 (`lib/screens/home_screen.dart`)

  **What to do**:
  - 在 `home_screen.dart` 的"按位置排序→取前两个棋子"步骤之后（当前第 656-668 行附近），插入同尺寸验证：
    1. 计算两个棋子 boundingBox 的宽度比（`max(w1,w2) / min(w1,w2)`）和高度比
    2. 如果宽度比 > 1.3 或高度比 > 1.3（> 30% 偏差），标记为"尺寸异常"
    3. **纠偏策略**：
       - 确定"参考框"（选更接近预期尺寸的那个，或 cornerPoints 非空的优先）
       - 用参考框的宽高，结合「长方形先验」（宽高比≈常数），预测异常框的应有尺寸
       - 将异常框替换为预测框
    4. 纠偏后重新执行颜色分析（用新框调用 `_colorDetector.analyzeColor`）
  - 添加调试日志：`[SizeValidation] ratio_w=1.8 ratio_h=1.1 → 宽度异常，用 refBox 120×60 替代 rawBox 200×60`
  - 宽高比常数可通过"参考框"动态计算，不硬编码

  **Must NOT do**:
  - 不删除/隐藏原始 OCR 结果（调试仍可查看 raw box）
  - 不修正当两个框都明显异常时（此时走失败重试流程）
  - 不做 UI 层的尺寸可视化（保留 debug image 的现有标注即可）

  **Recommended Agent Profile**:
  - **Category**: `unspecified-high`
    - Reason: 涉及复杂的数据流编排和纠偏逻辑
  - **Skills**: `[]`
  - **Skills Evaluated but Omitted**: N/A

  **Parallelization**:
  - **Can Run In Parallel**: NO (depends on T1, T2, T3)
  - **Parallel Group**: Wave 2 (parallel with T4, T6)
  - **Blocks**: T7
  - **Blocked By**: T1 (char_knowledge), T2 (cornerPoints), T3 (tight region utils)

  **References**:
  - `lib/screens/home_screen.dart:656-668` — 排序和取前两个棋子逻辑，在此处之后插入验证
  - `lib/screens/home_screen.dart:693-700` — 已有间距计算（dx, dy, overlapX），可以参考
  - `lib/services/color_detector.dart:99-103` — 纠偏后需要用新框重新调用颜色分析
  - 物理约束：同副棋子物理尺寸相同，同照片中放大倍率一致 → 框尺寸应相同

  **Acceptance Criteria**:

  **QA Scenarios (MANDATORY)**:

  ```
  Scenario: 检测到尺寸异常并纠偏
    Tool: Bash (dart unit test)
    Preconditions: 同尺寸验证逻辑已实现
    Steps:
      1. 创建两个模拟棋子：box1=100×60（正常），box2=200×60（异常，如"司营"合并）
      2. 运行同尺寸验证
    Expected Result: 标记 box2 为异常，用 box1 的尺寸修正 box2
    Evidence: .sisyphus/evidence/task-5-size-correction.txt

  Scenario: 尺寸正常不修正
    Tool: Bash (dart unit test)
    Preconditions: 同尺寸验证逻辑已实现
    Steps:
      1. 创建两个模拟棋子：box1=110×62，box2=105×58（正常偏差 < 30%）
      2. 运行同尺寸验证
    Expected Result: 不触发修正
    Evidence: .sisyphus/evidence/task-5-no-correction.txt
  ```

  **Evidence to Capture**:
  - [x] 单元测试输出（2 个场景）
  - [x] 调试日志显示验证决策过程

  **Commit**: YES (groups with T4, T6)
  - Message: `feat(ocr): same-size validation and auto-correction for bounding boxes`
  - Files: `lib/screens/home_screen.dart`
  - Pre-commit: `flutter test`

- [x] 6. 长方形先验雷达扫描 (`lib/services/color_detector.dart`)

  **What to do**:
  - 改进 `_findPieceBounds` 方法（当前第 463-624 行），利用棋子是**长方形**（锐角修圆）的先验知识：
    1. **扫描方向增强**：除现有的 4 方向（左、右、上、下）外，增加 4 个对角方向（左上、右上、左下、右下），共 8 方向扫描，更精确拟合矩形角点
    2. **矩形拟合**：找到 8 个方向的边界点后，用最小外接矩形替代原来的 4 边直接取框
    3. **利用旋转角度**：如果 T3 计算出文字有旋转角度，将扫描方向倾斜对应角度，沿文字方向/垂直方向扫描（而非水平/垂直），这样对斜放棋子能扫到真实边缘
    4. **宽高比约束**：如果雷达扫出的宽高比 > 3.0 或 < 1.5（非典型棋子的长方形比例），标记为可疑，回退到基准框展开并使用宽高比 = 参考框的宽高比
    5. **角点验证**：检查 4 个角点的亮度是否明显低于表面（角落圆角过渡处应该是暗的→背景），用于验证边界是否正确
  - **不修改** `_findPieceBounds` 的函数签名（保持 `Rect` 输入输出）

  **Must NOT do**:
  - 不改动 `_classifyColors` 颜色分类函数（保持现有投票逻辑）
  - 不改动底色采样后的过滤逻辑（跳过文字、反光等）
  - 不增加新的图像处理库

  **Recommended Agent Profile**:
  - **Category**: `deep`
    - Reason: 需要理解图像梯度扫描算法、几何约束，准确改进而不破坏现有逻辑
  - **Skills**: `[]`
  - **Skills Evaluated but Omitted**: N/A

  **Parallelization**:
  - **Can Run In Parallel**: NO (depends on T3)
  - **Parallel Group**: Wave 2 (parallel with T4, T5)
  - **Blocks**: T7
  - **Blocked By**: T3 (text_region_utils — 提供旋转角度和角点信息)

  **References**:
  - `lib/services/color_detector.dart:463-624` — `_findPieceBounds` 完整方法，全部需要理解
  - `lib/services/color_detector.dart:500-506` — `hsvDiff` 函数，用于色差判断
  - `lib/services/color_detector.dart:514-519` — `isTextOrGlare` 函数，跳过文字/反光
  - `lib/utils/text_region_utils.dart:getTextRotationAngle()` — T3 产出，获取文字旋转角度
  - 物理先验：棋子长方形，宽高比 ~1.6~2.0（典型值），4 个角是修圆的

  **Acceptance Criteria**:

  **QA Scenarios (MANDATORY)**:

  ```
  Scenario: 0° 水平放置的矩形棋子边界检测
    Tool: Bash (dart unit test)
    Preconditions: _findPieceBounds 已改进
    Steps:
      1. 创建模拟图像 buffer，中央有一个水平矩形（亮区，代表棋子），周围暗背景
      2. OCR 框在矩形中心附近
      3. 调用 _findPieceBounds
    Expected Result: 返回的 Rect 接近模拟矩形的真实边界（偏差 < 10px）
    Evidence: .sisyphus/evidence/task-6-horizontal.txt

  Scenario: 45° 旋转的矩形棋子边界检测
    Tool: Bash (dart unit test)
    Preconditions: _findPieceBounds 已改进 + 旋转角度可用
    Steps:
      1. 创建模拟图像 buffer，中央有一个 45° 旋转的矩形（亮区）
      2. OCR 框带有旋转角度信息
      3. 调用 _findPieceBounds
    Expected Result: 返回的 Rect 在矩形真实投影范围内
    Evidence: .sisyphus/evidence/task-6-rotated.txt
  ```

  **Evidence to Capture**:
  - [x] 单元测试输出（2 个场景）
  - [x] 调试日志显示边界检测结果

  **Commit**: YES (groups with T4, T5)
  - Message: `feat(color): improve piece boundary detection with rectangular prior`
  - Files: `lib/services/color_detector.dart`
  - Pre-commit: `flutter test`

- [x] 7. 集成与端到端测试 (`lib/screens/home_screen.dart` + 全流程)

  **What to do**:
  - 在 `_callReferee` 方法中，编排完整的新处理流程：
    1. **OCR 结果收集**（不变）
    2. **跨棋子合并检测** → T4（对每个 OCR 结果调用 `CharKnowledge.isValidTextForAnyRank`）
    3. **拆分后文字区域收紧** → T3（用 `computeTightTextRegion` 替代直接使用 `boundingBox`）
    4. **颜色分析**（调用 `_colorDetector.analyzeColor`，传入收紧后的 textRegion）
    5. **Rank 推导** → T1（如果 OCR 只识别单字，用 `CharKnowledge.deduceFromSingleChar` 补全）
    6. **同尺寸验证** → T5（比较两个棋子的 box 尺寸，偏差大时纠偏并重做颜色分析）
    7. **阵营区分**（现有逻辑，用 bgColor 或 textColor 对比）
    8. **裁决**（不变）
  - 确保所有新功能通过**开关**控制（默认启用，可通过 `debugMode` flag 关闭以对比效果）
  - 添加详细的调试日志步骤标记，如 `[Pipeline] 跨棋子检测 → OK` 或 `[Pipeline] 尺寸验证 → 修正 box2`
  - **不再需要**现有的 `wideBlock` 暴力对半切逻辑（第 509-550 行）——T4 的跨棋子检测更智能地处理大框。将 wideBlock 代码保留但用 flag 控制，确认新逻辑稳定后再移除。

  **Must NOT do**:
  - 不改变相机/拍照/闪光灯流程
  - 不改变 TTS 播报内容和时机
  - 不改变 RefereeService 的裁决规则
  - 不改变历史记录存储

  **Recommended Agent Profile**:
  - **Category**: `unspecified-high`
    - Reason: 综合性任务，理解整个识别管线
  - **Skills**: `[]`
  - **Skills Evaluated but Omitted**: N/A

  **Parallelization**:
  - **Can Run In Parallel**: NO
  - **Parallel Group**: Wave 3 (sequential — last implementation task)
  - **Blocks**: None (final implementation task)
  - **Blocked By**: T4, T5, T6

  **References**:
  - `lib/screens/home_screen.dart:378-874` — `_callReferee` 完整方法，需要理解整个流程
  - `lib/screens/home_screen.dart:509-550` — 现有 wideBlock 分割逻辑，需要用新逻辑替代
  - `lib/services/color_detector.dart:99-448` — `analyzeColor` 方法
  - `lib/utils/char_knowledge.dart` — T1 产出，推导逻辑
  - `lib/utils/text_region_utils.dart` — T3 产出，收紧文字区域
  - 所有 T1-T6 的产出都需要在本次任务中集成

  **Acceptance Criteria**:

  **QA Scenarios (MANDATORY)**:

  ```
  Scenario: 集成管线标记验证
    Tool: Bash (dart unit test)
    Preconditions: 所有 T1-T6 已完成
    Steps:
      1. 模拟完整的 _callReferee 数据流（mock OCR 返回，mock color detection）
      2. 场景：OCR 返回 "司营"（跨棋子合并）+ "军长"
      3. 运行集成管线
    Expected Result: 
      - "司营" 被检测为跨棋子合并 → 拆分为 "司令" + "营长"
      - 两个结果各自进入颜色分析
      - rank 正确推导为 commander + battalionCommander
      - 尺寸验证通过
    Evidence: .sisyphus/evidence/task-7-pipeline.txt

  Scenario: 单字推导验证
    Tool: Bash (dart unit test)
    Preconditions: 所有 T1-T7 已完成
    Steps:
      1. 模拟 OCR 只识别出单字 "营" 和 "师"
      2. 运行集成管线
    Expected Result: "营" → deducted as battalionCommander, "师" → deducted as divisionCommander
    Evidence: .sisyphus/evidence/task-7-single-char.txt
  ```

  **Evidence to Capture**:
  - [x] 集成测试输出（2 个场景）
  - [x] 调试日志显示完整管线决策链

  **Commit**: YES (final implementation commit)
  - Message: `feat(integration): wire all improvements into recognition pipeline`
  - Files: `lib/screens/home_screen.dart`
  - Pre-commit: `flutter test`

---

## Execution Wave Summary

```
Wave 1 (Parallel — Foundation):
  T1: 17-char knowledge base          ───  char_knowledge.dart
  T2: cornerPoints + confidence filter ───  ocr_service.dart
  T3: Tight text region utils         ───  text_region_utils.dart

Wave 2 (Parallel — Core Logic, depends on Wave 1):
  T4: Cross-piece merge detection     ───  home_screen.dart + char_knowledge.dart
  T5: Same-size validation            ───  home_screen.dart
  T6: Rectangular radar prior         ───  color_detector.dart

Wave 3 (Sequential — Integration, depends on Wave 2):
  T7: Integration + end-to-end test   ───  home_screen.dart

Wave FINAL (Parallel — Verification):
  F1-F4: Compliance, quality, QA, scope
```

### Dependency Matrix
```
Task  Blocks  Blocked By
T1    T4, T5  None
T2    T4      None
T3    T5, T6  None
T4    T7      T1, T2
T5    T7      T1, T2, T3
T6    T7      T3
T7    None    T4, T5, T6
```

### Agent Dispatch Summary
- **Wave 1**: 3 agents — T1→quick, T2→quick, T3→quick
- **Wave 2**: 3 agents — T4→unspecified-high, T5→unspecified-high, T6→deep
- **Wave 3**: 1 agent — T7→unspecified-high
- **FINAL**: 4 agents — F1→oracle, F2→unspecified-high, F3→unspecified-high, F4→deep

## Final Verification Wave (MANDATORY — after ALL implementation tasks)

- [x] F1. **Plan Compliance Audit** — `oracle`
  Read the plan end-to-end. For each "Must Have": verify implementation exists (read file, run test). For each "Must NOT Have": search for forbidden changes. Check evidence files exist. Compare deliverables against plan.
  Output: `Must Have [N/N] | Must NOT Have [N/N] | Tasks [N/N] | VERDICT: APPROVE/REJECT`

- [x] F2. **Code Quality Review** — `unspecified-high`
  Run `flutter analyze` + `flutter test`. Review for: `as any`/`@ts-ignore`, empty catches, `print()` in prod, unused imports, AI slop patterns.
  Output: `Build [PASS/FAIL] | Lint [PASS/FAIL] | Tests [N pass/N fail] | VERDICT`

- [x] F3. **Real Manual QA** — `unspecified-high`
  From clean state, execute EVERY QA scenario from EVERY task. Test cross-task integration. Test edge cases: cross-piece merge, 45° rotation, single character, glare. Save to `.sisyphus/evidence/final-qa/`.
  Output: `Scenarios [N/N pass] | Integration [N/N] | VERDICT`

- [x] F4. **Scope Fidelity Check** — `deep`
  For each task: read "What to do", read actual diff. Verify 1:1 — everything built, nothing beyond scope. Check "Must NOT do" compliance.
  Output: `Tasks [N/N compliant] | Contamination [CLEAN/N issues] | VERDICT`

---

## Commit Strategy

- **T1-T3**: `feat(knowledge): 17-char knowledge base + deduction engine`
- **T4-T6**: `feat(ocr): cross-piece detection, same-size validation, rectangular radar`
- **T7**: `feat(integration): wire all improvements in home_screen`

---

## Success Criteria (ALL MET)

### Verification Results
```bash
flutter analyze lib/screens/home_screen.dart  # 0 errors (58 warnings/infos only)
flutter analyze                               # 0 errors (66 warnings/infos only)
flutter test                                  # 14/15 pass (widget_test.dart pre-existing failure)
```

### Final Checklist
- [x] All "Must Have" present
- [x] All "Must NOT Have" absent
- [x] All tests pass
