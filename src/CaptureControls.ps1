function Start-NikkeCaptureClock {
    if ($script:NikkeCapturePause) { return $script:NikkeCapturePause.StartClock() }
    return [Diagnostics.Stopwatch]::StartNew()
}

function Test-NikkeResumeFrame {
    param($Page, $Frame)
    if ($Frame.Window -ne $Page.Frame.Window -or $Frame.Client -ne $Page.Frame.Client) { return $false }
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
        'InventoryDetail' { ,@(1028,($Page.CloseY + 224),504,88) }
        'Gear' { ,@(950,($Page.CloseY + 36),655,540) }
        'Collection' { ,@(930,880,480,190) }
    })
    foreach ($area in $areas) {
        $region = [Drawing.Rectangle]::new($area[0],$area[1],$area[2],$area[3])
        if (-not [NikkeCollector.Raster]::SameVisibleContent($Page.Frame.Image,$Frame.Image,$region)) { return $false }
    }
    return $true
}

function Wait-NikkePausedFrame {
    param($Page, [Threading.CancellationToken]$Cancellation)
    $pause = $script:NikkeCapturePause
    if (-not $pause -or -not $pause.BeginPause()) { return }
    while ($true) {
        Assert-NikkeRunning $Cancellation
        if ($pause.State -eq 'Resuming') {
            $frame = $null
            $confirmed = $false
            try {
                if ([NikkeCollector.Desktop]::ForegroundGame() -eq $Page.Frame.Window) {
                    $frame = [NikkeCollector.Desktop]::Capture($Page.Frame.Window)
                    $confirmed = Test-NikkeResumeFrame $Page $frame
                    if ($confirmed) { return $frame }
                }
            }
            catch {
                $cause = $_.Exception.GetBaseException()
                if ($cause -isnot [InvalidOperationException] -and $cause -isnot [ComponentModel.Win32Exception]) { throw }
            }
            finally {
                $pause.FinishResume($confirmed)
                if ($frame -and -not $confirmed) { $frame.Dispose() }
            }
        }
        [void]$Cancellation.WaitHandle.WaitOne(50)
    }
}

function Invoke-NikkeInput {
    param($Page, [Threading.CancellationToken]$Cancellation, [scriptblock]$InputAction)
    Assert-NikkeRunning $Cancellation
    $fresh = Wait-NikkePausedFrame $Page $Cancellation
    try {
        Assert-NikkeRunning $Cancellation
        $frame = if ($fresh) { $fresh } else { $Page.Frame }
        & $InputAction $frame
    }
    finally { if ($fresh) { $fresh.Dispose() } }
}
