[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Payload,
    [Parameter(Mandatory)][string]$Target,
    [Parameter(Mandatory)][int]$ParentProcess,
    [version]$PreviousVersion,
    [ValidatePattern('^Local\\NikkeCollector\.Update\.[0-9a-f]{32}$')][string]$ReadyEvent
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'CollectorUpdates.ps1')
$targetPath = [IO.Path]::GetFullPath($Target)
$payloadPath = [IO.Path]::GetFullPath($Payload)
$stage = Split-Path -Parent $payloadPath
$backup = Join-Path $stage 'backup'
$executable = Join-Path $targetPath 'NikkeCollector.exe'
$installWindow = $null
$panel = $null
$script:startupConfirmed = $false
$script:cleanupPlan = $null

function Update-NikkeInstallerWindow {
    if ($installWindow) {
        $installWindow.Dispatcher.Invoke([Action]{}, [Windows.Threading.DispatcherPriority]::Background)
    }
}

function Start-NikkeInstalledProgram {
    $env:NIKKE_COLLECTOR_UPDATED_FROM = if ($PreviousVersion) { $PreviousVersion.ToString() } else { $null }
    $env:NIKKE_COLLECTOR_UPDATED_TO = [Diagnostics.FileVersionInfo]::GetVersionInfo($executable).ProductVersion
    if (-not $installWindow) {
        # 兼容尚未传递安装器就绪信号的旧版更新入口。
        Start-Process -FilePath $executable -WorkingDirectory $targetPath -WindowStyle Normal
        return
    }
    Set-NikkeUpdateProgress $panel '正在重启采集器'
    Update-NikkeInstallerWindow
    $eventName = 'Local\NikkeCollector.Started.' + [Guid]::NewGuid().ToString('N')
    $started = [Threading.EventWaitHandle]::new($false,'ManualReset',$eventName)
    $program = $null
    try {
        $env:NIKKE_COLLECTOR_STARTED_EVENT = $eventName
        $program = Start-Process -FilePath $executable -WorkingDirectory $targetPath -WindowStyle Normal -PassThru
        $clock = [Diagnostics.Stopwatch]::StartNew()
        while (-not $started.WaitOne(60)) {
            if ($program.HasExited) { throw '新版采集器未能启动。' }
            if ($clock.Elapsed.TotalSeconds -ge 60) {
                # 已经启动的进程可能仍在加载，不能覆盖它正在使用的文件。
                $script:programRunning = $true
                throw '新版已安装，启动确认超时。请检查采集器窗口。'
            }
            Update-NikkeInstallerWindow
        }
        $script:startupConfirmed = $true
    }
    finally {
        $env:NIKKE_COLLECTOR_STARTED_EVENT = $null
        $started.Dispose()
        if ($program) { $program.Dispose() }
    }
}

function Invoke-NikkeFileInstall {
    $movedOld = [Collections.Generic.List[string]]::new()
    $movedNew = [Collections.Generic.List[string]]::new()
    try {
        [void][IO.Directory]::CreateDirectory($backup)
        [void][IO.Directory]::CreateDirectory($targetPath)
        foreach ($name in $script:NikkeInstallEntries) {
            if ($panel) {
                Set-NikkeUpdateProgress $panel '正在安装更新' -Completed $movedNew.Count -Total $script:NikkeInstallEntries.Count
                Update-NikkeInstallerWindow
            }
            $path = Join-Path $targetPath $name
            if (Test-Path -LiteralPath $path) {
                $item = Get-Item -LiteralPath $path -Force
                if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "程序文件 $name 是重解析点。" }
                Move-Item -LiteralPath $path -Destination (Join-Path $backup $name)
                $movedOld.Add($name)
            }
            Move-Item -LiteralPath (Join-Path $payloadPath $name) -Destination $path
            $movedNew.Add($name)
        }
        $script:cleanupPlan = $null
        if ($ReadyEvent -and $PSScriptRoot -ieq (Join-Path $stage 'installer\src')) {
            try {
                $files = Get-NikkeInstalledStage $stage $targetPath $newVersion $movedOld.ToArray()
                if ($files) {
                    $script:cleanupPlan = @{ Stage=$stage; Target=$targetPath; Version=$newVersion
                        Moved=$movedOld.ToArray(); Files=$files }
                }
            }
            catch { Write-Verbose "暂存文件无法核实，保留原目录。$_" }
        }
        Start-NikkeInstalledProgram
    }
    catch {
        if ($script:programRunning) { throw }
        $message = $_.Exception.Message
        try {
            foreach ($name in $movedNew) {
                Move-Item -LiteralPath (Join-Path $targetPath $name) -Destination (Join-Path $payloadPath $name)
            }
            foreach ($name in $movedOld) {
                Move-Item -LiteralPath (Join-Path $backup $name) -Destination (Join-Path $targetPath $name)
            }
        }
        catch {
            $script:rollbackFailed = $true
            throw "$message 无法恢复上一版本。备份目录为 $backup"
        }
        throw $message
    }
}

function Wait-NikkeInstallRetry {
    param([string]$Message)
    $unsafe = $script:rollbackFailed -or $script:programRunning
    Set-NikkeUpdateFailure $panel $Message -DisableRetry:$unsafe
    $script:retryInstall = $false
    $script:choice = [Windows.Threading.DispatcherFrame]::new()
    [Windows.Threading.Dispatcher]::PushFrame($script:choice)
    return $script:retryInstall -and -not $unsafe
}

try {
    if ((Split-Path -Leaf $payloadPath) -cne 'package' -or
        (Split-Path -Leaf $stage) -cnotmatch '^\.nikke-update-[a-f0-9]{32}$' -or
        (Split-Path -Parent $stage) -ine (Split-Path -Parent $targetPath) -or
        (Test-Path -LiteralPath (Join-Path $targetPath '.git'))) {
        throw '更新暂存目录与程序位置不匹配。'
    }
    foreach ($directory in @($stage,$payloadPath,$targetPath,$backup)) {
        if (Test-Path -LiteralPath $directory) {
            $item = Get-Item -LiteralPath $directory -Force
            if (-not $item.PSIsContainer -or $item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "更新目录无效或指向其他位置。$directory"
            }
        }
    }
    $previous = Get-Process -Id $ParentProcess -ErrorAction SilentlyContinue
    if (-not $PreviousVersion -and $previous -and $previous.ProcessName -eq 'NikkeCollector') {
        try { [void][version]::TryParse($previous.MainModule.FileVersionInfo.ProductVersion, [ref]$PreviousVersion) }
        catch { }
    }
    if (-not $PreviousVersion -and [IO.File]::Exists($executable)) {
        [void][version]::TryParse([Diagnostics.FileVersionInfo]::GetVersionInfo($executable).ProductVersion, [ref]$PreviousVersion)
    }

    if ($ReadyEvent) {
        Add-Type -AssemblyName PresentationFramework
        $newVersion = [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $payloadPath 'NikkeCollector.exe')).ProductVersion
        $panel = New-NikkeUpdatePanel (Join-Path $payloadPath 'src') $PreviousVersion $newVersion
        $installWindow = [Windows.Window]::new()
        $installWindow.Title = 'NIKKE 采集器更新'
        $installWindow.WindowStyle = 'None'
        $installWindow.ResizeMode = 'NoResize'
        $installWindow.AllowsTransparency = $true
        $installWindow.Background = [Windows.Media.Brushes]::Transparent
        $installWindow.WindowStartupLocation = 'CenterScreen'
        $installWindow.SizeToContent = 'WidthAndHeight'
        $panel.View.Margin = [Windows.Thickness]::new(24)
        $installWindow.Content = $panel.View
        $installWindow.Add_Closing({ param($sender,$eventArgs) $eventArgs.Cancel = -not $script:finishInstaller })
        $panel.Retry.Add_Click({ $script:retryInstall = $true; $script:choice.Continue = $false })
        $panel.Quit.Add_Click({ $script:choice.Continue = $false })
        Set-NikkeUpdateProgress $panel '正在准备安装'
        $installWindow.Show()
        Update-NikkeInstallerWindow
        $ready = [Threading.EventWaitHandle]::OpenExisting($ReadyEvent)
        try { [void]$ready.Set() } finally { $ready.Dispose() }
    }
    do {
        try {
            if ($previous -and $previous.ProcessName -eq 'NikkeCollector') {
                $clock = [Diagnostics.Stopwatch]::StartNew()
                while (-not $previous.WaitForExit(60)) {
                    if ($clock.Elapsed.TotalSeconds -ge 30) { throw '等待采集器退出超时。' }
                    Update-NikkeInstallerWindow
                }
            }
            Invoke-NikkeFileInstall
            break
        }
        catch {
            if (-not $installWindow) { throw }
            if (-not (Wait-NikkeInstallRetry $_.Exception.Message)) { break }
        }
    } while ($true)
}
catch {
    if ($ReadyEvent) { throw }
    $message = $_.Exception.Message
    Add-Type -AssemblyName System.Windows.Forms
    [void][Windows.Forms.MessageBox]::Show($message, 'NIKKE 采集器更新失败', 'OK', 'Error')
    exit 1
}
finally {
    if ($installWindow) {
        $script:finishInstaller = $true
        $installWindow.Close()
    }
    if ($previous) { $previous.Dispose() }
}

# Cleanup is outside the rollback boundary. Never undo an acknowledged
# installation if another process has locked or changed its temporary files.
if ($script:startupConfirmed -and -not $script:rollbackFailed -and -not $script:programRunning) {
    try { Remove-NikkeInstalledStage $script:cleanupPlan $script:startupConfirmed }
    catch { Write-Verbose "保留未能清理的暂存文件。$_" }
}
