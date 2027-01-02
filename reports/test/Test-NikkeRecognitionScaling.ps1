[CmdletBinding()]
param([string]$Frames, [string]$ProjectRoot, [string]$DetailDiagnostic)
$ErrorActionPreference='Stop'
if (-not $Frames) { $Frames=Join-Path $PSScriptRoot 'frames' }
if (-not $ProjectRoot) { $ProjectRoot=Split-Path (Split-Path $PSScriptRoot) }
foreach ($file in 'Initialize','CaptureDiagnostics','Navigation','Recognition','AccountResources') {
    . (Join-Path $ProjectRoot "src\$file.ps1")
}
. (Join-Path $PSScriptRoot 'ResourceFixtures.ps1')
$full=Join-Path $Frames 'v011-full-1440'
$res=Join-Path $Frames 'v019-resources'

function Invoke-SmallView($Path,$Widths,[scriptblock]$Check) {
    $source=[Drawing.Bitmap]::new($Path)
    try {
        foreach ($w in $Widths) {
            $view=Get-FixtureView $source $w
            try { & $Check $view $w }
            finally { $view.Dispose() }
        }
    } finally { $source.Dispose() }
}

# Only a single, complete tab keyword can identify the active tab.
& {
    foreach ($case in @(
        @('装备 0','装备'), @('装备O','装备'), @('》装备','装备'), @('技能①','技能'),
        @('装备 技能',$null), @('装',$null), @('技',$null), @('',$null)
    )) {
        if ((Get-NikkeDetailTabKeyword $case[0]) -cne $case[1]) { throw "页签关键词错误 $case" }
    }
    function Read-NikkeText($Image,$Area,$Scale) {
        if ($Area[2] -eq 119) { return $fullRead }
        if ($Area[0] -ne 2141 -or $Area[2] -ne 69) { throw '文字区应避开信息图标。' }
        if ($Scale -eq 6) { $sixReads.Add($Area[3]) }
        if ($Area[1] -eq $y -and $Area[3] -eq 34) {
            if ($Scale -eq 2) { return $shortRead }
            if ($Scale -eq 6) { return $shortSix }
        }
        if ($Area[1] -eq $y-4 -and $Area[3] -eq 42) {
            if ($Scale -eq 4) { return $tallRead }
            if ($Scale -eq 6) { return $tallSix }
        }
        throw '页签补读区域或倍率不符。'
    }
    foreach ($y in 929,879) {
        $label=@(2141,$y,119,34)
        foreach ($case in @(
            @('装备','装备O','','','','',$true,''),
            @('技能','','','技能 0','','',$true,''),
            @('装备','装备技能','》装备','','','',$true,''),
            @('装备','技能O','装备','装备','装备','装备',$false,''),
            @('装备','','装备','技能','装备','装备',$false,''),
            @('装备','','','','装备O','》装备',$true,'34,42'),
            @('技能','装备技能','','','技能','技能 0',$true,'34,42'),
            @('装备','','','','装备','',$false,'34,42'),
            @('装备','','','','装备','技能',$false,'34,42'),
            @('装备','','','','','装备',$false,'34'),
            @('装备','','','','装备技能','装备',$false,'34')
        )) {
            $target,$fullRead,$shortRead,$tallRead,$shortSix,$tallSix,$want,$heights=$case
            $sixReads=[Collections.Generic.List[int]]::new()
            if ((Test-NikkeDetailTab $null $label $target) -ne $want -or ($sixReads -join ',') -cne $heights) {
                throw "页签复核失败 y=$y $case"
            }
        }
    }
}

# The two possible 1258-wide client heights give different OCR results.
$normalize=[NikkeCollector.Desktop].GetMethod('NormalizeFrame',[Reflection.BindingFlags]'NonPublic,Static')
foreach ($height in 707,708) {
    $client=[Drawing.Rectangle]::new(0,0,1258,$height)
    foreach ($sample in '009-Return','043-Return','065-Detail','079-Return','115-Return','120-Skills','030-Return') {
        $source=[Drawing.Bitmap]::new((Join-Path $full "$sample.png"))
        try { $small=Resize-ResourceFixture $source 1258 $height }
        finally { $source.Dispose() }
        try { $frame=$normalize.Invoke($null,@([IntPtr]1,$client,$small)) }
        finally { $small.Dispose() }
        try {
            $expected,$other=if ($sample -like '*-Skills') { 'Skills','Equipment' } else { 'Equipment','Skills' }
            $failure=''
            $script:NikkeDiagnosticReads=[Collections.Generic.List[object]]::new()
            $page=Get-NikkePage $frame.Image $expected -FailureDetail ([ref]$failure)
            $six=@($script:NikkeDiagnosticReads | Where-Object { $_.area[0] -eq 2141 -and $_.scale -eq 6 })
            $script:NikkeDiagnosticReads=$null
            if ($sample -eq '030-Return') {
                if ($page -or $failure -notlike '详情辅助标题*') { throw "遮挡标题不应通过 $height" }
                continue
            }
            if (-not $page -or -not $page.Signature -or (Get-NikkePage $frame.Image $other)) {
                throw "1258x$height $sample 页签错误 $failure"
            }
            $needSix=$height -eq 707 -and $sample -in '043-Return','065-Detail'
            if ($six.Count -ne (2 * [int]$needSix)) { throw "1258x$height $sample 的 6 倍补读次数异常" }
        } finally { $frame.Dispose() }
    }
}
foreach ($number in '095','098') {
    Invoke-SmallView (Join-Path $full "$number-Skills.png") @(2414) {
        param($Image,$Width)
        $page=Get-NikkePage $Image Skills
        if (-not $page -or $page.OffsetY -ne 0 -or (Get-NikkePage $Image Equipment)) { throw "$number / $Width 技能页签" }
    }
}
if ($DetailDiagnostic) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip=[IO.Compression.ZipFile]::OpenRead((Get-Item -LiteralPath $DetailDiagnostic).FullName)
    try {
        $entries=@($zip.Entries | Where-Object { $_.FullName.Replace('\','/') -cmatch '^resources/\d+-Waiting-Equipment-\d+-2414x1358\.png$' })
        if ($entries.Count -ne 1 -or $entries[0].Length -gt 20MB) { throw '需要 574 级装备页超时的诊断包。' }
        $stream=$entries[0].Open()
        try {
            $image=[Drawing.Bitmap]::new($stream)
            try {
                $page=Get-NikkePage $image Equipment
                if (-not $page -or $page.OffsetY -ne 0 -or -not $page.Signature -or
                    (Get-NikkePage $image Skills) -or (Read-NikkeSynchronizerLevel $image) -ne 574) {
                    throw '未正确确认装备页、角色特征和 574 级同步器。'
                }
            } finally { $image.Dispose() }
        } finally { $stream.Dispose() }
    } finally { $zip.Dispose() }
    '2414 宽装备页超时原图和 574 级同步器通过。'
}
'两种布局的关键词匹配、冲突拦截、1258 宽两种高度的页签复核和 2414 宽技能页通过。'

# Weak T10 marks at the left, ordinary cards and the core badge are tested
# before any popup exists. Check the actual page offset, including compact UI.
$refs=(Get-Content -LiteralPath (Join-Path $full 'nikke-full-150.json') -Raw -Encoding UTF8 | ConvertFrom-Json).characters
foreach ($id in 1,6,10,17,35,40,54,72) {
    $ref=$refs[$id-1]
    Invoke-SmallView (Join-Path $full "$($id.ToString('000'))-Detail.png") @(1280,1366,1920,3840) {
        param($Image,$Width)
        $page=Get-NikkePage $Image Equipment
        if (-not $page -or (Read-NikkeStarLevel $Image).Stars -ne $ref.stars) { throw "$id / $Width 星级或装备页" }
        foreach ($part in $script:SlotPoints.Keys) {
            $want=@($ref.gear.$part | Where-Object { $_ }).Count -gt 0
            if ((Test-NikkeOverload $Image $part $page.OffsetY) -ne $want) { throw "$id / $Width / $part T10 标记" }
        }
    }
}
foreach ($part in $script:SlotPoints.Keys) {
    Invoke-SmallView (Join-Path $full "001-$part.png") @(2560,1366,1920) {
        param($Image,$Width)
        $page=Get-NikkePage $Image Gear
        if ($page.Part -cne $part) { throw "$part / $Width 装备弹窗" }
        & {
            function Read-NikkeText { if ($part -ceq '头部') { '腿部' } else { '头部' } }
            if (Read-NikkeGearPart $Image $page.CloseY) { throw '部位图标与文字冲突时仍接受。' }
        }
    }
}
'装备识别、部位冲突、星级和核心强化通过。'

$labels=(Import-PowerShellDataFile (Join-Path $res 'expected.psd1')).Quantity
$labels+=@{'item-c10'=1; 'item-c11'=15; 'item-c13'=15; 'item-c15'=36}
$kinds=@{5='thirtyDay';8='challenger';9='arkSupplyI';10='creditBox';11='coreDustBox'
         13='battleDataBox';15='creditBox';19='growthSet';20='growthSet'}
$hours=@{10=8;11=2;13=2;15=2;19=8;20=1}
$profiles=Get-NikkeInventoryProfiles
foreach ($tab in 'Consumables','Materials') {
    $isMaterial=$tab -ceq 'Materials'
    $prefix=if ($isMaterial) { 'item-m' } else { 'item-c' }
    $wanted=if ($isMaterial) { @{1='battleData';2='credit';3='coreDust'} } else { $kinds }
    Invoke-SmallView (Join-Path $res "live-$tab.png") @(1280,1352,1366,1440,1536) {
        param($List,$Width)
        if ((Get-NikkePage $List $tab).Tab -cne $tab) { throw "$Width 物品栏页签 $tab" }
        $cards=[NikkeCollector.ResourceVision]::InventoryCards($List)
        foreach ($id in $wanted.Keys) {
            $key="$prefix$id"
            $card=$cards[$id]
            $icon=[NikkeCollector.ResourceVision]::DescribeIcon($List,$card)
            $kind=Find-NikkeInventoryKind $icon $profiles.$tab
            if ($kind -cne $wanted[$id]) { throw "$key / $Width 图标" }
            $candidate=@{Kind=$kind;Hours=$null;MaterialIcon=$null}
            if ($isMaterial) { $candidate.MaterialIcon=Get-NikkeMaterialIconMatch $icon }
            elseif ($kind -in $script:NikkeTimedBoxes) {
                $candidate.Hours=Read-NikkeBoxHours $List @(($card.X+32),($card.Y+12),63,23) -Optional -KnownBox
            }
            Invoke-SmallView (Join-Path $res "$key.png") @($Width) {
                param($Image,$Width)
                $page=Get-NikkePage $Image InventoryDetail
                if (-not $page) { throw "$key / $Width 无详情" }
                $detail=@{ Frame=@{ Image=$Image }; CloseY=$page.CloseY }
                $item=Read-NikkeInventoryItem $detail $candidate -Materials:$isMaterial
                if ($item.kind -cne $kind -or $item.quantity -ne $labels[$key] -or
                    (-not $isMaterial -and $item.hours -ne $hours[$id])) { throw "$key / $Width 物品种类、数量或规格" }
            }
        }
    }
}
'五种小窗口宽度下的 60 次物品栏列表与详情配对通过。'

$lists=@('list.png','v011-full-1440\000-List.png','v011-lobby-forest\000-List.png',
    'v011-lobby-third\000-List.png','v011-window-1080\000-List.png',
    'v013-selection\search-d.png','v013-selection\search-variant.png',
    'v013-selection\search-empty.png','v0111-name\search.png')
foreach ($sample in $lists) {
    Invoke-SmallView (Join-Path $Frames $sample) @(1280,1366,1600,1920,2560) {
        param($Image,$Width)
        $page=Get-NikkePage $Image List
        if (-not $page -or $page.SearchOpen -ne ($sample -like '*search*')) { throw "$sample / $Width 列表或搜索状态" }
    }
}

$token=[Threading.CancellationToken]::None
foreach ($id in 31,78,79,82,109,115,124,140,150) {
    $number=$id.ToString('000')
    foreach ($tab in 'Detail','Skills','Return') {
        $expected=if ($tab -eq 'Skills') { 'Skills' } else { 'Equipment' }
        $other=if ($tab -eq 'Skills') { 'Equipment' } else { 'Skills' }
        Invoke-SmallView (Join-Path $full "$number-$tab.png") @(1280) {
            param($Image,$Width)
            $page=Get-NikkePage $Image $expected
            if (-not $page -or (Get-NikkePage $Image $other)) { throw "$id / $tab 页签" }
            if ($id -in 82,124,150 -and $tab -eq 'Detail') {
                $page | Add-Member NoteProperty Frame @{Image=$Image;Window=[IntPtr]::Zero}
                $want=$refs[$id-1].name
                $got=Read-NikkeRoleName @{Detail=$page} $token -VerifySelection -VerifiedQuery $want
                if ($got -cne $want) { throw "$number 姓名 $got" }
            }
        }
    }
}
'45 次列表和搜索状态、装备与技能页签、普通版姓名和士兵 O.W. 通过。'

$popupCount=0
foreach ($id in 1,2,11,17,22,24,26,27,37,41,43,46,48,49,50,51,53,55,56,58,60,75,76,81) {
    $number=$id.ToString('000')
    foreach ($part in $script:SlotPoints.Keys) {
        $path=Join-Path $full "$number-$part.png"
        if (-not [IO.File]::Exists($path)) { continue }
        $popupCount++
        Invoke-SmallView $path @(1280,1366,1600,2560) {
            param($Image,$Width)
            $page=Get-NikkePage $Image Gear
            if ($page.Part -cne $part -or $page.RowsY.Count -ne 3) { throw "$number / $part / $Width 弹窗" }
            foreach ($row in 0..2) {
                $actual=(Read-NikkeAffix $Image $page.RowsY[$row]) -join '/'
                $want=$refs[$id-1].gear.$part[$row] -join '/'
                if ($actual -cne $want) { throw "$number / $part / $Width / $row 期望 $want，实际 $actual。" }
            }
        }
    }
}
if ($popupCount -ne 44) { throw "缺少装备弹窗样张，实际 $popupCount。" }
'44 张弹窗在四档宽度下的部位、词条、空槽和百分比通过。'
