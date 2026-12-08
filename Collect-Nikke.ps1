[CmdletBinding(DefaultParameterSetName='Characters')]
param(
    [Parameter(ParameterSetName='Characters')][ValidateRange(0,10000)][int]$Count = 0,
    [Threading.CancellationToken]$Cancellation = [Threading.CancellationToken]::None,
    [string]$DiagnosticDirectory,
    [Parameter(ParameterSetName='Characters')][ValidateNotNullOrEmpty()][string[]]$Names,
    [Parameter(Mandatory,ParameterSetName='Account')][switch]$AccountResources
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'src\Initialize.ps1') -RequireAdministrator
. (Join-Path $PSScriptRoot 'src\CaptureDiagnostics.ps1')
. (Join-Path $PSScriptRoot 'src\Navigation.ps1')
. (Join-Path $PSScriptRoot 'src\Recognition.ps1')
$script:NikkeCaptureDiagnostics = $null
if ($DiagnosticDirectory) {
    try {
        [void][IO.Directory]::CreateDirectory($DiagnosticDirectory)
        $script:NikkeCaptureDiagnostics = @{ Directory = $DiagnosticDirectory; Sequence = 0; WriteFailed = $false }
    }
    catch { Write-Information -MessageData "无法创建诊断截图目录。$($_.Exception.GetBaseException().Message)" -InformationAction Continue }
}
if ($AccountResources) {
    . (Join-Path $PSScriptRoot 'src\AccountResources.ps1')
    return Invoke-NikkeAccountCapture $Cancellation {
        param($message)
        Write-Information -MessageData $message -InformationAction Continue
    }
}
. (Join-Path $PSScriptRoot 'src\Search.ps1')

$selecting = $PSBoundParameters.ContainsKey('Names')
$skipped = [Collections.Generic.List[object]]::new()
$records = [Collections.Generic.List[object]]::new()
$seen = [Collections.Generic.HashSet[string]]::new()
$readRole = {
    param($role)
    $record = Read-NikkeRecord $role $Cancellation
    if (-not $seen.Add($record.name)) { throw "同一轮重复识别到 $($record.name)。" }
    $records.Add($record)
    $done = if (-not $selecting) { $records.Count }
    Write-Information -MessageData ([pscustomobject]@{
        Done = $done; Message = "已读取 $($record.name)"
    }) -InformationAction Continue
}
$reportProgress = {
    param($completed, $message)
    Write-Information -MessageData ([pscustomobject]@{
        Done = $completed; Message = $message
    }) -InformationAction Continue
}
if ($selecting) {
    if ($Count) { throw '指定角色名单时请移除 Count 参数。' }
    $queries = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($name in $Names) {
        $key = Get-NikkeNameKey $name
        if (-not $key.Trim(':') -or $name -match '\p{C}' -or -not $queries.Add($key)) {
            throw "采集名单包含空白、无效或重复的名称（$name）。"
        }
    }
    $skipRole = {
        param($name, $reason, $message)
        $skipped.Add([ordered]@{ name = $name; reason = $reason; detail = $message })
        Write-Information -MessageData ([pscustomobject]@{ Message = "已跳过 $name。$message" }) -InformationAction Continue
    }
    Initialize-NikkeNames $Names
    Invoke-NikkeSelectedNavigation $Names $Cancellation $readRole $skipRole $reportProgress
}
else {
    Invoke-NikkeNavigation -Count $Count -Cancellation $Cancellation -OnRole $readRole -OnProgress $reportProgress
}
Assert-NikkeRunning $Cancellation
if (-not $selecting -and ($records.Count -eq 0 -or ($Count -gt 0 -and $records.Count -ne $Count))) {
    throw "本轮只确认了 $($records.Count) 名角色。"
}
$export = [ordered]@{
    date = [DateTimeOffset]::Now.ToString('yyyy-MM-dd')
    capturedAt = [DateTimeOffset]::Now.ToString('o')
    source = 'NIKKE PC 国服实机画面，Windows OCR 与游戏数字字形识别'
    order = if ($selecting) { '指定名单顺序' } elseif ($Count) { "战斗力排序，前 $Count 名" } else { '战斗力排序，全部已拥有角色' }
    characters = $records.ToArray()
}
if ($selecting) {
    $export.requested = $Names
    $export.skipped = $skipped.ToArray()
}

[pscustomobject]$export
