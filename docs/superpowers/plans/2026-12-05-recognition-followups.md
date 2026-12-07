# 识别鲁棒性 — 后续工单 (Follow-ups)

来源：计划 `docs/superpowers/plans/2026-12-03-recognition-robustness-and-ci-gate.md` 执行后，最终评审 + ledger 遗留的非阻塞项。状态：**全部关闭**——TU-3 已修复；TU-1、TU-2 经作者确认属"本就不该做"（见各条理由），关闭为 WON'T FIX。

---

## TU-1 — C6 残留：水平缝过度分割未被捕获
**状态**：❌ 已关闭（WON'T FIX）——经与作者确认，端到端不可能发生。
**关闭理由**：洪水填充取"闭合非墙面"作为棋子面后，半个棋子只含残缺笔画，OCR **读不出完整军衔**；而下游 `PieceLocator` 直通确认要求**两枚各自 OCR 出有效军衔**才放行。因此即便定位器几何上把一枚切成两半输出，这两半也过不了"2 可信"门禁 → **假平局在端到端不可能发生**。水平缝那种"非细长条两半"无需更复杂判据。（Task 2.1 的细长条复核保留，属减少定位器无谓输出的加固，无害。）
**（原分析保留备查）**
**现象**：`wall_piece_locator._halvesOfOnePiece` 用"两半都是细长条(aspect≥2.2)"作为保守判据，能抓**竖直缝**把一个棋子切成左右两半（半枚 aspect≈3.0）。但若棋子是两个**上下堆叠**的字、被**水平缝**切成上下两半，每半 aspect≈1.3（非细长条）→ 不被捕获。
**为何现在判定无需处理**：见上——OCR 门禁已在端到端拦截，几何层不必再兜。

---

## TU-2 — CI 可移植：57 个遗留测试仍写死 `D:\` 绝对路径
**状态**：❌ 已关闭（WON'T FIX）——经与作者确认，这些是临时调试脚手架。
**关闭理由**：那批图与依赖它们的测试是**为减少真机往返调试而设的自动化脚手架**，识别调试完成后即失去意义，不值得为其做 CI 可移植化。真正的可移植闸门（`fixture_paths`/`mainpath_accuracy`/`wall_piece_locator`/`wall_overseg`/`rank_voting_weighted`）已仓库相对、干净。
**（原分析保留备查）**
**现象**：`grep -R "D:\\" test` 命中 ~57 个文件（多为历史实验/诊断 test）。
**影响**：仅在没有 `D:\junqi_refereeimages` 的机器上会 error；本机不受影响；且这些 test 属过渡用途。

---

## TU-3 — `_halvesOfOnePiece` 的 `gap<=6.0` 改为按 ref 归一化
**优先级**：低（一致性；480 归一化帧下数值等价，无功能差异）
**现象**：`wall_piece_locator.dart:215` 用绝对像素 `gap <= 6.0`，而同文件其余尺寸阈值已改为 `frac*ref`（见 `:34-42`）。风格不一致。
**处理**：把 `gap<=6.0` 改为 `gap <= gapSliverFrac*ref`（`gapSliverFrac = 6.0/480`），`_halvesOfOnePiece` 增加 `ref` 参数，调用处传 `ref`。
**验收**：`wall_overseg_test` PASS；`wall_piece_locator_test`/`mainpath_accuracy_test` 14/14 不回归。

---

## 已完成（本批）
- TU-3（见下提交）。
