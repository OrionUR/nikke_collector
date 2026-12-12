$script:NikkeSearchHint = '搜索妮姬的名字'
$script:NikkeSearchInputRegion = [Drawing.Rectangle]::new(974,381,590,74)
$script:NikkeSearchPreferPaste = $false

function Test-NikkeSearchInputDistorted {
    param([string]$Observed,[string]$Expected)
    $compact = $Observed -replace '\s+',''
    # Windows OCR can read a row of question marks as repeated digits.
    return $compact -cmatch '^[?？]+$' -or
        ($Expected -match '[\u3400-\u9FFF]' -and $compact -cmatch '^(?<glyph>[A-Za-z0-9])\k<glyph>+$')
}

function Test-NikkeSearchReading {
    param($Reading, [string]$Expected, [int]$Left, [int]$Right, [int]$Scale)
    if ((Get-NikkeNameKey $Reading.Text) -cne $Expected) { return $false }

    # An OCR result may omit a leading or trailing glyph and still spell another name.
    $leftEdge = $Left * $Scale
    $rightEdge = $Right * $Scale
    $readLeft = $rightEdge
    $readRight = $leftEdge
    foreach ($line in $Reading.Lines) {
        foreach ($word in $line.Words) {
            $box = $word.BoundingRect
            $end = $box.X + $box.Width
            if ($end -gt ($leftEdge + $Scale) -and $box.X -lt ($rightEdge - $Scale)) {
                $readLeft = [Math]::Min($readLeft, $box.X)
                $readRight = [Math]::Max($readRight, $end)
            }
        }
    }
    return $readRight -gt $readLeft -and
        $readLeft -le ($leftEdge + 7 * $Scale) -and $readRight -ge ($rightEdge - 7 * $Scale)
}

function Test-NikkeSearchText {
    param([System.Drawing.Bitmap]$Image, [string]$Text, [ref]$Observed)
    $key = Get-NikkeNameKey $Text
    $query = [NikkeCollector.Raster]::GetSearchTextBounds($Image)
    if ($query.IsEmpty) { return $false }
    $area = @(994,393,440,50)
    $left = $query.Left - $area[0]
    $right = $query.Right - $area[0]
    foreach ($scale in 2,1,3) {
        $reading = Read-NikkeOcr $Image $area $scale
        if (Test-NikkeSearchReading $reading $key $left $right $scale) { return $true }
        if ($Observed -and $reading.Text -and (-not $Observed.Value -or (Test-NikkeSearchInputDistorted $reading.Text $Text))) {
            $Observed.Value = $reading.Text.Trim()
        }
    }
    if (Test-NikkeSearchReading (Read-NikkeOcr $Image $area 2 SoftDark) $key $left $right 2) { return $true }

    $padding = 8
    $area = @(($query.Left - $padding),395,($query.Width + 2 * $padding),49)
    $reading = Read-NikkeOcr $Image $area 2 SoftDark
    if (Test-NikkeSearchReading $reading $key $padding ($query.Width + $padding) 2) { return $true }
    if ($Observed -and -not $Observed.Value) { $Observed.Value = ([string]$reading.Text).Trim() }

    # Add context around the full visible query so OCR can read even isolated or mixed-script names.
    $latin = $key -match '^[A-Z0-9]+$'
    $label = [Drawing.Rectangle]::Empty
    $line = [NikkeCollector.Raster]::AddSearchTextContext($Image, $query, $latin, [ref]$label)
    try {
        $area = @(0,0,$line.Width,$line.Height)
        $expected = if ($latin) { 'CODE' + $key + 'END' } else { '角色' + $key + '资料' }
        foreach ($ink in 'Dark','SoftDark','Original') {
            foreach ($scale in 2,3) {
                $reading = Read-NikkeOcr $line $area $scale $ink
                if (Test-NikkeSearchReading $reading $expected $label.Left $label.Right $scale) { return $true }
            }
        }
        return $false
    }
    finally { $line.Dispose() }
}

function Wait-NikkeSearchText {
    param([IntPtr]$Window, [string]$Text, [Threading.CancellationToken]$Cancellation, [double]$Seconds, [string]$InputMode)
    $watch = Start-NikkeCaptureClock
    do {
        $search = Wait-NikkePage $Window 'Search' $Cancellation -Quick
        if ($search) {
            $matched = $false
            try {
                $actual = ''
                $matched = if ($InputMode) { Test-NikkeSearchText $search.Frame.Image $Text ([ref]$actual) }
                    else { Test-NikkeSearchText $search.Frame.Image $Text }
                if ($matched) { return $search }
                if ($InputMode -and $actual -and ($actual -replace '\s+','') -cne $script:NikkeSearchHint) {
                    $distorted = Test-NikkeSearchInputDistorted $actual $Text
                    if ($script:NikkeCaptureDiagnostics -and ($distorted -or -not $script:NikkeCaptureDiagnostics.FailureFrame)) {
                        Write-NikkeSearchInputEvidence $search.Frame "预期「$Text」。输入方式 $InputMode。搜索框 OCR「$actual」。"
                    }
                    if ($distorted) { return }
                }
            }
            finally { if (-not $matched) { $search.Frame.Dispose() } }
        }
        Start-Sleep -Milliseconds 140
    } while ($watch.Elapsed.TotalSeconds -lt $Seconds)
}

function Write-NikkeSearchInputEvidence {
    param($Frame,[string]$Detail)
    Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $Frame 'SearchInputMismatch' -Failure -CropOnly -Region $script:NikkeSearchInputRegion -Detail $Detail
}

function Save-NikkeSearchFailure {
    param([IntPtr]$Window, [string]$Page, [string]$InputFailure)
    if (-not $script:NikkeCaptureDiagnostics) { return }
    try { $frame = [NikkeCollector.Desktop]::Capture($Window) }
    catch { return }
    try {
        if ($InputFailure) { Write-NikkeSearchInputEvidence $frame $InputFailure }
        else { Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $frame $Page -Failure }
    }
    finally { $frame.Dispose() }
}

function Submit-NikkeSearch {
    param([IntPtr]$Window, [string]$Query, [Threading.CancellationToken]$Cancellation)
    $hint = $script:NikkeSearchHint
    $typed = $null
    $waitAfterClear = $false
    $useUnicode = $Query -cmatch '[^\x00-\x7F]'
    $pasteModes = if ($useUnicode) {
        $script:NikkeSearchPreferPaste,(-not $script:NikkeSearchPreferPaste),$script:NikkeSearchPreferPaste
    } else { $false,$false,$false }
    $attempted = [Collections.Generic.List[string]]::new()
    for ($attempt = 0; $attempt -lt $pasteModes.Count -and -not $typed; $attempt++) {
        $search = Wait-NikkePage $Window 'Search' $Cancellation
        try {
            if (Test-NikkeSearchText $search.Frame.Image $Query) {
                $typed = $search
                $search = $null
                break
            }
            if (-not (Test-NikkeSearchText $search.Frame.Image $hint)) {
                Invoke-NikkeInput $search $Cancellation {
                    param($frame)
                    [NikkeCollector.Desktop]::Click($frame, 1458, 418)
                }
                $waitAfterClear = $true
            }
        }
        finally { if ($search) { $search.Frame.Dispose() } }

        $empty = Wait-NikkeSearchText $Window $hint $Cancellation 4
        if (-not $empty) { continue }
        if ($waitAfterClear) {
            try {
                $settling = Start-NikkeCaptureClock
                while ($settling.ElapsedMilliseconds -lt 2000) {
                    Assert-NikkeRunning $Cancellation
                    $resumed = Wait-NikkePausedFrame $empty $Cancellation
                    if ($resumed) { $resumed.Dispose() }
                    if ($Cancellation.WaitHandle.WaitOne(50)) { break }
                }
                Assert-NikkeRunning $Cancellation
            }
            finally { $empty.Frame.Dispose() }
            $waitAfterClear = $false
            $empty = Wait-NikkeSearchText $Window $hint $Cancellation 4
            if (-not $empty) { continue }
        }
        $paste = $pasteModes[$attempt]
        $mode = if ($paste) { 'Unicode 剪贴板粘贴' } else { 'Unicode 模拟按键' }
        $attempted.Add($mode)
        Write-Information -Tags 'NikkeCaptureStep' -MessageData "用 $mode 输入「$Query」" -InformationAction Continue
        try {
            Invoke-NikkeInput $empty $Cancellation {
                param($frame)
                [NikkeCollector.Desktop]::Click($frame, 1210, 418)
            }
            Start-Sleep -Milliseconds 230
            $sent = Invoke-NikkeInput $empty $Cancellation {
                param($frame)
                if ($paste) { [NikkeCollector.Desktop]::TryPasteText($frame, $Query, $Cancellation) }
                else { [NikkeCollector.Desktop]::TypeText($frame, $Query); $true }
            }
        }
        finally { $empty.Frame.Dispose() }
        if (-not $sent) {
            $attempted[$attempted.Count - 1] += '（剪贴板不可用）'
            continue
        }
        # The placeholder can reappear before a roster reload accepts input.
        Write-Information -Tags 'NikkeCaptureStep' -MessageData "核对搜索框中的「$Query」（$mode）" -InformationAction Continue
        $typed = Wait-NikkeSearchText $Window $Query $Cancellation 1.8 -InputMode $mode
        if ($typed -and $useUnicode) { $script:NikkeSearchPreferPaste = $paste }
    }
    if (-not $typed) {
        $paths = if ($attempted.Count) { $attempted -join '、' } else { '未能确认空搜索框' }
        if (-not $script:NikkeCaptureDiagnostics.FailureFrame) {
            Save-NikkeSearchFailure $Window 'SearchInputTimeout' -InputFailure "预期「$Query」。输入步骤 $paths。搜索框文字未确认。"
        }
        throw [FormatException]::new("未能确认搜索框已输入「$Query」。输入步骤 $paths。")
    }
    $evidence = $script:NikkeCaptureDiagnostics.FailureFrame
    if ($evidence.Page -ceq 'SearchInputMismatch') {
        $script:NikkeCaptureDiagnostics.FailureFrame = $null
        $evidence.Image.Dispose()
    }
    try {
        Invoke-NikkeInput $typed $Cancellation {
            param($frame)
            [NikkeCollector.Desktop]::Click($frame, 1527, 418)
        }
        if ($script:NikkeCaptureDiagnostics) { Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $typed.Frame 'SearchQuery' }
    }
    finally { $typed.Frame.Dispose() }
    Start-Sleep -Milliseconds 750
}

function Find-NikkeSearchHits {
    param([IntPtr]$Window, [string]$Query, [Threading.CancellationToken]$Cancellation)
    try { Submit-NikkeSearch $Window $Query $Cancellation }
    catch {
        if (($Cancellation.IsCancellationRequested -or $_.Exception.GetBaseException() -is [OperationCanceledException]) -and
            $script:NikkeCaptureDiagnostics.FailureFrame.Page -ceq 'SearchInputMismatch') {
            Complete-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics '搜索输入未确认时停止采集。'
        }
        throw
    }
    $watch = Start-NikkeCaptureClock
    do {
        $result = Wait-NikkePage $Window 'Search' $Cancellation -Quick
        if ($result) {
            $accepted = $false
            try {
                if (Test-NikkeSearchText $result.Frame.Image $Query) {
                    $cards = @(for ($row = 0; $row -lt 2; $row++) {
                        for ($column = 0; $column -lt 12; $column++) {
                            $x = [int](198.2 * $column)
                            $y = 338 * $row
                            if ([NikkeCollector.Raster]::HasRosterCard($result.Frame.Image, (111 + $x), (522 + $y))) {
                                [pscustomobject]@{ X = 185 + $x; Y = 610 + $y }
                            }
                        }
                    })
                    if ($cards.Count -or (Test-NikkeText $result.Frame.Image @(1184,750,146,45) '暂无内容') -or
                        (Test-NikkeText $result.Frame.Image @(1167,825,227,33) '没有可查看的妮姬。')) {
                        $result | Add-Member -NotePropertyName Cards -NotePropertyValue $cards
                        $more = [NikkeCollector.Raster]::HasRosterCard($result.Frame.Image, 111, 1198)
                        $result | Add-Member -NotePropertyName MoreCards -NotePropertyValue $more
                        if ($script:NikkeCaptureDiagnostics) { Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $result.Frame 'SearchResult' }
                        $accepted = $true
                        return $result
                    }
                }
            }
            finally { if (-not $accepted) { $result.Frame.Dispose() } }
        }
        Start-Sleep -Milliseconds 150
    } while ($watch.Elapsed.TotalSeconds -lt 5)
    Save-NikkeSearchFailure $Window 'SearchResultTimeout'
    throw [FormatException]::new("搜索「$Query」后无法确认游戏中的结果列表。")
}

function Invoke-NikkeSelectedNavigation {
    param(
        [string[]]$Names,
        [Threading.CancellationToken]$Cancellation,
        [scriptblock]$OnRole,
        [scriptblock]$OnSkip,
        [scriptblock]$OnProgress
    )
    $list = Open-NikkeRoster $Cancellation $OnProgress
    $window = $list.Frame.Window
    try {
        foreach ($x in 996,1084,1172,1266,1340) {
            if (Test-NikkeListToggle $list.Frame.Image $x) {
                Invoke-NikkeInput $list $Cancellation {
                    param($frame)
                    [NikkeCollector.Desktop]::Click($frame, $x, 286)
                }
                Start-Sleep -Milliseconds 300
                $updated = Wait-NikkePage $window 'List' $Cancellation
                $list.Frame.Dispose()
                $list = $updated
                if (Test-NikkeListToggle $list.Frame.Image $x) { throw '无法清除妮姬列表的额外筛选。' }
            }
        }
        if (-not $list.SearchOpen) {
            $search = Move-NikkePage $list @(939,292) 'Search' $Cancellation
            $search.Frame.Dispose()
        }
    }
    finally { $list.Frame.Dispose() }

    for ($index = 0; $index -lt $Names.Count; $index++) {
        $name = $Names[$index]
        if ($script:NikkeCaptureDiagnostics) { Start-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics "妮姬「$name」" }
        & $OnProgress $index "正在搜索 $name"
        try { $result = Find-NikkeSearchHits $window $name $Cancellation }
        catch [FormatException] {
            & $OnSkip $name 'unconfirmed' $_.Exception.Message
            & $OnProgress ($index + 1) "已处理 $($index + 1) / $($Names.Count) 名"
            continue
        }
        catch {
            $cause = $_.Exception.GetBaseException()
            if (-not $Cancellation.IsCancellationRequested -and $cause -isnot [OperationCanceledException]) {
                & $OnSkip $name 'unconfirmed' $cause.Message
            }
            throw
        }
        $handled = $false
        try {
            $uncertain = $result.MoreCards
            $identityIssue = '搜索有结果，角色身份未能确认。'
            $candidateDetail = "已核对搜索文字。首屏候选 $($result.Cards.Count) 张。"
            if ($result.MoreCards) { $candidateDetail += '列表还有更多候选。' }
            for ($cardIndex = 0; $cardIndex -lt $result.Cards.Count; $cardIndex++) {
                $card = $result.Cards[$cardIndex]
                if ($cardIndex -gt 0) {
                    # Another card can only be used after the filtered list has settled again.
                    Start-Sleep -Milliseconds 450
                    $current = Wait-NikkePage $window 'Search' $Cancellation
                    try {
                        if (-not (Test-NikkeSearchText $current.Frame.Image $name)) {
                            $uncertain = $true
                            if ($script:NikkeCaptureDiagnostics) {
                                Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $current.Frame 'SearchQueryChanged' -Failure
                            }
                            $identityIssue = '重新确认搜索结果时，无法确认搜索框中的角色名称。'
                            break
                        }
                    }
                    finally { $current.Frame.Dispose() }
                }
                $detail = Move-NikkePage $result @($card.X,$card.Y) 'Equipment' $Cancellation
                $ownedFrames = [Collections.Generic.List[NikkeCollector.WindowFrame]]::new()
                $ownedFrames.Add($detail.Frame)
                try {
                    $observed = $null
                    try {
                        $query = if ($result.Cards.Count -eq 1 -and -not $result.MoreCards) { $name } else { '' }
                        if ($script:NikkeCaptureDiagnostics) {
                            $observed = Invoke-NikkeDiagnosticRead $script:NikkeCaptureDiagnostics '候选身份' $detail $script:NikkeNameDiagnosticRegion {
                                param($page)
                                Read-NikkeRoleName ([pscustomobject]@{ Detail = $page }) $Cancellation -VerifySelection -VerifiedQuery $query
                            }
                        }
                        else {
                            $observed = Read-NikkeRoleName ([pscustomobject]@{ Detail = $detail }) $Cancellation -VerifySelection -VerifiedQuery $query
                        }
                    }
                    catch [FormatException] {
                        $uncertain = $true
                        $identityIssue = $_.Exception.Message
                        if ($script:NikkeCaptureDiagnostics) {
                            $region = $_.Exception.Data['NikkeRoleIdentityRegion']
                            if (-not $region) { $region = $script:NikkeNameDiagnosticRegion }
                            Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $detail.Frame 'RoleIdentity' -Failure -Region $region -CropOnly -Detail $candidateDetail
                        }
                    }
                    if ($observed -and (Get-NikkeNameKey $observed) -ceq (Get-NikkeNameKey $name)) {
                        $identityEvidence = $script:NikkeCaptureDiagnostics.FailureFrame
                        if ($identityEvidence.Page -ceq 'RoleIdentity') {
                            $script:NikkeCaptureDiagnostics.FailureFrame = $null
                            $identityEvidence.Image.Dispose()
                        }
                        & $OnProgress $index "正在采集 $name"
                        $handled = $true
                        $detail = Invoke-NikkeRolePages $detail ($index + 1) $Cancellation $ownedFrames $OnRole -SelectedName $name -OnSkip $OnSkip
                    }
                    elseif ($observed) {
                        $uncertain = $true
                        $identityIssue = "搜索结果的姓名与目标不一致。预期「$name」，实际读到「$observed」。"
                        if ($script:NikkeCaptureDiagnostics) {
                            Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $detail.Frame 'RoleIdentity' -Failure -Region $script:NikkeNameDiagnosticRegion -CropOnly -Detail $candidateDetail
                        }
                    }
                    $returned = Move-NikkePage $detail @(102,1358) 'Search' $Cancellation
                    $returned.Frame.Dispose()
                }
                finally { foreach ($frame in $ownedFrames) { $frame.Dispose() } }
                if ($handled) { break }
            }
            if (-not $handled) {
                if ($uncertain) { & $OnSkip $name 'unconfirmed' $identityIssue }
                else { & $OnSkip $name 'not_in_roster' '已拥有列表中未找到该角色名称。' }
            }
        }
        catch {
            $cause = $_.Exception.GetBaseException()
            if (-not $handled -and -not $Cancellation.IsCancellationRequested -and $cause -isnot [OperationCanceledException]) {
                & $OnSkip $name 'unconfirmed' $cause.Message
            }
            throw
        }
        finally { $result.Frame.Dispose() }
        & $OnProgress ($index + 1) "已处理 $($index + 1) / $($Names.Count) 名"
    }

    if ($script:NikkeCaptureDiagnostics) { Start-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics '从妮姬列表返回大厅' }
    $search = Wait-NikkePage $window 'Search' $Cancellation
    try {
        $plainList = Move-NikkePage $search @(939,292) 'PlainList' $Cancellation
        try {
            $lobby = Move-NikkePage $plainList @(1280,1323) 'Lobby' $Cancellation
            $lobby.Frame.Dispose()
        }
        finally { $plainList.Frame.Dispose() }
    }
    finally { $search.Frame.Dispose() }
}
