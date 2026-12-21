# Only the screenshot-verified rows of the 202507 transfer table are bundled.
function Import-NikkeOutpostTable {
    param([string]$Path)
    try {
        $text = [IO.File]::ReadAllText($Path).Replace("`r`n","`n")
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $hash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))).Replace('-','') }
        finally { $sha.Dispose() }
        if ($hash -cne '7EA939454C7D38EB8691EA29D92672F3CAE0172433632BB5FCCF029A532C18A6') { return }
        return ConvertFrom-Json -InputObject $text -ErrorAction Stop
    }
    catch { return }
}
$script:NikkeOutpostTable = Import-NikkeOutpostTable (Join-Path $PSScriptRoot 'outpost-verified.json')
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
        $glyphs = @([NikkeCollector.ResourceVision]::RateDigits($Image,$Field.Label,$Field.Ink,$t) |
            Where-Object { $_.Bounds.Height -ge 11 })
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
    param([Drawing.Bitmap]$Image, $Field, [int]$Strength)
    # Read the whole label independently, including the slash and the actual unit.
    $glyphs = @([NikkeCollector.ResourceVision]::RateDigits($Image,$Field.Label,$Field.Ink,$Strength) |
        Where-Object { $_.Bounds.Height -ge 11 })
    if ($glyphs.Count -notin 3..7) { return }
    $slash = $glyphs[-2]
    $unit = [NikkeCollector.LevelVision]::RateUnit($slash,$glyphs[-1])
    if ($unit -eq '?' -or $slash.Bounds.Left - $glyphs[-3].Bounds.Right -gt 8) { return }
    $digits = $glyphs[0..($glyphs.Count - 3)]
    foreach ($digit in $digits) {
        if ($digit.Bounds.Height -lt 13 -or $digit.Bounds.Width -notin 2..9 -or
            [Math]::Abs($digit.Bounds.Top - $glyphs[-1].Bounds.Top) -gt 3) { return }
    }
    try { $number = -join ($digits | ForEach-Object { Read-NikkeGlyph $_ $script:NikkeRateDigits }) }
    catch { return }
    if ($number -cmatch '^[1-9][0-9]*$') { return "$number/$unit" }
}

function Confirm-NikkeOutpostRates {
    param([Drawing.Bitmap]$Image, $Rates, $Review)
    if (-not $script:NikkeOutpostTable) { $Review.reason = 'table-unavailable'; return }
    $levels = @(foreach ($threshold in 165,205) {
        [NikkeCollector.LevelVision]::OutpostLevel($Image,$threshold)
    })
    $Review.thresholds = @(165,205)
    $Review.levels = $levels
    if (-not $levels[0] -or $levels[0] -ne $levels[1]) { $Review.reason = 'unknown-level'; return }
    $row = $script:NikkeOutpostTable.levels.([string]$levels[0])
    if ($row.cnVerifiedFull -isnot [bool] -or -not $row.cnVerifiedFull) { $Review.reason = 'unverified-level'; return }

    $fields = $script:NikkeRateFields
    foreach ($field in $fields) {
        if (-not $Rates[$field.Key]) {
            $Review.reason = 'missing-number'
            throw '前哨基地产出不完整。'
        }
    }
    $different = @($fields | Where-Object { $Rates[$_.Key] -ne $row.full.($_.Key) })
    if (-not $different.Count) { $Review.reason = 'matched'; return }
    if (-not ($fields | Where-Object { $Rates[$_.Key] -ne $row.base.($_.Key) })) {
        $Review.reason = 'base-rates'
        return
    }
    $Review.conflicts = @($different.Key)
    # If every rate is below full and within its base-to-full range, we have
    # no evidence of a full bonus. Keep the initial values only if the labels
    # independently repeat all three. Never use a full rate for this case.
    $partial = $different.Count -eq 3 -and -not ($fields | Where-Object {
        $Rates[$_.Key] -lt $row.base.($_.Key) -or $Rates[$_.Key] -ge $row.full.($_.Key)
    })
    if ($different.Count -ne 1 -and -not $partial) {
        $Review.reason = 'multiple-conflicts'
        throw "防御等级 $($levels[0]) 与多项产出不符，无法确认加成或画面。"
    }

    # No result from another frame (or from the table) can be a vote.
    $Review.labels = [ordered]@{}
    $changed = if (-not $partial) { $different[0].Key }
    $candidate = $null
    $valid = $true
    foreach ($field in $fields) {
        $key = $field.Key
        $number = if ($partial) { $Rates[$key] } else { $row.full.$key }
        $expected = "$number/$($script:NikkeOutpostTable.units.$key)"
        $counts = 0
        # Too low fills a 0 into an 8. Too high breaks the left stroke of a 0.
        $Review.labels[$key] = @(foreach ($strength in $script:NikkeLabelStrengths) {
            $label = Read-NikkeRateLabel $Image $field $strength
            [ordered]@{ threshold=$strength; label=$(if ($label) { $label }) }
            if (-not $label) { continue }
            if ($label -cne $expected) { $valid = $false; continue }
            $counts++
            if ($key -ceq $changed) { $candidate = [long]$label.Split('/')[0] }
        })
        if ($counts -lt 1 -or (($partial -or $key -ceq $changed) -and $counts -lt 2)) { $valid = $false }
    }
    if ($partial -and $valid) { $Review.reason = 'non-full-labels'; return }
    if (-not $valid -or $null -eq $candidate) {
        $Review.reason = 'inconsistent-labels'
        throw "防御等级 $($levels[0]) 的产出与同帧数字及单位无法交叉确认。"
    }
    $Review.reason = 'confirmed-by-labels'
    $Review.original = $Rates[$changed]
    $Review.corrected = $candidate
    $Rates[$changed] = $candidate
}
