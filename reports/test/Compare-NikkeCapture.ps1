[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Actual,
    [string]$Reference
)
$ErrorActionPreference = 'Stop'
if (-not $Reference) { $Reference = Join-Path $PSScriptRoot 'nikke-front-five-2026-12-07.json' }
$referenceRecords = @( (Get-Content -LiteralPath $Reference -Raw -Encoding UTF8 | ConvertFrom-Json).characters )
$actualRecords = @( (Get-Content -LiteralPath $Actual -Raw -Encoding UTF8 | ConvertFrom-Json).characters )
if ($actualRecords.Count -ne $referenceRecords.Count) {
    throw "角色数量不一致。基准 $($referenceRecords.Count)，实测 $($actualRecords.Count)。"
}

$totals = [ordered]@{ Identity = 0; Stars = 0; Skills = 0; Collections = 0; GearRows = 0; EmptySlots = 0 }
$differences = [Collections.Generic.List[string]]::new()
function Compare-NikkeField($path, $expected, $observed) {
    $expectedJson = ConvertTo-Json -InputObject $expected -Depth 6 -Compress
    $observedJson = ConvertTo-Json -InputObject $observed -Depth 6 -Compress
    if ($expectedJson -cne $observedJson) {
        $differences.Add("$path 基准为 $expectedJson，实测为 $observedJson")
    }
}

for ($index = 0; $index -lt $referenceRecords.Count; $index++) {
    $expected = $referenceRecords[$index]
    $observed = $actualRecords[$index]
    $role = "第 $($index + 1) 名 $($expected.name)"
    Compare-NikkeField "$role 姓名" $expected.name $observed.name
    $totals.Identity++
    Compare-NikkeField "$role 星级" $expected.stars $observed.stars
    Compare-NikkeField "$role 星级画面值" $expected.starDisplay $observed.starDisplay
    $totals.Stars++
    Compare-NikkeField "$role 技能组" @($expected.skills) @($observed.skills)
    $totals.Skills += $expected.skills.Count
    Compare-NikkeField "$role 已佩戴收藏品" ($null -ne $expected.collection) ($null -ne $observed.collection)
    if ($expected.collection.type) {
        Compare-NikkeField "$role 收藏品品质" $expected.collection.type $observed.collection.type
    }
    Compare-NikkeField "$role 收藏品等级" $expected.collection.stage $observed.collection.stage
    $totals.Collections++
    foreach ($part in @('头部','身躯','臂部','腿部')) {
        $expectedRows = $expected.gear.$part
        $observedRows = $observed.gear.$part
        if ($observedRows.Count -ne 3) {
            $differences.Add("$role 的$part 缺少完整的三行词条位置。")
            continue
        }
        for ($slot = 0; $slot -lt 3; $slot++) {
            Compare-NikkeField "$role 的$part 第 $($slot + 1) 行" $expectedRows[$slot] $observedRows[$slot]
            $totals.GearRows++
            if ($null -eq $expectedRows[$slot]) { $totals.EmptySlots++ }
        }
    }
}

[pscustomobject]@{ Counts = $totals; Differences = $differences.ToArray() } | ConvertTo-Json -Depth 5
if ($differences.Count) { exit 1 }
