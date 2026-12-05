# 识别鲁棒性 — 后续工单 (Follow-ups)

来源：计划 `docs/superpowers/plans/2026-12-03-recognition-robustness-and-ci-gate.md` 执行后，最终评审 + ledger 遗留的非阻塞项。状态：TU-3 已在本批处理；TU-1、TU-2 待排期。

---

## TU-1 — C6 残留：水平缝过度分割未被捕获
**优先级**：中（真实但当前未观测到）
**现象**：`wall_piece_locator._halvesOfOnePiece` 用"两半都是细长条(aspect≥2.2)"作为保守判据，能抓**竖直缝**把一个棋子切成左右两半（半枚 aspect≈3.0）。但若棋子是两个**上下堆叠**的字、被**水平缝**切成上下两半，每半 aspect≈1.3（非细长条）→ 不被捕获 → 仍可能误配成两枚 → 假平局。
**为何不做**：并集长宽比判据无法区分它和"短边相贴的真实两枚"（两者并集长宽比都落在 ~1.3–1.9），强做会误杀真实对（回归）。
**建议方向**：改用"接缝梯度/内部边"判据——检测两框之间是否存在一条**笔直、连续、贯穿**的高梯度内部边（笔画/反光缝），而非依赖并集外形；或对"非墙连通面"做**外轮廓闭合归并**（同一外轮廓内的多个面视为一枚）。
**验收**：新增合成"水平缝两半"用例 → `locate` 返回 ≤1；`wall_piece_locator_test`/`mainpath_accuracy_test` 14/14 不回归；真机 CAP51/REAL18 不回归。

---

## TU-2 — CI 可移植：57 个遗留测试仍写死 `D:\` 绝对路径
**优先级**：中（仅影响 CI/换机；本机不受影响）
**现象**：`grep -R "D:\\" test` 命中 ~57 个文件（多为历史实验/诊断 test，如 `cap1252_*`、`diag_*`、`mirror_*`、`bridge_*`、`color_white_red_test`、`truth_offline_accuracy_test` 等）。本计划新增的 5 个闸门文件（`fixture_paths`、`mainpath_accuracy`、`wall_piece_locator` 等）已仓库相对，干净。
**影响**：在没有 `D:\junqi_refereeimages` 的机器/CI 上，这些 test 会因找不到图而**报错**（非跳过），`flutter test test/` 全量跑不绿。
**建议方向**（二选一或结合）：
1. **数据缺失即跳过**：仿 `color_region_accuracy_test`（已加 `skip:` 当 `colorRegionRoots` 不可用）。给依赖 `D:\...images` 的 test 统一加"目录不存在→skip"。
2. **集中数据根解析**：新增 `test/utils/data_root.dart`，从环境变量 `JUNQI_FULL_IMAGES` 取全量图目录、否则回退 `test/fixtures/recognition`；把各 test 的绝对路径替换为该解析器。
3. **CI 只跑闸门子集**：CI 命令限定为 5 个闸门文件，遗留诊断 test 不进 CI。
**验收**：在一台无 `D:\junqi_refereeimages` 的机器上 `flutter test test/`（或 CI 限定子集）全绿或合理 skip，无因缺数据而 error。

---

## TU-3 — `_halvesOfOnePiece` 的 `gap<=6.0` 改为按 ref 归一化
**优先级**：低（一致性；480 归一化帧下数值等价，无功能差异）
**现象**：`wall_piece_locator.dart:215` 用绝对像素 `gap <= 6.0`，而同文件其余尺寸阈值已改为 `frac*ref`（见 `:34-42`）。风格不一致。
**处理**：把 `gap<=6.0` 改为 `gap <= gapSliverFrac*ref`（`gapSliverFrac = 6.0/480`），`_halvesOfOnePiece` 增加 `ref` 参数，调用处传 `ref`。
**验收**：`wall_overseg_test` PASS；`wall_piece_locator_test`/`mainpath_accuracy_test` 14/14 不回归。

---

## 已完成（本批）
- TU-3（见下提交）。
