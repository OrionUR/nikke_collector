[CmdletBinding()]
param([Parameter(Mandatory)][string]$DiagnosticArchive)

$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\Navigation.ps1')
. (Join-Path $project 'src\Recognition.ps1')
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Use-NikkeTestImage {
    param($Entry,[scriptblock]$Check)
    if (-not $Entry -or $Entry.Length -gt 20MB) { throw '诊断包中的样张缺失或过大。' }
    $stream = $Entry.Open()
    $buffer = [IO.MemoryStream]::new()
    try {
        $stream.CopyTo($buffer)
        $buffer.Position = 0
        $bitmap = [Drawing.Bitmap]::new($buffer)
        try { & $Check $bitmap }
        finally { $bitmap.Dispose() }
    }
    finally { $stream.Dispose(); $buffer.Dispose() }
}

function Clear-NikkeTestRegion {
    param([Drawing.Bitmap]$Image,[Drawing.Rectangle]$Area)
    $drawing = [Drawing.Graphics]::FromImage($Image)
    try { $drawing.FillRectangle([Drawing.Brushes]::Black,$Area) }
    finally { $drawing.Dispose() }
}

$cases = [ordered]@{
    '00172-Collection-125018577-2560x1440.jpg' = @('SR',15)
    '00248-Collection-125140338-2560x1440.jpg' = @('SR',15)
    '00329-Waiting-Collection-125335915-2560x1440.png' = @('favorite',3)
    '00350-Collection-125402714-2560x1440.jpg' = @('SR',15)
    '00369-Collection-125428741-2560x1440.jpg' = @('favorite',3)
}
$archive = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $DiagnosticArchive).Path)
try {
    foreach ($sample in $cases.GetEnumerator()) {
        $entry = $archive.Entries | Where-Object Name -CEQ $sample.Key | Select-Object -First 1
        Use-NikkeTestImage $entry {
            param($image)
            $failure = ''
            $page = Get-NikkePage $image 'Collection' -FailureDetail ([ref]$failure)
            if (-not $page -or -not $page.CollectionBadge) { throw "$($sample.Key) 页面校验失败。$failure" }
            $actual = Read-NikkeCollection $image $page.CollectionBadge
            if ($actual.Count -ne 2 -or ($actual.type,$actual.stage -join '/') -cne ($sample.Value -join '/')) {
                throw "$($sample.Key) 收藏品读数偏离原图。"
            }
        }
    }

    $reference = $archive.Entries | Where-Object Name -CEQ '00172-Collection-125018577-2560x1440.jpg' | Select-Object -First 1
    Use-NikkeTestImage $reference {
        param($image)
        $title = [Drawing.Rectangle]::new(0,0,160,90)
        $badge = [Drawing.Rectangle]::new(895,875,285,135)
        $itemName = [Drawing.Rectangle]::new(950,1001,445,66)
        $back = [Drawing.Rectangle]::new(0,1315,190,85)
        foreach ($scenario in 'OnlyBadge','OnlyTitle','NoItemName','NoReturn','NoIdentity') {
            $copy = $image.Clone()
            try {
                if ($scenario -in 'OnlyBadge','NoIdentity') { Clear-NikkeTestRegion $copy $title }
                if ($scenario -in 'OnlyTitle','NoIdentity') { Clear-NikkeTestRegion $copy $badge }
                if ($scenario -eq 'NoItemName') { Clear-NikkeTestRegion $copy $itemName }
                if ($scenario -eq 'NoReturn') { Clear-NikkeTestRegion $copy $back }
                $page = Get-NikkePage $copy 'Collection'
                switch ($scenario) {
                    'OnlyBadge' {
                        if (-not $page.CollectionBadge -or $page.CollectionBadge.stage -ne 15) { throw '标题缺失时未依徽标确认页面。' }
                    }
                    'OnlyTitle' {
                        if (-not $page -or $page.CollectionBadge) { throw '徽标缺失时未使用标题辅助确认，或填入了无效读数。' }
                        $rejected = $false
                        try { [void](Read-NikkeCollection $copy) }
                        catch [FormatException] { $rejected = $true }
                        if (-not $rejected) { throw '辅助标题不能替代收藏品数据校验。' }
                    }
                    'NoItemName' {
                        $actual = Read-NikkeCollection $copy $page.CollectionBadge
                        if ($actual.type -cne 'SR' -or $actual.stage -ne 15) { throw '物品名称缺失时应采集 SR 15 阶段。' }
                    }
                    default {
                        if ($page) { throw "缺少必要页面特征仍被接受（$scenario）。" }
                    }
                }
            }
            finally { $copy.Dispose() }
        }
    }

    $otherPages = @($archive.Entries | Where-Object Name -match '^\d+-(?:Equipment|Gear|Skills|SearchQuery|SearchResult|Inventory|InventoryDetail|Consumables|Materials|Lobby|ResourceLobby|Outpost|List|PlainList)-.*\.(?:png|jpg)$')
    if (-not $otherPages.Count) { throw '诊断包中没有其他页面的反例。' }
    foreach ($entry in $otherPages) {
        Use-NikkeTestImage $entry {
            param($image)
            if (Get-NikkePage $image 'Collection') { throw "非收藏品页面被接受（$($entry.Name)）。" }
        }
    }
    "收藏品页面回归通过。$($cases.Count) 张原始失败图通过校验，$($otherPages.Count) 张其他页面均被拒绝。"
}
finally { $archive.Dispose() }
