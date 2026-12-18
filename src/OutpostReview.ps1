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
       Label=[Drawing.Rectangle]::new(1377,646,70,29); AdditionalStrengths=@(134,136,110) },
    @{ Key='battleData'; Ink='Blue'; Area=[Drawing.Rectangle]::new(1514,646,50,29)
       Label=[Drawing.Rectangle]::new(1514,646,74,29); AdditionalStrengths=@(90,117,118,110,116,113,115) },
    @{ Key='coreDust'; Ink='Red'; Area=[Drawing.Rectangle]::new(1514,709,53,29)
       Label=[Drawing.Rectangle]::new(1514,709,74,29); AdditionalStrengths=@(100,113,115) }
)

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
        $Review.labels[$key] = @(foreach ($strength in 107,109,110,112,113,115,116) {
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
