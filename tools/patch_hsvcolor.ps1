$f = 'D:\junqi_referee\lib\services\color_detector.dart'
$enc = New-Object System.Text.UTF8Encoding($true)
$lines = [System.Collections.ArrayList]@([System.IO.File]::ReadAllLines($f, $enc))
$start = 1922 - 1
$end = 1973 - 1
if ($lines[$start] -notmatch 'Simple HSV color representation') { throw "起始行不匹配: $($lines[$start])" }
if ($lines[$end] -ne '}') { throw "结束行不匹配: [$($lines[$end])]" }
$lines.RemoveRange($start, $end - $start + 1)
# 移除后紧跟的空行也清一个，保持格式
if ($lines[$start] -eq '' -and $lines[$start + 1] -eq '') { $lines.RemoveAt($start) }
[System.IO.File]::WriteAllLines($f, [string[]]$lines, $enc)
"removed local HSVColor; new total=$($lines.Count)"
