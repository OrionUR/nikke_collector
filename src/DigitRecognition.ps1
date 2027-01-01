function Read-NikkeGlyph {
    param([NikkeCollector.Glyph]$Glyph, $Profiles)
    $best = $null
    $lowest = [double]::PositiveInfinity
    $second = [double]::PositiveInfinity
    foreach ($profile in $Profiles.PSObject.Properties) {
        $distance = [double]::PositiveInfinity
        foreach ($sample in $profile.Value) {
            $score = [NikkeCollector.Glyphs]::Distance($Glyph, $sample.shape, $sample.aspect)
            $distance = [Math]::Min($distance, $score)
        }
        if ($distance -lt $lowest) {
            $second = $lowest
            $lowest = $distance
            $best = $profile.Name
        }
        elseif ($distance -lt $second) { $second = $distance }
    }
    if ($null -ne $script:NikkeDiagnosticReads) {
        $script:NikkeDiagnosticReads.Add([ordered]@{
            method = 'glyph'; best = $best
            distance = $(if (-not [double]::IsInfinity($lowest)) { [Math]::Round($lowest,4) })
            nextDistance = $(if (-not [double]::IsInfinity($second)) { [Math]::Round($second,4) })
        })
    }
    if ($lowest -gt 0.23 -or $second - $lowest -lt 0.034) {
        throw ('数字字形不明确（最佳匹配 {0}，距离 {1:N3}，次佳距离 {2:N3}）。' -f $best,$lowest,$second)
    }
    return $best
}

# Call only on the numeric part of a field. Names, labels, units and Roman
# item identifiers must never go through digit substitutions.
function ConvertFrom-NikkeNumberText {
    param([string]$Text)
    if ($Text -cmatch '^[0-9.,]+$') { return $Text }
    if ($Text -cnotmatch '^[0-9.,oODdØ〇IiLl丨|ZzƷЗзASsGTBq]+$') { return $Text }
    $number = $Text -creplace '[oODdØ〇]','0' -creplace '[IiLl丨|]','1' -creplace '[Zz]','2'
    $number = $number -creplace '[ƷЗз]','3' -creplace 'A','4' -creplace '[Ss]','5'
    $number = $number -creplace 'G','6' -creplace 'T','7' -creplace 'B','8' -creplace 'q','9'
    if ($null -ne $script:NikkeDiagnosticReads -and $number -cne $Text) {
        $script:NikkeDiagnosticReads.Add([ordered]@{method='numeric-ocr'; raw=$Text; candidate=$number})
    }
    return $number
}

$script:NikkeTextMarks = & {
    $marks = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'text-marks.json') -Encoding UTF8 -Raw | ConvertFrom-Json
    foreach ($group in $marks.names,$marks.affix) {
        foreach ($item in $group.PSObject.Properties) { $item.Value = [Convert]::FromBase64String($item.Value) }
    }
    return $marks
}

# The masks and raw pixels are separate checks. An uncertain neighboring
# digit cannot vote on this position. A split or merged mask is unusable.
function Get-NikkeDigitEvidence {
    param([Drawing.Bitmap]$Image,[Drawing.Rectangle]$Area,[NikkeCollector.Glyph[]]$Digits,
          [int[]]$Strengths,$Profiles)
    $masks = @(foreach ($strength in $Strengths) {
        $set = [NikkeCollector.ResourceVision]::Digits($Image,$Area,'Gold',$strength,13)
        if ($set.Count -eq $Digits.Count) { ,$set }
    })
    $results = @(for ($i=0; $i -lt $Digits.Count; $i++) {
        $g = $Digits[$i]
        $ink = [string][NikkeCollector.ResourceVision]::RateStroke($Image,$g,'Gold')
        $votes = -join @(foreach ($set in $masks) {
            $other = $set[$i]
            if ([Math]::Abs($other.Bounds.Left-$g.Bounds.Left) -gt 2 -or
                [Math]::Abs($other.Bounds.Right-$g.Bounds.Right) -gt 2) { continue }
            [NikkeCollector.LevelVision]::LevelDigit($other)
        })
        $template = try { Read-NikkeGlyph $g $Profiles } catch { '?' }
        $confirmed = $null
        $hits = $votes.Length - $votes.Replace($ink,'').Length
        if ($ink -ne '?' -and $hits -ge 3 -and
            ($template -ceq $ink -or ($template -eq '?' -and $hits -eq 4))) {
            $confirmed = $ink
        }
        [ordered]@{index=$i; raw=$ink; masks=$votes; template=$template; confirmed=$confirmed}
    })
    return ,$results
}

# Native-scale text marks only, no surrounding account or item imagery.
$script:NikkeLabelProfiles = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'label-profiles.json') -Encoding UTF8 -Raw | ConvertFrom-Json
