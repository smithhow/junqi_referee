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
