[CmdletBinding()]
param([string]$Project)

$ErrorActionPreference = 'Stop'
if (-not $Project) { $Project = Split-Path (Split-Path $PSScriptRoot) }
Add-Type -AssemblyName PresentationFramework
$src = Join-Path $Project 'src'
. (Join-Path $src 'CatalogPicker.ps1')
. (Join-Path $src 'CollectorUpdates.ps1')
$version = [version]'0.5.5'
$work = Join-Path $PSScriptRoot ('frames\mandatory-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
$ProgramDirectory = $work
$updatesScript = Join-Path $work 'fixture.ps1'
$entry = [Management.Automation.Language.Parser]::ParseFile((Join-Path $Project 'NikkeCollector.ps1'),[ref]$null,[ref]$null)
foreach ($fn in $entry.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] }) {
    . ([scriptblock]::Create($fn.Extent.Text))
}
$raw = $entry.Extent.Text
$bindings = [scriptblock]::Create($raw.Substring($raw.IndexOf('$ui = @{}'), $raw.IndexOf('$script:noticeHandle =') - $raw.IndexOf('$ui = @{}')))
$start = $raw.IndexOf('$updateTimer = [Windows.Threading.DispatcherTimer]::new()')
$events = [scriptblock]::Create($raw.Substring($start, $raw.IndexOf('$dialog.Add_Closed(') - $start))
$tick = $entry.Find({
    param($node)
    $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and $node.Member.Value -eq 'Add_Tick' -and
        $node.Expression.VariablePath.UserPath -eq 'updateTimer'
}, $true).Arguments[0].ScriptBlock.GetScriptBlock()

# 保留实际异步工作线程、定时器和窗口事件，仅替代网络及安装器进程。
[IO.File]::WriteAllText($updatesScript, @'
function Find-NikkeCollectorRelease {
    switch ([IO.File]::ReadAllText((Join-Path $Directory 'mode.txt'))) {
        'offline' { throw '模拟检查失败' }
        'current' { return }
        default { [pscustomobject]@{ Version=[version]'0.5.6'; Source='Gitee' } }
    }
}
function New-NikkeUpdateStage {
    param($Release,$Directory,$Cancellation,$OnProgress)
    if ($Release.Version -ne [version]'0.5.6') { throw '更新目标发生变化' }
    & $OnProgress ([pscustomobject]@{ IsDownload=$true; Received=16MB; Total=25MB })
    if ([IO.File]::ReadAllText((Join-Path $Directory 'mode.txt')) -eq 'failure') { throw '模拟下载失败' }
    [pscustomobject]@{ Payload='fixture' }
}
'@, [Text.UTF8Encoding]::new($true))
function Request-NikkeActivityScroll {}
function Invoke-NikkeReleaseInstaller {
    param($Staged)
    if ($Staged.Payload -cne 'fixture') { throw '更新包丢失' }
    $fakeProcess = [pscustomobject]@{ HasExited = $false }
    $fakeProcess | Add-Member ScriptMethod Dispose {}
    @{ Process=$fakeProcess; Ready=[Threading.ManualResetEvent]::new($false); Clock=[Diagnostics.Stopwatch]::StartNew() }
}
function Set-TestMode([string]$Mode) { [IO.File]::WriteAllText((Join-Path $work 'mode.txt'),$Mode) }
function Complete-TestOperation {
    if (-not $script:updatePending -or -not $script:updatePending.AsyncWaitHandle.WaitOne(10000)) { throw '异步更新未完成。' }
    & $tick
}
function Click-TestButton($Button) {
    $Button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent,$Button))
}
foreach ($manual in $false,$true) {
    $dialog = Read-NikkeWindow (Join-Path $src 'NikkeCollector.xaml')
    $logView = Read-NikkeWindow (Join-Path $src 'NikkeCaptureLog.xaml')
    $notice = Read-NikkeWindow (Join-Path $src 'NikkeCaptureNotice.xaml')
    $updatePanel = New-NikkeUpdatePanel $src
    . $bindings
    $ui.UpdateOverlay.Child = $updatePanel.View
    $script:updateOperation = 'Startup'
    $script:availableRelease = $script:updatePending = $script:installerHandoff = $null
    $script:closeRequested = $script:allowUpdateExit = $script:closed = $false
    $script:updateLines = [Collections.Generic.List[object]]::new()
    . $events
    $dialog.Add_Closed({ $script:closed = $true })
    Update-NikkeControls
    if ($ui.StartButton.IsEnabled) { throw '首次渲染前可开始采集。' }
    foreach ($mode in 'current','offline','failure') {
        Set-TestMode $mode
        if ($manual) { Click-TestButton $ui.UpdateButton } else { Start-NikkeReleaseTask Check }
        if ($ui.StartButton.IsEnabled -or $ui.EmptySelection.IsEnabled) { throw '检查时允许开始采集或选人。' }
        Complete-TestOperation
        if ($mode -ne 'failure' -and (-not $ui.StartButton.IsEnabled -or $ui.UpdateOverlay.Visibility -ne 'Collapsed')) {
            throw "未确认新版时错误锁死操作 $mode"
        }
    }
    if ($script:updateOperation -ne 'Install' -or $ui.MainViewport.IsEnabled -or
        $ui.UpdateOverlay.Visibility -ne 'Visible' -or $updatePanel.Versions.Text -cne 'v0.5.5   →   v0.5.6') {
        throw '发现新版后未自动开始更新并锁定窗口。'
    }
    $dialog.Close()
    Start-NikkeCapture
    Open-NikkeRosterPicker
    if ($script:closed -or $script:closeRequested -or $script:updateCancellation.IsCancellationRequested -or $script:capturePending) {
        throw '升级中允许操作或取消。'
    }
    Complete-TestOperation
    if ($script:updateOperation -ne 'Failed' -or $updatePanel.Failure.Visibility -ne 'Visible' -or
        $updatePanel.Reason.Text -notlike '*模拟下载失败*' -or $ui.MainViewport.IsEnabled) { throw '下载失败未锁定重试界面。' }
    $dialog.Close()
    Click-TestButton $ui.UpdateButton
    if ($script:closed -or $script:updatePending) { throw '下载失败后允许跳过。' }
    Set-TestMode 'install'
    Click-TestButton $updatePanel.Retry
    if ($script:updateOperation -ne 'Install' -or $updatePanel.Failure.Visibility -ne 'Collapsed') { throw '重试未启动。' }
    Complete-TestOperation
    if ($script:updateOperation -ne 'Handoff' -or $ui.MainViewport.IsEnabled -or $script:closed) { throw '安装器就绪前窗口被释放。' }
    & $tick
    if ($script:closed) { throw '安装器未就绪却已退出。' }
    if ($manual) {
        $script:installerHandoff.Process.HasExited = $true
        & $tick
        if ($script:updateOperation -ne 'Failed' -or $ui.MainViewport.IsEnabled) { throw '安装器启动失败后允许跳过。' }
        Click-TestButton $updatePanel.Quit
    } else {
        [void]$script:installerHandoff.Ready.Set()
        & $tick
    }
    if (-not $script:closed) { throw '安装器接管或明确退出后仍未关闭。' }
    $notice.Close()
}
$view = New-NikkeUpdatePanel $src '0.5.5' '0.5.6'
Set-NikkeUpdateProgress $view '下载更新包' -Download (New-NikkeDownloadStatus 16MB 25MB)
if ($view.Transfer.Value -ne 64 -or $view.Percent.Text -cne '64%' -or $view.Amount.Text -notlike '*MB / *MB') { throw '下载进度不符。' }
Set-NikkeUpdateProgress $view '下载更新包' -Download (New-NikkeDownloadStatus 4MB 0)
if (-not $view.Transfer.IsIndeterminate -or $view.Percent.Text -or $view.Amount.Text -notlike '*MB') { throw '未知长度显示虚假进度。' }
Set-NikkeUpdateProgress $view '正在校验'
if ($view.Amount.Text -or $view.Percent.Text -or -not $view.Transfer.IsIndeterminate) { throw '阶段切换遗留进度。' }
Set-NikkeUpdateProgress $view '正在安装更新' -Completed 3 -Total 5
if ($view.Transfer.Value -ne 60 -or $view.Transfer.IsIndeterminate) { throw '安装进度不符。' }
'自动与手动检查、无新版、检查失败、强制更新、锁定与关窗、失败重试和退出、安装器交接与各阶段进度均通过。'
