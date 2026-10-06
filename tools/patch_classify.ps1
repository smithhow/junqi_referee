$f = 'D:\junqi_referee\lib\services\color_detector.dart'
$snippet = 'C:\Users\ADMINI~1\AppData\Local\Temp\opencode\classify_replacement.txt'
$enc = New-Object System.Text.UTF8Encoding($true)
$lines = [System.Collections.ArrayList]@([System.IO.File]::ReadAllLines($f, $enc))
# 片段末尾自带换行 -> 去掉最后一行空串
$rep = [System.Collections.ArrayList]@([System.IO.File]::ReadAllLines($snippet, $enc))
while ($rep.Count -gt 0 -and $rep[$rep.Count - 1] -eq '') { $rep.RemoveAt($rep.Count - 1) }

$start = 1060 - 1
$end = 1209 - 1
if ($lines[$start] -notmatch '_ColorVoteResult _classifyColors') { throw "起始行不匹配: $($lines[$start])" }
if ($lines[$end] -ne '  }') { throw "结束行不匹配: [$($lines[$end])]" }

$lines.RemoveRange($start, $end - $start + 1)
$lines.InsertRange($start, [string[]]$rep)
[System.IO.File]::WriteAllLines($f, [string[]]$lines, $enc)
"spliced: new total=$($lines.Count)  插入 $(( 1210 - 1060 )) 行 -> $($rep.Count) 行"
