[CmdletBinding()]
param([string]$Project)

$ErrorActionPreference = 'Stop'
if (-not $Project) { $Project = Split-Path (Split-Path $PSScriptRoot) }
Add-Type -AssemblyName PresentationFramework,System.IO.Compression.FileSystem
Add-Type -Path (Join-Path $project 'src\DataCode.cs')
foreach ($module in 'Catalog','CatalogPicker','DataCode','CaptureSession','CaptureResults','CaptureDiagnostics') {
    . (Join-Path $project "src\$module.ps1")
}
$version = [version]'0.5.2'
$dictionary = Read-NikkeDataDictionary (Read-NikkeCatalogData (Join-Path $project 'src\roster-cn.json'))
$resourceDictionary = Read-NikkeResourceDictionary
$work = Join-Path $PSScriptRoot ('frames\completion-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)

# Load the actual event handlers and controls, without showing a window, registering hotkeys or checking online.
$entry = [Management.Automation.Language.Parser]::ParseFile((Join-Path $project 'NikkeCollector.ps1'),[ref]$null,[ref]$null)
foreach ($definition in $entry.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] }) {
    . ([scriptblock]::Create($definition.Extent.Text))
}
$handlers = @{}
foreach ($registration in $entry.FindAll({
    param($node)
    $node -is [Management.Automation.Language.InvokeMemberExpressionAst] -and
        $node.Member.Value -in 'Add_Tick','Add_Closing','Add_Closed'
},$true)) {
    $handlers[$registration.Expression.VariablePath.UserPath + '.' + $registration.Member.Value] = $registration.Arguments[0].ScriptBlock.GetScriptBlock()
}
$source = $entry.Extent.Text
$start = $source.IndexOf('$ui = @{}')
$bindings = [scriptblock]::Create($source.Substring($start,($source.IndexOf('$script:noticeHandle =') - $start)))
function Show-NikkeRescanDialog { [pscustomobject]@{ Skipped = [string[]]@('红莲') } }
function Request-NikkeActivityScroll {}
function New-TestWorker {
    param($Result)
    $worker = [pscustomobject]@{ Result=$Result; Streams=@{ Information=@(); Error=@() } }
    $worker | Add-Member ScriptMethod EndInvoke { $this.Result }
    $worker | Add-Member ScriptMethod Dispose {}
    return $worker
}
function New-TestRole {
    param([string]$Name,[int]$Skill)
    $gear = @{}
    foreach ($part in '头部','身躯','臂部','腿部') { $gear[$part] = @($null,$null,$null) }
    [pscustomobject]@{ name=$Name; stars=3; skills=@($Skill,2,3); gear=$gear; gearLevels=@{} }
}
$good = New-TestRole '红莲' 1
$bad = New-TestRole '爱丽丝' 0
$valid = [pscustomobject]@{ synchronizerLevel=582; consumables=@() }
$invalid = [pscustomobject]@{ synchronizerLevel=582; consumables=@(@{ kind='creditBox'; hours=9; quantity=36 }) }
$failed = '采集失败，请查看运行日志'
$partial = '部分采集完成，请查看运行日志'
foreach ($order in 'capture-first','update-first') {
    $settings = Join-Path $work $order
    $captureHistoryPath = Join-Path $settings 'history.xml'
    $script:activityLines = [Collections.Generic.List[string]]::new()
    $script:updateLines = [Collections.Generic.List[object]]::new()
    $script:closeRequested = $false
    $script:messageIndex = $script:updateMessageIndex = 0
    $script:confirmedRows = @([pscustomobject]@{ Name='红莲' })
    $captureTimer = [Windows.Threading.DispatcherTimer]::new()
    $updateTimer = [Windows.Threading.DispatcherTimer]::new()
    $dialog = Read-NikkeWindow (Join-Path $project 'src\NikkeCollector.xaml')
    $logView = Read-NikkeWindow (Join-Path $project 'src\NikkeCaptureLog.xaml')
    $notice = Read-NikkeWindow (Join-Path $project 'src\NikkeCaptureNotice.xaml')
    . $bindings
    $log.ResultRoles.Add_SelectionChanged({ Show-NikkeSelectedResult })
    $dialog.Add_Closing($handlers['dialog.Add_Closing'])
    $dialog.Add_Closed($handlers['dialog.Add_Closed'])
    try {
        foreach ($case in @(
            @{ Roles=@($bad); Status=$failed; Prefix='' }
            @{ Resource=$invalid; Status=$failed; Prefix='' }
            @{ Roles=@($good,$bad); Status=$partial; Prefix='NK2.' }
            @{ Roles=@($good); Resource=$invalid; Status=$partial; Prefix='NK2.' }
            @{ Roles=@($bad); Resource=$valid; Status=$partial; Prefix='NKR1.' }
            @{ Roles=@($good,$bad); Resource=$valid; Status=$partial; Prefix='NKB2.' }
            @{ Roles=@($good); Resource=$valid; Status='采集完成'; Prefix='NKB2.' }
        )) {
            $script:rolesRequested = $case.Roles.Count
            $script:resourcesRequested = [bool]$case.Resource
            $script:characterCode = $script:resourceCode = ''
            $script:captureCancellation = [Threading.CancellationTokenSource]::new()
            $script:capturePending = [pscustomobject]@{ IsCompleted=$true }
            $script:diagnosticRun = New-NikkeDiagnosticRun $version $script:rolesRequested $script:resourcesRequested
            $session = Invoke-NikkeCaptureSession -Names $case.Roles.name -Resources:$script:resourcesRequested -Collector {
                param($Names,[switch]$AccountResources)
                if ($AccountResources) { return $case.Resource }
                [pscustomobject]@{ requested=$Names; characters=$case.Roles; skipped=@() }
            } 6>$null
            $script:captureWorker = New-TestWorker $session
            & $handlers['captureTimer.Add_Tick']
            $outcome = $script:diagnosticRun.Outcome
            if ($ui.StatusText.Text -cne $case.Status -or $outcome.status -cne $case.Status -or
                $outcome.code -cne $ui.CodeBox.Text -or [bool]$outcome.code -ne [bool]$case.Prefix -or
                -not $outcome.code.StartsWith($case.Prefix) -or
                [bool]$outcome.capture.Issues.Count -ne ($case.Status -cne '采集完成')) {
                throw "状态与数据码不符，预期 $($case.Status) $($case.Prefix)，实际 $($ui.StatusText.Text) $($outcome.code)。"
            }
            if ($case.Roles -and $case.Resource -eq $invalid -and $ui.CountText.Text -notlike '*资源未完成') {
                throw '资源编码失败仍显示资源已完成。'
            }
            Clear-NikkeDiagnostics
        }
        $ui.CollectCharacters.IsChecked = $true
        $ui.CollectResources.IsChecked = $false
        Add-NikkeActivity '检查更新记录' -Update
        Add-NikkeActivity '上轮采集记录'
        Start-NikkeCapture
        if ($ui.CodeBox.Text -or $log.ResultRoles.ItemsSource -or $log.RoleSummaryTable.ItemsSource -or
            $log.SynchronizerResult.Text -or $log.ResourceSummaryTable.ItemsSource -or $log.ResourceBoxTable.ItemsSource -or
            $log.CaptureTabs.SelectedItem -ne $log.ActivityTab -or $log.Activity.Items.Count -ne 2 -or
            $log.Activity.Items[0].Text -cne '检查更新记录' -or $script:activityLines.Count -ne 1 -or
            $script:diagnosticRun.SkippedNames[0] -cne '红莲' -or $script:diagnosticRun.Outcome.status -cne '本轮已跳过全部 1 名妮姬') {
            throw '全跳过后混入上轮数据或丢失本轮说明。'
        }
        Clear-NikkeDiagnostics
        $script:diagnosticRun = New-NikkeDiagnosticRun $version 1 $false -Names '红莲'
        $directory = $script:diagnosticRun.Directory
        $script:captureWorker = New-TestWorker ([pscustomobject]@{ Stopped=$true; Issues=@(); Stop=@{Source='CancellationRequest'} })
        $script:updateWorker = New-TestWorker $null
        $script:updateOperation = 'Check'
        $script:capturePending = [pscustomobject]@{ IsCompleted=$false }
        $script:updatePending = [pscustomobject]@{ IsCompleted=$false }
        $script:captureCancellation = [Threading.CancellationTokenSource]::new()
        $script:updateCancellation = [Threading.CancellationTokenSource]::new()
        $dialog.Close()
        if (-not $script:closeRequested -or $script:captureStopRequest.Source -cne 'WindowClose') { throw '关窗未请求停止。' }
        $script:capturePending.IsCompleted = $script:updatePending.IsCompleted = $true
        $sequence = if ($order -eq 'capture-first') { 'capture','update' } else { 'update','capture' }
        foreach ($task in $sequence) { & $handlers["${task}Timer.Add_Tick"] }
        $archive = [IO.Compression.ZipFile]::OpenRead((Join-Path $settings 'NIKKE-diagnostic-last-stop.zip'))
        try {
            $reader = [IO.StreamReader]::new($archive.GetEntry('result.json').Open())
            try { $report = ConvertFrom-Json $reader.ReadToEnd() } finally { $reader.Dispose() }
            if ($report.outcome.stopRequest.Source -cne 'WindowClose' -or -not $report.outcome.capture.Stopped -or
                $report.selected[0] -cne '红莲' -or [IO.Directory]::Exists($directory)) { throw "$order 关窗诊断或清理失败。" }
        }
        finally { $archive.Dispose() }
    }
    finally { Clear-NikkeDiagnostics }
}
'已验证编码成败、部分数据保留、全跳过清空上轮结果，以及两种关窗顺序的停止诊断包。'
