$script:NikkeGearStatTemplates = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'gear-stats.json') -Raw -Encoding UTF8 | ConvertFrom-Json

function Get-NikkeGearStatRows {
    param([Drawing.Bitmap]$Image, $Observation, [string[]]$Fields)
    $top = if ($Observation.RowsY.Count) { $Observation.RowsY[0] - 312 } else { 532 }
    $height = if ($Observation.RowsY.Count) { 104 } else { 425 }
    $styles = @(
        @{ Area = @(1198,$top,118,$height); Scale = 2; Ink = 'Original' }
        @{ Area = @(1194,$top,143,$height); Scale = 3; Ink = 'SoftDark' }
    )
    foreach ($style in $styles) {
        $positions = @{}
        $result = Read-NikkeOcr $Image @style
        foreach ($line in $result.Lines) {
            $label = ($line.Text -replace '\s+','')
            if ($label -notmatch '(体力|攻击力|防御力)') { continue }
            $name = $Matches[1]
            if ($name -cnotin $Fields -or $positions.ContainsKey($name)) { continue }
            $bounds = ($line.Words | Select-Object -First 1).BoundingRect
            $positions[$name] = $top + [int][Math]::Round(($bounds.Y + $bounds.Height / 2.0) / $style.Scale)
        }
        if ($positions.Count -ne 2) { continue }
        $gap = $positions[$Fields[1]] - $positions[$Fields[0]]
        if ($gap -ge 24 -and $gap -le 40) { return $positions[$Fields[0]],$positions[$Fields[1]] }
    }
}

function Get-NikkeGearStatDigitScores {
    param([NikkeCollector.Glyph]$Glyph)
    $distances = [double[]]::new(10)
    $minimum = [double]::PositiveInfinity
    for ($digit = 0; $digit -lt 10; $digit++) {
        $best = [double]::PositiveInfinity
        foreach ($sample in $script:NikkeGearStatTemplates.digits.([string]$digit)) {
            $best = [Math]::Min($best, [NikkeCollector.Glyphs]::Distance($Glyph,$sample.shape,$sample.aspect))
        }
        $distances[$digit] = $best
        $minimum = [Math]::Min($minimum,$best)
    }
    return [pscustomobject]@{ Distances = $distances; Minimum = $minimum }
}

function Test-NikkeGearStatValue {
    param($Row, [string]$Value)
    if ($Row.Count -ne $Value.Length) { return $false }
    # A table entry must match the visible digits and stay close to each digit's best candidate.
    for ($index = 0; $index -lt $Value.Length; $index++) {
        $score = $Row[$index].Distances[[int]$Value[$index] - [int][char]'0']
        if ($score -gt 0.28 -or $score - $Row[$index].Minimum -gt 0.08) { return $false }
    }
    return $true
}

function Find-NikkeGearStatLevel {
    param([Drawing.Bitmap]$Image, $Types, [int[]]$Centers, [int]$Threshold)
    $rows = @(foreach ($y in $Centers) {
        $area = [Drawing.Rectangle]::new(1328,($y - 13),80,27)
        $glyphs = if ($Threshold) { [NikkeCollector.Glyphs]::SegmentDarkText($Image,$area,$Threshold) }
            else { [NikkeCollector.Glyphs]::Segment($Image,$area,'GearValue') }
        $digits = @($glyphs | Where-Object { $_.Bounds.Height -ge 12 -and $_.Bounds.Height -le 25 } |
            ForEach-Object { Get-NikkeGearStatDigitScores $_ })
        ,$digits
    })
    foreach ($type in $Types.PSObject.Properties) {
        for ($level = 0; $level -lt $type.Value.Count; $level++) {
            $values = $type.Value[$level]
            if ((Test-NikkeGearStatValue $rows[0] $values[0]) -and (Test-NikkeGearStatValue $rows[1] $values[1])) {
                [pscustomobject]@{ Type = $type.Name; Level = ('{0:D2}' -f $level); Values = $values }
            }
        }
    }
}

function Read-NikkeGearStatLevel {
    param($Observation, $Frame, [string]$Part)
    if (-not $Frame -or -not $Frame.Image -or $Observation.Part -cne $Part -or -not $Observation.CloseY) { return }
    $spec = $script:NikkeGearStatTemplates.parts.$Part
    $centers = @(Get-NikkeGearStatRows $Frame.Image $Observation $spec.fields)
    if ($centers.Count -ne 2) { return }

    $matches = @(Find-NikkeGearStatLevel $Frame.Image $spec.types $centers 0)
    if ($matches.Count -ne 1) {
        $matches = @(145,174 | ForEach-Object { Find-NikkeGearStatLevel $Frame.Image $spec.types $centers $_ } |
            Group-Object Type,Level | ForEach-Object { $_.Group[0] })
    }
    if ($matches.Count -ne 1) { return }

    $reading = $matches[0]
    $top = $Observation.CloseY + 151
    $region = [Drawing.Rectangle]::new(1192,$top,238,($centers[1] + 20 - $top))
    $summary = "$($reading.Type)，$($spec.fields[0]) $($reading.Values[0])，$($spec.fields[1]) $($reading.Values[1])"
    if ($script:NikkeCaptureDiagnostics) {
        Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics "$Part/装备弹窗能力值" 'observed' $summary $reading.Level $Frame $region
    }
    return [pscustomobject]@{
        Level = $reading.Level
        Summary = $summary
        Frame = $Frame
        Region = $region
    }
}
