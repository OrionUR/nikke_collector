param([string]$PackageRoot)
$ErrorActionPreference = 'Stop'
$project = if ($PackageRoot) { $PackageRoot } else { Split-Path (Split-Path $PSScriptRoot) }
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\Navigation.ps1')
. (Join-Path $project 'src\Recognition.ps1')
. (Join-Path $project 'src\Search.ps1')

$token = [Threading.CancellationToken]::None
$peers = $script:NikkeIdentityPeers
$pairs = @(foreach ($short in $script:NikkeSharedShortNames | Sort-Object) {
    foreach ($long in $peers[$short] | Sort-Object) {
        if ($long.StartsWith(($short + ':'),[StringComparison]::Ordinal)) {
            [pscustomobject]@{ Base = $short; Variant = $long; Suffix = ($long -split ':',2)[1] }
        }
    }
})
if ($pairs.Count -lt 34) { throw "同名前缀测试只覆盖 $($pairs.Count) 对。" }
foreach ($newName in '梅登：冰玫瑰','吉萝婷：寒冬杀手','白雪公主：重型武装') {
    $key = Get-NikkeNameKey $newName
    if ($key -cnotin $pairs.Variant -or $script:NikkeIdentityRoster[$key].official_name -cne $newName) {
        throw "缺少 $newName 的同名识别资料。"
    }
}
$normalize = [NikkeCollector.Desktop].GetMethod('NormalizeFrame',[Reflection.BindingFlags]'NonPublic,Static')
$client = [Drawing.Rectangle]::new(0,0,2560,1440)
$unresolved = @('艾玛','银华')

function New-FixturePage {
    param([string]$Page,[string]$Key,[string[]]$Fragments,[switch]$IncludeVisual,[switch]$ElementOnly)
    $image = [Drawing.Bitmap]::new(2560,1440,[Drawing.Imaging.PixelFormat]::Format32bppRgb)
    $profile = if ($Key) { $script:NikkeIdentityRoster[$Key] }
    $image.Tag = [pscustomobject]@{
        Key = $Key
        Fragments = $Fragments
        Element = $null
        Weapon = $null
        Squad = $null
    }
    if ($IncludeVisual -or $ElementOnly) { $image.Tag.Element = $profile.element }
    if ($IncludeVisual -and $Key) {
        $image.Tag.Weapon = $profile.weapon
        $image.Tag.Squad = $script:NikkeIdentitySquads[$Key]
    }
    try {
        $frame = $normalize.Invoke($null,@([IntPtr]::Zero,$client,$image))
        return [pscustomobject]@{ Page = $Page; SearchOpen = ($Page -eq 'List'); Frame = $frame; OffsetY = 0 }
    }
    catch { $image.Dispose(); throw }
}

function Read-NikkeNameFragment {
    param($Image,[switch]$Context)
    $Image.Tag.Fragments
}
function Read-NikkePrimaryElement { param($Image,$OffsetY) $Image.Tag.Element }
function Read-NikkeWeaponType { param($Image,$OffsetY) $Image.Tag.Weapon }
function Read-NikkeIdentitySquad {
    param($Image,$OffsetY)
    [pscustomobject]@{ Value = $Image.Tag.Squad; Reads = $Image.Tag.Squad }
}
function Start-Sleep { param([int]$Milliseconds) }
function Get-NikkeCaptureFrame { throw '同名角色测试不得采集屏幕。' }

function Assert-FixtureName {
    param($Page,[string]$Expected,[string]$VerifiedQuery,[switch]$Sequential)
    try {
        $actual = ''
        try {
            $actual = Read-NikkeRoleName ([pscustomobject]@{ Detail = $Page }) $token -VerifySelection:(-not $Sequential) -VerifiedQuery $VerifiedQuery
        }
        catch [FormatException] {
            if ($Expected) { throw }
            if (-not $_.Exception.Data['NikkeRoleIdentityRegion']) { throw '身份未确认时缺少身份区域诊断。' }
        }
        if ([string]$actual -cne $Expected) { throw "预期身份「$Expected」，实际「$actual」。" }
    }
    finally { $Page.Frame.Dispose() }
}

function Open-NikkeRoster { New-FixturePage 'List' }
function Test-NikkeListToggle { return $false }
function Wait-NikkePage { New-FixturePage 'Search' }
function Test-NikkeSearchText { return $true }
function Find-NikkeSearchHits {
    $result = New-FixturePage 'Search'
    $cards = @([pscustomobject]@{ X = 185; Y = 610 })
    if ($script:ShowTarget) { $cards += [pscustomobject]@{ X = 383; Y = 610 } }
    $result | Add-Member Cards $cards
    $result | Add-Member MoreCards $false
    return $result
}
function Move-NikkePage {
    param($From,[int[]]$Point,[string]$To)
    if ($To -cne 'Equipment') { return New-FixturePage $To }
    $key = if ($Point[0] -eq 185) { $script:FirstHit } else { $script:Target }
    $script:Opened.Add($key)
    New-FixturePage $To $key @($script:Pair.Base) -IncludeVisual
}
function Invoke-NikkeRolePages {
    param($Detail,$Index,$Cancellation,$Owned,$OnRole,[string]$SelectedName,$OnSkip)
    & $OnRole $SelectedName $Detail.Frame.Image.Tag.Key
    return $Detail
}

& {
    $evidence=@{starts=0;ends=0}
    $emma=New-FixturePage Equipment '艾玛:战术升级' @() -IncludeVisual
    $other=New-FixturePage Equipment '银华:战术升级' @() -IncludeVisual
    $weak=New-FixturePage Equipment '艾玛:战术升级' @() -ElementOnly
    $label=$script:NameLabels['艾玛:战术升级']
    try {
        Add-NikkeTacticalFrame $evidence @('战术','战术','战术升')
        Add-NikkeTacticalFrame $evidence @('术升级','升级','升级')
        if ($evidence.starts -ne 1 -or $evidence.ends -ne 1 -or
            (Find-NikkeTacticalVariant $evidence $emma $emma @('战术','升级') $label)) { throw '同帧被重复确认。' }
        Add-NikkeTacticalFrame $evidence @('战术升')
        if (Find-NikkeTacticalVariant $evidence $emma $emma @('战术升') $label) { throw '残缺后缀被接受。' }
        Add-NikkeTacticalFrame $evidence @('术升级')
        if ((Find-NikkeTacticalVariant $evidence $emma $emma @('战术升','术升级') '') -cne $label) { throw '属性与武器未能确认战术升级。' }
        foreach ($case in @(
            @($emma,$weak,'战术升',$label),@($emma,$other,'战术升',$label),
            @($other,$other,'战术升',$label),@($emma,$emma,'银华:',''),@($emma,$emma,'战术升','艾玛'),
            @($emma,$emma,'华:战术升级','')
        )) {
            if (Find-NikkeTacticalVariant $evidence $case[0] $case[1] @($case[2],'术升级') $case[3]) { throw '误接受了武器缺失或身份冲突。' }
        }
        $saved=$script:NikkeIdentityRoster['银华:战术升级']
        try {
            $script:NikkeIdentityRoster['银华:战术升级']=$script:NikkeIdentityRoster['艾玛:战术升级']
            if (Find-NikkeTacticalVariant $evidence $emma $emma @('战术升','术升级') $label) { throw '多个战术升级候选时仍接受了搜索词。' }
        }
        finally { $script:NikkeIdentityRoster['银华:战术升级']=$saved }
    }
    finally { $emma.Frame.Dispose(); $other.Frame.Dispose(); $weak.Frame.Dispose() }
}
foreach ($case in @(@('女仆','普丽瓦蒂:不友善的女仆',6),@('士兵0','士兵OW',3))) {
    $part,$identity,$size=$case
    if (@(Get-NikkeRepeatedFragmentPeers @($part)).Count -or
        @(Get-NikkeRepeatedFragmentPeers @($part,$part)).Count -ne $size) { throw "重复残片范围错误 $part" }
    $label=$script:NameLabels[$identity]
    Assert-FixtureName (New-FixturePage Equipment $identity @($part,$part) -IncludeVisual) $label ''
    Assert-FixtureName (New-FixturePage Equipment $identity @($part,$part) -ElementOnly) '' $label
    Assert-FixtureName (New-FixturePage Equipment $identity @($part,$part)) '' $label
}
foreach ($pair in $pairs) {
    $baseName = $script:NameLabels[$pair.Base]
    $variantName = $script:NameLabels[$pair.Variant]
    Assert-FixtureName (New-FixturePage 'Equipment' $pair.Variant @($pair.Base,$pair.Base)) '' $baseName
    Assert-FixtureName (New-FixturePage 'Equipment' $pair.Variant @($pair.Base)) '' '' -Sequential
    Assert-FixtureName (New-FixturePage 'Equipment' $pair.Base @(($pair.Base + ':'),($pair.Base + ':'))) '' $variantName
    Assert-FixtureName (New-FixturePage 'Equipment' $pair.Variant @($pair.Base) -ElementOnly) '' ''
    Assert-FixtureName (New-FixturePage 'Equipment' $pair.Variant @($pair.Variant,$pair.Base)) $variantName ''
    Assert-FixtureName (New-FixturePage 'Equipment' $pair.Variant @(($pair.Base + ':'),$pair.Suffix)) $variantName ''
    $baseExpected = if ($pair.Base -cnotin $unresolved) { $baseName } else { '' }
    $variantExpected = if ($pair.Base -cnotin $unresolved) { $variantName } else { '' }
    Assert-FixtureName (New-FixturePage 'Equipment' $pair.Base @($pair.Base) -IncludeVisual) $baseExpected ''
    Assert-FixtureName (New-FixturePage 'Equipment' $pair.Variant @($pair.Base) -IncludeVisual) $variantExpected ''

    $script:Pair = $pair
    foreach ($target in $pair.Base,$pair.Variant) {
        $script:Target = $target
        $script:FirstHit = if ($target -ceq $pair.Base) { $pair.Variant } else { $pair.Base }
        $targetName = $script:NameLabels[$target]
        foreach ($includeTarget in $true,$false) {
            $script:ShowTarget = $includeTarget
            $script:Opened = [Collections.Generic.List[string]]::new()
            $script:Records = [Collections.Generic.List[string]]::new()
            $script:Skipped = [Collections.Generic.List[string]]::new()
            Invoke-NikkeSelectedNavigation @($targetName) $token {
                param($selected,$actual)
                if ((Get-NikkeNameKey $selected) -cne $actual) {
                    throw "将「$actual」传入了「$selected」的记录生成。"
                }
                $script:Records.Add($selected)
            } {
                param($selected,$reason,$message)
                $script:Skipped.Add("$selected/$reason")
            } {}
            $wantRecord = $includeTarget -and [bool]$baseExpected
            $wantOpened = if ($includeTarget) { 2 } else { 1 }
            if ($script:Opened.Count -ne $wantOpened -or $script:Opened[0] -cne $script:FirstHit -or
                $script:Records.Count -ne [int]$wantRecord -or $script:Skipped.Count -ne [int](-not $wantRecord)) {
                throw "候选顺序或跳过结果错误，目标「$targetName」。"
            }
            if (-not $wantRecord -and $script:Skipped[0] -cne "$targetName/unconfirmed") {
                throw "候选存在但身份未确认时应记录跳过原因，目标「$targetName」。"
            }
        }
    }
    [pscustomobject]@{ Base = $baseName; Variant = $variantName; DistinctTraits = [bool]$baseExpected
        FullName = '通过'; SharedPrefix = '拒绝'; OtherFirst = '通过'; OnlyOther = '跳过' }
}

foreach ($name in '索拉','阿尔卡娜','蕾贝儿') {
    Assert-FixtureName (New-FixturePage Equipment $name @($name)) $name $name
    Assert-FixtureName (New-FixturePage Equipment $name @($name)) $name '' -Sequential
}
$snow = '白雪公主:重型武装'
if (@(Get-NikkeIdentityPeers '白雪公主' @('白雪公主')).Count -ne 3) { throw '白雪公主候选未覆盖三个版本。' }
Assert-FixtureName (New-FixturePage Equipment $snow @('白雪公主') -IncludeVisual) '白雪公主：重型武装' '白雪公主：纯真年代'
Assert-FixtureName (New-FixturePage Equipment '白雪公主:纯真年代' @('白雪公主') -IncludeVisual) '白雪公主：纯真年代' '白雪公主：重型武装'
$conflict = New-FixturePage Equipment $snow @('白雪公主') -IncludeVisual
$conflict.Frame.Image.Tag.Weapon = '步枪'
Assert-FixtureName $conflict '' '白雪公主：重型武装'
$ambiguous = New-FixturePage Equipment '白雪公主' @('白雪公主') -IncludeVisual
$ambiguous.Frame.Image.Tag.Squad = $null
Assert-FixtureName $ambiguous '' '白雪公主'
$rapi = Get-NikkeNameKey '拉毗：小红帽'
Assert-FixtureName (New-FixturePage 'Equipment' $rapi @('小红帽') -IncludeVisual) '拉毗：小红帽' '小红帽'
Assert-FixtureName (New-FixturePage 'Equipment' '小红帽' @('小红','红帽') -IncludeVisual) '小红帽' ''
Assert-FixtureName (New-FixturePage 'Equipment' 'QUEEN真' @('QUE','EN真')) 'QUEEN（真）' 'QUEEN（真）'
Assert-FixtureName (New-FixturePage 'Equipment' '伊莱格:BOOM与惊吓' @('BOOM','与惊吓')) '伊莱格：BOOM与惊吓' '伊莱格：BOOM与惊吓'
$conflict = New-FixturePage 'Equipment' '红莲:暗影' @('红莲') -IncludeVisual
$conflict.Frame.Image.Tag.Element = '电击'
Assert-FixtureName $conflict '' ''
if (Find-NikkeExplicitVariant @('艾玛:','华:战术升级') @('艾玛','艾玛:战术升级')) {
    throw '其他角色的后缀不能用来确认艾玛。'
}
