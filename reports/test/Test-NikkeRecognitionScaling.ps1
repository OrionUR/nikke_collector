[CmdletBinding()]
param([string]$Frames, [string]$ProjectRoot)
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
