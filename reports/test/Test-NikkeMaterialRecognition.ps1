[CmdletBinding()]
param([string]$FrameDirectory, [string]$DiagnosticPath, [string]$Project)
$ErrorActionPreference = 'Stop'
if (-not $Project) { $Project = Split-Path (Split-Path $PSScriptRoot) }
if (-not $FrameDirectory) { $FrameDirectory = Join-Path $PSScriptRoot 'frames\v019-resources' }
. (Join-Path $Project 'src\Initialize.ps1')
. (Join-Path $Project 'src\Navigation.ps1')
. (Join-Path $Project 'src\AccountResources.ps1')
. (Join-Path $PSScriptRoot 'ResourceFixtures.ps1')
$widths = 1280,1366,1600,1920,2560,3840
$kinds = @('','battleData','credit','coreDust')
$labels = (Import-PowerShellDataFile (Join-Path $FrameDirectory 'expected.psd1')).Quantity

function Assert-MaterialBlocked($Detail,$Candidate,$Pattern) {
    try { $null = Read-NikkeInventoryItem $Detail $Candidate -Materials }
    catch {
        if ($_.Exception.GetBaseException().Message -notmatch $Pattern) { throw }
        return
    }
    throw "材料反例未被拦截。$Pattern"
}

# A frozen diagnostic contains the list icon and two text crops, not a popup icon.
# Test what is actually present. Never substitute a list image for a missing popup.
if ($DiagnosticPath) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead((Get-Item -LiteralPath $DiagnosticPath).FullName)
    try {
        foreach ($sample in @(
            @(74,'08a1e10d3b8d110e28573de1248780f71843e85f063c5e03c0fb85e1c29a3cd0'),
            @(76,'3f370abe4938bd7bf1abf6d903da40ebce31c4a089cfc20203beda8888b07789'),
            @(77,'02b97687d4b2f9a3ab98754d93645dea147f275b5cdecffdc9f0532661551243')
        )) {
            $entry = $zip.Entries | Where-Object Name -CEQ "$($sample[1]).png"
            if (-not $entry -or $entry.Length -gt 100000) { throw '请使用 20261221-102656 芯尘诊断包。' }
            $stream = $entry.Open()
            try {
                if ((Get-FileHash -InputStream $stream -Algorithm SHA256).Hash -ine $sample[1]) { throw '诊断裁图内容不符。' }
            }
            finally { $stream.Dispose() }
            $stream = $entry.Open()
            $crop = [Drawing.Bitmap]::new($stream)
            $canvas = [Drawing.Bitmap]::new(2560,1440)
            try {
                if ($sample[0] -eq 74) {
                    $card = [Drawing.Rectangle]::new(0,0,104,104)
                    $match = Get-NikkeMaterialIconMatch ([NikkeCollector.ResourceVision]::DescribeIcon($crop,$card))
                    if (-not $match.accepted -or $match.kind -cne 'coreDust') { throw '第 74 帧芯尘卡片错误。' }
                    continue
                }
                $graphics = [Drawing.Graphics]::FromImage($canvas)
                try { $graphics.DrawImageUnscaled($crop,1028,606) } finally { $graphics.Dispose() }
                foreach ($width in $widths) {
                    $view = Resize-FixturePanel $canvas $width ([Drawing.Rectangle]::new(1028,606,504,88))
                    try {
                        $detail = @{ Frame=@{ Image=$view }; CloseY=382 }
                        $record = Read-NikkeInventoryDetail $detail -Materials
                        if ($record.Name -cne '芯尘' -or $record.Quantity -ne 14885) {
                            throw "第 $($sample[0]) 帧在 $width 宽度未取得正确标题及数量。"
                        }
                        Assert-MaterialBlocked $detail @{Kind='coreDust'; MaterialIcon=$match} '图案和颜色'
                    }
                    finally { $view.Dispose() }
                }
            }
            finally { $crop.Dispose(); $stream.Dispose(); $canvas.Dispose() }
        }
        '第 74 帧列表与第 76、77 帧分行读数通过。缺失弹窗图标时不能凭列表写入。'
    }
    finally { $zip.Dispose() }
}

# Removing chroma keeps the old nearest artwork match. The new check must veto it.
$profiles = Get-NikkeInventoryProfiles
foreach ($reference in $profiles.Materials) {
    $gray = $reference.Pixels.Clone()
    for ($i=0; $i -lt $gray.Length - 3; $i+=3) {
        $y = [byte](([int]$gray[$i]+$gray[$i+1]+$gray[$i+2])/3)
        $gray[$i]=$gray[$i+1]=$gray[$i+2]=$y
    }
    if ((Find-NikkeInventoryKind $gray $profiles.Materials) -cne $reference.Kind -or
        (Get-NikkeMaterialIconMatch $gray).accepted) { throw "仅有图案时未验证颜色。$($reference.Kind)" }
}

$stats = [ordered]@{ targets=0; otherCards=0; noTitle=0; insufficient=0; wrongMaterial=0; boxes=0; conflicts=0 }
foreach ($width in $widths) {
    $candidates = @{}
    foreach ($tab in 'materials','consumables') {
        $base = [Drawing.Bitmap]::new((Join-Path $FrameDirectory "live-$tab.png"))
        $image = Get-FixtureView $base $width
        try {
            $cards = [NikkeCollector.ResourceVision]::InventoryCards($image)
            $count = if ($tab -eq 'materials') { 90 } else { 64 }
            if ($cards.Length -ne $count) { throw "卡片总数错误 $tab $width" }
            for ($i=0; $i -lt $cards.Length; $i++) {
                $sig = [NikkeCollector.ResourceVision]::DescribeIcon($image,$cards[$i])
                $icon = Get-NikkeMaterialIconMatch $sig
                if ($tab -eq 'materials' -and $i -in 1..3) {
                    if (-not $icon.accepted -or $icon.kind -cne $kinds[$i]) { throw "漏识别材料 $width $i" }
                    $candidates[$i] = @{ Kind=$kinds[$i]; MaterialIcon=$icon }
                    $stats.targets++
                }
                elseif ($icon.accepted) { throw "其他卡片误认为材料 $width $tab $i" }
                else { $stats.otherCards++ }
            }
        }
        finally { $image.Dispose(); $base.Dispose() }
    }
    foreach ($file in 'item-m1','item-m2','item-m3','item-c5','item-c8','item-c9','item-c10','item-c11','item-c13','item-c15','item-c19') {
        $base = [Drawing.Bitmap]::new((Join-Path $FrameDirectory "$file.png"))
        $image = Get-FixtureView $base $width
        try {
            $page = Get-NikkePage $image InventoryDetail
            if (-not $page) { throw "详情定位失败 $file $width" }
            $detail = @{ Frame=@{Image=$image}; CloseY=$page.CloseY }
            foreach ($index in 1..3) {
                if ($file -ceq "item-m$index") { continue }
                Assert-MaterialBlocked $detail $candidates[$index] '图案和颜色'
                if ($file -like 'item-c*') { $stats.boxes++ } else { $stats.wrongMaterial++ }
            }
            if ($file -like 'item-c*') { continue }
            $candidate = $candidates[[int]$file.Substring(6)]
            $popup = Get-NikkeMaterialIconMatch ([NikkeCollector.ResourceVision]::DescribeDetailIcon($image,(Get-NikkeMaterialIconArea $detail.CloseY)))
            if (-not $popup.accepted -or $popup.kind -cne $candidate.Kind) { throw "详情图标错误 $width $file" }
            # Mask the title and use the real quantity. Artwork must stand on its own.
            $graphics = [Drawing.Graphics]::FromImage($image)
            try { $graphics.FillRectangle([Drawing.Brushes]::White,1028,($detail.CloseY+224),504,46) }
            finally { $graphics.Dispose() }
            try {
                $item = Read-NikkeInventoryItem $detail $candidate -Materials
                if ($item.kind -cne $candidate.Kind -or $item.quantity -ne $labels[$file]) { throw "错误读数 $width $file" }
                $stats.noTitle++
            }
            catch {
                if ($width -ne 1280 -or $file -ne 'item-m1' -or $_.Exception.Message -notmatch '无法确认物品名称或持有数') { throw }
                $stats.insufficient++
            }
            & {
                function Read-NikkeText($Image,$Area,$Scale,$Ink) {
                    if ($Area[3] -eq 88) { return "持有数:14885" }
                    if ($Area[0] -eq 1180) { return $case.title }
                    return $case.line
                }
                $other = if ($candidate.Kind -ceq 'credit') { '芯尘' } else { '信用点' }
                foreach ($case in @(
                    @{ title=$other; line='持有数:14885'; error='图标与详情不符' },
                    @{ title='芯尘盒'; line='持有数:14885'; error='消耗品标题' },
                    @{ title=''; line='持有数:14886'; error='持有数读数冲突' },
                    @{ title=''; line='持有数:14,88'; error='无法确认物品名称或持有数' }
                )) {
                    Assert-MaterialBlocked $detail $candidate $case.error
                    $stats.conflicts++
                }
            }
        }
        finally { $image.Dispose(); $base.Dispose() }
    }
}
[pscustomobject]$stats
