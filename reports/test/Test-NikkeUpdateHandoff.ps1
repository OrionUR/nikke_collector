[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ArchivePath,
    [Parameter(Mandatory)][string]$PreviousArchivePath
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework,System.IO.Compression.FileSystem
$root = Join-Path $PSScriptRoot ('frames\handoff-' + [guid]::NewGuid().ToString('N'))
$testStage = Join-Path $root ('.nikke-update-' + [guid]::NewGuid().ToString('N'))
$testTarget = Join-Path $root 'installed'
$testPayload = Join-Path $testStage 'package'
foreach ($file in $ArchivePath,$PreviousArchivePath) {
    if ((Get-FileHash -LiteralPath $file).Hash -ine ((Get-Content -LiteralPath "$file.sha256" -Raw).Split(' ')[0])) { throw "测试包校验失败 $file" }
}
[IO.Compression.ZipFile]::ExtractToDirectory((Get-Item -LiteralPath $ArchivePath).FullName,$testPayload)
[IO.Compression.ZipFile]::ExtractToDirectory((Get-Item -LiteralPath $PreviousArchivePath).FullName,$testTarget)
$testExe = Join-Path $testTarget 'NikkeCollector.exe'
$oldHash = (Get-FileHash -LiteralPath $testExe).Hash
$oldVersion = [version](Get-Item -LiteralPath $testExe).VersionInfo.ProductVersion
$newExe = Join-Path $testPayload 'NikkeCollector.exe'
$newHash = (Get-FileHash -LiteralPath $newExe).Hash
$newVersion = [version](Get-Item -LiteralPath $newExe).VersionInfo.ProductVersion
[void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes($newExe))
$installer = [NikkeCollector.PackagedRuntime]::PrepareInstaller($testPayload,$testStage)
$testInstaller = Join-Path (Split-Path -Parent $installer) 'InstallTest.ps1'
# 测试窗口移至屏幕外。更新逻辑和交接信号均取自发布包。
$text = [IO.File]::ReadAllText($installer)
$position = '$installWindow.WindowStartupLocation = ''CenterScreen'''
if (-not $text.Contains($position)) { throw '找不到安装器窗口位置。' }
$text = $text.Replace($position,'$installWindow.Left = $installWindow.Top = -4000; $installWindow.ShowActivated = $false; $installWindow.ShowInTaskbar = $false')
[IO.File]::WriteAllText($testInstaller,$text,[Text.UTF8Encoding]::new($true))
$main = [Management.Automation.Language.Parser]::ParseFile((Join-Path $testPayload 'NikkeCollector.ps1'),[ref]$null,[ref]$null)
$onRendered = $main.Find({
    param($node)
    $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and $node.Member.Value -eq 'Add_ContentRendered'
},$true).Arguments[0].ScriptBlock.GetScriptBlock()
function Show-NikkeFirstUse {}
function Show-NikkeInstalledUpdate {}
function Start-NikkeReleaseTask { param($Operation) if ($Operation -ne 'Check') { throw '启动检查未执行。' } }
$probe = @{ Attempts = 0; Launches = 0; Retry = $false }
$eventId = 'Local\NikkeCollector.Update.' + [guid]::NewGuid().ToString('N')
$testReady = [Threading.EventWaitHandle]::new($false,'ManualReset',$eventId)
function Move-Item {
    param([string]$LiteralPath,[string]$Destination)
    foreach ($path in $LiteralPath,$Destination) {
        if (-not [IO.Path]::GetFullPath($path).StartsWith(($root + '\'),[StringComparison]::OrdinalIgnoreCase)) {
            throw '测试文件移动越界。'
        }
    }
    if ($LiteralPath -ieq (Join-Path $testPayload 'src')) {
        $probe.Attempts++
        if ($probe.Attempts -eq 1) {
            [void]$installWindow.Dispatcher.BeginInvoke([Action]{
                $probe.Retry = $panel.Failure.Visibility -eq 'Visible' -and $panel.Reason.Text -like '*模拟替换失败*' -and
                    (Get-FileHash -LiteralPath $testExe).Hash -ceq $oldHash -and $testReady.WaitOne(0)
                $panel.Retry.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent,$panel.Retry))
            })
            throw '模拟替换失败'
        }
    }
    Microsoft.PowerShell.Management\Move-Item -LiteralPath $LiteralPath -Destination $Destination
}
function Start-Process {
    param($FilePath,$WorkingDirectory,$WindowStyle,[switch]$PassThru)
    if ($FilePath -ine $testExe -or $WorkingDirectory -ine $testTarget -or -not $PassThru) { throw '重启入口不符。' }
    $probe.Launches++
    $probe.Restart = $panel.Phase.Text -eq '正在重启采集器' -and $installWindow.IsVisible
    $installWindow.Close()
    $probe.Locked = $installWindow.IsVisible
    & $onRendered
    $proc = [pscustomobject]@{ HasExited = $true }
    $proc | Add-Member ScriptMethod Dispose {}
    return $proc
}
$guard = [Windows.Threading.DispatcherTimer]::new()
$guard.Interval = [TimeSpan]::FromSeconds(10)
$guard.Add_Tick({
    $guard.Stop()
    if ($panel -and $panel.Failure.Visibility -eq 'Visible') {
        $probe.Failure = $panel.Reason.Text
        $panel.Quit.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Primitives.ButtonBase]::ClickEvent,$panel.Quit))
    }
})
try {
    $guard.Start()
    & $testInstaller -Payload $testPayload -Target $testTarget -ParentProcess $PID -PreviousVersion $oldVersion -ReadyEvent $eventId
    if (-not $testReady.WaitOne(0) -or -not $probe.Retry -or $probe.Attempts -ne 2 -or $probe.Launches -ne 1 -or
        -not $probe.Locked -or -not $probe.Restart -or (Get-FileHash -LiteralPath $testExe).Hash -cne $newHash -or
        $env:NIKKE_COLLECTOR_UPDATED_TO -cne $newVersion.ToString() -or $env:NIKKE_COLLECTOR_UPDATED_FROM -cne $oldVersion.ToString()) {
        throw "安装进度、回滚重试或启动交接不符。$(ConvertTo-Json $probe -Compress)"
    }
    '已验证安装器就绪信号、文件替换失败回滚、点击重试、禁止关闭、重启状态与新版窗口就绪信号。'
}
finally { $guard.Stop(); $testReady.Dispose() }
