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
    try {
        $State.Sequence++
        $label = $Page -replace '[^\p{L}\p{N}-]', '-'
        $extension = if ($Failure) { 'png' } else { 'jpg' }
        $format = if ($Failure) { [Drawing.Imaging.ImageFormat]::Png } else { [Drawing.Imaging.ImageFormat]::Jpeg }
        $filename = '{0:D5}-{1}-{2:HHmmssfff}-{3}x{4}.{5}' -f
            $State.Sequence,$label,[DateTimeOffset]::Now,$Frame.Client.Width,$Frame.Client.Height,$extension
        $Frame.Image.Save((Join-Path $State.Directory $filename),$format)
        if ($Detail) {
            Write-Information -MessageData "$label。$Detail 截图 $filename。" -InformationAction Continue
        }
    }
    catch {
        $State.WriteFailed = $true
        Write-Information -MessageData "无法保存诊断截图。$($_.Exception.GetBaseException().Message)" -InformationAction Continue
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
        [IO.Compression.ZipFile]::CreateFromDirectory($Run.Directory,$temporary,[IO.Compression.CompressionLevel]::Fastest,$false)
        if ([IO.File]::Exists($target)) { [IO.File]::Replace($temporary,$target,[NullString]::Value) }
        else { [IO.File]::Move($temporary,$target) }
    }
    finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
}
