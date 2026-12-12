function Start-NikkeCaptureClock {
    if ($script:NikkeCapturePause) { return $script:NikkeCapturePause.StartClock() }
    return [Diagnostics.Stopwatch]::StartNew()
}

function Test-NikkeFrameGeometry {
    param($First, $Second)
    return ($First.Window -eq $Second.Window -and $First.Client -eq $Second.Client -and
        $First.Viewport -eq $Second.Viewport)
}

function Test-NikkeResumeFrame {
    param($Page, $Frame)
    if (-not (Test-NikkeFrameGeometry $Frame $Page.Frame)) { return $false }
    $current = Get-NikkePage $Frame.Image $Page.Page
    if (-not $current -or $current.Part -cne $Page.Part -or $current.CloseY -ne $Page.CloseY -or
        $current.Tab -cne $Page.Tab -or $current.SearchOpen -ne $Page.SearchOpen) { return $false }
    if ($Page.Signature -and -not [NikkeCollector.Raster]::SameRoleShape($Page.Signature,$current.Signature)) {
        return $false
    }

    $areas = @(switch ($Page.Page) {
        'Search' { ,@(994,393,440,50); ,@(110,520,2350,650) }
        { $_ -in 'List','PlainList' } { ,@(970,256,442,57); ,@(110,510,2350,660) }
        { $_ -in 'Inventory','Consumables','Materials' } { ,@(124,325,2280,868) }
        'InventoryDetail' { ,@(1028,($Page.CloseY + 224),504,88); ,@(1263,($Page.CloseY + 83),68,29) }
        'Gear' { ,@(950,($Page.CloseY + 36),655,540) }
        'Collection' { ,@(930,880,480,190) }
    })
    foreach ($area in $areas) {
        $region = [Drawing.Rectangle]::new($area[0],$area[1],$area[2],$area[3])
        if (-not [NikkeCollector.Raster]::SameVisibleContent($Page.Frame.Image,$Frame.Image,$region)) { return $false }
    }
    return $true
}

function Wait-NikkeCaptureResume {
    param([IntPtr]$Window, [Threading.CancellationToken]$Cancellation, [scriptblock]$ValidateFrame)
    $pause = $script:NikkeCapturePause
    if (-not $pause) { return }
    if (-not $pause.ForegroundLossProcess -and [NikkeCollector.Desktop]::ForegroundGame() -ne $Window) {
        $pause.PauseForForeground([NikkeCollector.Desktop]::ForegroundProcessName())
    }
    if ($pause.State -in 'Running','PauseRequested') { return }
    $reportedLoss = $false
    while ($true) {
        Assert-NikkeRunning $Cancellation
        if (-not $reportedLoss -and $pause.ForegroundLossProcess) {
            $reportedLoss = $true
            Write-Information -Tags 'NikkeDiagnostic' -MessageData (
                "NIKKE 已失去前台，采集已暂停。当前前台进程「$($pause.ForegroundLossProcess)」。"
            ) -InformationAction Continue
        }
        if ($pause.State -eq 'Resuming') {
            $frame = $null
            $confirmed = $false
            try {
                if ([NikkeCollector.Desktop]::ForegroundGame() -eq $Window) {
                    $frame = [NikkeCollector.Desktop]::Capture($Window)
                    $confirmed = (& $ValidateFrame $frame) -and [NikkeCollector.Desktop]::ForegroundGame() -eq $Window
                }
            }
            catch {
                $cause = $_.Exception.GetBaseException()
                if ($cause -isnot [InvalidOperationException] -and $cause -isnot [ComponentModel.Win32Exception]) { throw }
                if ($cause.Data['NikkeForegroundProcess']) {
                    $pause.PauseForForeground($cause.Data['NikkeForegroundProcess'])
                }
            }
            finally {
                $pause.FinishResume($confirmed)
                if ($frame -and -not $confirmed) { $frame.Dispose() }
            }
            if ($confirmed) { return $frame }
        }
        [void]$Cancellation.WaitHandle.WaitOne(50)
    }
}

function Get-NikkeCaptureFrame {
    param([IntPtr]$Window, [Threading.CancellationToken]$Cancellation, [scriptblock]$ValidateFrame)
    while ($true) {
        Assert-NikkeRunning $Cancellation
        $fresh = Wait-NikkeCaptureResume $Window $Cancellation $ValidateFrame
        if ($fresh) { return $fresh }
        try { return [NikkeCollector.Desktop]::Capture($Window) }
        catch {
            $process = $_.Exception.GetBaseException().Data['NikkeForegroundProcess']
            if (-not $script:NikkeCapturePause -or -not $process) { throw }
            $script:NikkeCapturePause.PauseForForeground($process)
        }
    }
}

function Wait-NikkePausedFrame {
    param($Page, [Threading.CancellationToken]$Cancellation)
    if (-not $script:NikkeCapturePause) { return }
    [void]$script:NikkeCapturePause.BeginPause()
    Wait-NikkeCaptureResume $Page.Frame.Window $Cancellation {
        param($frame)
        Test-NikkeResumeFrame $Page $frame
    }
}

function Invoke-NikkeInput {
    param($Page, [Threading.CancellationToken]$Cancellation, [scriptblock]$InputAction)
    while ($true) {
        Assert-NikkeRunning $Cancellation
        $fresh = Wait-NikkePausedFrame $Page $Cancellation
        try {
            Assert-NikkeRunning $Cancellation
            $frame = if ($fresh) { $fresh } else { $Page.Frame }
            return & $InputAction $frame
        }
        catch {
            # Native routines tag foreground loss before sending the click, scroll or keystroke.
            $process = $_.Exception.GetBaseException().Data['NikkeForegroundProcess']
            if (-not $script:NikkeCapturePause -or -not $process) { throw }
            $script:NikkeCapturePause.PauseForForeground($process)
        }
        finally { if ($fresh) { $fresh.Dispose() } }
    }
}
