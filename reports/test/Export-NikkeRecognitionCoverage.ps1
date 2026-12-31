[CmdletBinding()]
param([string]$Frames)
$ErrorActionPreference='Stop'
if (-not $Frames) { $Frames=Join-Path $PSScriptRoot 'frames' }
$historical=(Get-Content -LiteralPath (Join-Path $Frames 'recognition-All.json') -Raw -Encoding UTF8 | ConvertFrom-Json).cases
$digits=(Get-Content -LiteralPath (Join-Path $Frames 'recognition-Digits.json') -Raw -Encoding UTF8 | ConvertFrom-Json).cases

# Position is one-based from the left within one field. Keep real-source hashes
# distinct from the number of resizes, shifts and newly composed strings.
$coverage=@{}
$totals=@{}
function Add-Bucket($Table,$Key,$Properties,$Case,$Synthetic) {
    if (-not $Table.ContainsKey($Key)) {
        $Table[$Key]=[ordered]@{
            fields=$Properties; sources=@{}; cases=0; ok=0; wrong=0; refused=0; blocked=0
            firstOcr=0; ocrCases=0; reviewed=0
        }
    }
    $item=$Table[$Key]
    if (-not $Synthetic) { $item.sources[$Case.source]=1 }
    $item.cases++
    $item[$Case.result]++
    if ($Case.firstOcr -is [bool]) {
        $item.ocrCases++
        if ($Case.firstOcr) { $item.firstOcr++ }
    }
    if ($Case.reread -or $Case.reason -eq 'pixel-review') { $item.reviewed++ }
}
foreach ($row in @($historical)+@($digits)) {
    $kind=if ($row.kind) { $row.kind } else { 'history' }
    $artificial=$kind -in 'shifted','generated'
    $width=if ($row.width) { $row.width }
        elseif ($row.variant -match '^(?:w|Skills-|Detail-)?([1-4]\d{3})(?:-|$)' -and $row.suite -ne 'ItemIcon') { [int]$Matches[1] }
        else { 'unknown' }
    $suite=[string]$row.suite
    Add-Bucket $totals "$suite/$kind" ([ordered]@{suite=$suite;kind=$kind}) $row $artificial
    if ($row.expected -eq 'reject') { continue }
    $series=switch -Regex ($suite) {
        '^Synchronizer$' { '同步器 金色宽体' }
        '^Outpost$' { '防御等级 白色宽体','信用点 金色窄体','战斗数据辑 蓝色窄体','芯尘 红色窄体' }
        '^Rate' { '信用点 金色窄体','战斗数据辑 蓝色窄体','芯尘 红色窄体' }
        '^(Skill|Scaled)$' { '技能1 白色徽标','技能2 白色徽标','技能3 白色徽标' }
        '^Skill([123])$' { "技能$($Matches[1]) 白色徽标" }
        '^(Quantity|Supply|Material|Consumable)$' { '持有数 灰色正文' }
    }
    if (-not $series) { continue }
    $parts=([string]$row.expected).Split('/')
    if ($parts.Count -ne @($series).Count) { throw "$suite 样本字段数量不匹配。" }
    for ($j=0;$j -lt $parts.Count;$j++) {
        $module,$font=(@($series)[$j]).Split(' ')
        for ($i=0;$i -lt $parts[$j].Length;$i++) {
            $d=[string]$parts[$j][$i]
            $attrs=[ordered]@{module=$module;font=$font;digit=$d;position=($i+1);length=$parts[$j].Length;width=$width;kind=$kind}
            Add-Bucket $coverage ($attrs.Values -join '/') $attrs $row $artificial
        }
    }
}
function Get-ReportRows($Table) {
    foreach ($key in ($Table.Keys | Sort-Object)) {
        $entry=$Table[$key]
        $out=$entry.fields
        $out.sources=$entry.sources.Count
        foreach ($name in 'cases','ok','wrong','refused','blocked','firstOcr','ocrCases','reviewed') {
            $out[$name]=$entry[$name]
        }
        [pscustomobject]$out
    }
}
# Results describe the whole read containing that position, not a guessed
# attribution of a rejected string to one particular digit.
Get-ReportRows $coverage | Export-Csv -LiteralPath (Join-Path $Frames 'digit-coverage.csv') -NoTypeInformation -Encoding UTF8
Get-ReportRows $totals | Export-Csv -LiteralPath (Join-Path $Frames 'recognition-summary.csv') -NoTypeInformation -Encoding UTF8
"已统计 $($coverage.Count) 种字段、字体、数字、位置、位数、窗口宽度和来源组合。"
