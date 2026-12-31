. (Join-Path $PSScriptRoot 'OutpostTable.ps1')
$script:NikkeOutpostTitle = [Drawing.Rectangle]::new(975,164,289,103)
$script:NikkeRateFields = @(
    @{ Key='credit'; Ink='Gold'; Area=[Drawing.Rectangle]::new(1377,646,46,29)
       Label=[Drawing.Rectangle]::new(1377,646,73,29); Unit='M'; AdditionalStrengths=@(134,136,110) },
    @{ Key='battleData'; Ink='Blue'; Area=[Drawing.Rectangle]::new(1514,646,50,29)
       Label=[Drawing.Rectangle]::new(1514,646,77,29); Unit='M'; AdditionalStrengths=@(90,117,118,110,116,113,115) },
    @{ Key='coreDust'; Ink='Red'; Area=[Drawing.Rectangle]::new(1514,709,53,29)
       Label=[Drawing.Rectangle]::new(1514,709,77,29); Unit='H'; AdditionalStrengths=@(100,113,115) }
)
$script:NikkeLabelStrengths = @(107,109,110,112,113,115,116)

function Get-NikkeRateBoundary {
    param([Drawing.Bitmap]$Image, $Field)
    # The slash and unit must be visible even without a usable defense title.
    # Read their position before the narrow masks can vote on a clipped value.
    $positions = [Collections.Generic.List[int]]::new()
    foreach ($t in $script:NikkeLabelStrengths + @(80,86,92,118,120,122,124)) {
        $glyphs = [NikkeCollector.ResourceVision]::Digits($Image,$Field.Label,$Field.Ink,$t,11)
        if ($glyphs.Count -lt 3) { continue }
        $unit = [NikkeCollector.LevelVision]::RateUnit($glyphs[-2],$glyphs[-1])
        if ($unit -eq '?') { continue }
        if ($unit -cne $Field.Unit) { throw "前哨基地产出单位不符（$unit）。" }
        $x = $glyphs[-2].Bounds.Left
        if ($x - $glyphs[-3].Bounds.Right -gt 8 -or $glyphs[0].Bounds.Left -le $Field.Label.Left) { continue }
        $positions.Add($x)
        if ($positions.Count -eq 2) {
            if ([Math]::Abs($positions[0]-$x) -gt 1) { break }
            return [Math]::Min($positions[0],$x)
        }
    }
    throw "无法确认前哨基地的 $($script:NikkeMaterialNames[$Field.Key]) 数字边界或单位。"
}

function Test-NikkeRateAgreement {
    param([Drawing.Bitmap]$Image, $Field, [long]$Value, $Trace)
    $expected = "$Value/$($Field.Unit)"
    if ($null -ne $script:NikkeDiagnosticReads) {
        $script:NikkeDiagnosticReads.Add([ordered]@{ method='outpost-label-review'; field=$Field.Key })
    }
    $hits = 0
    foreach ($t in $script:NikkeLabelStrengths + @(118,120,122,124)) {
        if ($t -eq 118 -and ($hits -or $Field.Key -cne 'coreDust')) { break }
        $label = Read-NikkeRateLabel $Image $Field $t
        if (-not $label) { continue }
        $Trace.Add([ordered]@{ threshold=$t; label=$label })
        if ($label -cne $expected) { return $false }
        $hits++
    }
    return $hits -ge 2
}

function Read-NikkeRateLabel {
    param([Drawing.Bitmap]$Image, $Field, [int]$Strength, $Evidence)
    # Read the whole label independently, including the slash and the actual unit.
    $glyphs = [NikkeCollector.ResourceVision]::Digits($Image,$Field.Label,$Field.Ink,$Strength,11)
    if ($glyphs.Count -notin 3..7) { return }
    $slash = $glyphs[-2]
    $unit = [NikkeCollector.LevelVision]::RateUnit($slash,$glyphs[-1])
    if ($unit -eq '?' -or $slash.Bounds.Left - $glyphs[-3].Bounds.Right -gt 8) { return }
    $digits = $glyphs[0..($glyphs.Count - 3)]
    foreach ($digit in $digits) {
        if ($digit.Bounds.Height -lt 13 -or $digit.Bounds.Width -notin 2..9 -or
            [Math]::Abs($digit.Bounds.Top - $glyphs[-1].Bounds.Top) -gt 3) { return }
    }
    if ($null -ne $Evidence) {
        $Evidence.stroke = -join @(foreach ($digit in $digits) {
            [NikkeCollector.ResourceVision]::RateStroke($Image,$digit,$Field.Ink)
        })
        $Evidence.slash = $slash.Bounds.Left
    }
    try { $number = -join ($digits | ForEach-Object { Read-NikkeGlyph $_ $script:NikkeRateDigits }) }
    catch { return }
    if ($number -cmatch '^[1-9][0-9]*$') { return "$number/$unit" }
}

function Get-NikkeOutpostContext {
    param([Drawing.Bitmap]$Image, $Review, [string]$Store)
    $Review.thresholds = @(165,205)
    $Review.levels = @(foreach ($threshold in $Review.thresholds) {
        [NikkeCollector.LevelVision]::OutpostLevel($Image,$threshold)
    })
    if (-not $Review.levels[0] -or $Review.levels[0] -ne $Review.levels[1]) {
        $Review.reason = 'unknown-level'
        return
    }
    $row = Get-NikkeOutpostReference $Review.levels[0] $Store
    if (-not $row) { $Review.reason='table-unavailable'; return }
    $Review.reference = [ordered]@{
        level=$row.level; version=$row.version; source=$row.source; full=$row.full
        verified=$row.verified; proof=$row.proof
    }
    return $row
}

function Read-NikkeRateStrokes {
    param([Drawing.Bitmap]$Image,$Field,[int]$Slash,$Trace)
    # Start with the calibrated pair. A faint label can supply extra masks,
    # but only at new strengths and with the same unit, boundary and strokes.
    $strengths = if ($Field.Key -eq 'coreDust') { 110,115 } else { 60,70 }
    $adaptive = [NikkeCollector.ResourceVision]::DigitThresholds($Image,$Field.Label,$Field.Ink)
    if ($adaptive.Count) {
        $start = if ($Field.Key -eq 'coreDust') { $adaptive[2] } else { $adaptive[0] }
        $strengths += $start,($start + 8)
    }
    $values = [Collections.Generic.List[long]]::new()
    foreach ($strength in ($strengths | Select-Object -Unique)) {
        $item = [ordered]@{threshold=$strength}
        $label = Read-NikkeRateLabel $Image $Field $strength $item
        $item.label = $label
        $Trace.Add($item)
        if (-not $label -or $label -cnotmatch '^([1-9][0-9]*)/([MH])$' -or
            $Matches[2] -cne $Field.Unit -or [Math]::Abs($Slash-$item.slash) -gt 1) { continue }
        $digits = $Matches[1]
        if ($item.stroke.Length -ne $digits.Length) { continue }
        $support = 0
        for ($i=0; $i -lt $digits.Length; $i++) {
            if ($digits[$i] -notin [char[]]'05689') { continue }
            if ($digits[$i] -ne $item.stroke[$i]) { $support=0; break }
            $support++
        }
        if (-not $support) { continue }
        if ($values.Count -and $values[0] -ne [long]$digits) { return }
        $values.Add([long]$digits)
        if ($values.Count -eq 2) { return $values[0] }
    }
}

function Read-NikkeRateField {
    param([Drawing.Bitmap]$Image,$Field,$Review,$Row,$Frame)
    $key = $Field.Key
    $slash = Get-NikkeRateBoundary $Image $Field
    $area = $Field.Area
    $area.Width = $slash - 1 - $area.Left
    $labels = [Collections.Generic.List[object]]::new()
    $Review.boundaries[$key] = [ordered]@{slash=$slash;unit=$Field.Unit;labels=$labels}
    $reads = [Collections.Generic.List[string]]::new()
    $attempts = [Collections.Generic.List[object]]::new()
    $Review.attempts[$key] = $attempts
    $value = $null
    foreach ($strength in @(80,86,92) + $Field.AdditionalStrengths) {
        $attempt = [ordered]@{threshold=$strength;value=$null}
        $attempts.Add($attempt)
        $digits = [NikkeCollector.ResourceVision]::Digits($Image,$area,$Field.Ink,$strength,11)
        if (-not $digits.Count -or $digits[0].Bounds.Left -le $area.Left -or
            $digits[-1].Bounds.Right -ge $area.Right) { continue }
        try { $number = -join ($digits | ForEach-Object { Read-NikkeGlyph $_ $script:NikkeRateDigits }) }
        catch { continue }
        $attempt.value = $number
        $repeat = $reads.Contains($number)
        $reads.Add($number)
        if ($repeat) { $value = [long]$number; break }
    }
    $Review.primary[$key] = $value
    $needsLabels = [Math]::Abs($slash - $Field.Area.Right - 2) -gt 1 -or $reads.Count -gt 2
    $labelConflict = $value -and $needsLabels -and -not (Test-NikkeRateAgreement $Image $Field $value $labels)
    $trace = [Collections.Generic.List[object]]::new()
    $Review.strokes[$key] = $trace
    $strokeValue = Read-NikkeRateStrokes $Image $Field $slash $trace
    if ($strokeValue -and $strokeValue -ne $value -and $Row -and $strokeValue -eq $Row.full[$key]) {
        $Review.assisted[$key] = 'raw-strokes'
        $value = $strokeValue
    }
    elseif (($labelConflict -or -not $value) -and $Row.verified -and $value -ne $Row.full[$key] -and
        (-not $strokeValue -or $strokeValue -eq $Row.full[$key]) -and
        (Test-NikkeRateAgreement $Image $Field $Row.full[$key] $labels)) {
        $Review.assisted[$key] = 'full-labels'
        $value = $Row.full[$key]
    }
    elseif ($labelConflict) { throw "前哨基地的 $($script:NikkeMaterialNames[$key]) 无法通过完整标签复核。" }
    elseif (-not $value) { throw "无法确认前哨基地的 $($script:NikkeMaterialNames[$key]) 产出（$($reads -join ' / ')）。" }
    elseif ($strokeValue -and $value -ne $strokeValue) {
        throw "前哨基地的 $($script:NikkeMaterialNames[$key]) 与原始笔画冲突。"
    }
    if ($script:NikkeCaptureDiagnostics) {
        Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics "前哨基地/$($script:NikkeMaterialNames[$key])" 'read' $reads.ToArray() $value $Frame $area -Image $Image
    }
    return $value
}

function Confirm-NikkeOutpostRates {
    param([Drawing.Bitmap]$Image, $Rates, $Review, $Row)
    if (-not $PSBoundParameters.ContainsKey('Row')) { $Row = Get-NikkeOutpostContext $Image $Review }
    if (-not $Row) { return }
    if ($null -eq $Review.assisted) { $Review.assisted=[ordered]@{} }
    if ($null -eq $Review.boundaries) { $Review.boundaries=[ordered]@{} }
    $fields = $script:NikkeRateFields
    foreach ($field in $fields) {
        if (-not $Rates[$field.Key]) {
            $Review.reason = 'missing-number'
            throw '前哨基地产出不完整。'
        }
    }
    $different = @($fields | Where-Object { $Rates[$_.Key] -ne $Row.full[$_.Key] })
    if (-not $different.Count) {
        $Review.reason = 'matched'
        if ($Review.assisted.Count) {
            $Review.reason = if ($Review.assisted.Values -contains 'raw-strokes') { 'confirmed-by-strokes' } else { 'confirmed-by-labels' }
            return
        }
        if ($Row.verified -or -not $Row.path) { return }
        # Only clean primary reads PLUS independently repeated full labels can
        # promote a new level. Neither a correction nor a retry contributes.
        foreach ($field in $fields) {
            $key = $field.Key
            $boundary = $Review.boundaries[$key]
            if (-not $boundary -or $Review.primary[$key] -ne $Rates[$key] -or
                @($Review.attempts[$key] | Where-Object { $_.value -and [long]$_.value -ne $Rates[$key] }).Count -or
                -not (Test-NikkeRateAgreement $Image $field $Rates[$key] $boundary.labels)) {
                $Review.reason='insufficient-proof'
                return
            }
        }
        $Review.proof = Save-NikkeOutpostProof $Row
        return
    }
    $Review.conflicts = @($different.Key)
    if (-not $Row.verified) { $Review.reason='unverified-level'; return }
    if (-not ($fields | Where-Object { $Rates[$_.Key] -ne $Row.base[$_.Key] })) {
        $Review.reason = 'base-rates'
        return
    }
    # Multiple rates in the base-to-full range, or a recognizable base rate,
    # can mean incomplete academy bonuses. Require independent label readings.
    $inRange = -not ($fields | Where-Object {
        $Rates[$_.Key] -lt $Row.base[$_.Key] -or $Rates[$_.Key] -gt $Row.full[$_.Key]
    })
    $partial = $inRange -and ($different.Count -ge 2 -or $Rates[$different[0].Key] -eq $Row.base[$different[0].Key])
    if (-not $partial -and ($different.Count -eq 3 -or
        ($different.Count -gt 1 -and $Review.boundaries.Count -ne 3))) {
        $Review.reason = 'multiple-conflicts'
        throw "防御等级 $($Row.level) 与多项产出不符，无法确认加成或画面。"
    }
    $Review.labels = [ordered]@{}
    $valid = $true
    $changes = [ordered]@{}
    foreach ($field in $fields) {
        $key = $field.Key
        $current = "$($Rates[$key])/$($field.Unit)"
        $expected = "$($Row.full[$key])/$($field.Unit)"
        $Review.labels[$key] = @(foreach ($strength in $script:NikkeLabelStrengths) {
            $label = Read-NikkeRateLabel $Image $field $strength
            [ordered]@{threshold=$strength;label=$label}
        })
        if ($Review.assisted[$key] -eq 'raw-strokes' -and $current -ceq $expected) { continue }
        $votes = @($Review.labels[$key] | Where-Object label | ForEach-Object { $_.label })
        $target = if ($partial) { $current } else { $expected }
        $needed = if ($partial -or $current -cne $target) { 2 } else { 1 }
        $labelsMatch = $votes.Count -ge $needed -and -not @($votes -cne $target).Count
        if ($labelsMatch) {
            if ($target -cne $current) { $changes[$key]='full-labels' }
            continue
        }
        # Repeated OCR can agree on the same wrong digit. A verified level
        # takes priority for a numerical mismatch, never for a missing unit.
        if (-not $partial -and $current -cne $target -and $Review.boundaries[$key] -and
            $votes.Count -ge 2 -and -not @($votes -cne $current).Count) {
            $changes[$key]='verified-level'
            continue
        }
        $valid=$false
    }
    if (-not $valid) {
        $Review.reason='inconsistent-labels'
        throw "防御等级 $($Row.level) 的产出与同帧数字及单位无法交叉确认。"
    }
    if ($partial) { $Review.reason='non-full-labels'; return }
    foreach ($key in $changes.Keys) {
        $Review.assisted[$key]=$changes[$key]
        $Review.original=$Rates[$key]
        $Review.corrected=$Row.full[$key]
        $Rates[$key]=$Row.full[$key]
    }
    $Review.reason = if ($changes.Values -contains 'verified-level') { 'verified-level' } else { 'confirmed-by-labels' }
}
