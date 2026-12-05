# 2026-11-17 Side-Color Segment + Length-Width Pair Design

## Objective
去掉内外圈舍弃原则，改为“两侧颜色稳定且不同”作为墙段保留条件，结合长宽比配对，恢复 CAP2009 / 144436p2 的闭合外轮廓，并把真机 CAP 从 45/51 提升到 51/51。

## Problem
当前像素级两侧色差诊断显示断点：wall 本身连续，但青色保留像素因不稳定/同色/ring 被剔除。内外圈假设不可靠，文字笔画会形成内圈，光晕位置不定，无法预测边框在第几层。缺角情况下面积不近似，不能用面积比配对。

## Design

### 1. SideColorSegmenter
输入：wall@0.45 二值图、GradMag、RGBA。
处理：
- 连通链提取 → 共线合并为段 `_Seg`。
- 每段在中心采样两侧颜色 4 点（±7px / ±10px），去同一色桶去重。
- 稳定判别：4 点中 ≥3 标签相同 → 稳定。
- keep 条件：两侧标签稳定且不同。**不做 ring/face/outSide 优先，不做内外圈剔除**。
输出：keep 段集合。

### 2. PolygonBuilder
- 基于 keep 段重建 per-seed polygon。
- 不做半径最近优先、不做外侧优先，所有 keep 段都参与。
- 保留现有 `_wallPolygon` 骨架，仅把墙源换为 keep 段。

### 3. PairSelector
- 配对仅用长宽比，不用面积比。
- 长宽定义：对缺角五边形，取两端近似直角的边，更准确；等价于 5 边中近似平行的两对边，每对取较长边，较长者为长，通常为最长边与两端直角边。
- 计算 w/h 比，阈值放宽，互为最佳才成对。

### Data Flow
`fitEdgeRansacQuadsAt` → wall@0.45 → SideColorSegmenter → keep 段 → PolygonBuilder → 原始 polygon → PairSelector 长宽比 → LocatedPiece。

### Success Criteria
- 诊断图 `sidecolor_144436p2.png` / `sidecolor_CAP2009.png` 青线闭合，断点 <2px。
- 真机 CAP 51/51 PASS，OCR 文本命中。

### Testing
- 单元：段级色差稳定判别测试。
- 集成：diag_side_color_test 段级输出对比像素级。
- 回归：offline 69/69，real 18 张不变。

## Open Questions
无。
