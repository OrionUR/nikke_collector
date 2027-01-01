$script:GlyphProfiles = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'digit-profiles.json') -Raw -Encoding UTF8 | ConvertFrom-Json
. (Join-Path $PSScriptRoot 'GearLevelStats.ps1')
$script:AffixNames = @(
    '最大装弹数增加', '蓄力速度增加', '优越代码伤害增加', '蓄力伤害增加',
    '攻击力增加', '命中率增加', '防御力增加', '暴击伤害增加', '暴击率增加'
)
. (Join-Path $PSScriptRoot 'DataCode.ps1')
$script:NikkeAffixTiers = (Read-NikkeDataDictionary).Affixes
$script:GearLevelAreas = [ordered]@{
    '头部' = @(2152,1048,27,27)
    '身躯' = @(2328,1060,27,27)
    '臂部' = @(2152,1195,27,27)
    '腿部' = @(2328,1211,27,27)
}
$script:NikkeNameDiagnosticRegion = [Drawing.Rectangle]::new(2303,288,199,90)

$bundle = Join-Path $PSScriptRoot 'roster-bundle.json'
$bundled = [IO.File]::Exists($bundle)
$catalog = if ($bundled) { Read-NikkeCatalogData $bundle } else {
    Read-NikkeCatalogData (Join-Path $PSScriptRoot 'roster-cn.json')
}
$script:NikkeIdentityRoster = @{}
foreach ($person in $catalog.characters) {
    $script:NikkeIdentityRoster[(Get-NikkeNameKey $person.official_name)] = $person
}
$script:KnownNames = @($catalog.characters.official_name)
if (-not $bundled) {
    $extra = (Read-NikkeCatalogData (Join-Path $PSScriptRoot 'character-names-cn.json')).names
    $script:KnownNames += @($extra | Where-Object { $_ -cnotin $script:KnownNames })
}
. (Join-Path $PSScriptRoot 'RoleIdentity.ps1')

function Initialize-NikkeNames {
    param([string[]]$AdditionalNames = @())
    $script:NameLabels = @{}
    foreach ($name in $script:KnownNames + $AdditionalNames) {
        $script:NameLabels[(Get-NikkeNameKey $name)] = $name
    }
    $script:VariantLabels = foreach ($key in $script:NameLabels.Keys) {
        if ($key.Contains(':')) {
            $base, $suffix = $key -split ':', 2
            [pscustomobject]@{ Name = $script:NameLabels[$key]; Base = $base; Suffix = $suffix }
        }
    }
    Initialize-NikkeIdentityPeers
}
Initialize-NikkeNames

function Read-NikkeNameFragment {
    param([System.Drawing.Bitmap]$Image, [switch]$Context)
    if ($Context) {
        foreach ($rise in 0,9,15) {
            $label = [NikkeCollector.Raster]::Straighten($Image, [Drawing.Rectangle]::new(2317,304,172,54), $rise)
            try {
                foreach ($stretch in 1.2,1.5,0.85) {
                    $line = [NikkeCollector.Raster]::AddNameContext($label, $stretch)
                    try {
                        foreach ($ink in 'Original','Light') {
                            foreach ($scale in 1,2) {
                                $text = Read-NikkeText $line @(0,0,285,122) $scale $ink
                                if ($text -match '^角色[,，。、-]*(.+)$') {
                                    $fragment = Get-NikkeNameKey $Matches[1]
                                    if ($fragment.Trim(':')) { $fragment }
                                }
                            }
                        }
                    }
                    finally { $line.Dispose() }
                }
            }
            finally { $label.Dispose() }
        }
        return
    }
    $straight = [NikkeCollector.Raster]::Straighten($Image, [Drawing.Rectangle]::new(2318,301,171,61), 9)
    try { $aligned = Read-NikkeText $straight @(0,0,171,70) 3 Light }
    finally { $straight.Dispose() }
    $texts = @($aligned,
        (Read-NikkeText $Image @(2318,300,171,65) 2),
        (Read-NikkeText $Image @(2318,303,163,59) 3 Light),
        (Read-NikkeText $Image @(2315,301,174,62) 2 Light),
        (Read-NikkeText $Image @(2317,306,164,55) 1),
        (Read-NikkeText $Image @(2320,312,159,42) 2 Light)
    )
    foreach ($text in $texts) {
        $fragment = Get-NikkeNameKey $text
        if ($fragment.Trim(':') -and $fragment.Split(':').Length -le 2) { $fragment }
    }
}

function Confirm-NikkeNamePart {
    param([string[]]$Candidates)
    $groups = @($Candidates | Group-Object | Sort-Object Count -Descending)
    if ($groups.Count -and $groups[0].Count -ge 2 -and
        ($groups.Count -eq 1 -or $groups[0].Count -gt $groups[1].Count)) {
        return $groups[0].Name
    }
}

function Resolve-NikkeNameFragments {
    param([string[]]$Samples)
    $withSeparator = @($Samples | Where-Object { $_.Contains(':') })
    $plain = @($Samples | ForEach-Object { $_.TrimStart(':') } | Where-Object { -not $_.Contains(':') })
    if ($withSeparator.Count) {
        $full = @($withSeparator | Where-Object { $script:NameLabels.ContainsKey($_) } | Select-Object -Unique)
        if ($full.Count -eq 1) { return $script:NameLabels[$full[0]] }
        if ($full.Count -gt 1) { return }

        $left = @($withSeparator | ForEach-Object { $_.Split(':')[0] } | Where-Object { $_ })
        $right = @($withSeparator | ForEach-Object { $_.Split(':')[1] } | Where-Object Length -ge 1)
        $variants = @(foreach ($label in $script:VariantLabels) {
            $prefix = $left | Where-Object { $label.Base.EndsWith($_, [StringComparison]::Ordinal) } |
                Sort-Object Length -Descending | Select-Object -First 1
            if (-not $prefix) {
                $prefix = Confirm-NikkeNamePart @($plain | Where-Object {
                    $_.Length -ge 3 -and $label.Base.StartsWith($_, [StringComparison]::Ordinal)
                })
            }
            if (-not $prefix) { continue }
            $suffix = @($right | ForEach-Object {
                if ($label.Suffix.StartsWith($_, [StringComparison]::Ordinal)) { $_ }
                elseif ($_.Length -ge 3 -and $label.Suffix.StartsWith($_.Substring(0, $_.Length - 1), [StringComparison]::Ordinal)) {
                    $_.Substring(0, $_.Length - 1)
                }
            })
            $suffix += @($plain | Where-Object { $_.Length -ge 2 -and $label.Suffix.Contains($_) })
            $best = $suffix | Sort-Object Length -Descending | Select-Object -First 1
            if ($best) {
                [pscustomobject]@{ Name = $label.Name; Score = 2 * $prefix.Length + $best.Length }
            }
        })
        $ranked = @($variants | Sort-Object Score -Descending | Select-Object -First 2)
        if ($ranked.Count -eq 1 -or ($ranked.Count -eq 2 -and $ranked[0].Score -gt $ranked[1].Score)) {
            return $ranked[0].Name
        }
        if ($ranked.Count -gt 1) { return }
        $confirmedBase = Confirm-NikkeNamePart @($left | Where-Object { $_.Length -ge 2 })
        if ($confirmedBase) {
            $knownVariants = @($script:VariantLabels | Where-Object Base -ceq $confirmedBase)
            if ($knownVariants.Count -eq 1) { return $knownVariants[0].Name }
            if ($knownVariants.Count -gt 1) { return }
        }
    }

    $exact = @($plain | Where-Object { $script:NameLabels.ContainsKey($_) })
    $name = Confirm-NikkeNamePart $exact
    if ($name) { return $script:NameLabels[$name] }
    if ($exact.Count -gt 1) { return }

    # A scrolling name can show its first and last characters in different frames.
    $covered = @(foreach ($key in $script:NameLabels.Keys) {
        if ($key.Contains(':') -or $key.Length -lt 4) { continue }
        $prefix = $plain | Where-Object { $_.Length -ge 2 -and $key.StartsWith($_, [StringComparison]::Ordinal) } |
            Sort-Object Length -Descending | Select-Object -First 1
        $suffix = $plain | Where-Object { $_.Length -ge 2 -and $key.EndsWith($_, [StringComparison]::Ordinal) } |
            Sort-Object Length -Descending | Select-Object -First 1
        if ($prefix -and $suffix -and $prefix.Length + $suffix.Length -gt $key.Length) {
            $script:NameLabels[$key]
        }
        elseif ($key -match '^[A-Z0-9]+[\p{IsCJKUnifiedIdeographs}]+$') {
            $latin = $key -replace '[\p{IsCJKUnifiedIdeographs}]', ''
            $cjk = $key.Substring($latin.Length)
            if ($latin -cin $plain -and $cjk -cin $plain) { $script:NameLabels[$key] }
        }
    })
    if ($covered.Count -eq 1) { return $covered[0] }

    $longMatches = @($(foreach ($sample in $plain | Group-Object | Where-Object { $_.Count -ge 2 -and $_.Name.Length -ge 3 }) {
        $keys = @($script:NameLabels.Keys | Where-Object {
            $_.Length -eq $sample.Name.Length + 1 -and
                ($_.StartsWith($sample.Name, [StringComparison]::Ordinal) -or $_.EndsWith($sample.Name, [StringComparison]::Ordinal))
        })
        if ($keys.Count -eq 1) { $script:NameLabels[$keys[0]] }
    }) | Select-Object -Unique)
    if ($longMatches.Count -eq 1 -and (-not $exact.Count -or $script:NameLabels[$exact[0]] -ceq $longMatches[0])) {
        return $longMatches[0]
    }

    $near = @(foreach ($sample in $plain | Group-Object | Where-Object { $_.Count -ge 3 -and $_.Name.Length -ge 3 }) {
        foreach ($key in $script:NameLabels.Keys) {
            if ($key.Length -ne $sample.Name.Length -or $key.Contains(':')) { continue }
            $difference = 0
            for ($i = 0; $i -lt $key.Length; $i++) {
                if ($key[$i] -cne $sample.Name[$i]) { $difference++ }
            }
            if ($difference -eq 1) { $script:NameLabels[$key] }
        }
    })
    $unique = @($near | Select-Object -Unique)
    if ($unique.Count -eq 1 -and (-not $exact.Count -or $script:NameLabels[$exact[0]] -ceq $unique[0])) {
        return $unique[0]
    }
    if ($exact.Count -eq 1) { return $script:NameLabels[$exact[0]] }
}

function Confirm-NikkeVariantSuffix {
    param([string]$Suffix, [string[]]$Samples)
    $parts = @($Samples | ForEach-Object { ($_ -split ':')[-1] })
    if ($parts -ccontains $Suffix) { return $true }
    $prefix = $parts | Where-Object { $_.Length -ge 2 -and $Suffix.StartsWith($_, [StringComparison]::Ordinal) } |
        Sort-Object Length -Descending | Select-Object -First 1
    $ending = $parts | Where-Object { $_.Length -ge 2 -and $Suffix.EndsWith($_, [StringComparison]::Ordinal) } |
        Sort-Object Length -Descending | Select-Object -First 1
    return ($prefix -and $ending -and ($prefix.Length + $ending.Length -ge $Suffix.Length))
}

function Get-NikkeUniqueQuerySuffix {
    param([string]$Query)
    $key = Get-NikkeNameKey $Query
    $parts = $key -split ':', 2
    $label = if ($parts.Count -eq 2) { $parts[1] }
        elseif ($key -cmatch '^[A-Z0-9]+[\p{IsCJKUnifiedIdeographs}]+$') { $key }
        elseif ($key -cmatch '^[\p{IsCJKUnifiedIdeographs}]{5,}$') {
            # A long rolling label can consistently clip its first character.
            $key.Substring(1)
        }
    if ($label.Length -ge 3 -and $script:NameLabels.ContainsKey($key) -and
        -not $script:NameLabels.Keys.Where({ $_ -cne $key -and $_.Contains($label) },'First').Count) {
        return $label
    }
}

function Read-NikkeRoleName {
    param($Role, [Threading.CancellationToken]$Cancellation, [switch]$VerifySelection, [string]$VerifiedQuery)
    $samples = [Collections.Generic.List[string]]::new()
    $tabs = @($Role.Detail, $Role.Skills, $Role.ReturnDetail).Where({ $null -ne $_ })
    $active = $tabs[-1]
    $tactical = @{ starts=0; ends=0 }
    foreach ($tab in $tabs) {
        $fragments = @(Read-NikkeNameFragment $tab.Frame.Image)
        foreach ($candidate in $fragments) { $samples.Add($candidate) }
    }
    # Follow only the active tab and subsequent frames with the same signature.
    Add-NikkeTacticalFrame $tactical $fragments
    $name = Resolve-NikkeNameFragments $samples.ToArray()
    $marqueeNames = @($script:VariantLabels.Base | Where-Object Length -ge 4)
    if ($VerifySelection) {
        # A short label in a search hit can also be part of a variant's rolling name.
        $marqueeNames += @($script:VariantLabels.Base) + @($script:VariantLabels.Suffix)
        if ($name) {
            $key = Get-NikkeNameKey $name
            if ($script:NameLabels.Keys.Where({ $_ -cne $key -and $_.Contains($key) }, 'First').Count) {
                $marqueeNames += $key
            }
        }
    }
    $checkMarquee = $name -and $marqueeNames -ccontains (Get-NikkeNameKey $name)
    if ($name -and -not $checkMarquee -and -not $script:NikkeIdentityPeers.ContainsKey((Get-NikkeNameKey $name))) {
        return $name
    }
    foreach ($tab in $tabs) {
        foreach ($candidate in @(Read-NikkeNameFragment $tab.Frame.Image -Context)) { $samples.Add($candidate) }
    }
    $watch = Start-NikkeCaptureClock
    $signature = $active.Signature
    $window = if ($active.Frame.Window) { $active.Frame.Window } else { [IntPtr]::Zero }
    $uniqueSuffix = if ($VerifiedQuery) { Get-NikkeUniqueQuerySuffix $VerifiedQuery }
    $queryKey = if ($uniqueSuffix) { Get-NikkeNameKey $VerifiedQuery }
    $identityDetail = ''
    $evidenceKey = ''
    $freshIdentityRead = $false
    do {
        $name = Resolve-NikkeNameFragments $samples.ToArray()
        $peers = @(Get-NikkeIdentityPeers $name $samples.ToArray())
        $fragmentOnly = $false
        if (-not $name -and -not $peers.Count) {
            $peers = @(Get-NikkeRepeatedFragmentPeers $samples.ToArray())
            $fragmentOnly = $peers.Count -gt 1
        }
        if ($peers.Count -and -not $fragmentOnly) {
            $explicit = Find-NikkeExplicitVariant $samples.ToArray() $peers
            if ($explicit) { return $explicit }
            if ($queryKey -and $peers -ccontains $queryKey -and
                -not $samples.Where({ $_ -cne $queryKey -and $script:NameLabels.ContainsKey($_) -and
                    -not $script:NikkeSharedShortNames.Contains($_) },'First').Count -and
                (Confirm-NikkeVariantSuffix $uniqueSuffix $samples.ToArray())) { return $VerifiedQuery }
        }
        if ($peers.Count) {
            $groupKey = "$fragmentOnly|" + ($peers -join '|')
            if ($evidenceKey -cne $groupKey) {
                $evidenceKey = $groupKey
                foreach ($tab in $tabs) {
                    $identity = Read-NikkeIdentityEvidence $tab $peers -RequireBoth:$fragmentOnly
                    if ($identity.Name) { return $identity.Name }
                    $identityDetail = $identity.Detail
                }
            }
        }
        else {
            if ($name -and ($marqueeNames -cnotcontains (Get-NikkeNameKey $name) -or
                $window -eq [IntPtr]::Zero -or $watch.Elapsed.TotalSeconds -ge 4.5)) { return $name }
            # A verified full-name search returned one card. Confirm it with a unique part of the rolling label.
            if (-not $name -and $uniqueSuffix -and (Confirm-NikkeVariantSuffix $uniqueSuffix $samples.ToArray())) {
                return $VerifiedQuery
            }
        }
        if ($window -eq [IntPtr]::Zero) { break }
        Assert-NikkeRunning $Cancellation
        Start-Sleep -Milliseconds 180
        $frame = Wait-NikkePausedFrame $active $Cancellation
        if (-not $frame) {
            $frame = Get-NikkeCaptureFrame $window $Cancellation {
                param($resumeFrame)
                Test-NikkeResumeFrame $active $resumeFrame
            }
        }
        try {
            $shape = Get-NikkeRoleSignature $frame.Image $active.OffsetY
            if (-not [NikkeCollector.Raster]::SameRoleShape($signature, $shape)) {
                throw '读取滚动角色名时，详情页身份发生变化。'
            }
            $fragments = @(Read-NikkeNameFragment $frame.Image)
            foreach ($candidate in $fragments) { $samples.Add($candidate) }
            Add-NikkeTacticalFrame $tactical $fragments
            if ($tactical.starts -ge 2 -and $tactical.ends -ge 2) {
                $current = [pscustomobject]@{ Frame=$frame; OffsetY=$active.OffsetY }
                $variant = Find-NikkeTacticalVariant $tactical $active $current $samples.ToArray() $VerifiedQuery
                if ($variant) { return $variant }
            }
            if ($peers.Count -and -not $freshIdentityRead) {
                $freshIdentityRead = $true
                $identity = Read-NikkeIdentityEvidence ([pscustomobject]@{ Frame = $frame; OffsetY = $active.OffsetY }) $peers -RequireBoth:$fragmentOnly
                if ($identity.Name) { return $identity.Name }
                $identityDetail = $identity.Detail
            }
        }
        finally { $frame.Dispose() }
    } while ($watch.Elapsed.TotalSeconds -lt 8.5)
    $failure = [FormatException]::new("角色名称无法确认（$(($samples | Select-Object -Unique) -join ' / ')）。$identityDetail")
    if ($identityDetail) { $failure.Data['NikkeRoleIdentityRegion'] = $script:NikkeIdentityRegion }
    throw $failure
}


function Read-NikkeStarLevel {
    param([System.Drawing.Bitmap]$Image)
    $gold = [NikkeCollector.Raster]::CountGold($Image, [Drawing.Rectangle]::new(2308,241,179,62))
    $base = [int][Math]::Round($gold / 410.0)
    if ($base -gt 3 -or [Math]::Abs($gold - $base * 410) -gt 160) {
        # A resampled row of three stars can lose edge pixels. Require three
        # equally spaced, comparably filled stars and an actual core badge.
        $stars = @(foreach ($x in 2341,2371,2401) {
            [NikkeCollector.Raster]::CountGold($Image,[Drawing.Rectangle]::new($x,241,30,62))
        })
        $range = $stars | Measure-Object -Minimum -Maximum -Sum
        if ($range.Minimum -lt 310 -or $range.Maximum - $range.Minimum -gt 65 -or
            $gold - $range.Sum -gt 70 -or $gold -gt 1070 -or
            [NikkeCollector.Raster]::CountPurple($Image,[Drawing.Rectangle]::new(2428,234,58,62)) -lt 170) {
            throw "星星图形无法确认（$gold）。"
        }
        $base = 3
    }
    $area = [Drawing.Rectangle]::new(2428,234,58,62)
    $purple = [NikkeCollector.Raster]::CountPurple($Image, $area)
    if ($null -ne $script:NikkeDiagnosticReads) {
        $script:NikkeDiagnosticReads.Add([ordered]@{ method = 'star-pixels'; gold = $gold; purple = $purple; baseStars = $base })
    }
    if ($purple -lt 170) { return @{ Stars = $base; Display = "$base 星" } }
    if ($base -ne 3) { throw '核心强化标志与基础星级不一致。' }
    $glyphs = @([NikkeCollector.Glyphs]::Segment($Image, [Drawing.Rectangle]::new(2433,248,43,29), 'White'))
    if ($glyphs.Count -eq 2) {
        try {
            $prefix = Read-NikkeGlyph $glyphs[0] $script:GlyphProfiles.corePrefix
            $suffix = Read-NikkeGlyph $glyphs[1] $script:GlyphProfiles.coreSuffix
            if ($prefix -ceq 'M' -and $suffix -ceq 'MAX') { return @{ Stars = 10; Display = '3 星 + MAX' } }
            if ($prefix -ceq '0' -and $suffix -match '^[1-6]$') {
                return @{ Stars = 3 + [int]$suffix; Display = "3 星 + 0$suffix" }
            }
        }
        catch {
            # OCR also covers core levels with no usable glyph sample.
        }
    }
    $reads = @(
        (Read-NikkeText $Image @(2435,250,36,25) 4),
        (Read-NikkeText $Image @(2435,247,40,33) 3),
        (Read-NikkeText $Image @(2435,246,40,36) 4 Light)
    )
    $cores = @($(foreach ($text in $reads) {
        $core = $text.ToUpperInvariant().Normalize([Text.NormalizationForm]::FormD) -replace '\p{Mn}',''
        if ($core -match 'MAX') { 'MAX'; continue }
        # B can only be 0 in the leading position of a two-digit core badge.
        $core = ConvertFrom-NikkeNumberText ($core -creplace '^B(?=.$)','0')
        if ($core -cmatch '^0[1-6]$') { $core }
    }) | Select-Object -Unique)
    if ($cores.Count -gt 1) { throw "核心强化读数冲突（$($cores -join ' / ')）。" }
    if ($cores.Count -eq 1) {
        if ($cores[0] -ceq 'MAX') { return @{ Stars = 10; Display = '3 星 + MAX' } }
        return @{ Stars = 3 + [int]$cores[0]; Display = "3 星 + $($cores[0])" }
    }
    if ($glyphs.Count -eq 3) {
        try {
            $letters = -join ($glyphs | ForEach-Object { Read-NikkeGlyph $_ $script:GlyphProfiles.coreMax })
            if ($letters -ceq 'MAX') { return @{ Stars = 10; Display = '3 星 + MAX' } }
        }
        catch [System.Management.Automation.RuntimeException] {}
    }
    # The M, A and X can merge at low resolution. Match the complete word
    # only when the purple core badge and all three gold stars are present.
    $distance = [NikkeCollector.Raster]::LabelDistance($Image,[Drawing.Rectangle]::new(2440,254,31,20),
        [Convert]::FromBase64String($script:NikkeLabelProfiles.coreMax))
    if ($distance -lt 0.23) { return @{ Stars=10; Display='3 星 + MAX' } }
    throw "核心强化数字无法确认（$($reads -join ' / ')）。"
}

function ConvertFrom-NikkePercentageGlyphs {
    param([NikkeCollector.Glyph[]]$Glyphs)
    for ($i = $glyphs.Count - 1; $i -gt 0; $i--) {
        if ($glyphs[$i].Bounds.Left - $glyphs[$i - 1].Bounds.Right -gt 18) {
            $glyphs = @($glyphs[$i..($glyphs.Count - 1)])
            break
        }
    }
    if ($glyphs.Count -lt 5 -or $glyphs.Count -gt 7) { throw "词条数字的字符数异常（$($glyphs.Count)）。" }
    $read = -join $(for ($index = 0; $index -lt $glyphs.Count; $index++) {
        $glyph = $glyphs[$index]
        if ($index -eq $glyphs.Count - 1) {
            $template = $script:GlyphProfiles.gear.'%' | Where-Object {
                [NikkeCollector.Glyphs]::Distance($glyph, $_.shape, $_.aspect) -lt 0.24
            } | Select-Object -First 1
            if (-not $template) { throw '百分号字形无法确认。' }
            '%'
        }
        elseif ($glyph.Bounds.Height -le 6 -and $glyph.Bounds.Width -le 6) { '.' }
        elseif ($glyph.Bounds.Width -le $glyph.Bounds.Height * 0.53) {
            $one = $script:GlyphProfiles.gear.'1'[0]
            if ([NikkeCollector.Glyphs]::Distance($glyph, $one.shape, $one.aspect) -gt 0.25) {
                throw '窄数字字形无法确认。'
            }
            '1'
        }
        else { [NikkeCollector.Glyphs]::ReadSegmentDigit($glyph) }
    })
    if ($read -notmatch '^\d{1,3}\.\d{2}%$') { throw "词条百分比格式无法确认（$read）。" }
    return $read
}

function Get-NikkeAffixTierCandidates {
    param([string]$Label, [string[]]$Candidates)
    $name = Get-NikkeAffixLabel $Label
    $Candidates | Select-Object -Unique | Where-Object { $script:NikkeAffixTiers.ContainsKey("$name|$_") }
}

function Read-NikkePercentage {
    param([System.Drawing.Bitmap]$Image, [int]$Center, [string]$Label)
    $area = [Drawing.Rectangle]::new(1282, ($Center - 13), 186, 27)
    $glyphs = [NikkeCollector.Glyphs]::Segment($Image, $area, 'GearValue')
    $originalFailure = $null
    $candidates = @(
        try { ConvertFrom-NikkePercentageGlyphs $glyphs }
        catch { $originalFailure = $_ }
        foreach ($strength in 55,64,75,85,105,135) {
            $blueGlyphs = [NikkeCollector.ResourceVision]::RateDigits($Image, $area, 'Blue', $strength)
            try { ConvertFrom-NikkePercentageGlyphs $blueGlyphs } catch {}
        }
    )
    $valid = @(Get-NikkeAffixTierCandidates $Label $candidates)
    if (-not $valid.Count) {
        $ocrArea = @($area.X, $area.Y, $area.Width, $area.Height)
        $candidates += @(foreach ($scale in 4,5) {
            $read = Read-NikkeText $Image $ocrArea $scale
            if ($read -cnotmatch '^(.{1,3}\..{2})%$') { continue }
            $percent = ConvertFrom-NikkeNumberText $Matches[1]
            if ($percent -cmatch '^[0-9]{1,3}\.[0-9]{2}$') { "$percent%" }
        })
        $valid = @(Get-NikkeAffixTierCandidates $Label $candidates)
    }

    if ($valid.Count -eq 1) { return $valid[0] }
    if ($valid.Count -gt 1) { throw "词条「$Label」有多个百分比符合档位（$($valid -join ' / ')）。" }
    if ($candidates.Count) {
        $observed = @($candidates | Select-Object -Unique) -join ' / '
        throw "词条「$Label」的百分比候选与档位不符（$observed）。"
    }
    throw $originalFailure
}

function Test-NikkeEmptyAffix {
    param([System.Drawing.Bitmap]$Image, [int]$Center)
    $textArea = [Drawing.Rectangle]::new(1214, ($Center - 15), 113, 30)
    $icon = [NikkeCollector.Glyphs]::DescribeMutedIcon($Image, $textArea)
    $sample = $script:GlyphProfiles.emptyAffix
    if (-not $icon -or [NikkeCollector.Glyphs]::Distance($icon, $sample.shape, $sample.aspect) -gt 0.18) {
        $area = [Drawing.Rectangle]::new(1214,($Center-13),113,27)
        $mark = [NikkeCollector.Raster]::TextMark($Image,$area,$false)
        if ([NikkeCollector.Raster]::TextMarkDistance($mark,$script:NikkeTextMarks.affix.'未获得效果',4) -gt 0.21) { return $false }
    }

    # An empty slot has centered text and no separate name or percentage.
    $left = [Drawing.Rectangle]::new(1093, ($Center - 11), 112, 24)
    $tail = [Drawing.Rectangle]::new(1335, ($Center - 11), 126, 24)
    return (-not [NikkeCollector.Glyphs]::DescribeMutedIcon($Image, $left) -and
        [NikkeCollector.Glyphs]::Segment($Image, $tail, 'GearValue').Count -eq 0 -and
        [NikkeCollector.ResourceVision]::RateDigits($Image, $tail, 'Blue', 55).Count -eq 0)
}

function Find-NikkeAffixMark {
    param([Drawing.Bitmap]$Image,[int]$Center)
    $light = $Image.GetPixel(1485,$Center).GetBrightness() -lt .35
    $area = [Drawing.Rectangle]::new(1084,($Center-13),200,27)
    $mark = [NikkeCollector.Raster]::TextMark($Image,$area,$light)
    if (-not $mark) { return }
    $best = $next = 1
    $label = $null
    foreach ($name in $script:AffixNames) {
        $score = [NikkeCollector.Raster]::TextMarkDistance($mark,$script:NikkeTextMarks.affix.$name,25)
        if ($score -lt $best) { $next=$best; $best=$score; $label=$name }
        elseif ($score -lt $next) { $next=$score }
    }
    if ($best -le 0.185 -and $next - $best -ge 0.01) { return $label }
}

function Read-NikkeAffix {
    param([System.Drawing.Bitmap]$Image, [int]$Center)
    foreach ($area in @(,@(1089,($Center-16),192,32) + ,@(1087,($Center-19),209,32))) {
        $labelText = Read-NikkeText $Image $area 4
        if ($labelText.Contains('未获得效果')) { return }
        foreach ($label in $script:AffixNames) {
            if ($labelText.Contains($label)) { return ,@($label, (Read-NikkePercentage $Image $Center $label)) }
        }
    }
    $match = Find-NikkeAffixMark $Image $Center
    if ($match) { return ,@($match, (Read-NikkePercentage $Image $Center $match)) }
    if (Test-NikkeEmptyAffix $Image $Center) { return }
    foreach ($adjustment in 0,-4,3) {
        $area = @(1090,($Center - 16 + $adjustment),315,33)
        foreach ($ink in 'Original','Dark','Light') {
            $text = Read-NikkeText $Image $area 3 $ink
            if ($text.Contains('未获得效果')) { return }
            foreach ($label in $script:AffixNames) {
                if ($text.Contains($label)) {
                    return ,@($label, (Read-NikkePercentage $Image $Center $label))
                }
            }
        }
    }

    $nameAreas = @(
        ,@(1096,($Center - 14),187,28) +
        ,@(1096,($Center - 12),179,26) +
        ,@(1100,($Center - 13),174,27)
    )
    $candidates = @(foreach ($area in $nameAreas) {
        foreach ($scale in 3,4,5,6) {
            $nameText = (Read-NikkeText $Image $area $scale).Replace('晷击伤害增加','暴击伤害增加')
            foreach ($label in $script:AffixNames) {
                if ($nameText.Contains($label)) { $label }
            }
        }
    })
    $labels = @($candidates | Select-Object -Unique)
    if ($labels.Count -eq 1) { return ,@($labels[0], (Read-NikkePercentage $Image $Center $labels[0])) }
    if ($labels.Count -gt 1) { throw "词条名称读数冲突（$($labels -join ' / ')）。" }
    throw "无法确认词条名称或空槽（OCR 为 $text）。"
}

function Read-NikkeGearRow {
    param($Observation, [int]$Center, [string]$Field = '装备词条')
    $read = {
        param($page)
        Read-NikkeAffix $page.Frame.Image $Center
    }
    $readFrame = {
        param($frame)
        $page = [pscustomobject]@{ Frame = $frame }
        if ($script:NikkeCaptureDiagnostics) {
            $area = [Drawing.Rectangle]::new(1086,($Center - 20),404,42)
            return Invoke-NikkeDiagnosticRead $script:NikkeCaptureDiagnostics $Field $page $area $read
        }
        return & $read $page
    }
    try {
        $value = & $readFrame $Observation.Frame
    }
    catch {
        if (-not $Observation.AlternateFrame) { throw }
        $value = & $readFrame $Observation.AlternateFrame
    }
    if ($null -ne $value) { return ,$value }
}

function Read-NikkeGearCardLevel {
    param($Role, [string]$Part, [switch]$TrimTop)
    $area = $script:GearLevelAreas[$Part]
    $topOffsets = if ($TrimTop) { 2 } elseif ($Part -ceq '腿部') { 0,2 } else { 0 }
    $failures = @()
    foreach ($topOffset in $topOffsets) {
        $context = if ($topOffset) { '避开顶部亮点补读时，' } else { '' }
        $reads = foreach ($detail in $Role.Detail, $Role.ReturnDetail) {
            if (-not $detail) { continue }
            $viewport = if ($detail.Frame.Viewport) { $detail.Frame.Viewport } else { $detail.Frame.Client }
            if ($topOffset -and ($viewport.Width -ne 1920 -or $viewport.Height -ne 1080)) { continue }
            $rectangle = [Drawing.Rectangle]::new($area[0], ($area[1] + $detail.OffsetY + $topOffset), $area[2], ($area[3] - $topOffset))
            $glyphs = @([NikkeCollector.Glyphs]::Segment($detail.Frame.Image, $rectangle, 'White') |
                Where-Object { $_.Bounds.Height -ge 17 })
            if ($glyphs.Count -ne 2) {
                $failures += "$($context)分割后得到 $($glyphs.Count) 个符合高度的字形。"
                continue
            }
            try {
                $level = -join ($glyphs | ForEach-Object { Read-NikkeGlyph $_ $script:GlyphProfiles.gearLevel })
                if ($script:NikkeCaptureDiagnostics) {
                    Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics "$Part/装备卡面" 'observed' $context $level $detail.Frame $rectangle
                }
                if ($level -cmatch '^0[0-5]$') { $level }
                else { $failures += "$($context)装备等级读数 $level 超出范围。" }
            }
            catch {
                $failures += "$context$($_.Exception.GetBaseException().Message)"
            }
        }
        $levels = @($reads | Select-Object -Unique)
        if ($levels.Count -eq 1) { return $levels[0] }
        if ($levels.Count -gt 1) { throw "两张装备详情的等级读数不一致（$($levels -join ' / ')）。" }
    }
    throw "无法确认装备卡左下角的两位等级。$(($failures | Select-Object -Unique) -join ' ')"
}

function Read-NikkePopupCardLevel {
    param([Drawing.Bitmap]$Image, [int]$CloseY)
    $reads = @(foreach ($offset in 157,160) {
        $area = [Drawing.Rectangle]::new(1215,($CloseY + $offset),30,39)
        $glyphs = @([NikkeCollector.Glyphs]::Segment($Image,$area,'White') | Where-Object { $_.Bounds.Height -ge 17 })
        if ($glyphs.Count -ne 2) { continue }
        try {
            $level = -join ($glyphs | ForEach-Object { Read-NikkeGlyph $_ $script:GlyphProfiles.gearLevel })
            if ($level -cmatch '^0[0-5]$') { $level }
        }
        catch { continue }
    })
    $levels = @($reads | Select-Object -Unique)
    if ($levels.Count -eq 1) { return $levels[0] }
}

function Read-NikkeGearLevel {
    param($Role, [string]$Part)
    $cardFailure = $null
    $cardLevel = try { Read-NikkeGearCardLevel $Role $Part }
        catch { $cardFailure = $_.Exception.GetBaseException() }
    $popup = if ($Role.Gear) { $Role.Gear[$Part] }
    $stats = Read-NikkeGearStatLevel $popup $popup.Frame $Part
    if (-not $stats -and $popup.AlternateFrame) {
        $stats = Read-NikkeGearStatLevel $popup $popup.AlternateFrame $Part
    }
    if (-not $stats) {
        if ($cardFailure) { throw $cardFailure }
        return $cardLevel
    }
    if ($cardLevel -ceq $stats.Level) { return $cardLevel }

    # A conflicting card can still have a valid-looking level. Check the larger card in the popup.
    $retryLevels = @($popup.Frame,$popup.AlternateFrame | ForEach-Object {
        if ($_ -and $_.Image) {
            $level = Read-NikkePopupCardLevel $_.Image $popup.CloseY
            if ($script:NikkeCaptureDiagnostics) {
                $area = [Drawing.Rectangle]::new(1215,($popup.CloseY + 157),30,42)
                Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics "$Part/装备卡面补读" 'observed' $null $level $_ $area
            }
            $level
        }
    } | Select-Object -Unique)
    if (-not $retryLevels.Count -and $Part -ceq '腿部') {
        try { $retryLevels = @(Read-NikkeGearCardLevel $Role $Part -TrimTop) }
        catch { $retryLevels = @() }
    }
    $otherFrame = if ([object]::ReferenceEquals($stats.Frame,$popup.Frame)) { $popup.AlternateFrame } else { $popup.Frame }
    $otherStats = Read-NikkeGearStatLevel $popup $otherFrame $Part
    if ($retryLevels.Count -eq 1 -and $retryLevels[0] -ceq $stats.Level -and
        (-not $otherStats -or $otherStats.Level -ceq $stats.Level)) { return $stats.Level }

    $cardText = if ($cardLevel) { $cardLevel } else { '无法确认' }
    $retryText = if ($retryLevels.Count) { $retryLevels -join ' / ' } else { '无法确认' }
    $otherText = if ($otherStats) { "。另帧能力值 $($otherStats.Summary)，对应 $($otherStats.Level)" }
    $failure = [FormatException]::new("装备等级交叉校验失败。卡面 $cardText，弹窗能力值 $($stats.Summary)，对应 $($stats.Level)，卡面补读 $retryText$otherText。")
    $failure.Data['NikkeGearStatFrame'] = $stats.Frame
    $failure.Data['NikkeGearStatRegion'] = $stats.Region
    throw $failure
}

. (Join-Path $PSScriptRoot 'SkillRecognition.ps1')

function Read-NikkeCollection {
    param([System.Drawing.Bitmap]$Image, $Badge)
    if ($Badge) { return $Badge }
    Read-NikkeCollectionBadge $Image
}

function Read-NikkeRecord {
    param($Role, [Threading.CancellationToken]$Cancellation)
    $name = $Role.Name
    $stage = '姓名'
    $evidence = $Role.Detail.Frame
    $region = $script:NikkeNameDiagnosticRegion
    $diagnostics = $script:NikkeCaptureDiagnostics
    try {
        if (-not $name) {
            $name = if ($diagnostics) {
                Invoke-NikkeDiagnosticRead $diagnostics '身份姓名' $Role.Detail $region { Read-NikkeRoleName $Role $Cancellation }
            } else { Read-NikkeRoleName $Role $Cancellation }
        }
        $stage = '星级'
        $region = [Drawing.Rectangle]::new(2306,232,183,72)
        $stars = if ($diagnostics) {
            Invoke-NikkeDiagnosticRead $diagnostics $stage $Role.Detail $region {
                param($observed)
                Read-NikkeStarLevel $observed.Frame.Image
            }
        } else { Read-NikkeStarLevel $Role.Detail.Frame.Image }
        $gear = [ordered]@{}
        $gearLevels = [ordered]@{}
        foreach ($part in $Role.Gear.Keys) {
            $observation = $Role.Gear[$part]
            if ($null -ne $observation) {
                $stage = "$($part)装备等级"
                $detail = if ($Role.ReturnDetail) { $Role.ReturnDetail } else { $Role.Detail }
                $evidence = $detail.Frame
                $area = $script:GearLevelAreas[$part]
                $region = [Drawing.Rectangle]::new(($area[0] - 18),($area[1] + $detail.OffsetY - 16),88,76)
                $gearLevels[$part] = if ($diagnostics) {
                    Invoke-NikkeDiagnosticRead $diagnostics $stage $detail $null { Read-NikkeGearLevel $Role $part }
                } else { Read-NikkeGearLevel $Role $part }
            }
            if ($null -eq $observation -or -not $observation.RowsY.Count) {
                $gear[$part] = @($null, $null, $null)
                if ($diagnostics) {
                    $state = if ($observation) { 'no_affixes' } else { 'not_overloaded' }
                    $badge = $script:GearBadgeAreas[$part]
                    $badgeArea = [Drawing.Rectangle]::new($badge[0],($badge[1] + $Role.Detail.OffsetY),$badge[2],$badge[3])
                    Write-NikkeDiagnosticObservation $diagnostics "$part/装备词条" $state $null $null $Role.Detail.Frame $badgeArea
                }
                continue
            }
            $rows = [Collections.Generic.List[object]]::new()
            foreach ($center in $observation.RowsY) {
                $stage = "$part 第 $($rows.Count + 1) 条词条"
                $evidence = if ($observation.AlternateFrame) { $observation.AlternateFrame } else { $observation.Frame }
                $region = [Drawing.Rectangle]::new(1067,($center - 26),422,54)
                $rows.Add((Read-NikkeGearRow $observation $center $stage))
            }
            $gear[$part] = $rows.ToArray()
        }
        $collection = $null
        if ($Role.Collection) {
            $stage = '收藏品'
            $evidence = $Role.Collection.Frame
            $badgeReads = $Role.Collection.CollectionReads
            $region = [Drawing.Rectangle]::new(885,861,530,225)
            try { $collection = Read-NikkeCollection $Role.Collection.Frame.Image $Role.Collection.CollectionBadge }
            catch {
                if (-not $Role.Collection.AlternateFrame) { throw }
                $evidence = $Role.Collection.AlternateFrame
                $badgeReads = $Role.Collection.AlternateReads
                $collection = Read-NikkeCollection $evidence.Image $Role.Collection.AlternateBadge
            }
            if ($diagnostics) {
                $badgeArea = if ($collection.type -ceq 'favorite') { [Drawing.Rectangle]::new(895,875,260,85) }
                    else { [Drawing.Rectangle]::new(960,960,224,42) }
                Write-NikkeDiagnosticObservation $diagnostics $stage 'read' $badgeReads $collection $evidence $badgeArea
            }
        }
        elseif ($diagnostics) {
            $empty = [Drawing.Rectangle]::new(54,249,34,32)
            Write-NikkeDiagnosticObservation $diagnostics '收藏品' 'not_equipped' $null $null $Role.Skills.Frame $empty
        }
        $stage = '技能等级'
        $evidence = $Role.Skills.Frame
        $region = [Drawing.Rectangle]::new(2205,(1056 + $Role.Skills.OffsetY),255,174)
        $skills = @(Read-NikkeSkills $Role.Skills.Frame.Image $Role.Skills.OffsetY -Frame $Role.Skills.Frame)
        return [ordered]@{
            name = $name
            starDisplay = $stars.Display
            stars = $stars.Stars
            skills = $skills
            collection = $collection
            gear = $gear
            gearLevels = $gearLevels
        }
    }
    catch {
        $cause = $_.Exception.GetBaseException()
        if ($Cancellation.IsCancellationRequested -or $cause -is [OperationCanceledException]) { throw }
        if ($cause.Data['NikkeGearStatFrame']) {
            $evidence = $cause.Data['NikkeGearStatFrame']
            $region = $cause.Data['NikkeGearStatRegion']
        }
        elseif ($cause.Data['NikkeRoleIdentityRegion']) {
            $region = $cause.Data['NikkeRoleIdentityRegion']
        }
        if ($script:NikkeCaptureDiagnostics -and $evidence) {
            Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $evidence "Read-$stage" -Failure -Region $region -CropOnly
        }
        $failure = [FormatException]::new("$($stage)读取失败。$($cause.Message)")
        if ($name) { $failure.Data['NikkeRoleName'] = $name }
        throw $failure
    }
}
