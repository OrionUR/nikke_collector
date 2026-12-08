[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Payload,
    [Parameter(Mandatory)][string]$Target,
    [Parameter(Mandatory)][int]$ParentProcess,
    [version]$PreviousVersion
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'CollectorUpdates.ps1')
$targetPath = [IO.Path]::GetFullPath($Target)
$payloadPath = [IO.Path]::GetFullPath($Payload)
$stage = Split-Path -Parent $payloadPath
$backup = Join-Path $stage 'backup'
$movedOld = [Collections.Generic.List[string]]::new()
$movedNew = [Collections.Generic.List[string]]::new()
try {
    if ((Split-Path -Leaf $payloadPath) -cne 'package' -or
        (Split-Path -Leaf $stage) -cnotmatch '^\.nikke-update-[a-f0-9]{32}$' -or
        (Split-Path -Parent $stage) -ine (Split-Path -Parent $targetPath) -or
        (Test-Path -LiteralPath (Join-Path $targetPath '.git'))) {
        throw '更新暂存目录与程序位置不匹配。'
    }
    foreach ($directory in @($stage,$payloadPath,$targetPath)) {
        if (Test-Path -LiteralPath $directory) {
            $item = Get-Item -LiteralPath $directory -Force
            if (-not $item.PSIsContainer -or $item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "更新目录无效或指向其他位置。$directory"
            }
        }
    }
    $previous = Get-Process -Id $ParentProcess -ErrorAction SilentlyContinue
    $executable = Join-Path $targetPath 'NikkeCollector.exe'
    if (-not $PreviousVersion -and $previous -and $previous.ProcessName -eq 'NikkeCollector') {
        try { [void][version]::TryParse($previous.MainModule.FileVersionInfo.ProductVersion, [ref]$PreviousVersion) }
        catch { }
    }
    if ($previous -and $previous.ProcessName -eq 'NikkeCollector' -and -not $previous.WaitForExit(30000)) {
        throw '等待采集器退出超时。'
    }
    if (-not $PreviousVersion -and [IO.File]::Exists($executable)) {
        [void][version]::TryParse([Diagnostics.FileVersionInfo]::GetVersionInfo($executable).ProductVersion, [ref]$PreviousVersion)
    }
    [void][IO.Directory]::CreateDirectory($backup)
    [void][IO.Directory]::CreateDirectory($targetPath)
    foreach ($name in $script:NikkeInstallEntries) {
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
    $env:NIKKE_COLLECTOR_UPDATED_FROM = if ($PreviousVersion) { $PreviousVersion.ToString() } else { $null }
    $env:NIKKE_COLLECTOR_UPDATED_TO = [Diagnostics.FileVersionInfo]::GetVersionInfo($executable).ProductVersion
    Start-Process -FilePath $executable -WorkingDirectory $targetPath -WindowStyle Normal
}
catch {
    $message = $_.Exception.Message
    try {
        foreach ($name in $movedNew) {
            Move-Item -LiteralPath (Join-Path $targetPath $name) -Destination (Join-Path $payloadPath $name)
        }
        foreach ($name in $movedOld) {
            Move-Item -LiteralPath (Join-Path $backup $name) -Destination (Join-Path $targetPath $name)
        }
    }
    catch { $message = "$message`n无法恢复上一版本。备份目录为 $backup" }
    Add-Type -AssemblyName System.Windows.Forms
    [void][Windows.Forms.MessageBox]::Show($message, 'NIKKE 采集器更新失败', 'OK', 'Error')
    exit 1
}
