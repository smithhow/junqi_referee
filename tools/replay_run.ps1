# 单个变体的完整回放循环：install -> 注入 replay_in -> 设备端回放 -> 落盘输出
# 用法: powershell -File tools\replay_run.ps1 -Label after
param(
  [Parameter(Mandatory = $true)][string]$Label,
  [string]$Device = 'be83d2fd',
  [string]$Test = 'integration_test/replay_all_test.dart',
  [string]$OutDir = 'C:\Users\Administrator\junqi_phone_pull_20260904\replay'
)
$ErrorActionPreference = 'Stop'
$root = 'D:\junqi_referee'
Set-Location $root
$flutter = 'D:\flutter\bin\flutter.bat'
$adb = 'C:\Users\Administrator\AppData\Local\Android\Sdk\platform-tools\adb.exe'
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Force -Path $OutDir | Out-Null }

Write-Host "[1/4] 唤醒 + 常亮"
& $adb shell input keyevent KEYCODE_WAKEUP
& $adb shell svc power stayon true

Write-Host "[2/4] flutter install（注意：install 后 app_flutter 才存在）"
& $flutter install -d $Device --debug
if ($LASTEXITCODE -ne 0) { throw "flutter install 失败 exit=$LASTEXITCODE" }

Write-Host "[3/4] 注入 replay_in 到 app_flutter"
& $adb shell run-as com.junqi.junqi_referee mkdir -p app_flutter/replay_in
& $adb shell run-as com.junqi.junqi_referee cp -r /data/local/tmp/replay_in/. app_flutter/replay_in/
$n = (& $adb shell run-as com.junqi.junqi_referee ls app_flutter/replay_in | Measure-Object -Line).Lines
Write-Host "  注入 $n 个文件"
if ($n -lt 40) { throw "注入数量异常: $n" }

Write-Host "[4/4] 设备端回放"
$outTxt = Join-Path $OutDir "replay_$Label.txt"
if (Test-Path $outTxt) { Remove-Item $outTxt }
$logTxt = Join-Path $OutDir "replay_$Label.log"
& cmd /c "cd /d D:\junqi_referee && `"$flutter`" test $Test -d $Device --reporter expanded > `"$logTxt`" 2>&1"
$code = $LASTEXITCODE
Write-Host "  flutter test exit=$code (测试结束会卸载 App，属正常)"

# 从日志中抽取 REPLAY 段。dart print 与 flutter test reporter 的输出在
# 同一行交错，REPLAY 段不一定在行首，所以按整段正则抓取。
$text = [System.IO.File]::ReadAllText($logTxt)
$text = $text -replace "`e\[[0-9;]*[A-Za-z]", ''
$lines = @()
foreach ($m in [regex]::Matches($text, 'REPLAY\|([^|\r\n]+)\|([^|\r\n]*)\|([^\r\n]*)')) {
  $lines += ('REPLAY|{0}|{1}|{2}' -f $m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value.Trim())
}
$lines | Set-Content -Path $outTxt -Encoding UTF8
Write-Host "  抽取 REPLAY 行: $($lines.Count)"
if ($lines.Count -lt 40) { Write-Host "  !! 行数偏少：$($lines.Count) —— 详见 $logTxt" }
Write-Host "完成 -> $outTxt"
