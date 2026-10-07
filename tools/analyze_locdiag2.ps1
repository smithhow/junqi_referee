param(
  [string]$Log = 'C:\Users\Administrator\junqi_phone_pull_20260904\replay\replay_locdiag2.log',
  [string]$Truth = 'D:\junqi_referee\junqi_refereeimages\replay_truth_real.csv'
)
$ErrorActionPreference = 'Stop'
$text = [IO.File]::ReadAllText($Log)
$text = $text -replace "`e\[[0-9;]*[A-Za-z]", ''

# truth: name -> list of rank tokens
$truthMap = [ordered]@{}
foreach ($l in [IO.File]::ReadAllLines($Truth)) {
  if ($l -eq '' -or $l.StartsWith('image,')) { continue }
  $c = $l -split ','
  if ($c.Count -lt 2) { continue }
  $truthMap[$c[0].Trim()] = @($c[1] -split ';' | ForEach-Object { ($_ -split '/')[0] } | Where-Object { $_ -ne '' })
}

# LOCDIAG2: per photo, valid ranks observed in top-12
$obs = @{}
foreach ($m in [regex]::Matches($text, 'LOCDIAG2\|([^|\r\n]+)\|i=(\d+)\|box=([^|]*)\|area=(\d+)\|score=([^|]*)\|ocr="([^"]*)"\|rank=([^|\r\n]*)')) {
  $name = $m.Groups[1].Value
  $rank = $m.Groups[7].Value.Trim()
  if (-not $obs.ContainsKey($name)) { $obs[$name] = @() }
  if ($rank -ne '-' -and $rank -ne '') { $obs[$name] = @($obs[$name]) + $rank }
}

# LOCSUM: pair + confirmed
$pairMap = @{}
foreach ($m in [regex]::Matches($text, 'LOCSUM\|([^|\r\n]+)\|confirmed=(\d+)\|pair=([YN])')) {
  $pairMap[$m.Groups[1].Value] = @{ conf = [int]$m.Groups[2].Value; pair = $m.Groups[3].Value }
}

# LOCDIAG2B: dedup comparison
$dup = @()
foreach ($m in [regex]::Matches($text, 'LOCDIAG2B\|([^|\r\n]+)\|t05_suppress=(\d+)\|t05_top=(\d+)\|t05_conf=(\d+)\|t03_suppress=(\d+)\|t03_top=(\d+)\|t03_conf=(\d+)')) {
  $dup += [pscustomobject]@{
    name = $m.Groups[1].Value
    t05s = [int]$m.Groups[2].Value; t05t = [int]$m.Groups[3].Value; t05c = [int]$m.Groups[4].Value
    t03s = [int]$m.Groups[5].Value; t03t = [int]$m.Groups[6].Value; t03c = [int]$m.Groups[7].Value
  }
}

function MatchCount($exp, $got) {
  $pool = [System.Collections.ArrayList]@($got)
  $n = 0
  foreach ($e in $exp) { $idx = $pool.IndexOf($e); if ($idx -ge 0) { $pool.RemoveAt($idx); $n++ } }
  return $n
}
function Median($vals) {
  $s = @($vals | Sort-Object)
  if ($s.Count -eq 0) { return 'n/a' }
  return $s[[int][math]::Floor($s.Count / 2)]
}

$bN = @{ 0 = 0; 1 = 0; 2 = 0 }
$bY = @{ 0 = 0; 1 = 0; 2 = 0 }
$detailN = @()
foreach ($name in $truthMap.Keys) {
  if (-not $pairMap.ContainsKey($name)) { continue }
  $exp = @($truthMap[$name])
  $got = if ($obs.ContainsKey($name)) { @($obs[$name]) } else { @() }
  $mc = MatchCount $exp $got
  $p = $pairMap[$name].pair
  if ($p -eq 'N') {
    $bN[$mc]++
    $detailN += [pscustomobject]@{ name = $name; match = $mc; conf = $pairMap[$name].conf; validRanks = ($got -join ',') }
  } else { $bY[$mc]++ }
}

"=== photos with LOCSUM: $($pairMap.Count)  (truth rows: $($truthMap.Count)) ==="
""
"=== pair=N ($($bN[0]+$bN[1]+$bN[2])) bucketed by #correct-ranks-in-top12 ==="
"  match=0 (correct rank ABSENT from top12)      : $($bN[0])"
"  match=1 (only one correct rank present)        : $($bN[1])"
"  match=2 (both correct ranks present)           : $($bN[2])"
""
"=== pair=Y ($($bY[0]+$bY[1]+$bY[2])) ==="
"  match=0: $($bY[0])   match=1: $($bY[1])   match=2: $($bY[2])"
""
"=== pair=N detail ==="
$detailN | Sort-Object match, name | Format-Table name, match, conf, validRanks -AutoSize
""
"=== dedup 0.5 vs 0.3 (N=$($dup.Count)) ==="
"  t05_suppress  med=$((Median ($dup | ForEach-Object { $_.t05s })))   t03_suppress med=$((Median ($dup | ForEach-Object { $_.t03s })))"
"  t05_top       med=$((Median ($dup | ForEach-Object { $_.t05t })))   t03_top      med=$((Median ($dup | ForEach-Object { $_.t03t })))"
"  t05_conf      med=$((Median ($dup | ForEach-Object { $_.t05c })))   t03_conf     med=$((Median ($dup | ForEach-Object { $_.t03c })))"
$gt = @($dup | Where-Object { $_.t03c -gt $_.t05c }).Count
$lt = @($dup | Where-Object { $_.t03c -lt $_.t05c }).Count
$eq = @($dup | Where-Object { $_.t03c -eq $_.t05c }).Count
"  photos t03_conf > t05_conf : $gt"
"  photos t03_conf < t05_conf : $lt"
"  photos t03_conf = t05_conf : $eq"
"  t03_conf==2 count: $(@($dup | Where-Object { $_.t03c -eq 2 }).Count)   t05_conf==2 count: $(@($dup | Where-Object { $_.t05c -eq 2 }).Count)"
""
"=== confirmed distribution ==="
"  -- t05 (LOCSUM) --"
$dup | Group-Object t05c | Sort-Object { [int]$_.Name } | ForEach-Object { "  t05_conf=$($_.Name): $($_.Count)" }
"  -- t03 (LOCDIAG2B) --"
$dup | Group-Object t03c | Sort-Object { [int]$_.Name } | ForEach-Object { "  t03_conf=$($_.Name): $($_.Count)" }
""
"=== distinct-rank photos (commander + battalionCommander), 12 ==="
foreach ($name in $truthMap.Keys) {
  $r = @($truthMap[$name])
  if (($r -contains 'commander') -and ($r -contains 'battalionCommander')) {
    $d = $dup | Where-Object { $_.name -eq $name }
    "  {0} pair={1} t05_conf={2} t03_conf={3}" -f $name, $pairMap[$name].pair, $pairMap[$name].conf, $d.t03c
  }
}
""
"=== per-candidate geometry (pair=N, distinct-rank) ==="
foreach ($name in $truthMap.Keys) {
  $r = @($truthMap[$name])
  if (-not (($r -contains 'commander') -and ($r -contains 'battalionCommander'))) { continue }
  if ($pairMap[$name].pair -ne 'N') { continue }
  "  --- $name ---"
  $pat = 'LOCDIAG2\|' + [regex]::Escape($name) + '\|i=(\d+)\|box=([^|]*)\|area=(\d+)\|score=([^|]*)\|ocr="([^"]*)"\|rank=([^|\r\n]*)'
  foreach ($m in [regex]::Matches($text, $pat)) {
    $rk = $m.Groups[6].Value.Trim()
    if ($rk -eq '-' -or $rk -eq '') { continue }
    "    i={0} box={1} area={2} rank={3}" -f $m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value, $rk
  }
}
