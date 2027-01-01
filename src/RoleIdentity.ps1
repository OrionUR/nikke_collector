$script:NikkeIdentitySquads = @{
    '红莲' = '开拓者部队'
    '红莲:暗影' = '女神部队'
    '白雪公主' = '开拓者部队'
    '白雪公主:纯真年代' = '女神部队'
    '小红帽' = '女神部队'
    '拉毗' = '反击部队'
    '拉毗:小红帽' = '反击部队'
    '桃乐丝' = '继承者部队'
    '桃乐丝:机缘巧遇' = '继承者部队'
    '索达' = '专属女仆部队'
    '索达:闪亮兔女郎' = '专属女仆部队'
    '伊莱格' = '电力冲击部队'
    '伊莱格:BOOM与惊吓' = '电力冲击部队'
    '艾玛' = '特种部队'
    '艾玛:战术升级' = '特种部队'
    '银华' = '特种部队'
    '银华:战术升级' = '特种部队'
}
$script:NikkeIdentityRegion = [Drawing.Rectangle]::new(2105,286,400,614)
$script:NikkeIdentityWeaponIcons = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'identity-weapon-icons.json') -Raw -Encoding UTF8 | ConvertFrom-Json

function Initialize-NikkeIdentityPeers {
    $script:NikkeIdentityPeers = @{}
    $script:NikkeTacticalVariants = @($script:NameLabels.Keys | Where-Object { $_.EndsWith(':战术升级') } | Sort-Object)
    $script:NikkeSharedShortNames = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $keys = @($script:NameLabels.Keys)
    foreach ($short in $keys) {
        foreach ($long in $keys.Where({ $_.Length -gt $short.Length -and $_.Contains($short) })) {
            [void]$script:NikkeSharedShortNames.Add($short)
            foreach ($key in $short,$long) {
                if (-not $script:NikkeIdentityPeers.ContainsKey($key)) {
                    $script:NikkeIdentityPeers[$key] = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
                }
                [void]$script:NikkeIdentityPeers[$key].Add($short)
                [void]$script:NikkeIdentityPeers[$key].Add($long)
            }
        }
    }
}

function Get-NikkeIdentityPeers {
    param([string]$Name, [string[]]$Samples)
    $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    if ($Name) {
        $key = Get-NikkeNameKey $Name
        if (-not $script:NikkeIdentityPeers.ContainsKey($key)) { return }
        $keys.UnionWith($script:NikkeIdentityPeers[$key])
    }
    foreach ($sample in $Samples) {
        $key = $sample.Trim(':')
        if ($script:NikkeIdentityPeers.ContainsKey($key) -and
            (-not $Name -or $keys.Contains($key))) {
            $keys.UnionWith($script:NikkeIdentityPeers[$key])
        }
    }
    if (-not $keys.Count) {
        foreach ($sample in $Samples) {
            $part = $sample.Trim(':')
            if ($part.Length -lt 2) { continue }
            $matches = @($script:NameLabels.Keys.Where({ $_.Contains($part) }))
            if (-not $matches.Count -or -not $script:NikkeIdentityPeers.ContainsKey($matches[0])) { continue }
            $family = $script:NikkeIdentityPeers[$matches[0]]
            if (-not $matches.Where({ -not $family.Contains($_) },'First').Count) {
                $keys.UnionWith($family)
            }
        }
    }
    $keys | Sort-Object
}

function Get-NikkeRepeatedFragmentPeers {
    param([string[]]$Samples)
    $keys = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($group in ($Samples | Group-Object -CaseSensitive)) {
        $part = $group.Name.Trim(':')
        if ($group.Count -lt 2 -or $part.Length -lt 2 -or '战术升级'.Contains($part)) { continue }
        # For mixed names keep the entire family. A noisy Latin suffix
        # such as 0 instead of O cannot select an individual soldier.
        if ($part -cmatch '^([\u4e00-\u9fff]{2,})[A-Z0-9]') {
            $prefix = '^' + $Matches[1] + '[A-Z]'
            $candidates = @($script:NameLabels.Keys.Where({ $_ -cmatch $prefix }))
        }
        else { $candidates = @($script:NameLabels.Keys.Where({ $_.Contains($part) })) }
        if ($candidates.Count -lt 2) { continue }
        foreach ($candidate in $candidates) {
            [void]$keys.Add($candidate)
            if ($script:NikkeIdentityPeers.ContainsKey($candidate)) {
                $keys.UnionWith($script:NikkeIdentityPeers[$candidate])
            }
        }
    }
    $keys | Sort-Object
}

function Add-NikkeTacticalFrame {
    param($Evidence, [string[]]$Fragments)
    # Count independent frames, never the number of OCR styles in one frame.
    $left = 0
    $right = 0
    foreach ($fragment in $Fragments) {
        $part = ($fragment -split ':')[-1]
        if ($part.Length -lt 2) { continue }
        if ('战术升级'.StartsWith($part,[StringComparison]::Ordinal)) { $left = [Math]::Max($left,$part.Length) }
        if ('战术升级'.EndsWith($part,[StringComparison]::Ordinal)) { $right = [Math]::Max($right,$part.Length) }
    }
    if ($left) { $Evidence.starts++ }
    if ($right) { $Evidence.ends++ }
}

function Find-NikkeTacticalVariant {
    param($Evidence, $Initial, $Current, [string[]]$Samples, [string]$Query)
    if ($Evidence.starts -lt 2 -or $Evidence.ends -lt 2 -or $script:NikkeTacticalVariants.Count -lt 2) { return }
    # Only the repeated, complete suffix can exclude the ordinary versions.
    # Both the starting and final page must independently identify one variant.
    $first = Read-NikkeIdentityEvidence $Initial $script:NikkeTacticalVariants -RequireBoth
    if (-not $first.Name) { return }
    $key = Get-NikkeNameKey $first.Name
    if ($Query -and (Get-NikkeNameKey $Query) -cne $key) { return }
    $base = $key.Split(':')[0]
    foreach ($sample in $Samples) {
        $prefix = $sample.Split(':')[0]
        if ($script:NameLabels.ContainsKey($prefix) -and $prefix -cne $base) { return }
        if ($prefix -and $sample.Contains(':') -and -not $base.EndsWith($prefix) -and
            $script:NikkeTacticalVariants.Where({ $_.Split(':')[0].EndsWith($prefix) },'First').Count) { return }
        if ($script:NameLabels.ContainsKey($sample) -and $sample -cnotin $base,$key) { return }
    }
    $last = Read-NikkeIdentityEvidence $Current $script:NikkeTacticalVariants -RequireBoth
    if ($first.Name -ceq $last.Name) { return $first.Name }
}

function Find-NikkeExplicitVariant {
    param([string[]]$Samples, [string[]]$Candidates)
    $exact = @($Samples | Where-Object {
        $Candidates -ccontains $_ -and -not $script:NikkeSharedShortNames.Contains($_)
    } | Select-Object -Unique)
    if ($exact.Count -eq 1) { return $script:NameLabels[$exact[0]] }
    if ($exact.Count -gt 1) { return }

    # A shared prefix followed by the separator still needs the whole variant suffix.
    $complete = @(foreach ($key in $Candidates) {
        $prefix,$suffix = $key -split ':',2
        $separator = $prefix + ':'
        if (-not $suffix -or $Samples -cnotcontains $separator) { continue }
        $parts = @($Samples | Where-Object { $_ -cnotmatch '^.+:' -or $_.StartsWith($separator,[StringComparison]::Ordinal) })
        if (Confirm-NikkeVariantSuffix $suffix $parts) { $key }
    })
    if ($complete.Count -eq 1) { return $script:NameLabels[$complete[0]] }
}

function Read-NikkePrimaryElement {
    param([Drawing.Bitmap]$Image, [int]$OffsetY)
    $colors = [ordered]@{ '燃烧' = 0; '水冷' = 0; '风压' = 0; '电击' = 0; '铁甲' = 0 }
    for ($y = 850; $y -le 874; $y += 4) {
        for ($x = 2146; $x -le 2170; $x += 4) {
            $pixel = $Image.GetPixel($x,($y + $OffsetY))
            $r,$g,$b = [int]$pixel.R,[int]$pixel.G,[int]$pixel.B
            if ($r -ge 135 -and $g -le 85 -and $b -le 100) { $colors['燃烧']++ }
            elseif ($r -ge 135 -and $r - $g -ge 42 -and $g -ge 90 -and $b -le 105) { $colors['铁甲']++ }
            elseif ($g -ge 135 -and $g - $r -ge 65 -and $g - $b -ge 42) { $colors['风压']++ }
            elseif ($b -ge 135 -and $b - $r -ge 60 -and $b - $g -ge 34) { $colors['水冷']++ }
            elseif ([Math]::Min($r,$b) -ge 125 -and [Math]::Min($r,$b) - $g -ge 65) { $colors['电击']++ }
        }
    }
    $strong = @($colors.Keys | Where-Object { $colors[$_] -ge 5 })
    if ($strong.Count -eq 1) { return $strong[0] }
}

function Read-NikkeWeaponType {
    param([Drawing.Bitmap]$Image, [int]$OffsetY)
    $area = [Drawing.Rectangle]::new(2230,(848 + $OffsetY),39,33)
    $glyph = [NikkeCollector.Glyphs]::DescribeMutedIcon($Image,$area)
    if (-not $glyph) { return }
    $ranks = @(foreach ($entry in $script:NikkeIdentityWeaponIcons.PSObject.Properties) {
        $best = [double]::PositiveInfinity
        foreach ($sample in $entry.Value) {
            $best = [Math]::Min($best, [NikkeCollector.Glyphs]::Distance($glyph,$sample.shape,$sample.aspect))
        }
        [pscustomobject]@{ Name = $entry.Name; Distance = $best }
    })
    $ranks = @($ranks | Sort-Object Distance | Select-Object -First 2)
    if ($ranks.Count -eq 2 -and $ranks[0].Distance -le 0.17 -and
        $ranks[1].Distance - $ranks[0].Distance -ge 0.035) { return $ranks[0].Name }
}

function Read-NikkeIdentitySquad {
    param([Drawing.Bitmap]$Image, [int]$OffsetY)
    $y = 783 + $OffsetY
    $tight = @(2246,$y,200,32)
    $wide = @(2230,($y - 9),235,48)
    $reads = @(foreach ($mode in @(@($tight,2,'Original'),@($tight,3,'Light'),@($wide,2,'Original'),
            @($wide,3,'Original'),@($tight,3,'Original'),@($wide,4,'Original'))) {
        Read-NikkeText $Image $mode[0] $mode[1] $mode[2]
    })
    $squads = @($reads | Where-Object { $_ -cin $script:NikkeIdentitySquads.Values } | Group-Object)
    $value = $null
    if ($squads.Count -eq 1 -and $squads[0].Count -ge 2) { $value = $squads[0].Name }
    [pscustomobject]@{
        Value = $value
        Reads = ($reads | Where-Object { $_ } | Select-Object -Unique) -join ' / '
    }
}

# Short, centered labels have clear margins, unlike the scrolling prefix
# (including its colon). Only compare members of the observed family.
function Find-NikkeLabelIdentity {
    param([Drawing.Bitmap]$Image,$Remaining,$Element,$Weapon)
    if (-not $Element) { return }
    $marks = $script:NikkeTextMarks.names
    foreach ($person in $Remaining) {
        $key = $person.Key
        if (-not $marks.PSObject.Properties[$key]) { continue }
        $profile = $script:NikkeIdentityRoster[$key]
        if ($profile.element -cne $Element) { continue }
        if ($key -eq '士兵OW') {
            if ($Weapon -and $Weapon -cne $profile.weapon) { continue }
        } elseif ($Weapon -cne $profile.weapon) { continue }
        $label = [NikkeCollector.Raster]::TextMark($Image,[Drawing.Rectangle]::new(2316,309,166,50),$true)
        $distance = [NikkeCollector.Raster]::TextMarkDistance($label,$marks.$key,3)
        if ($distance -le 0.105) { return $script:NameLabels[$key] }
    }
}

function Read-NikkeIdentityEvidence {
    param($Page, [string[]]$Candidates, [switch]$RequireBoth)
    $image = $Page.Frame.Image
    $element = Read-NikkePrimaryElement $image $Page.OffsetY
    $weapon = Read-NikkeWeaponType $image $Page.OffsetY
    $squad = if (-not $RequireBoth -and $Candidates.Where({ $script:NikkeIdentitySquads.ContainsKey($_) },'First').Count) {
        Read-NikkeIdentitySquad $image $Page.OffsetY
    }
    $remaining = @(foreach ($key in $Candidates) {
        $known = $script:NikkeIdentityRoster[$key]
        $matched = 0
        $conflict = $false
        foreach ($trait in @(@($element,$known.element),@($weapon,$known.weapon),@($squad.Value,$script:NikkeIdentitySquads[$key]))) {
            if (-not $trait[0] -or -not $trait[1]) { continue }
            if ($trait[0] -ceq $trait[1]) { $matched++ }
            else { $conflict = $true; break }
        }
        if (-not $conflict) { [pscustomobject]@{ Key = $key; Matches = $matched } }
    })
    $name = $null
    if ($remaining.Count -eq 1 -and $remaining[0].Matches -ge 2) { $name = $script:NameLabels[$remaining[0].Key] }
    elseif ($remaining.Count) {
        $name = Find-NikkeLabelIdentity $image $remaining $element $weapon
    }
    $labels = @($Candidates | ForEach-Object { $script:NameLabels[$_] }) -join ' / '
    if ($script:NikkeCaptureDiagnostics -and $Page.Frame.Image) {
        $read = [ordered]@{ candidates = $labels; squad = $squad.Reads; element = $element; weapon = $weapon }
        $area = [Drawing.Rectangle]::new(2136,(768 + $Page.OffsetY),340,115)
        $status = if ($name) { 'confirmed' } else { 'unconfirmed' }
        Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics '身份特征' $status $read $name $Page.Frame $area
    }
    return [pscustomobject]@{
        Name = $name
        Detail = "候选「$labels」，小队 OCR「$($squad.Reads)」，主属性「$element」，武器类型「$weapon」。"
    }
}
