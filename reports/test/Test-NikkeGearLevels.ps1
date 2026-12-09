[CmdletBinding()]
param([string]$FrameDirectory)

$ErrorActionPreference = 'Stop'
if (-not $FrameDirectory) { $FrameDirectory = Join-Path $PSScriptRoot 'frames' }
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\Navigation.ps1')
. (Join-Path $project 'src\Recognition.ps1')

function Get-TestEquipment {
    param([Drawing.Bitmap]$Image)
    $detail = Get-NikkePage $Image 'Equipment'
    if (-not $detail) { throw '样张没有通过装备页校验。' }
    $detail | Add-Member -NotePropertyName Frame -NotePropertyValue ([pscustomobject]@{ Image = $Image })
    return $detail
}

$cases = @(
    @{ File = 'v011-full-1440/001-Detail.png'; Expected = @{ '头部'='05'; '身躯'='05'; '臂部'='05'; '腿部'='05' } }
    @{ File = 'v011-full-1440/010-Detail.png'; Expected = @{ '头部'='00'; '身躯'='00'; '臂部'='00'; '腿部'='00' } }
    @{ File = 'v011-full-1440/016-Detail.png'; Expected = @{ '腿部'='03' } }
    @{ File = 'v011-full-1440/017-Detail.png'; Expected = @{ '头部'='01' } }
    @{ File = 'v011-full-1440/024-Detail.png'; Expected = @{ '腿部'='01' } }
    @{ File = 'v011-full-1440/027-Detail.png'; Expected = @{ '身躯'='01' } }
    @{ File = 'v011-full-1440/040-Detail.png'; Expected = @{ '头部'='02' } }
    @{ File = 'v011-window-1080/001-Detail.png'; Expected = @{ '头部'='05'; '身躯'='05'; '臂部'='05'; '腿部'='05' } }
    @{ File = 'v011-window-1080/002-Detail.png'; Expected = @{ '腿部'='00' } }
)

$verified = 0
foreach ($case in $cases) {
    $image = [Drawing.Bitmap]::new((Join-Path $FrameDirectory $case.File))
    try {
        $detail = Get-TestEquipment $image
        foreach ($pair in $case.Expected.GetEnumerator()) {
            if (-not (Test-NikkeOverload $image $pair.Key $detail.OffsetY)) {
                throw "$($case.File) $($pair.Key)未通过 T10 校验。"
            }
            $actual = Read-NikkeGearLevel ([pscustomobject]@{ Detail = $detail }) $pair.Key
            if ($actual -cne $pair.Value) { throw "$($case.File) $($pair.Key)预期 $($pair.Value)，实测 $actual。" }
            $verified++
        }
    }
    finally { $image.Dispose() }
}

$original = [Drawing.Bitmap]::new((Join-Path $FrameDirectory 'v011-full-1440/001-Detail.png'))
$testFour = [Drawing.Bitmap]::new($original)
$testMissing = [Drawing.Bitmap]::new($original)
$compact = [Drawing.Bitmap]::new($original.Width, $original.Height)
try {
    $detail = Get-TestEquipment $original
    $area = $script:GearLevelAreas['头部']
    $x = $area[0] + 15
    $y = $area[1] + $detail.OffsetY + 2
    $graphics = [Drawing.Graphics]::FromImage($testFour)
    try {
        $graphics.FillRectangle([Drawing.Brushes]::Black, $x - 1, $y - 2, 13, 27)
        $graphics.FillRectangle([Drawing.Brushes]::White, $x, $y + 1, 2, 14)
        $graphics.FillRectangle([Drawing.Brushes]::White, $x + 8, $y, 2, 24)
        $graphics.FillRectangle([Drawing.Brushes]::White, $x, $y + 12, 10, 3)
    }
    finally { $graphics.Dispose() }
    $graphics = [Drawing.Graphics]::FromImage($compact)
    try { $graphics.DrawImageUnscaled($testFour, 0, -50) }
    finally { $graphics.Dispose() }
    $four = [pscustomobject]@{ Frame = [pscustomobject]@{ Image = $compact }; OffsetY = $detail.OffsetY - 50 }
    if ((Read-NikkeGearLevel ([pscustomobject]@{ Detail = $four }) '头部') -cne '04') {
        throw '合成 04 字形或紧凑布局识别失败。'
    }
    $result = try { Read-NikkeGearLevel ([pscustomobject]@{ Detail = $four; ReturnDetail = $detail }) '头部' } catch { $_ }
    if ($result -isnot [Management.Automation.ErrorRecord] -or $result.Exception.Message -notmatch '读数不一致') {
        throw '没有拒绝前后不一致的等级读数。'
    }
    $graphics = [Drawing.Graphics]::FromImage($testMissing)
    try {
        $graphics.FillRectangle([Drawing.Brushes]::Black, $area[0], ($area[1] + $detail.OffsetY), $area[2], $area[3])
    }
    finally { $graphics.Dispose() }
    $missing = [pscustomobject]@{ Frame = [pscustomobject]@{ Image = $testMissing }; OffsetY = $detail.OffsetY }
    if ((Read-NikkeGearLevel ([pscustomobject]@{ Detail = $missing; ReturnDetail = $detail }) '头部') -cne '05') {
        throw '未能从返回装备页补读等级。'
    }
}
finally {
    $compact.Dispose()
    $testMissing.Dispose()
    $testFour.Dispose()
    $original.Dispose()
}

$normal = [Drawing.Bitmap]::new((Join-Path $FrameDirectory 'v011-full-1440/052-Detail.png'))
$skills = [Drawing.Bitmap]::new((Join-Path $FrameDirectory 'v011-full-1440/001-Skills.png'))
$t10 = [Drawing.Bitmap]::new((Join-Path $FrameDirectory 'v011-full-1440/001-Detail.png'))
try {
    $normalDetail = Get-TestEquipment $normal
    $t10Detail = Get-TestEquipment $t10
    $gear = [ordered]@{}
    foreach ($part in $script:SlotPoints.Keys) {
        if (Test-NikkeOverload $normal $part $normalDetail.OffsetY) { throw "$part 的普通装备被识别成 T10。" }
        $gear[$part] = $null
    }
    $observation = Get-NikkePage $skills 'Skills'
    if (-not $observation) { throw '样张没有通过技能页校验。' }
    $observation | Add-Member -NotePropertyName Frame -NotePropertyValue ([pscustomobject]@{ Image = $skills })
    $role = [pscustomobject]@{ Name = '测试角色'; Detail = $normalDetail; Skills = $observation; Gear = $gear }
    $record = Read-NikkeRecord $role ([Threading.CancellationToken]::None)
    if ($record.gearLevels.Count -ne 0) { throw '非 T10 装备被写入了等级。' }

    $role.Detail = $t10Detail
    $role.Gear['头部'] = [pscustomobject]@{ RowsY = @() }
    $record = Read-NikkeRecord $role ([Threading.CancellationToken]::None)
    if ($record.gearLevels.Count -ne 1 -or $record.gearLevels['头部'] -cne '05' -or
        @($record.gear['头部'] | Where-Object { $null -ne $_ }).Count) {
        throw 'T10 装备的等级和词条输出不一致。'
    }
}
finally {
    $t10.Dispose()
    $skills.Dispose()
    $normal.Dispose()
}

$baseCard = [Drawing.Bitmap]::new((Join-Path $FrameDirectory 'v011-window-1080/002-Detail.png'))
$baseReturnCard = [Drawing.Bitmap]::new((Join-Path $FrameDirectory 'v011-window-1080/002-Return.png'))
$levelZeroPopup = [Drawing.Bitmap]::new((Join-Path $FrameDirectory 'v011-window-1080/002-腿部.png'))
$levelThreePopup = [Drawing.Bitmap]::new((Join-Path $FrameDirectory 'v011-full-1440/016-腿部.png'))
$skills = [Drawing.Bitmap]::new((Join-Path $FrameDirectory 'v011-full-1440/001-Skills.png'))
$unreadablePopupCard = [Drawing.Bitmap]::new($levelThreePopup)
try {
    $part = '腿部'
    $detail = Get-TestEquipment $baseCard
    $returnDetail = Get-TestEquipment $baseReturnCard
    foreach ($card in $detail,$returnDetail) {
        $card.Frame | Add-Member -NotePropertyName Client -NotePropertyValue ([Drawing.Rectangle]::new(0,0,1920,1080))
    }
    $popup = Get-NikkePage $levelThreePopup 'Gear'
    $zero = Get-NikkePage $levelZeroPopup 'Gear'
    $skillPage = Get-NikkePage $skills 'Skills'
    if ($popup.Part -cne $part -or $zero.Part -cne $part -or -not $skillPage) { throw '交叉校验样张没有通过页面校验。' }
    $popup | Add-Member -NotePropertyName Frame -NotePropertyValue ([pscustomobject]@{ Image = $levelThreePopup })
    $zero | Add-Member -NotePropertyName Frame -NotePropertyValue ([pscustomobject]@{ Image = $levelZeroPopup })
    $skillPage | Add-Member -NotePropertyName Frame -NotePropertyValue ([pscustomobject]@{ Image = $skills })
    $role = [pscustomobject]@{
        Name = '测试角色'
        Detail = $detail
        ReturnDetail = $returnDetail
        Skills = $skillPage
        Gear = [ordered]@{ '头部' = $null; '身躯' = $null; '臂部' = $null; '腿部' = $zero }
    }
    if ((Read-NikkeGearStatLevel $zero $zero.Frame $part).Level -cne '00' -or
        (Read-NikkeGearLevel $role $part) -cne '00') { throw '两路一致时应保留真实的等级 00。' }

    # Pair a real 00 card with a real 03 popup to reproduce a plausible first read of 00.
    $role.Gear[$part] = $popup
    $statReading = Read-NikkeGearStatLevel $popup $popup.Frame $part
    if ((Read-NikkeGearCardLevel $role $part) -cne '00' -or $statReading.Level -cne '03' -or
        $statReading.Summary -cnotmatch '53281.*1417') { throw '未重现首读 00、弹窗能力值对应 03 的场景。' }
    $record = Read-NikkeRecord $role ([Threading.CancellationToken]::None)
    $dictionary = Read-NikkeDataDictionary
    $dictionary.Roles[(Get-NikkeNameKey $role.Name)] = 1
    $code = ConvertTo-NikkeCodeRecord $record $dictionary
    $decoded = [NikkeCollector.DataCode]::DecodeRecord([Convert]::FromBase64String($code.Encoded))
    if ($record.gearLevels[$part] -cne '03' -or $decoded.Levels[3] -ne 3) {
        throw '确认后的腿部装备等级 03 未写入数据码。'
    }

    $graphics = [Drawing.Graphics]::FromImage($unreadablePopupCard)
    try { $graphics.FillRectangle([Drawing.Brushes]::Black,1215,($popup.CloseY + 157),30,42) }
    finally { $graphics.Dispose() }
    $popup.Frame = [pscustomobject]@{ Image = $unreadablePopupCard }
    $failure = try { Read-NikkeGearLevel $role $part } catch { $_.Exception.GetBaseException() }
    if ($failure -isnot [FormatException] -or $failure.Message -cnotmatch '卡面 00.*对应 03' -or
        -not [object]::ReferenceEquals($failure.Data['NikkeGearStatFrame'],$popup.Frame) -or
        $failure.Data['NikkeGearStatRegion'].IsEmpty) { throw '未拒绝冲突读数或未选中弹窗诊断截图。' }
    $failure = try { Read-NikkeRecord $role ([Threading.CancellationToken]::None) } catch { $_.Exception.GetBaseException() }
    if ($failure -isnot [FormatException] -or $failure.Data['NikkeRoleName'] -cne $role.Name) {
        throw '等级冲突无法确认时仍生成了角色记录。'
    }
}
finally {
    $unreadablePopupCard.Dispose()
    $skills.Dispose()
    $levelThreePopup.Dispose()
    $levelZeroPopup.Dispose()
    $baseReturnCard.Dispose()
    $baseCard.Dispose()
}
"装备等级验证通过。实机卡面 $verified 次，覆盖 04 合成字形、紧凑布局、跨帧补读、非 T10 跳过、00 与 03 冲突后正确编码，以及未确认读数拒绝和诊断截图。"
