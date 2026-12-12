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

function Read-NikkeIdentityEvidence {
    param($Page, [string[]]$Candidates)
    $image = $Page.Frame.Image
    $element = Read-NikkePrimaryElement $image $Page.OffsetY
    $weapon = Read-NikkeWeaponType $image $Page.OffsetY
    $squad = if ($Candidates.Where({ $script:NikkeIdentitySquads.ContainsKey($_) },'First').Count) {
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
