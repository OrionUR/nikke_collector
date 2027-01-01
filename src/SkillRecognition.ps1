function Read-NikkeSkillCandidate {
    param([Drawing.Bitmap]$Image, [Drawing.Rectangle]$Rectangle, [int]$Index, [int]$Threshold, [bool]$Located)
    $minHeight = [Math]::Ceiling($Rectangle.Height * 0.7)
    $glyphs = @([NikkeCollector.Glyphs]::Segment($Image,$Rectangle,'White',$Threshold) |
        Where-Object { $_.Bounds.Height -ge $minHeight })
    $attempt = [ordered]@{ method='segments'; threshold=$Threshold; count=$glyphs.Count
        candidate=$null; primary=$false; single=$false }
    if ($null -ne $script:NikkeDiagnosticReads) {
        $attempt.boxes = @(foreach ($b in $glyphs.Bounds) { ,@($b.X,$b.Y,$b.Width,$b.Height) })
        $script:NikkeDiagnosticReads.Add($attempt)
    }
    if ($glyphs.Count -notin 1,2) { return $attempt }
    $first = $glyphs[0].Bounds
    $last = $glyphs[-1].Bounds
    # Located badges include a margin on both sides. A long stroke at
    # either edge can be the border or the clipped end of a digit.
    if ($Located -and ($first.Left -le $Rectangle.Left -or $last.Right -ge $Rectangle.Right)) {
        $attempt.clipped = $true
        return $attempt
    }
    # A lone 1 at the left edge of a 10 is not a centered level.
    if ([Math]::Abs(($first.Left+$last.Right-$Rectangle.Left-$Rectangle.Right)/2) -gt $Rectangle.Width*.18) {
        return $attempt
    }
    if ($glyphs.Count -eq 2) {
        if ($first.Width -ge $first.Height*.68 -or $last.Width -lt $last.Height*.68) { return $attempt }
        $overlap = [Math]::Min($first.Bottom,$last.Bottom) - [Math]::Max($first.Top,$last.Top)
        if ($last.Left - $first.Right -gt [Math]::Ceiling($Rectangle.Height*.4) -or
            $overlap -lt [Math]::Max($first.Height,$last.Height)*.75) { return $attempt }
    }

    $trusted = $true
    $text = ''
    foreach ($glyph in $glyphs) {
        $aspect = $glyph.Bounds.Width / $glyph.Bounds.Height
        if ($aspect -lt .23 -or $aspect -gt 1.45) { return $attempt }
        $stroke = [string][NikkeCollector.LevelVision]::LevelDigit($glyph)
        $template = $null
        try { $template = Read-NikkeGlyph $glyph $script:GlyphProfiles.skills }
        catch {
            $sample = $script:GlyphProfiles.skillLargeEight
            if ($Index -eq 3 -and $glyphs.Count -eq 1 -and $glyph.Bounds.Height -ge 19 -and $sample -and
                [NikkeCollector.Glyphs]::Distance($glyph,$sample.shape,$sample.aspect) -le .06) {
                $template = '8'
                if ($null -ne $script:NikkeDiagnosticReads) {
                    $script:NikkeDiagnosticReads.Add([ordered]@{ method='large-eight'; value='8' })
                }
            }
        }
        $attempt.strokes += $stroke
        if ($glyphs.Count -eq 1) {
            $attempt.single = ($aspect -ge .68 -or $stroke -eq '1') -and
                $glyph.Shape.Replace('0','').Length -in 28..145
        }
        # A normalized 9 may match an 8 template after resampling. Discard a
        # disputed mask instead of allowing it to outvote the lower-left stroke.
        if ($template -and $stroke -ne '?' -and $template -ne $stroke) {
            if ($glyphs.Count -eq 1) { return $attempt }
            # Both readings still describe a pair of digits. Require a second mask.
            $trusted = $false
        }
        if (-not $template) {
            if ($stroke -eq '?') { return $attempt }
            $trusted = $false
            $template = $stroke
        }
        if (($template -eq '1') -ne ($aspect -lt .68)) { return $attempt }
        $text += $template
    }
    if ($text -cmatch '^[0-9]{2}$') { $attempt.candidate = 10 }
    elseif ($text -cmatch '^[1-9]$') { $attempt.candidate = [int]$text }
    $attempt.primary = $trusted
    return $attempt
}

function Read-NikkeSkillLevel {
    param([Drawing.Bitmap]$Image, [Drawing.Rectangle]$Rectangle, [int]$Index, [switch]$Located)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $decision = [ordered]@{ method='skill-decision'; reason='insufficient'; value=$null }
    try {
        $votes = [Collections.Generic.List[int]]::new()
        $single = $false
        foreach ($threshold in 185,155,175,195,210) {
            $read = Read-NikkeSkillCandidate $Image $Rectangle $Index $threshold $Located.IsPresent
            if ($read.single) { $single = $true }
            if (-not $read.candidate) { continue }
            if ($threshold -eq 185 -and $read.primary) {
                $decision.reason = 'template'
                $decision.value = $read.candidate
                return $decision.value
            }
            $votes.Add($read.candidate)
        }
        $ocr = [Collections.Generic.List[int]]::new()
        # Windows OCR supplies text, not calibrated confidence. OCR alone can
        # never establish a second digit, or change a partial 10 into a 1.
        if ($single -and -not $votes.Contains(10)) {
            $area = @($Rectangle.X,$Rectangle.Y,$Rectangle.Width,$Rectangle.Height)
            foreach ($scale in 3,4,5) {
                $reading = Read-NikkeOcr $Image $area $scale
                $value = ConvertFrom-NikkeNumberText ($reading.Text.Trim())
                if ($value -cmatch '^[1-9]$') { $ocr.Add([int]$value) }
            }
        }
        $decision.glyphs = $votes.ToArray()
        $decision.ocr = $ocr.ToArray()
        $distinct = @(($decision.glyphs + $decision.ocr) | Sort-Object -Unique)
        if ($distinct.Count -gt 1) {
            $decision.reason = 'conflict'
            $errorRecord = [InvalidOperationException]::new("第 $Index 个技能读数冲突（$($distinct -join ' / ')）。")
            $errorRecord.Data['NikkeSkillConflict'] = $true
            throw $errorRecord
        }
        if ($votes.Count -ge 2 -or $ocr.Count -ge 2) {
            $decision.reason = if ($votes.Count -ge 2) { 'repeated-glyph' } else { 'repeated-ocr' }
            $decision.value = $distinct[0]
            return $decision.value
        }
        throw "无法确认第 $Index 个技能等级。"
    }
    finally {
        if ($null -ne $script:NikkeDiagnosticReads) {
            $decision.elapsedMs = [Math]::Round($timer.Elapsed.TotalMilliseconds,2)
            $script:NikkeDiagnosticReads.Add($decision)
        }
    }
}

function Read-NikkeSkills {
    param([Drawing.Bitmap]$Image, [int]$OffsetY, $Frame)
    $diagnostics = if ($Frame) { $script:NikkeCaptureDiagnostics }
    $page = [pscustomobject]@{ Frame=$Frame }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    [int[]]$thresholds = @()
    $areas = [NikkeCollector.LevelVision]::LocateSkills($Image,$OffsetY,[ref]$thresholds)
    $layout = [ordered]@{ method='skill-layout'; thresholds=$thresholds; offset=$OffsetY
        elapsedMs=[Math]::Round($timer.Elapsed.TotalMilliseconds,2) }
    if ($null -ne $script:NikkeDiagnosticReads) { $script:NikkeDiagnosticReads.Add($layout) }
    if ($diagnostics -and (-not $areas -or $thresholds.Count -gt 1 -or
        [Math]::Abs($areas[0].X-2228) -gt 1 -or [Math]::Abs($areas[0].Y-1085-$OffsetY) -gt 1)) {
        $region = [Drawing.Rectangle]::new(2080,(950+$OffsetY),450,345)
        $state = if ($areas) { 'observed' } else { 'error' }
        Write-NikkeDiagnosticObservation $diagnostics '技能区域复核' $state $layout $areas $Frame $region
    }
    if (-not $areas) { throw '无法确认三个技能图标与等级标记的位置。' }
    # Buffer all three values from this one complete layout.
    $levels = foreach ($i in 0..2) {
        $index = $i+1
        $rectangle = $areas[$i]
        if ($diagnostics) {
            Invoke-NikkeDiagnosticRead $diagnostics "技能 $index" $page $rectangle {
                param($observed)
                Read-NikkeSkillLevel $observed.Frame.Image $rectangle $index -Located
            }
        }
        else { Read-NikkeSkillLevel $Image $rectangle $index -Located }
    }
    return $levels
}
