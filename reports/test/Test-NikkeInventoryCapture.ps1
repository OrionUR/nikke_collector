[CmdletBinding()]
param([string]$FrameDirectory)

$ErrorActionPreference = 'Stop'
if (-not $FrameDirectory) { $FrameDirectory = Join-Path $PSScriptRoot 'frames\v019-resources' }
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\Navigation.ps1')
. (Join-Path $project 'src\AccountResources.ps1')
. (Join-Path $project 'src\CaptureSession.ps1')
. (Join-Path $project 'src\CaptureResults.ps1')
. (Join-Path $project 'src\CaptureDiagnostics.ps1')
. (Join-Path $project 'src\DataCode.ps1')
$token = [Threading.CancellationToken]::None
$normalize = [NikkeCollector.Desktop].GetMethod('NormalizeFrame',[Reflection.BindingFlags]'NonPublic,Static')
$client = [Drawing.Rectangle]::new(0,0,2560,1440)
$fixtureProfiles = Get-NikkeInventoryProfiles

# Exercise the page and item readers without capturing the desktop or sending input.
function Invoke-NikkeInput {}
function Start-Sleep {}
function Assert-NikkeRunning { param($Cancellation) $Cancellation.ThrowIfCancellationRequested() }
function Get-NikkeCaptureFrame {
    if ($script:sourceImage -and $Expected -eq 'Materials') {
        if ($script:refreshList) {
            $script:refreshList = $false
            $script:refreshed++
            return (New-GridFixture $script:scrollOffset).Frame
        }
        if ($script:views -gt 6) { throw '没有正常结束物品栏遍历。' }
        $script:scrollOffset = [Math]::Min(240,($step * $script:views))
        $script:views++
        return (New-GridFixture $script:scrollOffset).Frame
    }
    $image = [Drawing.Bitmap]::new((Join-Path $FrameDirectory "$fixture.png"))
    $normalize.Invoke($null,@([IntPtr]::Zero,$client,$image))
}
function New-DetailFixture {
    param([string]$Fixture)
    Wait-NikkePage ([IntPtr]::Zero) InventoryDetail $token -TimeoutSeconds 0
}
function Open-NikkeInventoryCard {
    param($Page,$Card)
    if ($script:refreshList) { throw '列表证据不明确时提前点击卡片。' }
    $which = [int](($Card.X - 132) / 129)
    New-DetailFixture "item-m$which"
}
function Close-NikkeInventoryCard { New-GridFixture $script:scrollOffset }

$readText = (Get-Command Read-NikkeText).ScriptBlock
function Read-NikkeText {
    param($Image,$Area,$Scale=2,$Ink='Original')
    # Cover both the combined panel and the independent title-line review.
    if ($Area[0] -in 1028,1120 -and $Area[3] -in 43,45 -and $script:hideGrowthTitle) { return '成长套组' }
    if ($Area[0] -eq 1028 -and $Area[2] -eq 504 -and $Area[3] -eq 88) {
        $script:hideGrowthTitle = $script:dropHours -gt 0
    }
    if ($Area[0] -eq 1028 -and $Area[2] -eq 504 -and $Area[3] -eq 88 -and $script:dropHours -gt 0) {
        $script:dropHours--
        return '成长套组持有数:1'
    }
    if ($script:dropTitle -and $Area[0] -eq 0 -and $Area[1] -in 28,18) { return '物品' }
    & $readText $Image $Area $Scale $Ink
}

$eight = New-DetailFixture 'item-c10'
$two = New-DetailFixture 'item-c15'
$growth = New-DetailFixture 'item-c19'
try {
    $candidate = @{ Kind='creditBox'; Hours=8 }
    $item = Read-NikkeInventoryItem $eight $candidate
    if ($item.hours -ne 8 -or $item.quantity -ne 1 -or
        (New-NikkeResourceCode @{ consumables=@($item) }) -cne 'NKR1.AAEAASQBFDOPCw') {
        throw '8 小时信用点盒的数量、规格或资源码错误。'
    }
    $item = Read-NikkeInventoryItem $two @{ Kind='creditBox' }
    if ($item.hours -ne 2 -or $item.quantity -ne 36) { throw '列表缺少小时数时未能从详情确认规格。' }
    foreach ($bad in @(@{ Kind='creditBox'; Hours=8 },@{ Kind='coreDustBox'; Hours=2 })) {
        $fixture = 'item-c15'
        $session = Invoke-NikkeCaptureSession -Resources -Collector {
            Read-NikkeResourcePageData $two $token { param($detail) Read-NikkeInventoryItem $detail $bad }
        } 6>$null
        if ($session.Resources -or -not $session.ResourceReadFailed -or $session.Issues[0] -notmatch '小时数不一致|图标与详情不符') {
            throw '资源盒规格或种类冲突后仍接受了错误物品。'
        }
    }
    $fixture = 'item-c15'
    $session = Invoke-NikkeCaptureSession -Resources -Collector {
        Read-NikkeResourcePageData $eight $token {
            param($detail)
            if ($detail -eq $eight) { throw '模拟首帧识别失败。' }
            Read-NikkeInventoryItem $detail @{ Kind='creditBox' }
        }
    } 6>$null
    if ($session.Resources -or -not $session.ResourceReadFailed -or $session.Issues[0] -notmatch '原读取页面') {
        throw '补读误接受相同关闭按钮位置的另一件物品。'
    }
    $fixture = 'item-c19'
    foreach ($misses in 1,5,10) {
        $script:dropHours = $misses
        $session = Invoke-NikkeCaptureSession -Resources -Collector {
            Read-NikkeResourcePageData $growth $token {
                param($detail)
                Read-NikkeInventoryItem $detail @{ Kind='growthSet' }
            }
        } 6>$null
        if ($script:dropHours) { throw '成长套组缺少规格时提前结束了补读。' }
        if ($misses -lt 10) {
            if ($session.Resources.hours -ne 8 -or $session.Resources.quantity -ne 1) { throw '未能补读成长套组 8H。' }
        }
        elseif ($session.Resources -or -not $session.ResourceReadFailed -or $session.Issues[0] -notmatch '成长套组的小时数') {
            throw '两帧均无小时数时应拒绝成长套组。'
        }
    }
}
finally { $eight.Frame.Dispose(); $two.Frame.Dispose(); $growth.Frame.Dispose() }

$fixture = 'live-materials'
$script:dropTitle = $true
$session = Invoke-NikkeCaptureSession -Resources -Collector {
    Wait-NikkePage ([IntPtr]::Zero) Materials $token -TimeoutSeconds 0
} 6>$null
$script:dropTitle = $false
if ($session.Issues[0] -notmatch '材料页.*超时' -or (Get-NikkeCaptureFailureSummary $session) -cne '资源识别失败。') {
    throw '物品栏实际超时路径没有触发识别失败提醒。'
}

# Use real card spacing, with the three target materials in the ninth row.
function New-GridFixture {
    param([int]$Offset)
    $image = $sourceImage.Clone()
    $graphics = [Drawing.Graphics]::FromImage($image)
    try {
        $graphics.SetClip([Drawing.Rectangle]::new(0,320,2560,924))
        $row = 0
        foreach ($sourceRow in 1,3,2,4,3,2,1,4,$lastRow) {
            $dest = [Drawing.Rectangle]::new(0,(320 + 129 * $row - $Offset),2560,129)
            $graphics.DrawImage($sourceImage,$dest,0,(320 + 129 * $sourceRow),2560,129,[Drawing.GraphicsUnit]::Pixel)
            $row++
        }
    }
    finally { $graphics.Dispose() }
    $frame = $normalize.Invoke($null,@([IntPtr]::Zero,$client,$image))
    [pscustomobject]@{ Page='Materials'; Frame=$frame }
}
$sourceImage = [Drawing.Bitmap]::new((Join-Path $FrameDirectory 'live-materials.png'))
try {
    $measureIcon = (Get-Command Get-NikkeMaterialIconMatch).ScriptBlock
    function Get-NikkeMaterialIconMatch($Signature) {
        $match = & $measureIcon $Signature
        if ($script:obstructed -gt 0) {
            $script:obstructed--
            $match.accepted = $false
            $script:refreshList = $true
        }
        return $match
    }
    $script:obstructed = 1
    $script:refreshed = 0
    foreach ($step in 62,63,80,120) {
        $script:views = 0
        $lastRow = 0
        $start = New-GridFixture 0
        if ($step -eq 62) {
            $script:NikkeCaptureDiagnostics = @{
                Directory = Join-Path $PSScriptRoot ('frames\material-read-' + [guid]::NewGuid().ToString('N'))
                Subject = '材料'
            }
        }
        try { $items = Read-NikkeInventoryTab $start $fixtureProfiles.Materials $token }
        finally {
            $start.Frame.Dispose()
            $state = $script:NikkeCaptureDiagnostics
            Complete-NikkeDiagnosticScope $state
            $script:NikkeCaptureDiagnostics = $null
        }
        if ($state) {
            $lines = Get-Content -LiteralPath $state.ObservationPath -Encoding UTF8 | ForEach-Object { ConvertFrom-Json -InputObject $_ }
            $records = @($lines | Where-Object field -eq '物品名称、数量与规格')
            if ($records.Count -ne 3) { throw '缺少三种材料的详情记录。' }
            foreach ($row in $records) {
                $icon = $row.read | Where-Object method -eq 'material-icons'
                $text = $row.read | Where-Object method -eq 'material-text'
                $picture = $row.images[1]
                if ($row.status -cne 'read' -or -not $icon.list.accepted -or -not $icon.popup.accepted -or
                    $row.value.kind -cne $icon.list.kind -or $row.value.kind -cne $icon.popup.colorKind -or
                    $text.scales.Count -lt 2 -or $picture.area[0] -ne 1214 -or
                    $picture.area[1] -ne ($row.images[0].area[1] - 157) -or $picture.area[2] -ne 134 -or
                    $picture.area[3] -ne 136 -or -not (Test-Path -LiteralPath (Join-Path $state.ImageDirectory (Split-Path -Leaf $picture.file)))) {
                    throw '材料图标、颜色依据、独立数量复核记录或诊断裁图不完整。'
                }
            }
        }
        if ($items.Count -ne 3 -or $items['credit/'].quantity -ne 10283458 -or
            $items['battleData/'].quantity -ne 42633823 -or $items['coreDust/'].quantity -ne 6622) {
            throw "滚动 $step 像素时漏读末行材料。"
        }
    }
    if ($script:refreshed -ne 1) { throw '首次遮挡时未重新取材料列表帧。' }
    $script:obstructed = 2
    $script:views = 0
    $start = New-GridFixture 0
    try {
        $null = Read-NikkeInventoryTab $start $fixtureProfiles.Materials $token
        throw '连续两次材料图标不明确时未拦截。'
    }
    catch { if ($_.Exception.Message -notmatch '仍无法确认材料列表图标') { throw } }
    finally { $start.Frame.Dispose(); $script:refreshList = $false }
    $step = 120
    $lastRow = 2
    $script:views = 0
    $start = New-GridFixture 0
    try { $items = Read-NikkeInventoryTab $start $fixtureProfiles.Materials $token }
    finally { $start.Frame.Dispose() }
    if ($items.Count -or $script:views -ne 4) { throw '未在滚动后画面不再移动时结束。' }
}
finally { $sourceImage.Dispose() }
& {
    $mock = @{ Calls=0; Samples=@() }
    $data = New-DetailFixture 'item-m1'
    $reference = $fixtureProfiles.Materials | Where-Object Kind -CEQ 'battleData'
    $candidate = @{ Kind='battleData'; MaterialIcon=(Get-NikkeMaterialIconMatch $reference.Pixels) }
    function Read-NikkeText($Image,$Area,$Scale,$Ink) {
        if ($Area[0] -eq 1180) { return '战斗数据辑' }
        $i = $mock.Calls++
        if ($mock.SingleScale -and $Scale -ne 4) { return '' }
        $line = $mock.Samples[[Math]::Min($i,$mock.Samples.Count-1)]
        if ($Area[3] -eq 88) { return "战斗数据辑$line" }
        return $line
    }
    function Read-Quantity([string[]]$Numbers) {
        $mock.Calls=0
        $mock.Samples=@($Numbers | ForEach-Object { "持有数:$_" })
        (Read-NikkeInventoryItem $data $candidate -Materials).quantity
    }
    try {
        if ((Read-Quantity '42,633,82','42,633,823','42633823') -ne 42633823 -or $mock.Calls -lt 5) {
            throw '未跳过残缺分组并跨尺度确认数量。'
        }
        foreach ($case in @(@('42,633,82'),@('42,,633'),@('42,633,'),@(',42'),@('42,633','42,634'),
            @('42,633','42,633','42,633','42634'),@('1'))) {
            $mock.SingleScale = $case[0] -eq '1'
            try { $null=Read-Quantity $case; throw "误接受了持有数 $case。" }
            catch { if ($_.Exception.Message -notmatch '无法确认物品名称或持有数|持有数读数冲突') { throw } }
        }
    }
    finally { $data.Frame.Dispose() }
}
& {
    $source = [Drawing.Bitmap]::new((Join-Path $FrameDirectory 'live-materials.png'))
    $mock = @{ Calls=0 }
    function Wait-NikkePage {
        $mock.Calls++
        $image=$source.Clone()
        $g=[Drawing.Graphics]::FromImage($image)
        try {
            switch ($mode) {
                hole { $g.FillRectangle([Drawing.Brushes]::White,644,325,112,112) }
                first { $g.FillRectangle([Drawing.Brushes]::White,128,325,112,112) }
                row { $g.FillRectangle([Drawing.Brushes]::White,100,455,2370,110) }
                tail { $g.FillRectangle([Drawing.Brushes]::White,100,840,270,110) }
                default { $g.FillRectangle([Drawing.Brushes]::White,100,315,2370,935) }
            }
        }
        finally { $g.Dispose() }
        $frame=$normalize.Invoke($null,@([IntPtr]::Zero,$client,$image))
        [pscustomobject]@{Page='Materials';Frame=$frame}
    }
    function Read-NikkeText { if ($mode -eq 'empty' -or ($mode -eq 'once' -and $mock.Calls -eq 1)) { '暂无物品' } }
    function Open-NikkeInventoryCard { throw '异常网格不应点击。' }
    try {
        foreach ($mode in 'hole','first','row','tail','zero','once','empty') {
            $mock.Calls=0
            try {
                $items=Read-NikkeInventoryTab @{Page='Materials'; Frame=@{Window=[IntPtr]::Zero}} $fixtureProfiles.Materials $token
                if ($mode -ne 'empty' -or $items.Count) { throw "网格误判为空库存 $mode" }
            }
            catch [FormatException] { if ($mode -eq 'empty' -or $_.Exception.Message -notmatch '空库存提示') { throw } }
            if ($mock.Calls -ne 2) { throw "未独立判页两次 $mode" }
        }
    }
    finally { $source.Dispose() }
}
'持有数分组、跨尺度确认、网格残缺、两帧空库存与定位失败分流通过。'
'已验证物品规格、补读错页、成长套组漏字、物品栏超时提醒、长列表及滚动到底。'
