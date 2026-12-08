[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$DetailArchive,
    [Parameter(Mandatory)][string]$CoreSkillArchive
)

$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\Navigation.ps1')
. (Join-Path $project 'src\Recognition.ps1')
Add-Type -AssemblyName System.IO.Compression.FileSystem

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
        if ((@(Read-NikkeSkills $image 0) -join '/') -cne '10/5/10') { throw '丽塔技能应为 10 / 5 / 10。' }
    } -Origin @(2205,1056)
}
finally { $coreSkill.Dispose() }

'详情标题阈值、两张装备页及三处星级或技能读数回归通过。'
