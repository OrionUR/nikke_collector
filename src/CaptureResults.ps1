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

function Get-NikkeCharacterTables {
    param($Record, $Dictionary)
    $collection = if ($Record.collection) {
        $kind = if ($Record.collection.type -ceq 'favorite') { '珍藏品' } else { $Record.collection.type }
        "$kind $($Record.collection.stage)"
    } else { '-' }
    $summary = [pscustomobject]@{
        Stars = $Record.stars
        Skill1 = $Record.skills[0]
        Skill2 = $Record.skills[1]
        Skill3 = $Record.skills[2]
        Collection = $collection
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
