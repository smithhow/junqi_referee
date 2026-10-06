# 回放结果核验器（带真值断言 + 改动前后差分）
#
# 用法:
#   powershell -File tools\replay_verify.ps1 -Replay <REPLAY输出.txt> -Label after
#   powershell -File tools\replay_verify.ps1 -Replay <REPLAY输出.txt> -Label after -Baseline <改动前.txt>
#
# 输入: 设备端 integration_test/replay_all_test.dart 打印的 REPLAY|名|n=N|棋子,棋子 行
# 真值: tools\replay_truth.csv  (image,expected ; expected 为 军衔/底色/字色 用 ; 分隔)
#
# 判定:
#   PASS = 检出的棋子多重集 == 真值多重集
#   PART = 检出的棋子多重集 != 真值, 但至少 1 颗与真值吻合
#   FAIL = 一颗都没吻合 (含 n=0 全漏)
param(
  [Parameter(Mandatory = $true)][string]$Replay,
  [string]$Label = 'run',
  [string]$Baseline = '',
  [string]$Truth = '',
  [string]$OutDir = 'C:\Users\Administrator\junqi_phone_pull_20260904\replay'
)

$ErrorActionPreference = 'Stop'
if ($Truth -eq '') { $Truth = Join-Path (Split-Path -Parent $MyInvocation.MyCommand.Path) 'replay_truth.csv' }
if (-not (Test-Path $Replay)) { throw "找不到回放输出: $Replay" }
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Force -Path $OutDir | Out-Null }

# ---------- 1. 解析回放输出 ----------
$actual = [ordered]@{}
foreach ($raw in [System.IO.File]::ReadAllLines($Replay)) {
  $line = $raw.Trim()
  if ($line -notlike 'REPLAY|*') { continue }
  $parts = $line -split '\|'
  if ($parts.Count -lt 3) { continue }
  $name = $parts[1]
  $nField = $parts[2]                       # "n=2" 或 "ERROR"
  $desc = if ($parts.Count -ge 4) { $parts[3] } else { '' }
  $pieces = @()
  if ($desc -ne '' -and $desc -ne 'ERROR') {
    $pieces = @($desc -split ',' | Where-Object { $_.Trim() -ne '' } | ForEach-Object { $_.Trim() })
  }
  $actual[$name] = [pscustomobject]@{ Name = $name; NField = $nField; Pieces = $pieces }
}

# ---------- 2. 读真值 ----------
$truthMap = [ordered]@{}
foreach ($raw in [System.IO.File]::ReadAllLines($Truth)) {
  $line = $raw.Trim()
  if ($line -eq '' -or $line.StartsWith('image,')) { continue }
  $c = $line -split ','
  if ($c.Count -lt 2) { continue }
  $exp = @($c[1] -split ';' | Where-Object { $_.Trim() -ne '' } | ForEach-Object { $_.Trim() } | Sort-Object)
  $truthMap[$c[0].Trim()] = $exp
}

# ---------- 3. 逐张判定 ----------
# 判定桶（与交接文档口径一致，另加一个"检出了但全错"的桶）：
#   PASS  = 检出的棋子多重集 == 真值多重集
#   PART  = 有检出，且至少 1 颗与真值吻合（其余错/多/少）
#   WRONG = 有检出，但一颗都没对上真值
#   MISS  = n=0 全漏
function Get-Verdict($exp, $got) {
  if ($exp.Count -eq 0) { return 'WRONG' }
  if ($got.Count -eq 0) { return 'MISS' }
  $pool = [System.Collections.ArrayList]@($got)
  $hit = 0
  foreach ($e in $exp) {
    $idx = $pool.IndexOf($e)
    if ($idx -ge 0) { $pool.RemoveAt($idx); $hit++ }
  }
  if ($hit -eq $exp.Count -and $pool.Count -eq 0) { return 'PASS' }
  if ($hit -gt 0) { return 'PART' }
  return 'WRONG'
}

$rows = [System.Collections.ArrayList]@()
foreach ($name in $truthMap.Keys) {
  $exp = $truthMap[$name]
  $got = if ($actual.Contains($name)) { $actual[$name].Pieces } else { @() }
  $v = Get-Verdict $exp $got
  [void]$rows.Add([pscustomobject]@{
    Image     = $name
    Verdict   = $v
    Expected  = ($exp -join ';')
    Actual    = ($got -join ';')
    Missing   = (@($exp | Where-Object { $got -notcontains $_ }) -join ';')
    Spurious  = (@($got | Where-Object { $exp -notcontains $_ }) -join ';')
  })
}
# 回放里有、但真值表没有的图（应为空）
foreach ($name in $actual.Keys) {
  if (-not $truthMap.Contains($name)) {
    [void]$rows.Add([pscustomobject]@{
      Image = $name; Verdict = 'NOTRUTH'; Expected = ''; Actual = ($actual[$name].Pieces -join ';')
      Missing = ''; Spurious = ''
    })
  }
}

# ---------- 4. 输出判定文件 ----------
$verdictPath = Join-Path $OutDir "verdict_$Label.txt"
$rows | ForEach-Object {
  '{0,-8} {1,-62} => {2}' -f $_.Verdict, $_.Actual, $_.Image
} | Set-Content -Path $verdictPath -Encoding UTF8

$summary = [ordered]@{
  Label     = $Label
  Total     = ($rows | Where-Object { $_.Verdict -ne 'NOTRUTH' }).Count
  PASS      = @($rows | Where-Object { $_.Verdict -eq 'PASS' }).Count
  PART      = @($rows | Where-Object { $_.Verdict -eq 'PART' }).Count
  WRONG     = @($rows | Where-Object { $_.Verdict -eq 'WRONG' }).Count
  MISS      = @($rows | Where-Object { $_.Verdict -eq 'MISS' }).Count
  NOTRUTH   = @($rows | Where-Object { $_.Verdict -eq 'NOTRUTH' }).Count
  Replayed  = $actual.Count
  VerdictFile = $verdictPath
}
$summary.GetEnumerator() | ForEach-Object { '{0,-12} {1}' -f $_.Key, $_.Value }
$summary | ConvertTo-Json | Set-Content -Path (Join-Path $OutDir "summary_$Label.json") -Encoding UTF8

# ---------- 5. 改动前后差分 ----------
if ($Baseline -ne '') {
  if (-not (Test-Path $Baseline)) { throw "找不到基线: $Baseline" }
  $base = [ordered]@{}
  foreach ($raw in [System.IO.File]::ReadAllLines($Baseline)) {
    $line = $raw.Trim()
    if ($line -notlike 'REPLAY|*') { continue }
    $parts = $line -split '\|'
    if ($parts.Count -lt 3) { continue }
    $desc = if ($parts.Count -ge 4) { $parts[3] } else { '' }
    $base[$parts[1]] = @($desc -split ',' | Where-Object { $_.Trim() -ne '' } | ForEach-Object { $_.Trim() })
  }
  $baseV = [ordered]@{}
  foreach ($name in $truthMap.Keys) {
    $baseV[$name] = if ($base.Contains($name)) { Get-Verdict $truthMap[$name] $base[$name] } else { 'MISS' }
  }

  $changedBetter = [System.Collections.ArrayList]@()
  $changedWorse  = [System.Collections.ArrayList]@()
  $changedSame   = [System.Collections.ArrayList]@()
  foreach ($r in $rows) {
    if ($r.Verdict -eq 'NOTRUTH') { continue }
    $b = $baseV[$r.Image]
    $a = $r.Verdict
    if ($b -eq $a) {
      [void]$changedSame.Add($r.Image)
    } else {
      $rank = @{ MISS = 0; WRONG = 1; PART = 2; PASS = 3 }
      $entry = '{0,-6} -> {1,-6} {2,-62} => {3}' -f $b, $a, $r.Actual, $r.Image
      if ($rank[$a] -gt $rank[$b]) { [void]$changedBetter.Add($entry) } else { [void]$changedWorse.Add($entry) }
    }
  }
  $rank = @{ MISS = 0; WRONG = 1; PART = 2; PASS = 3 }
  $cnt = { param($v, $k) @($v | Where-Object { $_ -eq $k }).Count }
  $diffPath = Join-Path $OutDir "diff_$Label.txt"
  $out = @()
  $out += "=== 差分: 基线 -> $Label ==="
  $out += "判定桶排序: PASS(3) > PART(2) > WRONG(1) > MISS(0)"
  $out += "基线: PASS=$(& $cnt $baseV.Values 'PASS') PART=$(& $cnt $baseV.Values 'PART') WRONG=$(& $cnt $baseV.Values 'WRONG') MISS=$(& $cnt $baseV.Values 'MISS')"
  $out += "$Label : PASS=$($summary.PASS) PART=$($summary.PART) WRONG=$($summary.WRONG) MISS=$($summary.MISS)"
  $out += ""
  $out += "--- 变好 ($($changedBetter.Count)) ---"
  $out += $changedBetter
  $out += ""
  $out += "--- 变差/回归 ($($changedWorse.Count)) ---"
  $out += $changedWorse
  $out += ""
  $out += "--- 判定未变 ($($changedSame.Count)) ---"
  $out += $changedSame
  $out | Set-Content -Path $diffPath -Encoding UTF8
  ""
  "变好=$($changedBetter.Count)  回归=$($changedWorse.Count)  未变=$($changedSame.Count)  ->  $diffPath"
  if ($changedWorse.Count -gt 0) { "!! 存在回归，见上表" }
}
