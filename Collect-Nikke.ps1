[CmdletBinding(DefaultParameterSetName='Characters')]
param(
    [Parameter(ParameterSetName='Characters')][ValidateRange(0,10000)][int]$Count = 0,
    [Threading.CancellationToken]$Cancellation = [Threading.CancellationToken]::None,
    [string]$DiagnosticDirectory,
    [Parameter(ParameterSetName='Characters')][ValidateNotNullOrEmpty()][string[]]$Names,
    [Parameter(Mandatory,ParameterSetName='Account')][switch]$AccountResources,
    $Pause
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'src\Initialize.ps1') -RequireAdministrator
. (Join-Path $PSScriptRoot 'src\CaptureDiagnostics.ps1')
. (Join-Path $PSScriptRoot 'src\Navigation.ps1')
. (Join-Path $PSScriptRoot 'src\Recognition.ps1')
$script:NikkeCapturePause = $Pause
$script:NikkeCaptureDiagnostics = $null
if ($DiagnosticDirectory) {
    $script:NikkeCaptureDiagnostics = @{ Directory = $DiagnosticDirectory; Sequence = 0; WriteFailed = $false }
}
if ($AccountResources) {
    Start-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics '资源采集'
    try {
        . (Join-Path $PSScriptRoot 'src\AccountResources.ps1')
        return Invoke-NikkeAccountCapture $Cancellation {
            param($message)
            Start-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics $message
            Write-Information -MessageData $message -InformationAction Continue
        }
    }
    catch {
        $cause = $_.Exception.GetBaseException()
        if (-not $Cancellation.IsCancellationRequested -and $cause -isnot [OperationCanceledException]) {
            Complete-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics $cause.Message
        }
        throw
    }
    finally { Complete-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics }
}
. (Join-Path $PSScriptRoot 'src\Search.ps1')

$selecting = $PSBoundParameters.ContainsKey('Names')
$skipped = [Collections.Generic.List[object]]::new()
$records = [Collections.Generic.List[object]]::new()
$seen = [Collections.Generic.HashSet[string]]::new()
$skipRole = {
    param($name, $reason, $message)
    $skipped.Add([ordered]@{ name = $name; reason = $reason; detail = $message })
    Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics '妮姬结果' 'skipped' $message ([ordered]@{ name = $name; reason = $reason })
    if ($reason -eq 'not_in_roster') { Complete-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics }
    else { Complete-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics $message }
}
$readRole = {
    param($role)
    try { $record = Read-NikkeRecord $role $Cancellation }
    catch [FormatException] {
        $name = $_.Exception.Data['NikkeRoleName']
        if (-not $name) { $name = if ($role.Name) { $role.Name } else { "第 $($role.Index) 名妮姬" } }
        & $skipRole $name 'read_error' $_.Exception.Message
        return
    }
    if (-not $seen.Add($record.name)) {
        Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $role.Detail.Frame 'DuplicateRole' -Failure -Region $script:NikkeNameDiagnosticRegion -CropOnly
        & $skipRole $record.name 'read_error' "同一轮重复识别到 $($record.name)。"
        return
    }
    $records.Add($record)
    Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics '妮姬结果' 'collected' $null $record
    Write-Information -MessageData ([pscustomobject]@{
        Message = "已读取 $($record.name)"
    }) -InformationAction Continue
}
$reportProgress = {
    param($completed, $message)
    Write-Information -MessageData ([pscustomobject]@{
        Done = $completed; Message = $message
    }) -InformationAction Continue
}
Start-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics '打开妮姬列表'
$interrupted = $null
try {
    if ($selecting) {
        if ($Count) { throw '指定角色名单时请移除 Count 参数。' }
        $queries = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        foreach ($name in $Names) {
            $key = Get-NikkeNameKey $name
            if (-not $key.Trim(':') -or $name -match '\p{C}' -or -not $queries.Add($key)) {
                throw "采集名单包含空白、无效或重复的名称（$name）。"
            }
        }
        Initialize-NikkeNames $Names
        Invoke-NikkeSelectedNavigation $Names $Cancellation $readRole $skipRole $reportProgress
    }
    else {
        Invoke-NikkeNavigation -Count $Count -Cancellation $Cancellation -OnRole $readRole -OnProgress $reportProgress -OnSkip $skipRole
    }
    Assert-NikkeRunning $Cancellation
    $processed = $records.Count + $skipped.Count
    if (-not $selecting -and ($processed -eq 0 -or ($Count -gt 0 -and $processed -ne $Count))) {
        throw "本轮只确认了 $processed 名角色。"
    }
}
catch {
    $cause = $_.Exception.GetBaseException()
    if ($Cancellation.IsCancellationRequested -or $cause -is [OperationCanceledException]) { throw }
    Complete-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics $cause.Message
    if (-not ($records.Count -or $skipped.Count)) { throw }
    $interrupted = $cause.Message
}
finally { Complete-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics }
$export = [ordered]@{
    date = [DateTimeOffset]::Now.ToString('yyyy-MM-dd')
    capturedAt = [DateTimeOffset]::Now.ToString('o')
    source = 'NIKKE PC 国服实机画面，Windows OCR 与游戏数字字形识别'
    order = if ($selecting) { '指定名单顺序' } elseif ($Count) { "战斗力排序，前 $Count 名" } else { '战斗力排序，全部已拥有角色' }
    characters = $records.ToArray()
}
if ($selecting) { $export.requested = $Names }
if ($selecting -or $skipped.Count) { $export.skipped = $skipped.ToArray() }
if ($interrupted) { $export.captureError = $interrupted }

[pscustomobject]$export
