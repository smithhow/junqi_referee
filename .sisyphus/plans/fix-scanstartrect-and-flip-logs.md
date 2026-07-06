# Fix: scanStartRect Radar Zone + Flip Dialog Debug Logs

## TL;DR

> **Quick Summary**: Fix color_detector.dart radar scan starting rect (use original OCR box instead of tight text boundary) and add targeted debug logging to diagnose face-up flip dialog disappearance.
> 
> **Deliverables**:
> - Fixed `lib/services/color_detector.dart` — `_findPieceBounds` now receives original `textRegion` as scan start
> - Added debug logs to `lib/screens/home_screen.dart` — accelerometer handler and flip detection flow
> 
> **Estimated Effort**: Short
> **Parallel Execution**: YES — 2 independent tasks run in parallel
> **Critical Path**: Task 1 → verify, Task 2 → verify, then user runs app

---

## Context

### Original Request
The color recognition system's radar scan (which finds piece boundaries by scanning outward from text) was using a `computeTightTextRegion` bounding box that hugged the text too closely. This starved the state machine's "stable zone" detection (needs ≥5 consecutive low-difference pixels), causing premature edge triggers and fallback to a fixed-size expansion.

Separately, the face-up flip dialog stopped working after unrelated T4/T5 changes. The accelerometer handler logic wasn't changed, so targeted debug logs are needed to diagnose.

### Interview Summary
**Key Discussions**:
- User confirmed: face-down auto-detection still works, only face-up dialog is broken
- Tight rect from `computeTightTextRegion` leaves no buffer for radar state machine to establish stable baseline
- User wants both fix + investigation in parallel

**Research Findings**:
- `_findPieceBounds` state machine: `stableCount >= 5` (line 567) needed before edge search
- scanStartRect = tight rect → scan starts at text edge → no room for 5 stable pixels
- Accelerometer handler at L1530-1612 (unchanged); `_onFlipDetected` at L1575

---

## Work Objectives

### Core Objective
Fix the radar scan starting zone to use the original (wider) OCR box so the state machine has room to stabilize.

### Concrete Deliverables
- [ ] `lib/services/color_detector.dart`: scanStartRect → use `textRegion` for radar scan
- [ ] `lib/screens/home_screen.dart`: 5 debugPrint statements in flip detection flow

### Definition of Done
- [ ] `flutter analyze` passes with 0 errors
- [ ] All unit tests pass
- [ ] Debug logs can be observed in `flutter run` output

### Must Have
- Radar scan uses original `textRegion` (wider OCR box) not tight rect
- Debug logs cover: accelerometer events, face-down detect, face-up check, _onFlipDetected entry, _continuePlaying entry

### Must NOT Have (Guardrails)
- No logic changes in home_screen.dart — debugPrint only
- No changes to `_findPieceBounds` algorithm itself, only the input parameter

---

## Verification Strategy

> **ZERO HUMAN INTERVENTION** — ALL verification is agent-executed.

### Test Decision
- **Infrastructure exists**: YES (flutter_test)
- **Automated tests**: None needed for these changes (debug logs + 1 parameter change)
- **Framework**: flutter_test

### QA Policy
- Task 1: `flutter analyze lib/services/color_detector.dart` — 0 errors
- Task 2: `flutter analyze lib/screens/home_screen.dart` — 0 errors
- Combined: `flutter analyze` — 0 errors, `flutter test` — all pass

---

## Execution Strategy

### Parallel Execution Waves

```
Wave 1 (Start Immediately — 2 parallel tasks):
├── Task 1: Fix scanStartRect in color_detector.dart [quick]
└── Task 2: Add debug logs to home_screen.dart [quick]

Wave FINAL (After Wave 1):
└── Task F1: flutter analyze + flutter test verification
```

---

## TODOs

- [ ] 1. Fix scanStartRect in color_detector.dart

  **What to do**:
  In `D:\junqi_referee\lib\services\color_detector.dart`, lines 247-256:
  
  **Replace this block** (current):
  ```dart
      // T6: 用 cornerPoints 计算紧四边形外接矩形，用于更精确的雷达扫描起点
      // 雷达从紧贴文字线的框边缘开始扫描，比 OCR 框更准确
      final Rect scanStartRect;
      if (cornerPoints != null && cornerPoints.length >= 4) {
        scanStartRect = computeTightTextRegion(textRegion, cornerPoints);
        debugPrint('ColorDetector: tight scanStartRect=' + scanStartRect.toString());
      } else {
        scanStartRect = textRegion;
      }
      final pieceBounds = _findPieceBounds(buffer, width, height, scanStartRect, _lastTextHsv);
  ```
  
  **With this block** (fixed):
  ```dart
      // T6: 用 cornerPoints 计算紧四边形外接矩形（仅调试参考）。
      // 雷达扫描使用原始 textRegion（较宽 OCR 框）作为起始框，
      // 因为 tight rect 紧贴文字线，没有"底色稳定区"需要的缓冲空间。
      // 如果从 tight rect 边缘启动扫描，状态机无法建立稳定底色基线
      // （需要连续 ≥5px 低色差区域），导致雷达过早触发边界判定或误认文字阴影为边界。
      if (cornerPoints != null && cornerPoints.length >= 4) {
        final tightRect = computeTightTextRegion(textRegion, cornerPoints);
        debugPrint('ColorDetector: tightRect=' + tightRect.toString() + ' textRegion=' + textRegion.toString());
      }
      final pieceBounds = _findPieceBounds(buffer, width, height, textRegion, _lastTextHsv);
  ```

  **Key change**: `_findPieceBounds` receives `textRegion` (original OCR box) instead of `scanStartRect` (tight rect). Tight rect is still computed but only for debug logging.

  **Must NOT do**:
  - Do not change `_findPieceBounds` internals
  - Do not remove the tight rect computation (keep for debug)

  **Acceptance Criteria**:
  - [ ] `flutter analyze lib/services/color_detector.dart` → 0 errors
  - [ ] `flutter test` → all tests pass

  **QA Scenarios**:
  ```
  Scenario: Analyze check passes
    Tool: Bash
    Steps:
      1. Run: cd D:\junqi_referee && flutter analyze lib\services\color_detector.dart
    Expected Result: "No issues found" in output
    Evidence: .sisyphus/evidence/task-1-analyze.txt

  Scenario: Unit tests pass
    Tool: Bash
    Steps:
      1. Run: cd D:\junqi_referee && flutter test
    Expected Result: All tests pass (exit code 0)
    Evidence: .sisyphus/evidence/task-1-tests.txt
  ```

  **Commit**: YES (groups with Task 2)
  - Message: `fix(color-detector): use original textRegion for radar scan, not tight rect`
  - Files: `lib/services/color_detector.dart`
  - Pre-commit: `flutter analyze lib/services/color_detector.dart && flutter test`

- [ ] 2. Add debug logs to flip detection in home_screen.dart

  **What to do**:
  In `D:\junqi_referee\lib\screens\home_screen.dart`, add these 5 debugPrint statements at the indicated locations. **Do NOT change any logic.**

  **Location A** — Top of `_handleAccelerometerEvent` method (around L1530-1531):
  ```dart
  void _handleAccelerometerEvent(AccelerometerEvent event) {
    debugPrint('[Accel] event z=${event.z.toStringAsFixed(2)} wasFaceDown=$_wasFaceDown lastFlipTime=$_lastFlipTime state=$_state warEnded=$_warEnded');
    // 仅当游戏活跃且战争未结束时监测
    if (_warEnded || _state == AppState.welcome || !mounted) return;
  ```

  **Location B** — Face-down detection block (before `_wasFaceDown = true`, around L1540):
  ```dart
      if (_faceDownCount >= 3) {
        debugPrint('[Accel] FaceDown detected, setting _wasFaceDown=true (z=$z)');
        _wasFaceDown = true;
  ```

  **Location C** — Face-up detection block (before `_wasFaceDown = false`, around L1556):
  ```dart
      if (_pickingUpCount >= 3) {
        _pickingUpCount = 0;
        final elapsedMs = DateTime.now().difference(_lastFlipTime).inMilliseconds;
        debugPrint('[Accel] FaceUp check: elapsed=$elapsedMs ms cooldown=15000 state=$_state');
        _wasFaceDown = false;
  ```

  **Location D** — Entry of `_onFlipDetected()` (around L1575):
  ```dart
  void _onFlipDetected() {
    debugPrint('[Accel] _onFlipDetected() called, state=$_state');
    if (_warEnded || !mounted) return;
  ```

  **Location E** — Entry of `_continuePlaying()` (around L1455):
  ```dart
  void _continuePlaying() {
    debugPrint('[Accel] _continuePlaying() called, state=$_state');
  ```

  **Must NOT do**:
  - Do NOT change any logic, conditions, or control flow
  - Do NOT remove any existing code
  - Only add the 5 debugPrint lines

  **Acceptance Criteria**:
  - [ ] `flutter analyze lib/screens/home_screen.dart` → 0 errors
  - [ ] All 5 debugPrint statements present in file

  **QA Scenarios**:
  ```
  Scenario: Analyze check passes
    Tool: Bash
    Steps:
      1. Run: cd D:\junqi_referee && flutter analyze lib\screens\home_screen.dart
    Expected Result: "No issues found" in output
    Evidence: .sisyphus/evidence/task-2-analyze.txt

  Scenario: DebugPrint lines present (grep check)
    Tool: Bash
    Steps:
      1. Run: cd D:\junqi_referee && Select-String "\[Accel\]" lib\screens\home_screen.dart | Measure-Object | % { $_.Count }
    Expected Result: At least 5 matches
    Evidence: .sisyphus/evidence/task-2-grep.txt
  ```

  **Commit**: YES (groups with Task 1)
  - Message: `fix(color-detector): use original textRegion for radar scan, not tight rect`
  - Files: `lib/services/color_detector.dart lib/screens/home_screen.dart`
  - Pre-commit: `flutter analyze && flutter test`

---

## Final Verification Wave

- [ ] F1. **Plan Compliance Audit** — `oracle`
  Verify both files changed correctly. Read the modified regions and confirm:
  - color_detector.dart: `_findPieceBounds` receives `textRegion` instead of `scanStartRect`
  - home_screen.dart: All 5 debugPrint lines present, no logic changed
  Output: `VERDICT: APPROVE/REJECT`

- [ ] F2. **Code Quality Review** — `unspecified-high`
  Run `flutter analyze` + `flutter test`. Both must pass.
  Output: `Analyze [PASS/FAIL] | Tests [N pass/N fail] | VERDICT`

- [ ] F3. **Real Manual QA** — `unspecified-high`
  Verify the fix works conceptually by reading the code. (Can't run on device in CI.)
  Output: `VERDICT: APPROVE/REJECT`

- [ ] F4. **Scope Fidelity Check** — `deep`
  Verify only the specified changes were made, nothing else.
  Output: `Tasks [2/2 compliant] | Contamination [CLEAN/..] | VERDICT`

---

## Commit Strategy

- **1+2**: `fix(color-detector): use original textRegion for radar scan, not tight rect`
  Files: `lib/services/color_detector.dart lib/screens/home_screen.dart`
  Pre-commit: `flutter analyze && flutter test`

---

## Success Criteria

### Verification Commands
```bash
cd D:\junqi_referee
flutter analyze lib/services/color_detector.dart  # Expected: No issues found
flutter analyze lib/screens/home_screen.dart        # Expected: No issues found
flutter test                                         # Expected: All tests pass
```

### Final Checklist
- [ ] `flutter analyze` — 0 errors
- [ ] `flutter test` — all pass
- [ ] scanStartRect fix applied
- [ ] 5 debugPrint lines added
