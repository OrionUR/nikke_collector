[CmdletBinding()]
param([string]$FrameDirectory, [string]$CoreDustDiagnostic)

$ErrorActionPreference = 'Stop'
if (-not $FrameDirectory) { $FrameDirectory = Join-Path $PSScriptRoot 'frames\v019-resources' }
$expected = Import-PowerShellDataFile (Join-Path $FrameDirectory 'expected.psd1')
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\Navigation.ps1')
. (Join-Path $project 'src\Recognition.ps1')
. (Join-Path $project 'src\AccountResources.ps1')
$profiles = Get-NikkeInventoryProfiles

function Resize-ResourceFixture {
    param([Drawing.Bitmap]$Image, [int]$Width, [int]$Height)
    $result = [Drawing.Bitmap]::new($Width, $Height, [Drawing.Imaging.PixelFormat]::Format32bppRgb)
    $graphics = [Drawing.Graphics]::FromImage($result)
    $attributes = [Drawing.Imaging.ImageAttributes]::new()
    try {
        $graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $attributes.SetWrapMode([Drawing.Drawing2D.WrapMode]::TileFlipXY)
        $graphics.DrawImage($Image, [Drawing.Rectangle]::new(0,0,$Width,$Height), 0,0,
            $Image.Width, $Image.Height, [Drawing.GraphicsUnit]::Pixel, $attributes)
        return $result
    }
    catch {
        $result.Dispose()
        throw
    }
    finally {
        $attributes.Dispose()
        $graphics.Dispose()
    }
}

function Use-ResourceFixture {
    param([string]$Name, [scriptblock]$Test, $Archive)
    $image = $normalized = $stream = $null
    try {
        if ($Archive) {
            $entries = @($Archive.Entries | Where-Object Name -CLike $Name)
            if ($entries.Count -ne 1) { throw "诊断包缺少唯一的样张 $Name。" }
            $stream = $entries[0].Open()
            $image = [Drawing.Bitmap]::new($stream)
        }
        else { $image = [Drawing.Bitmap]::new((Join-Path $FrameDirectory "$Name.png")) }
        $normalized = $image
        if ($width -ne 2560) {
            $small = Resize-ResourceFixture $image ([int]($image.Width * $width / 2560)) ([int]($image.Height * $width / 2560))
            try { $normalized = Resize-ResourceFixture $small $image.Width $image.Height }
            finally { $small.Dispose() }
        }
        & $Test $normalized
    }
    finally {
        if ($normalized -and $normalized -ne $image) { $normalized.Dispose() }
        if ($image) { $image.Dispose() }
        if ($stream) { $stream.Dispose() }
    }
}

if ($CoreDustDiagnostic) {
    # v0.5.2 反馈包中的列表卡片和对应弹窗。测试直接读取 ZIP，不导出玩家截图。
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead((Get-Item -LiteralPath $CoreDustDiagnostic).FullName)
    try {
        foreach ($width in 2560,1920,3840) {
            $candidate = Use-ResourceFixture '67a30f5d498bf8e16911e58ca9b76ae659d1ce630fdf755e1fab5086a1a2c26f.png' -Archive $zip -Test {
                param($image)
                $signature = [NikkeCollector.ResourceVision]::DescribeIcon($image,[Drawing.Rectangle]::new(0,0,104,104))
                $kind = Find-NikkeInventoryKind $signature $profiles.Consumables
                $hours = Read-NikkeBoxHours $image @(32,12,63,23) -Optional -KnownBox:([bool]$kind)
                if ($kind -cne 'coreDustBox' -or $hours -ne 12) { throw "$width 芯尘盒列表误判为 $kind / $hours 小时。" }
                @{ Kind = $kind; Hours = $hours }
            }
            Use-ResourceFixture '*-Read-InventoryDetail-*.png' -Archive $zip -Test {
                param($image)
                $detail = Get-NikkePage $image 'InventoryDetail'
                $detail | Add-Member Frame ([pscustomobject]@{ Image = $image })
                $item = Read-NikkeInventoryItem $detail $candidate
                if ($item.kind -cne 'coreDustBox' -or $item.hours -ne 12 -or $item.quantity -ne 21 -or
                    (New-NikkeResourceCode @{ consumables=@($item) }) -cne 'NKR1.AAEAATUVecSMQg') {
                    throw "$width 芯尘盒详情或资源码不符。"
                }
            }
            "已验证 ${width}px 诊断样张的芯尘盒 12 小时 × 21 和资源码。"
        }
    }
    finally { $zip.Dispose() }
}

$boxKinds = @{
    5='thirtyDay'; 8='challenger'; 9='arkSupplyI'; 10='creditBox'; 11='coreDustBox'
    12='coreDustBox'; 13='battleDataBox'; 14='battleDataBox'; 15='creditBox'; 16='creditBox'
    19='growthSet'; 20='growthSet'
}
$boxHours = @{ 10=8; 11=2; 12=1; 13=2; 14=1; 15=2; 16=1 }
foreach ($width in 2560,1920,3840) {
    foreach ($background in 'lobby','lobby-alternate','current-diagnostic') {
        Use-ResourceFixture $background {
            param($image)
            if (-not (Get-NikkePage $image 'ResourceLobby')) { throw "$width $background 未识别大厅物品栏入口。" }
        }
    }
    Use-ResourceFixture 'live-consumables' {
        param($image)
        if (-not (Get-NikkePage $image 'Consumables') -or (Get-NikkePage $image 'Materials')) {
            throw "$width 消耗页校验失败。"
        }
        $cards = [NikkeCollector.ResourceVision]::InventoryCards($image)
        if ($cards.Count -ne $expected.ConsumableCards) { throw "$width 消耗页卡片数为 $($cards.Count)。" }
        foreach ($index in 0..($cards.Count - 1)) {
            $card = $cards[$index]
            $actual = Find-NikkeInventoryKind ([NikkeCollector.ResourceVision]::DescribeIcon($image, $card)) $profiles.Consumables
            if ($actual -cne $boxKinds[$index]) { throw "$width 消耗项 $index 图标误判（$actual）。" }
            if ($boxHours.Contains($index)) {
                $hours = Read-NikkeBoxHours $image @(($card.X + 32),($card.Y + 12),63,23) -Optional -KnownBox
                if ($hours -ne $boxHours[$index]) { throw "$width 消耗项 $index 小时数未识别（$hours）。" }
            }
        }
    }
    Use-ResourceFixture 'live-materials' {
        param($image)
        if (-not (Get-NikkePage $image 'Materials') -or (Get-NikkePage $image 'InventoryDetail')) {
            throw "$width 材料页校验失败。"
        }
        $cards = [NikkeCollector.ResourceVision]::InventoryCards($image)
        $names = @('battleData','credit','coreDust')
        for ($index = 1; $index -le 3; $index++) {
            $actual = Find-NikkeInventoryKind ([NikkeCollector.ResourceVision]::DescribeIcon($image, $cards[$index])) $profiles.Materials
            if ($actual -cne $names[$index - 1]) { throw "$width 材料项 $index 图标误判（$actual）。" }
        }
    }
    foreach ($case in @(
        @{ File='item-c10'; Kind='creditBox'; Hours=8; Quantity=1 },
        @{ File='item-c11'; Kind='coreDustBox'; Hours=2; Quantity=15 },
        @{ File='item-c13'; Kind='battleDataBox'; Hours=2; Quantity=15 },
        @{ File='item-c15'; Kind='creditBox'; Hours=2; Quantity=36 }
    )) {
        Use-ResourceFixture $case.File {
            param($image)
            $detail = Get-NikkePage $image 'InventoryDetail'
            $detail | Add-Member Frame ([pscustomobject]@{ Image = $image })
            $item = Read-NikkeInventoryItem $detail $case
            if ($item.kind -cne $case.Kind -or $item.hours -ne $case.Hours -or $item.quantity -ne $case.Quantity) {
                throw "$width $($case.File) 资源盒规格或数量不符。"
            }
        }
    }
    foreach ($case in @(
        @{ File='item-c5'; Name='30天成长补给箱' },
        @{ File='item-c8'; Name='挑战者成长宝箱' },
        @{ File='item-c9'; Name='方舟官方补给物资I' },
        @{ File='item-c19'; Name='成长套组:8H' },
        @{ File='item-c20'; Name='成长套组:1H' },
        @{ File='item-m1'; Name='战斗数据辑'; Material=$true },
        @{ File='item-m2'; Name='信用点'; Material=$true },
        @{ File='item-m3'; Name='芯尘'; Material=$true }
    )) {
        Use-ResourceFixture $case.File {
            param($image)
            $detail = Get-NikkePage $image 'InventoryDetail'
            if (-not $detail) { throw "$width $($case.File) 未找到详情关闭按钮。" }
            $detail | Add-Member Frame ([pscustomobject]@{ Image = $image })
            $item = Read-NikkeInventoryDetail $detail -RequireResource -Materials:([bool]$case.Material)
            if ($item.Name -cne $case.Name -or $item.Quantity -ne $expected.Quantity[$case.File]) {
                throw "$width $($case.File) 详情不符（$($item.Name) / $($item.Quantity)）。"
            }
        }
    }
    Use-ResourceFixture 'live-outpost' {
        param($image)
        if (-not (Get-NikkePage $image 'Outpost') -or (Get-NikkePage $image 'ResourceLobby')) { throw "$width 基地页面校验失败。" }
        $rates = Read-NikkeOutpostRates $image
        foreach ($key in $rates.Keys) {
            if ($rates[$key] -ne $expected.Outpost[$key]) { throw "$width 基地的 $key 产出不符。" }
        }
    }
    foreach ($nameplate in 'detail','live-first-detail') {
        Use-ResourceFixture $nameplate {
            param($image)
            if ((Read-NikkeSynchronizerLevel $image) -ne $expected.SynchronizerLevel) { throw "$width $nameplate 同步器等级不符。" }
        }
    }
    "已验证 ${width}px 样张的大厅入口、库存、基地产出和同步器等级。"
}

$badge = [Drawing.Bitmap]::new(85,31)
$font = [Drawing.Font]::new('Microsoft YaHei UI', 16, [Drawing.FontStyle]::Bold, [Drawing.GraphicsUnit]::Pixel)
$graphics = [Drawing.Graphics]::FromImage($badge)
try {
    foreach ($hours in 4,12,24) {
        $graphics.Clear([Drawing.Color]::White)
        $graphics.DrawString("${hours}小时", $font, [Drawing.Brushes]::Black, 5, 5)
        if ((Read-NikkeBoxHours $badge @(0,0,85,31)) -ne $hours) { throw "合成的 ${hours} 小时标记未通过识别。" }
    }
    '已验证 4、12、24 小时合成标记。'
}
finally {
    $graphics.Dispose()
    $font.Dispose()
    $badge.Dispose()
}
