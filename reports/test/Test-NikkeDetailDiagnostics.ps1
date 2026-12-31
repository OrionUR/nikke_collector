[CmdletBinding(DefaultParameterSetName='Detail')]
param(
    [Parameter(Mandatory,ParameterSetName='Detail')][string]$DetailArchive,
    [Parameter(Mandatory,ParameterSetName='Detail')][string]$CoreSkillArchive,
    [Parameter(Mandatory,ParameterSetName='Fields')][string]$FieldArchive,
    [Parameter(Mandatory,ParameterSetName='Readings')][string]$ReadingsArchive,
    [Parameter(Mandatory,ParameterSetName='LegLevels')][string]$LegLevelArchive,
    [Parameter(Mandatory,ParameterSetName='CoreLevels')][string]$CoreLevelArchive,
    [Parameter(Mandatory,ParameterSetName='Outpost')][string]$OutpostArchive,
    [Parameter(Mandatory,ParameterSetName='SkillLevels')][string]$SkillArchive,
    [Parameter(ParameterSetName='SkillLevels')][string]$EarlierSkillArchive
)

$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\Navigation.ps1')
. (Join-Path $project 'src\Recognition.ps1')
Add-Type -AssemblyName System.IO.Compression.FileSystem

# Older archives stored only the digits, without all three icons.
function Read-LegacySkillCrop([Drawing.Bitmap]$Image) {
    $index = 0
    foreach ($box in @(@(2230,1086,30,17),@(2230,1191,30,17),@(2393,1155,47,23))) {
        $index++
        Read-NikkeSkillLevel $Image ([Drawing.Rectangle]::new($box[0],$box[1],$box[2],$box[3])) $index
    }
}

function Use-NikkeDetailEvidence {
    param($Archive, [string]$NamePattern, [scriptblock]$Check, [int[]]$Origin)
    $entries = @($Archive.Entries | Where-Object Name -like $NamePattern)
    if ($entries.Count -ne 1 -or $entries[0].Length -gt 20MB) {
        throw "诊断包中的样张缺失、重复或过大。$NamePattern"
    }
    $stream = $entries[0].Open()
    $buffer = [IO.MemoryStream]::new()
    try {
        $stream.CopyTo($buffer)
        $buffer.Position = 0
        $image = [Drawing.Bitmap]::new($buffer)
        try {
            if (-not $Origin) { & $Check $image; return }

            # Crops preserve the pixels and use the same reference coordinates as the readers.
            $reference = [Drawing.Bitmap]::new(2560,1440,[Drawing.Imaging.PixelFormat]::Format32bppRgb)
            try {
                for ($y = 0; $y -lt $image.Height; $y++) {
                    for ($x = 0; $x -lt $image.Width; $x++) {
                        $reference.SetPixel(($Origin[0] + $x),($Origin[1] + $y),$image.GetPixel($x,$y))
                    }
                }
                & $Check $reference
            }
            finally { $reference.Dispose() }
        }
        finally { $image.Dispose() }
    }
    finally { $buffer.Dispose(); $stream.Dispose() }
}

if ($PSCmdlet.ParameterSetName -ceq 'Outpost') {
    . (Join-Path $project 'src\AccountResources.ps1')
    $archive = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $OutpostArchive).Path)
    try {
        Use-NikkeDetailEvidence $archive '*-Read-Outpost-Crop-*.png' {
            param($image)
            $rates = Read-NikkeOutpostLabels $image
            if ($rates.credit -ne 1062 -or $rates.battleData -ne 10752 -or $rates.coreDust -ne 106) {
                throw "前哨基地应读为 1062/10752/106，实测 $($rates.Values -join '/')。"
            }
        } -Origin @(1315,615)
    }
    finally { $archive.Dispose() }
    '前哨基地原图回归通过，信用点 1062，战斗数据辑 10752，芯尘 106。'
    return
}

if ($PSCmdlet.ParameterSetName -ceq 'SkillLevels') {
    $expected = [ordered]@{}
    for ($id = 1; $id -le 35; $id += 2) { $expected[$id.ToString('00000')] = '10,10,10' }
    $expected['00025'] = '8,8,8'
    $expected['00031'] = '8,7,7'
    $expected['00035'] = '10,10,9'
    $archive = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $SkillArchive).Path)
    try {
        foreach ($id in $expected.Keys) {
            Use-NikkeDetailEvidence $archive "$id-Read-技能等级-Crop-*-2967x1669.png" {
                param($image)
                $actual = (Read-LegacySkillCrop $image) -join ','
                if ($actual -cne $expected[$id]) { throw "技能样张 $id 应读为 $($expected[$id])，实测 $actual。" }
                if ($id -ceq '00025') {
                    # Four adjacent white pixels make a separate glyph-sized speck, but not a digit.
                    $area = [Drawing.Rectangle]::new(2393,1155,47,23)
                    $main = [NikkeCollector.Glyphs]::Segment($image,$area,'White')[0].Bounds
                    $x = if ($main.Left -ge $area.Left + 3) { $area.Left } else { $area.Right - 2 }
                    foreach ($dx in 0,1) {
                        foreach ($dy in 0,1) { $image.SetPixel(($x + $dx),($area.Top + $dy),[Drawing.Color]::White) }
                    }
                    $raw = [NikkeCollector.Glyphs]::Segment($image,$area,'White')
                    if ($raw.Count -lt 2 -or ((Read-LegacySkillCrop $image) -join ',') -cne '8,8,8') {
                        throw '单字 8 旁的独立亮点改变了识别结果。'
                    }
                }
            } -Origin @(2205,1056)
        }
    }
    finally { $archive.Dispose() }

    if ($EarlierSkillArchive) {
        . (Join-Path $project 'src\AccountResources.ps1')
        $earlier = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $EarlierSkillArchive).Path)
        try {
            $olderSkills = [ordered]@{ '00001' = '10,8,10'; '00003' = '10,10,10' }
            foreach ($id in $olderSkills.Keys) {
                Use-NikkeDetailEvidence $earlier "$id-Read-技能等级-Crop-*.png" {
                    param($image)
                    $actual = (Read-LegacySkillCrop $image) -join ','
                    if ($actual -cne $olderSkills[$id]) { throw "较早样张 $id 应读为 $($olderSkills[$id])，实测 $actual。" }
                } -Origin @(2205,1056)
            }
            Use-NikkeDetailEvidence $earlier '*-Read-Outpost-Crop-*.png' {
                param($image)
                $actual = Read-NikkeOutpostLabels $image
                if ($actual.credit -ne 1062 -or $actual.battleData -ne 10752 -or $actual.coreDust -ne 106) {
                    throw "基地读数不符。$($actual.Values -join '/')"
                }
            } -Origin @(1315,615)
        }
        finally { $earlier.Dispose() }
        '较早的伊芙、拉毗技能和防御前哨基地原图回归通过。'
    }
    '18 张技能诊断图和单字旁独立亮点回归通过。'
    return
}

if ($PSCmdlet.ParameterSetName -ceq 'CoreLevels') {
    $archive = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $CoreLevelArchive).Path)
    try {
        Use-NikkeDetailEvidence $archive '00003-Read-星级-Crop-*-1920x1080.png' {
            param($image)
            $actual = Read-NikkeStarLevel $image
            if ($actual.Stars -ne 6 -or $actual.Display -cne '3 星 + 03') { throw '艾可希雅应读为 3 星 + 03。' }
        } -Origin @(2295,222)
    }
    finally { $archive.Dispose() }
    '1920×1080 星级原图回归通过，艾可希雅读为 3 星 + 03。'
    return
}

if ($PSCmdlet.ParameterSetName -ceq 'LegLevels') {
    $expected = [ordered]@{ '00001'='03'; '00003'='03'; '00005'='03'; '00007'='03'; '00009'='04'; '00011'='03' }
    $archive = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $LegLevelArchive).Path)
    try {
        foreach ($id in $expected.Keys) {
            Use-NikkeDetailEvidence $archive "$id-Read-腿部装备等级-Crop-*-1920x1080.png" {
                param($image)
                $frame = [pscustomobject]@{ Image = $image; Client = [Drawing.Rectangle]::new(0,0,1920,1080) }
                $role = [pscustomobject]@{ ReturnDetail = [pscustomobject]@{ Frame = $frame; OffsetY = 0 } }
                $actual = Read-NikkeGearLevel $role '腿部'
                if ($actual -cne $expected[$id]) { throw "样张 $id 应读为 $($expected[$id])，实测 $actual。" }
            } -Origin @(2310,1195)
        }
    }
    finally { $archive.Dispose() }
    '1920×1080 腿部装备等级回归通过，五张读为 03，一张读为 04。'
    return
}

if ($PSCmdlet.ParameterSetName -ceq 'Readings') {
    . (Join-Path $project 'src\AccountResources.ps1')
    $unique = @(Get-NikkeAffixTierCandidates '蓄力速度增加' @('5.57%', '5.51%', '5.51%'))
    if ($unique.Count -ne 1 -or $unique[0] -cne '5.51%') { throw '档位筛选应唯一确认蓄力速度 5.51%。' }
    if (@(Get-NikkeAffixTierCandidates '暴击率增加' @('5.51%')).Count) {
        throw '档位筛选必须匹配词条类型。'
    }
    if (@(Get-NikkeAffixTierCandidates '蓄力速度增加' @('5.51%', '5.80%')).Count -ne 2) {
        throw '两个符合档位的候选应留待补读。'
    }

    $readings = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $ReadingsArchive).Path)
    try {
        foreach ($id in '00001','00005','00007','00009') {
            Use-NikkeDetailEvidence $readings "$id-Read-腿部装备等级-Crop-*.png" {
                param($image)
                $detail = [pscustomobject]@{ OffsetY = 0; Frame = [pscustomobject]@{ Image = $image } }
                $role = [pscustomobject]@{ Detail = $detail }
                if ((Read-NikkeGearLevel $role '腿部') -cne '00') { throw "装备样张 $id 应读为 00。" }
            } -Origin @(2310,1195)
        }
        Use-NikkeDetailEvidence $readings '00003-Read-技能等级-Crop-*.png' {
            param($image)
            if ((@(Read-LegacySkillCrop $image) -join '/') -cne '10/7/9') { throw '米哈拉技能应读为 10 / 7 / 9。' }
        } -Origin @(2205,1056)
        Use-NikkeDetailEvidence $readings '00011-Read-腿部-第-1-条词条-Crop-*.png' {
            param($image)
            $observation = [pscustomobject]@{ Frame = [pscustomobject]@{ Image = $image } }
            if (((Read-NikkeGearRow $observation 988) -join '/') -cne '蓄力速度增加/5.51%') {
                throw '爱丽丝词条应读为蓄力速度增加 5.51%。'
            }
        } -Origin @(1067,962)
        Use-NikkeDetailEvidence $readings '00001-Read-Outpost-Crop-*.png' {
            param($image)
            $rates = Read-NikkeOutpostLabels $image
            if ($rates.credit -ne 1055 -or $rates.battleData -ne 10673 -or $rates.coreDust -ne 105) {
                throw '前哨基地产出应读为信用点 1055、战斗数据辑 10673、芯尘 105。'
            }
        } -Origin @(1315,615)
    }
    finally { $readings.Dispose() }
    '两个候选的词条档位筛选和 7 张 1920×1080 反馈原图通过回归。'
    return
}

if ($PSCmdlet.ParameterSetName -ceq 'Fields') {
    . (Join-Path $project 'src\AccountResources.ps1')
    $expectedAffixes = @{
        '00001' = '优越代码伤害增加/24.96%'
        '00003' = '优越代码伤害增加/23.56%'
        '00005' = '优越代码伤害增加/19.35%'
        '00007' = ''
        '00011' = '优越代码伤害增加/22.15%'
        '00013' = ''
        '00015' = '暴击伤害增加/13.50%'
        '00017' = ''
        '00019' = '优越代码伤害增加/20.75%'
        '00021' = '优越代码伤害增加/24.96%'
        '00023' = '优越代码伤害增加/20.75%'
        '00025' = '优越代码伤害增加/22.15%'
        '00027' = ''
        '00029' = '暴击率增加/3.66%'
        '00031' = ''
        '00033' = ''
        '00035' = ''
        '00037' = '暴击率增加/2.98%'
        '00039' = '优越代码伤害增加/23.56%'
        '00041' = ''
        '00043' = '优越代码伤害增加/23.56%'
        '00045' = ''
        '00047' = ''
        '00049' = '优越代码伤害增加/23.56%'
        '00051' = ''
        '00055' = ''
        '00057' = '优越代码伤害增加/29.16%'
        '00059' = '优越代码伤害增加/16.55%'
        '00063' = '优越代码伤害增加/22.15%'
    }
    $fields = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $FieldArchive).Path)
    try {
        $captureLog = $fields.GetEntry('capture.log')
        if (-not $captureLog -or $captureLog.Length -gt 128KB) { throw '诊断包缺少有效的运行日志。' }
        $reader = [IO.StreamReader]::new($captureLog.Open(),[Text.Encoding]::UTF8)
        try { $log = $reader.ReadToEnd() } finally { $reader.Dispose() }
        $cases = [regex]::Matches($log,'条词条读取失败。[^\r\n]*?x=(?<x>\d+), y=(?<y>\d+), w=\d+, h=\d+。 截图 (?<png>(?<id>\d{5})-Read-[^、\r\n]+\.png)')
        if ($cases.Count -ne $expectedAffixes.Count) { throw '诊断包的装备词条样张数量不符。' }
        $checked = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($case in $cases) {
            $id = $case.Groups['id'].Value
            if (-not $expectedAffixes.ContainsKey($id) -or -not $checked.Add($id)) {
                throw "装备词条样张编号异常。$id"
            }
            $origin = @([int]$case.Groups['x'].Value, [int]$case.Groups['y'].Value)
            Use-NikkeDetailEvidence $fields $case.Groups['png'].Value {
                param($image)
                $observation = [pscustomobject]@{ Frame = [pscustomobject]@{ Image = $image } }
                $actual = (Read-NikkeGearRow $observation ($origin[1] + 26)) -join '/'
                if ($actual -cne $expectedAffixes[$id]) {
                    throw "词条样张 $id 应读为「$($expectedAffixes[$id])」，实际为「$actual」。"
                }
            } -Origin $origin
        }

        $coreLevels = [ordered]@{ '00009' = @(7,'3 星 + 04'); '00053' = @(10,'3 星 + MAX'); '00061' = @(10,'3 星 + MAX') }
        foreach ($core in $coreLevels.GetEnumerator()) {
            Use-NikkeDetailEvidence $fields "$($core.Key)-Read-星级-Crop-*.png" {
                param($image)
                $actual = Read-NikkeStarLevel $image
                if ($actual.Stars -ne $core.Value[0] -or $actual.Display -cne $core.Value[1]) {
                    throw "星级样张 $($core.Key) 应读为 $($core.Value[1])。"
                }
            } -Origin @(2295,222)
        }
        Use-NikkeDetailEvidence $fields '00001-Read-Outpost-Crop-*.png' {
            param($image)
            $rates = Read-NikkeOutpostLabels $image
            if ($rates.credit -ne 1060 -or $rates.battleData -ne 10726 -or $rates.coreDust -ne 105) {
                throw '防御前哨基地产出应读为信用点 1060、战斗数据辑 10726、芯尘 105。'
            }
        } -Origin @(1315,615)
    }
    finally { $fields.Dispose() }
    '29 张装备词条、3 张核心强化和 1 张前哨基地产出原图通过回归。'
    return
}

foreach ($text in '详细信息','详细信患','详细','详息') {
    if (-not (Test-NikkeLocationText $text '详细信息')) { throw "辅助标题「$text」应通过。" }
}
foreach ($text in '','详','详详','息信细详') {
    if (Test-NikkeLocationText $text '详细信息') { throw "辅助标题「$text」不应通过。" }
}

$detail = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $DetailArchive).Path)
try {
    Use-NikkeDetailEvidence $detail '00001-Read-星级-Crop-*.png' {
        param($image)
        if ((Read-NikkeStarLevel $image).Display -cne '3 星 + 01') { throw '莉贝雷利奥应为 3 星 + 01。' }
    } -Origin @(2295,222)

    foreach ($pattern in '00003-Waiting-Equipment-*.png','00005-Waiting-Equipment-*.png') {
        Use-NikkeDetailEvidence $detail $pattern {
            param($image)
            $failure = ''
            if (-not (Get-NikkePage $image 'Equipment' -FailureDetail ([ref]$failure))) {
                throw "装备页未通过。$pattern $failure"
            }
            $failure = ''
            if ((Get-NikkePage $image 'Skills' -FailureDetail ([ref]$failure)) -or
                $failure -notlike '未确认「技能」页签*') {
                throw "技能页校验没有正确拒绝装备页。$pattern $failure"
            }
        }
    }
}
finally { $detail.Dispose() }

$coreSkill = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $CoreSkillArchive).Path)
try {
    Use-NikkeDetailEvidence $coreSkill '00001-Read-星级-Crop-*.png' {
        param($image)
        if ((Read-NikkeStarLevel $image).Display -cne '3 星 + 06') { throw '桃乐丝应为 3 星 + 06。' }
    } -Origin @(2295,222)
    Use-NikkeDetailEvidence $coreSkill '00003-Read-技能等级-Crop-*.png' {
        param($image)
        if ((@(Read-LegacySkillCrop $image) -join '/') -cne '10/5/10') { throw '丽塔技能应为 10 / 5 / 10。' }
    } -Origin @(2205,1056)
}
finally { $coreSkill.Dispose() }

'详情标题阈值、两张装备页及三处星级或技能读数回归通过。'
