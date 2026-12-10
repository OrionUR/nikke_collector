function Invoke-NikkeCaptureSession {
    param(
        [Parameter(Mandatory)]$Collector,
        [string[]]$Names,
        [switch]$Resources,
        [string]$DiagnosticDirectory,
        [Threading.CancellationToken]$Cancellation = [Threading.CancellationToken]::None,
        $Pause
    )
    if (-not $Names.Count -and -not $Resources) { throw '请选择要采集的内容。' }

    $phases = [ordered]@{}
    if ($Names.Count) { $phases.Characters = '妮姬' }
    if ($Resources) { $phases.Resources = '资源' }
    $results = [ordered]@{ Characters = $null; Resources = $null; ResourceReadFailed = $false; Stopped = $false; Stop = $null; Issues = @() }
    $issues = [Collections.Generic.List[string]]::new()

    foreach ($phase in $phases.Keys) {
        $label = $phases[$phase]
        try {
            $Cancellation.ThrowIfCancellationRequested()
            Write-Information -MessageData ([pscustomobject]@{
                Phase = $phase; Message = "正在采集$label"
            }) -InformationAction Continue
            $captureOptions = @{ Cancellation = $Cancellation }
            if ($Pause) { $captureOptions.Pause = $Pause }
            if ($DiagnosticDirectory) {
                $captureOptions.DiagnosticDirectory = Join-Path $DiagnosticDirectory $phase.ToLowerInvariant()
            }
            $output = @(if ($phase -eq 'Characters') {
                & $Collector -Names $Names @captureOptions
            } else {
                & $Collector -AccountResources @captureOptions
            })
            if ($output.Count -ne 1) { throw '采集流程未返回完整结果。' }
            $results[$phase] = $output[0]
            if ($phase -eq 'Characters') {
                foreach ($skip in $results.Characters.skipped) {
                    if ($skip.reason -in @('read_error','unconfirmed')) {
                        $issues.Add("妮姬「$($skip.name)」识别失败。$($skip.detail)")
                    }
                }
                if ($results.Characters.captureError) {
                    $issues.Add("妮姬采集提前结束。$($results.Characters.captureError)")
                }
            }
        }
        catch {
            $cause = $_.Exception.GetBaseException()
            if ($Cancellation.IsCancellationRequested -or $cause -is [OperationCanceledException]) {
                $results.Stopped = $true
                $source = if ($cause.Data['NikkeStopKey'] -ceq 'F8') { 'F8' }
                    elseif ($Cancellation.IsCancellationRequested) { 'CancellationRequest' }
                    else { 'InternalCancellation' }
                $results.Stop = [pscustomobject]@{
                    Source = $source
                    Time = if ($cause.Data['NikkeStopTime']) { $cause.Data['NikkeStopTime'] } else { [DateTimeOffset]::Now }
                    Detail = if ($source -ceq 'InternalCancellation' -or $cause -isnot [OperationCanceledException]) {
                        "$($cause.GetType().FullName) $($cause.Message)"
                    }
                }
                break
            }
            $issues.Add("${label}采集失败。$($cause.Message)")
            if ($phase -eq 'Resources') {
                $results.ResourceReadFailed = $cause -is [FormatException] -or [bool]$cause.Data['NikkeResourceReadFailure']
                break
            }
        }
    }
    $results.Issues = $issues.ToArray()
    return [pscustomobject]$results
}
