[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$ArchivePath,
    [Parameter(Mandatory)][string]$PreviousArchivePath
)
$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw '请使用 Windows PowerShell 5.1 运行。' }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = (Get-Item -LiteralPath $ArchivePath).FullName
$previousArchive = (Get-Item -LiteralPath $PreviousArchivePath).FullName
$work = Join-Path $PSScriptRoot ('frames\packaged-startup-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
$downloaded = Join-Path $work 'downloaded'
$copiedArchive = Join-Path $work (Split-Path -Leaf $archive)
Copy-Item -LiteralPath $archive -Destination $copiedArchive
$zone = "[ZoneTransfer]" + [Environment]::NewLine + "ZoneId=3"
Set-Content -LiteralPath $copiedArchive -Stream Zone.Identifier -Value $zone
[IO.Compression.ZipFile]::ExtractToDirectory($copiedArchive,$downloaded)
foreach ($file in Get-ChildItem -LiteralPath $downloaded -File -Recurse) {
    Set-Content -LiteralPath $file.FullName -Stream Zone.Identifier -Value $zone
}

$executable = Join-Path $downloaded 'NikkeCollector.exe'
[void][Reflection.Assembly]::Load([IO.File]::ReadAllBytes($executable))
$version = [version](Get-Item -LiteralPath $executable).VersionInfo.ProductVersion
$manifestText = [Text.Encoding]::UTF8.GetString([IO.File]::ReadAllBytes($executable))
if ($manifestText -notmatch 'requestedExecutionLevel\s+level="requireAdministrator"') {
    throw '发布 EXE 没有 UAC 提权声明。'
}
$runtime = [NikkeCollector.PackagedRuntime]::new($downloaded)
$runtimePath = Split-Path -Parent $runtime.Entry
$settings = [Management.Automation.Runspaces.InitialSessionState]::CreateDefault2()
$settings.ExecutionPolicy = [Microsoft.PowerShell.ExecutionPolicy]::RemoteSigned
$runspace = [runspacefactory]::CreateRunspace($settings)
$runspace.ApartmentState = 'STA'
$runspace.ThreadOptions = 'UseCurrentThread'
$runspace.Open()
try {
    foreach ($script in Get-ChildItem -LiteralPath $downloaded -Filter '*.ps1' -File -Recurse) {
        $relative = $script.FullName.Substring($downloaded.Length + 1)
        $inside = Join-Path $runtimePath $relative
        if (-not [IO.File]::Exists($inside) -or
            (Get-FileHash -LiteralPath $script.FullName).Hash -cne (Get-FileHash -LiteralPath $inside).Hash -or
            (Get-Item -LiteralPath $inside -Stream Zone.Identifier -ErrorAction SilentlyContinue)) {
            throw "内置脚本与发布内容不一致，或继承了下载标记。$relative"
        }
    }
    $probe = Join-Path $downloaded 'origin-test.ps1'
    [IO.File]::WriteAllText($probe, 'throw "磁盘脚本被执行"')
    Set-Content -LiteralPath $probe -Stream Zone.Identifier -Value $zone
    $session = [PowerShell]::Create()
    $session.Runspace = $runspace
    try {
        [void]$session.AddCommand($probe)
        $securityError = $false
        try { [void]$session.Invoke() }
        catch { $securityError = $_.FullyQualifiedErrorId -like 'PSSecurityException*' }
        if (-not $securityError) {
            $securityError = @($session.Streams.Error | Where-Object { $_.Exception -is [Management.Automation.PSSecurityException] }).Count -gt 0
        }
        if (-not $securityError) { throw '测试环境没有复现 RemoteSigned 拦截带下载标记的外部脚本。' }

        $session.Commands.Clear()
        $session.Streams.Error.Clear()
        [void]$session.AddScript({
            param([string]$Runtime,[string]$ProgramDirectory)
            $ErrorActionPreference = 'Stop'
            $source = Join-Path $Runtime 'src'
            $entry = [IO.File]::ReadAllText((Join-Path $Runtime 'NikkeCollector.ps1'))
            $end = $entry.IndexOf('$ui = @{}',[StringComparison]::Ordinal)
            if ($end -lt 0) { throw '找不到启动初始化边界。' }
            $initialization = $entry.Substring(0,$end) -replace '(?m)^    \[void\]\[Windows.MessageBox\]::Show\(.*\r?\n    return','    throw'
            $startup = Join-Path $Runtime 'Test-Startup.ps1'
            [IO.File]::WriteAllText($startup,$initialization,[Text.UTF8Encoding]::new($true))
            . $startup -ProgramDirectory $ProgramDirectory
            . (Join-Path $source 'CaptureSession.ps1')
            $rescan = Read-NikkeWindow (Join-Path $source 'NikkeRescanDialog.xaml')
            if (-not $dialog.FindName('StartButton') -or -not $rescan.FindName('SkipChoices') -or -not $dictionary.Roles.Count) {
                throw '无法使用内置脚本初始化发布版界面和资料。'
            }
            $capture = {
                param($Names,[switch]$AccountResources,$Cancellation)
                if ($AccountResources) { [pscustomobject]@{ synchronizerLevel = 582 } }
                else { [pscustomobject]@{ requested = $Names; characters = @(); skipped = @() } }
            }
            $test = Invoke-NikkeCaptureSession $capture @('测试妮姬') -Resources 6>$null
            if ($test.Issues.Count -or $test.Characters.requested[0] -cne '测试妮姬' -or $test.Resources.synchronizerLevel -ne 582) {
                throw '内置脚本没有完成双选采集流程模拟。'
            }
        }.ToString()).AddArgument($runtimePath).AddArgument($downloaded)
        [void]$session.Invoke()
        if ($session.Streams.Error.Count) { throw $session.Streams.Error[0] }
    }
    finally { $session.Dispose() }
}
finally {
    $runspace.Dispose()
    $runtime.Dispose()
}
if ([IO.Directory]::Exists($runtimePath)) { throw '临时运行目录没有清理。' }

$legacy = Join-Path $work 'legacy'
$rollbackTarget = Join-Path $work 'rollback'
[IO.Compression.ZipFile]::ExtractToDirectory($previousArchive,$legacy)
[IO.Compression.ZipFile]::ExtractToDirectory($previousArchive,$rollbackTarget)
. (Join-Path $legacy 'src\CollectorUpdates.ps1')
$previous = [version](Get-Item -LiteralPath (Join-Path $legacy 'NikkeCollector.exe')).VersionInfo.ProductVersion
$release = [pscustomobject]@{ Source='Gitee'; Version=$version; ArchiveName=(Split-Path -Leaf $archive) }
function Save-NikkeCollectorRelease {
    param($Release,[string]$Directory,$Cancellation,$OnProgress)
    [void][IO.Directory]::CreateDirectory($Directory)
    $copy = Join-Path $Directory $Release.ArchiveName
    Copy-Item -LiteralPath $archive -Destination $copy
    return $copy
}
$cancel = [Threading.CancellationToken]::None
$stage = New-NikkeUpdateStage $release $legacy $cancel
$launches = [Collections.Generic.List[string]]::new()
function Start-Process {
    param([string]$FilePath,[string]$WorkingDirectory,$WindowStyle)
    $launches.Add($FilePath)
}
& (Join-Path $stage.Payload 'src\InstallCollectorUpdate.ps1') -Payload $stage.Payload -Target $stage.Target -ParentProcess $PID -PreviousVersion $previous
$legacyExe = Join-Path $legacy 'NikkeCollector.exe'
if ($launches.Count -ne 1 -or $launches[0] -cne $legacyExe -or (Get-Item -LiteralPath $legacyExe).VersionInfo.ProductVersion -cne "$version" -or
    $env:NIKKE_COLLECTOR_UPDATED_FROM -cne "$previous" -or $env:NIKKE_COLLECTOR_UPDATED_TO -cne "$version") {
    throw "旧版更新器不能原地安装或交接启动。已请求启动 $($launches -join ', ')，版本 $((Get-Item -LiteralPath $legacyExe).VersionInfo.ProductVersion)，更新来源 $env:NIKKE_COLLECTOR_UPDATED_FROM，更新目标 $env:NIKKE_COLLECTOR_UPDATED_TO。"
}

$stage = New-NikkeUpdateStage $release $rollbackTarget $cancel
$rollbackExe = Join-Path $rollbackTarget 'NikkeCollector.exe'
$oldExeHash = (Get-FileHash -LiteralPath $rollbackExe).Hash
$oldSourceHash = (Get-FileHash -LiteralPath (Join-Path $rollbackTarget 'src\digit-profiles.json')).Hash
$prepared = [NikkeCollector.PackagedRuntime]::PrepareInstaller($stage.Payload,$stage.Stage)
$sourceInstaller = Join-Path $stage.Payload 'src\InstallCollectorUpdate.ps1'
if ((Get-FileHash -LiteralPath $prepared).Hash -cne (Get-FileHash -LiteralPath $sourceInstaller).Hash) {
    throw '内置安装脚本与兼容入口内容不同。'
}
$failedPath = Join-Path $stage.Payload 'src'
function Move-Item {
    param([string]$LiteralPath,[string]$Destination)
    if ($LiteralPath -ieq $failedPath) { throw '模拟 src 移动失败。' }
    Microsoft.PowerShell.Management\Move-Item -LiteralPath $LiteralPath -Destination $Destination
}
$rollbackInstaller = Join-Path (Split-Path -Parent $prepared) 'RollbackTest.ps1'
$contents = [IO.File]::ReadAllText($prepared)
$dialogAndExit = '(?m)    \[void\]\[Windows.Forms.MessageBox\]::Show\(\$message,.*\r?\n    exit 1'
if ($contents -notmatch $dialogAndExit) { throw '找不到测试需要捕获的安装错误。' }
$contents = $contents -replace $dialogAndExit,'    throw $message'
[IO.File]::WriteAllText($rollbackInstaller,$contents,[Text.UTF8Encoding]::new($true))
try {
    & $rollbackInstaller -Payload $stage.Payload -Target $stage.Target -ParentProcess $PID -PreviousVersion $previous
    throw '模拟的失败没有触发回滚。'
}
catch {
    if ($_.Exception.GetBaseException().Message -notmatch '模拟 src 移动失败') { throw }
}
if ((Get-FileHash -LiteralPath $rollbackExe).Hash -cne $oldExeHash -or
    (Get-FileHash -LiteralPath (Join-Path $rollbackTarget 'src\digit-profiles.json')).Hash -cne $oldSourceHash -or
    $launches.Count -ne 1) {
    throw '安装失败后旧版未恢复，或启动了不完整的版本。'
}
'已验证下载标记、RemoteSigned、内置脚本首次初始化、双选采集模拟、旧版原地升级、安装失败回滚和 UAC 声明。'
