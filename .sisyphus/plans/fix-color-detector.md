# Fix: `color_detector.dart` — Reorder local functions & remove extra brace

## TL;DR

> **Quick Summary**: Fix two structural issues in `lib/services/color_detector.dart` that cause a `referenced_before_declaration` error (local function used before declaration) and a broken brace structure (extra `}`) that cascades into dead code warnings and build failure.
>
> **Deliverables**:
> - `lib/services/color_detector.dart` — one file, two edits
>
> **Estimated Effort**: Quick (~5 min)
> **Parallel Execution**: NO — single file, sequential edits
> **Critical Path**: Reorder function → Remove extra brace → `flutter analyze` pass

---

## Context

### Original Request
Finish fixing the structural issues in the refactored `color_detector.dart` after we extracted nested methods into class-level methods.

### Current State
The file has been restructured from 483 → 855 lines, adding missing helper methods (`_saveDebugImage`, `_drawRect`, `_setPixel`, `_drawLine`) and classes (`HSVColor`, `_BrightnessPixel`). But two issues remain:

1. **`_isCloseToTextColor` used before declaration** (line 513 → line 527): This local function is nested inside `analyzeColor()` alongside `_sampleBgPixels`, but called before it's defined. Dart requires local function declarations to precede their use.

2. **Extra `}`** (line 542): Orphaned closing brace between `_isCloseToTextColor`'s closing `}` and `_classifyColors`. Likely from the extraction script miscalculating brace depth.

### Metis Review
N/A — small, well-scoped fix.

---

## Work Objectives

### Core Objective
Make `flutter analyze` pass with zero errors on `color_detector.dart`.

### Concrete Deliverables
- `lib/services/color_detector.dart` — error-free

### Definition of Done
- [ ] `flutter analyze` reports 0 errors on `color_detector.dart`

### Must Have
- Move `_isCloseToTextColor` (lines 525-540) to before `_sampleBgPixels`
- Remove the extra `}` at line 542

### Must NOT Have
- Do NOT change any logic, naming, or behavior
- Do NOT touch other files

---

## Verification Strategy

### Test Decision
- **Infrastructure exists**: YES (Flutter test)
- **Automated tests**: None needed — structural fix only
- **Verification**: `flutter analyze 2>&1`

### QA Policy
Single verification command after both edits.

---

## Execution Strategy

Single sequential task: two edits, one file.

---

## TODOs

- [ ] 1. Fix `color_detector.dart` — reorder function & remove extra brace

  **What to do**:

  **Edit 1** — Move `_isCloseToTextColor` before `_sampleBgPixels`:
  - Read the file: `D:\junqi_referee\lib\services\color_detector.dart`
  - Find the `_isCloseToTextColor` function (starts at `  /// 判断像素 HSV 是否接近已知文字色。`)
  - Find `_sampleBgPixels` (starts at `  /// 在文字框邻域采样底色像素。`)
  - Swap them: place `_isCloseToTextColor` BEFORE `_sampleBgPixels`
  - Correct insertion point is right after the catch block's closing `    }` (4-space indent)

  Current structure:
  ```
    }        ← catch close (4-space indent, line 443)

  /// 在文字框邻域采样底色像素。      ← _sampleBgPixels doc comment (2-space, line 445)
  List<_ColorSample> _sampleBgPixels(
  ...
  }                                   ← _sampleBgPixels close (line 523)

  /// 判断像素 HSV 是否接近已知文字色。  ← _isCloseToTextColor doc comment (line 525)
  bool _isCloseToTextColor(...) {
  ...
  }                                   ← _isCloseToTextColor close (line 540)
  ```

  Target structure:
  ```
    }        ← catch close (4-space indent)

  /// 判断像素 HSV 是否接近已知文字色。  ← _isCloseToTextColor doc comment (MOVED HERE)
  bool _isCloseToTextColor(...) {
  ...
  }

  /// 在文字框邻域采样底色像素。      ← _sampleBgPixels doc comment
  List<_ColorSample> _sampleBgPixels(
  ...
  }
  ```

  **Edit 2** — Remove the extra `}`:
  - After `_isCloseToTextColor`'s closing `}`, there's a blank line, then `  }` (extra), then another blank line, then `_classifyColors`
  - Remove the extra `  }` line

  After Edit 1 + Edit 2, the transition from `_sampleBgPixels` to `_classifyColors` should be:
  ```
    return samples;
  }              ← _sampleBgPixels close

  /// 分类一组HSV颜色样本。           ← _classifyColors doc comment
  _ColorVoteResult _classifyColors(List<HSVColor> colors) {
  ```

  **Recommended Agent Profile**:
  > Structural file edits — straightforward but requires careful string matching.
  - **Category**: `unspecified-low` (simple text edits)
  - **Skills**: `[]` (no special skills needed)

  **Parallelization**:
  - **Can Run In Parallel**: NO
  - **Blocks**: None (final task)
  - **Blocked By**: None (only task)

  **References**:
  - The file itself: `lib/services/color_detector.dart` — work from current state

  **Acceptance Criteria**:

  - [ ] `cd D:\junqi_referee; flutter analyze 2>&1` — no errors related to color_detector.dart
  - [ ] Brace balance verified: `{` count == `}` count in the file

  **QA Scenarios**:

  ```
  Scenario: Verify flutter analyze passes
    Tool: Bash
    Preconditions: None
    Steps:
      1. cd D:\junqi_referee
      2. flutter analyze 2>&1
    Expected Result: Output contains "No issues found" or only pre-existing info-level messages. Zero errors.
    Failure Indicators: Any "error" mentioning color_detector.dart
    Evidence: .sisyphus/evidence/flutter-analyze-pass.txt

  Scenario: Verify brace balance
    Tool: Bash
    Preconditions: None
    Steps:
      1. Count { and } in the file
    Expected Result: Equal number of opening and closing braces
    Failure Indicators: Mismatch
    Evidence: .sisyphus/evidence/brace-balance.txt
  ```

  **Evidence to Capture**:
  - [ ] `.sisyphus/evidence/flutter-analyze-pass.txt`
  - [ ] `.sisyphus/evidence/brace-balance.txt`

  **Commit**: YES
  - Message: `fix(color_detector): reorder local function before use and remove extra brace`
  - Files: `lib/services/color_detector.dart`
  - Pre-commit: `flutter analyze`

---

## Success Criteria

### Verification Commands
```bash
cd D:\junqi_referee && flutter analyze 2>&1
```

### Final Checklist
- [ ] 0 errors on `color_detector.dart`
- [ ] Brace balance: { == }
