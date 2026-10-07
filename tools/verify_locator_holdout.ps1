# 按配色组留出验证：把 4 组配色各自单独统计 PASS/少子/过检。
# 目的：确认定位器的收益不是过拟合到某一组配色。
param(
  [Parameter(Mandatory=$true)][string]$Replay,
  [string]$Truth = 'D:\junqi_referee\junqi_refereeimages\replay_truth_real.csv'
)
$ErrorActionPreference = 'Stop'
$truthMap = @{}
foreach ($l in [System.IO.File]::ReadAllLines($Truth)) {
  if ($l -eq '' -or $l.StartsWith('image,')) { continue }
  $c = $l -split ','
  if ($c.Count -lt 2) { continue }
  $bgs = @($c[1] -split ';' | ForEach-Object { ($_ -split '/')[1] } | Sort-Object)
  $truthMap[$c[0].Trim()] = @{
    Exp  = @($c[1] -split ';' | ForEach-Object { $_.Trim() })
    Group = ($bgs -join '+')
  }
}
$stat = @{}
foreach ($l in [System.IO.File]::ReadAllLines($Replay)) {
  if ($l -notmatch '^REPLAY\|([^|]+)\|n=(\d+)\|(.*)$') { continue }
  $name = $Matches[1]; $desc = $Matches[3].Trim()
  if (-not $truthMap.ContainsKey($name)) { continue }
  $exp = $truthMap[$name].Exp
  $act = @()
  if ($desc -ne '' -and $desc -ne 'ERROR') {
    $act = @($desc -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' })
  }
  $g = $truthMap[$name].Group
  if (-not $stat.ContainsKey($g)) { $stat[$g] = @{ n = 0; pass = 0; short = 0; over = 0 } }
  $s = $stat[$g]; $s.n++
  if ((Compare-Object @($act | Sort-Object) @($exp | Sort-Object)).Count -eq 0) { $s.pass++ }
  if ($act.Count -lt $exp.Count) { $s.short++ }
  if ($act.Count -gt $exp.Count) { $s.over++ }
}
'{0,-16} {1,5} {2,7} {3,7} {4,7}' -f '配色组', '张数', 'PASS', '少子', '过检'
'-' * 50
foreach ($g in ($stat.Keys | Sort-Object)) {
  $s = $stat[$g]
  '{0,-16} {1,5} {2,7} {3,7} {4,7}' -f $g, $s.n, $s.pass, $s.short, $s.over
}
