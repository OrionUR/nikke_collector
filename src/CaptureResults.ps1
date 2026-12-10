function Get-NikkeCaptureFailureSummary {
    param($Session)
    if ($Session.Stopped) { return '' }

    $skillCount = 0
    $otherCount = 0
    foreach ($skip in $Session.Characters.skipped) {
        if ($skip.reason -notin @('read_error','unconfirmed')) { continue }
        if ($skip.detail -clike '技能等级读取失败。*') { $skillCount++ }
        else { $otherCount++ }
    }
    return (@(
        if ($skillCount) { "$skillCount 名妮姬的技能等级识别失败。" }
        if ($otherCount) { "$otherCount 名妮姬识别失败。" }
        if ($Session.ResourceReadFailed) { '资源识别失败。' }
    ) -join [Environment]::NewLine)
}

$script:NikkeResultPartNames = [ordered]@{ '头部'='头'; '身躯'='甲'; '臂部'='手'; '腿部'='脚' }
$script:NikkeResultAffixNames = @{
    '优越代码'='优越'; '攻击力'='攻击'; '最大装弹量'='装弹'; '暴击伤害'='爆伤'; '暴击率'='暴率'
    '蓄力速度'='蓄速'; '蓄力伤害'='蓄伤'; '命中率'='命中'; '防御力'='防御'
}

function Format-NikkeAffixCell {
    param($Affix, $Dictionary)
    if (-not $Affix) { return '-' }
    $label = Get-NikkeAffixLabel $Affix[0]
    $short = $script:NikkeResultAffixNames[$label]
    if (-not $short) { $short = $label }
    $value = $Affix[1]
    $code = $Dictionary.Affixes["$label|$value"]
    if ($code) {
        $tier = ($code - 1) % 15 + 1
        return "$short $value（$tier）"
    }
    return "$short $value"
}

function Format-NikkeCollection {
    param([string]$Type,$Stage)
    if (-not $Type) { return '-' }
    $kind = if ($Type -ceq 'favorite') { '珍藏品' } else { $Type }
    return "$kind $Stage"
}

function Get-NikkeCharacterTables {
    param($Record, $Dictionary)
    $summary = [pscustomobject]@{
        Stars = $Record.stars
        Skill1 = $Record.skills[0]
        Skill2 = $Record.skills[1]
        Skill3 = $Record.skills[2]
        Collection = Format-NikkeCollection $Record.collection.type $Record.collection.stage
    }
    $gear = @(foreach ($part in $script:NikkeResultPartNames.Keys) {
        $level = $Record.gearLevels[$part]
        $affixes = $Record.gear[$part]
        [pscustomobject]@{
            Part = $script:NikkeResultPartNames[$part]
            Level = if ($level -cmatch '^0?[0-5]$') { [int]$level } else { '-' }
            Slot1 = Format-NikkeAffixCell $affixes[0] $Dictionary
            Slot2 = Format-NikkeAffixCell $affixes[1] $Dictionary
            Slot3 = Format-NikkeAffixCell $affixes[2] $Dictionary
        }
    })
    return [pscustomobject]@{ Summary = $summary; Gear = $gear }
}

function New-NikkeCharacterChange {
    param([string]$Field,$Before,$After,$Difference,[string]$Unit)
    return [pscustomobject]@{
        Field = $Field
        Before = if ($null -ne $Before) { [string]$Before } else { '-' }
        After = if ($null -ne $After) { [string]$After } else { '-' }
        Delta = if ($null -ne $Difference) { ('{0:+0.##;-0.##;0}{1}' -f $Difference,$Unit) } else { '—' }
    }
}

function Get-NikkeCharacterChanges {
    param($Records,$Dictionary)
    $before = [NikkeCollector.DataCode]::DecodeRecord([Convert]::FromBase64String($Records.Before))
    $after = [NikkeCollector.DataCode]::DecodeRecord([Convert]::FromBase64String($Records.After))
    if ($before.Number -ne $after.Number) { throw '两条记录的角色编号不同。' }

    $fields = [ordered]@{
        '星级' = @($before.Stars,$after.Stars)
        '技能 1' = @($before.Skills[0],$after.Skills[0])
        '技能 2' = @($before.Skills[1],$after.Skills[1])
        '技能 3' = @($before.Skills[2],$after.Skills[2])
    }
    foreach ($field in $fields.GetEnumerator()) {
        $from, $to = $field.Value
        if ($from -ne $to) { New-NikkeCharacterChange $field.Key $from $to ($to - $from) }
    }

    if ($before.Collection -ne $after.Collection) {
        $types = @('','R','SR','favorite')
        $fromType = $types[$before.Collection -shr 4]
        $toType = $types[$after.Collection -shr 4]
        $from = $before.Collection -band 15
        $to = $after.Collection -band 15
        $difference = if ($fromType -ceq $toType) { $to - $from }
        New-NikkeCharacterChange '收藏品' (Format-NikkeCollection $fromType $from) (Format-NikkeCollection $toType $to) $difference
    }

    $parts = @($script:NikkeResultPartNames.Keys)
    for ($part = 0; $part -lt $parts.Count; $part++) {
        $name = $parts[$part]
        $from = $before.Levels[$part]
        $to = $after.Levels[$part]
        if ($from -ne $to) {
            $difference = if ($from -ne 7 -and $to -ne 7) { $to - $from }
            New-NikkeCharacterChange "$name 装备等级" $(if ($from -ne 7) { $from }) $(if ($to -ne 7) { $to }) $difference
        }
        for ($slot = 0; $slot -lt 3; $slot++) {
            $index = 3 * $part + $slot
            $fromCode = $before.Affixes[$index]
            $toCode = $after.Affixes[$index]
            if ($fromCode -eq $toCode) { continue }
            $from = $Dictionary.AffixValues[$fromCode]
            $to = $Dictionary.AffixValues[$toCode]
            if (($fromCode -and -not $from) -or ($toCode -and -not $to)) { throw '词条档位不在本版字典中。' }
            $fromText = if ($from) { Format-NikkeAffixCell @($from.Label,"$($from.Percent)%") $Dictionary } else { '-' }
            $toText = if ($to) { Format-NikkeAffixCell @($to.Label,"$($to.Percent)%") $Dictionary } else { '-' }
            $difference = if ($from -and $to -and $from.Label -ceq $to.Label) { [decimal]$to.Percent - [decimal]$from.Percent }
            New-NikkeCharacterChange "$name 第 $($slot + 1) 槽" $fromText $toText $difference ' 个百分点'
        }
    }
}

function Format-NikkeResourceValue {
    param($Value)
    if ($null -eq $Value) { return '未确认' }
    return ('{0:N0}' -f $Value)
}

function Get-NikkeResourceTables {
    param($Result, $Dictionary)
    $summary = @(foreach ($group in @(
        @{ Source = '材料持有数'; Values = $Result.materials }
        @{ Source = '基地产出'; Values = $Result.outpost }
    )) {
        [pscustomobject]@{
            Source = $group.Source
            Credit = Format-NikkeResourceValue $group.Values.credit
            BattleData = Format-NikkeResourceValue $group.Values.battleData
            CoreDust = Format-NikkeResourceValue $group.Values.coreDust
        }
    })
    $boxes = @(foreach ($item in $Result.consumables) {
        $entry = $Dictionary.boxKinds.PSObject.Properties[[string]$item.kind].Value
        [pscustomobject]@{
            Name = if ($entry.displayName) { $entry.displayName } else { $item.name }
            Hours = if ($item.hours) { "$($item.hours)H" } else { '—' }
            Quantity = Format-NikkeResourceValue $item.quantity
            KindOrder = if ($entry) { [int]$entry.id } else { [int]::MaxValue }
            HourOrder = [int]$item.hours
        }
    })
    return [pscustomobject]@{
        Summary = $summary
        Boxes = @($boxes | Sort-Object KindOrder, @{ Expression = 'HourOrder'; Descending = $true })
    }
}
