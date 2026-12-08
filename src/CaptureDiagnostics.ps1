function New-NikkeDiagnosticRun {
    param([version]$Version, [int]$Characters, [bool]$Resources)
    $directory = Join-Path ([IO.Path]::GetTempPath()) ('nikke-diagnostics-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($directory)
    return [pscustomobject]@{
        Directory = $directory; Started = [DateTimeOffset]::Now; Version = $Version
        Characters = $Characters; Resources = $Resources
    }
}

function Remove-NikkeDiagnosticRun {
    param($Run)
    if (-not $Run) { return }
    $directory = [IO.Path]::GetFullPath($Run.Directory)
    $temporary = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
    if ([IO.Path]::GetDirectoryName($directory) -ine $temporary -or
        [IO.Path]::GetFileName($directory) -cnotmatch '^nikke-diagnostics-[a-f0-9]{32}$') {
        throw '诊断暂存目录不符合清理范围。'
    }
    if (-not [IO.Directory]::Exists($directory)) { return }
    $root = [IO.DirectoryInfo]::new($directory)
    if ($root.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw '诊断暂存目录指向其他位置。' }
    foreach ($child in $root.GetDirectories()) {
        if ($child.Name -cnotin @('characters','resources') -or
            ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $child.GetDirectories().Count) {
            throw '诊断暂存目录包含无法清理的路径。'
        }
    }
    [IO.Directory]::Delete($directory,$true)
}

function Write-NikkeDiagnosticFrame {
    param($State,$Frame,[string]$Page,[switch]$Failure,[string]$Detail)
    if (-not $State -or $State.WriteFailed) { return }
    $slot = if ($Failure) { 'FailureFrame' } else { 'ContextFrame' }
    try {
        $previous = $State[$slot]
        $State[$slot] = [pscustomobject]@{
            Image = $Frame.Image.Clone(); Source = $Frame; Page = $Page
            Client = $Frame.Client; Captured = [DateTimeOffset]::Now; Detail = $Detail
        }
        if ($previous) { $previous.Image.Dispose() }
    }
    catch {
        $State.WriteFailed = $true
        Write-Information -Tags 'NikkeDiagnostic' -MessageData "无法暂存诊断截图。$($_.Exception.GetBaseException().Message)" -InformationAction Continue
    }
}

function Complete-NikkeDiagnosticScope {
    param($State, [string]$Failure)
    if (-not $State) { return }
    $context = $State.ContextFrame
    $failed = $State.FailureFrame
    $State.ContextFrame = $State.FailureFrame = $null
    try {
        if (-not $Failure) { return }
        $detail = if ($failed) { $failed.Detail }
        $files = [Collections.Generic.List[string]]::new()
        $saveError = ''
        try {
            $original = if ($failed) { $failed } else { $context }
            if ($original) { [void][IO.Directory]::CreateDirectory($State.Directory) }
            foreach ($frame in $original,$context) {
                if (-not $frame -or ($files.Count -and [object]::ReferenceEquals($frame.Source,$original.Source))) { continue }
                $lossless = [object]::ReferenceEquals($frame,$original)
                $label = $frame.Page -replace '[^\p{L}\p{N}-]', '-'
                $extension = if ($lossless) { 'png' } else { 'jpg' }
                $State.Sequence++
                $filename = '{0:D5}-{1}-{2:HHmmssfff}-{3}x{4}.{5}' -f
                    $State.Sequence,$label,$frame.Captured,$frame.Client.Width,$frame.Client.Height,$extension
                $path = Join-Path $State.Directory $filename
                if ($lossless) { $frame.Image.Save($path, [Drawing.Imaging.ImageFormat]::Png) }
                else {
                    $width = [Math]::Min(1280, $frame.Image.Width)
                    $height = [Math]::Max(1, [int][Math]::Round($frame.Image.Height * $width / $frame.Image.Width))
                    $preview = [Drawing.Bitmap]::new($frame.Image,$width,$height)
                    try { $preview.Save($path, [Drawing.Imaging.ImageFormat]::Jpeg) }
                    finally { $preview.Dispose() }
                }
                $files.Add($filename)
            }
        }
        catch { $saveError = "保存截图失败。$($_.Exception.GetBaseException().Message)" }
        $photos = if ($files.Count) { "截图 $($files -join '、')。" }
        $message = (@($State.Subject,$Failure,$detail,$photos,$saveError) | Where-Object { $_ }) -join ' '
        Write-Information -Tags 'NikkeDiagnostic' -MessageData $message -InformationAction Continue
    }
    finally {
        if ($context) { $context.Image.Dispose() }
        if ($failed) { $failed.Image.Dispose() }
    }
}

function Start-NikkeDiagnosticScope {
    param($State, [string]$Subject)
    if ($State) {
        Complete-NikkeDiagnosticScope $State
        $State.Subject = $Subject
    }
}

function Save-NikkeDiagnosticArchive {
    param($Run,[string]$Destination,[string[]]$Messages)
    $target = [IO.Path]::GetFullPath($Destination)
    if ($target.StartsWith(($Run.Directory.TrimEnd('\','/') + '\'),[StringComparison]::OrdinalIgnoreCase)) {
        throw '请选择诊断暂存目录之外的保存位置。'
    }
    $utf8 = [Text.UTF8Encoding]::new($false)
    $details = [string[]]@(
        "采集器版本 $($Run.Version)"
        "开始时间 $($Run.Started.ToString('o'))"
        "保存时间 $([DateTimeOffset]::Now.ToString('o'))"
        "本轮选择的妮姬数 $($Run.Characters)"
        "采集资源 $($Run.Resources)"
    )
    [IO.File]::WriteAllLines((Join-Path $Run.Directory 'run.txt'),$details,$utf8)
    [IO.File]::WriteAllLines((Join-Path $Run.Directory 'capture.log'),$Messages,$utf8)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $temporary = Join-Path ([IO.Path]::GetDirectoryName($target)) ('nikke-archive-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.Compression.ZipFile]::CreateFromDirectory($Run.Directory,$temporary,[IO.Compression.CompressionLevel]::Optimal,$false)
        if ([IO.File]::Exists($target)) { [IO.File]::Replace($temporary,$target,[NullString]::Value) }
        else { [IO.File]::Move($temporary,$target) }
    }
    finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
}
