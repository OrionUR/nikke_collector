[CmdletBinding()]
param([string]$ProjectRoot,[string]$Frames)
$ErrorActionPreference='Stop'
if (-not $ProjectRoot) { $ProjectRoot=Split-Path (Split-Path $PSScriptRoot) }
if (-not $Frames) { $Frames=Join-Path $PSScriptRoot 'frames' }
foreach ($file in 'Initialize','Navigation','Recognition','AccountResources') {
    . (Join-Path $ProjectRoot "src\$file.ps1")
}
foreach ($pair in @(
    @('s64','564'),@('S64','564'),@('56D','560'),@('56O','560'),@('dSo','050'),
    @('OIZƷASGTBq','0123456789'),@('0123456789','0123456789'),@('O5','05'),@('B.1S','8.15'),
    @('士兵O.W.','士兵O.W.'),@('方舟官方补给物资I','方舟官方补给物资I'),@('MAX','MAX'),
    @('LV.56D/200','LV.56D/200'),@('S小时','S小时'),@('56D/M','56D/M'),@('1?3','1?3')
)) {
    if ((ConvertFrom-NikkeNumberText $pair[0]) -cne $pair[1]) { throw "数字纠正 $($pair[0])" }
}
if ((ConvertFrom-NikkeQuantity '3,O57,73S') -ne 3057735 -or
    (ConvertFrom-NikkeQuantity 'O') -ne 0 -or $null -ne (ConvertFrom-NikkeQuantity '1,2S') -or
    $null -ne (ConvertFrom-NikkeQuantity '5.6O') -or $null -ne (ConvertFrom-NikkeQuantity '5O%')) {
    throw '持有数格式错误。'
}
if ((ConvertFrom-NikkeBoxName '成长套组:SH') -cne '成长套组:5H' -or
    (ConvertFrom-NikkeBoxName '3O天成长补给箱') -cne '30天成长补给箱' -or
    (ConvertFrom-NikkeBoxName '方舟官方补给物资II') -cne '方舟官方补给物资II') { throw '物品规格或编号。' }
$full=Join-Path $Frames 'v011-full-1440'
$blank=[Drawing.Bitmap]::new(2560,1440)
try {
    & {
        function Read-NikkeText { '成长套组:IH持有数:1,2S6' }
        $record=Read-NikkeInventoryDetail @{Frame=@{Image=$blank};CloseY=350} -RequireResource
        if ($record.Name -cne '成长套组:1H' -or $record.Quantity -ne 1256) { throw '物品详情纠正。' }
        function Read-NikkeText { 'S小时' }
        if ((Read-NikkeBoxHours $blank @(0,0,63,23) -KnownBox) -ne 5) { throw '箱子小时数。' }
        function Read-NikkeText { '1Z.S2%' }
        if ((Read-NikkePercentage $blank 820 '攻击力增加') -cne '12.52%') { throw '百分比纠正。' }
        function Read-NikkeSkillCandidate { @{single=$true} }
        function Read-NikkeOcr { @{Text='S'} }
        if ((Read-NikkeSkillLevel $blank ([Drawing.Rectangle]::Empty) 1) -ne 5) { throw '技能纠正。' }
        function Read-NikkeSkillCandidate { @{single=$true;candidate=6} }
        try { $null=Read-NikkeSkillLevel $blank ([Drawing.Rectangle]::Empty) 1; throw '技能冲突被放行。' }
        catch [InvalidOperationException] { if (-not $_.Exception.Data['NikkeSkillConflict']) { throw } }
        function Read-NikkeText { if ($args[2] -eq 4) { '信用点盒持有数:15' } else { '信用点盒持有数:1D' } }
        try { $null=Read-NikkeInventoryDetail @{Frame=@{Image=$blank};CloseY=350}; throw '持有数冲突被放行。' }
        catch { if ($_.Exception.Message -notlike '持有数读数冲突*') { throw } }
    }
    & {
        $badge=[Drawing.Bitmap]::new((Join-Path $full '001-Collection.png'))
        $detail=[Drawing.Bitmap]::new((Join-Path $full '001-Detail.png'))
        try {
            function Read-NikkeText { '1S阶段' }
            if ((Read-NikkeCollectionBadge $badge).stage -ne 15) { throw '收藏品阶段纠正。' }
            function Read-NikkeGlyph { throw '测试 OCR 补读' }
            function Read-NikkeText { 'OS' }
            if ((Read-NikkeStarLevel $detail).Stars -ne 8) { throw '核心强化前导零。' }
            function Read-NikkeText { 'MAX' }
            if ((Read-NikkeStarLevel $detail).Stars -ne 10) { throw 'MAX 被误改。' }
        } finally { $badge.Dispose(); $detail.Dispose() }
    }
} finally { $blank.Dispose() }
'数字纠正、单位、前导零、姓名、编号、数量、小时数、百分比、技能、收藏品、核心强化及冲突拦截通过。'
