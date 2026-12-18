function New-NikkeDiagnosticRun {
    param([version]$Version, [int]$Characters, [bool]$Resources, [string[]]$Names, [string[]]$SkippedNames)
    $directory = Join-Path ([IO.Path]::GetTempPath()) ('nikke-diagnostics-' + [Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($directory)
    return [pscustomobject]@{
        Directory = $directory; Started = [DateTimeOffset]::Now; Version = $Version
        Characters = $Characters; Resources = $Resources; Names = @($Names); SkippedNames = @($SkippedNames)
        Outcome = $null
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
        if ($child.Name -cnotin @('characters','resources','images') -or
            ($child.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $child.GetDirectories().Count) {
            throw '诊断暂存目录包含无法清理的路径。'
        }
    }
    [IO.Directory]::Delete($directory,$true)
}

function Save-NikkeDiagnosticCrop {
    param($State, [Drawing.Bitmap]$Image, [Drawing.Rectangle]$Area)
    $area = [Drawing.Rectangle]::Intersect($Area, [Drawing.Rectangle]::new(0,0,$Image.Width,$Image.Height))
    if ($area.Width -le 0 -or $area.Height -le 0) { throw '诊断截图的范围不在画面内。' }
    $crop = $Image.Clone($area,[Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $buffer = [IO.MemoryStream]::new()
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $crop.Save($buffer,[Drawing.Imaging.ImageFormat]::Png)
        $bytes = $buffer.ToArray()
        $name = [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','').ToLowerInvariant() + '.png'
        $path = Join-Path $State.ImageDirectory $name
        if (-not [IO.File]::Exists($path)) { [IO.File]::WriteAllBytes($path,$bytes) }
        [ordered]@{ file = "$($State.ImagePath)/$name"; area = @($area.X,$area.Y,$area.Width,$area.Height) }
    }
    finally { $sha.Dispose(); $buffer.Dispose(); $crop.Dispose() }
}

function Write-NikkeDiagnosticObservation {
    param($State, [string]$Field, [string]$Status, $Read, $Value, $Frame,
        [Drawing.Rectangle[]]$Regions, [Drawing.Bitmap]$Image)
    if (-not $State -or $State.ObservationFailed) { return }
    try {
        if (-not $State.ObservationPath) {
            $directory = [IO.Path]::GetFullPath($State.Directory).TrimEnd('\','/')
            $parent = [IO.Path]::GetDirectoryName($directory)
            $phase = [IO.Path]::GetFileName($directory)
            $shared = $phase -cin 'characters','resources' -and
                [IO.Path]::GetFileName($parent) -cmatch '^nikke-diagnostics-[a-f0-9]{32}$'
            [void][IO.Directory]::CreateDirectory($directory)
            $State.ObservationPath = Join-Path $directory 'observations.jsonl'
            $State.ImageDirectory = Join-Path $(if ($shared) { $parent } else { $directory }) 'images'
            $State.ImagePath = if ($shared) { 'images' } else { "$phase/images" }
        }
        if (-not $Image -and $Frame) { $Image = $Frame.Image }
        $captureError = $null
        $pictures = @(if ($Image -and $Regions.Count) {
            try {
                [void][IO.Directory]::CreateDirectory($State.ImageDirectory)
                foreach ($area in $Regions) { Save-NikkeDiagnosticCrop $State $Image $area }
            }
            catch { $captureError = $_.Exception.GetBaseException().Message }
        })
        $view = $Frame.Viewport
        $client = $Frame.Client
        $record = [ordered]@{
            time = [DateTimeOffset]::Now.ToString('o'); scope = $State.Subject; field = $Field; status = $Status
            read = $Read; value = $Value; images = $pictures
        }
        if ($Frame.FrameId) { $record.frameId = $Frame.FrameId }
        if ($Image) { $record.screen = @($Image.Width,$Image.Height) }
        if ($client) { $record.client = @($client.Width,$client.Height) }
        if ($view -and $client) { $record.viewport = @(($view.X - $client.X),($view.Y - $client.Y),$view.Width,$view.Height) }
        if ($captureError) { $record.imageError = $captureError }
        $line = ConvertTo-Json -InputObject $record -Depth 10 -Compress
        [IO.File]::AppendAllText($State.ObservationPath,($line + [Environment]::NewLine),[Text.UTF8Encoding]::new($false))
    }
    catch {
        $State.ObservationFailed = $true
        Write-Information -Tags 'NikkeDiagnostic' -MessageData "无法保存识别明细。$($_.Exception.GetBaseException().Message)" -InformationAction Continue
    }
}

# Record recognition attempts for the selected operation and leave the returned value intact.
function Invoke-NikkeDiagnosticRead {
    param($State, [string]$Field, $Page, [Drawing.Rectangle[]]$Regions, [scriptblock]$Read)
    if (-not $State) { return & $Read $Page }
    $previous = $script:NikkeDiagnosticReads
    $script:NikkeDiagnosticReads = [Collections.Generic.List[object]]::new()
    try {
        $value = & $Read $Page
        Write-NikkeDiagnosticObservation $State $Field 'read' $script:NikkeDiagnosticReads.ToArray() $value $Page.Frame $Regions
        return $value
    }
    catch {
        Write-NikkeDiagnosticObservation $State $Field 'error' $script:NikkeDiagnosticReads.ToArray() $_.Exception.GetBaseException().Message $Page.Frame $Regions
        throw
    }
    finally { $script:NikkeDiagnosticReads = $previous }
}

function Write-NikkeDiagnosticFrame {
    param(
        $State,$Frame,[string]$Page,[switch]$Failure,[string]$Detail,
        [Drawing.Rectangle]$Region = [Drawing.Rectangle]::Empty,[switch]$CropOnly,[Drawing.Rectangle[]]$Regions
    )
    if (-not $State -or $State.WriteFailed) { return }
    $slot = if ($Failure) { 'FailureFrame' } else { 'ContextFrame' }
    try {
        $previous = $State[$slot]
        $State[$slot] = [pscustomobject]@{
            Image = $Frame.Image.Clone(); Source = $Frame; Page = $Page
            Client = $Frame.Client; Captured = [DateTimeOffset]::Now; Detail = $Detail; Region = $Region
            CropOnly = [bool]$CropOnly; Regions = $Regions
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
        if ($failed.Regions.Count) {
            Write-NikkeDiagnosticObservation $State $failed.Page 'error' $detail $Failure $failed.Source $failed.Regions -Image $failed.Image
            $message = (@($State.Subject,$Failure,$detail,'局部截图见 observations.jsonl。') | Where-Object { $_ }) -join ' '
            Write-Information -Tags 'NikkeDiagnostic' -MessageData $message -InformationAction Continue
            return
        }
        $layout = ''
        $location = ''
        $files = [Collections.Generic.List[string]]::new()
        $saveError = ''
        try {
            $original = if ($failed) { $failed } else { $context }
            $crop = $false
            if ($original) {
                [void][IO.Directory]::CreateDirectory($State.Directory)
                $client = $original.Client
                $viewport = $original.Source.Viewport
                if ($viewport -and [Math]::Abs([long]$client.Width * 9 - [long]$client.Height * 16) -gt 16) {
                    $layout = '游戏客户区 {0}×{1}，有效画面 x={2}, y={3}, w={4}, h={5}。' -f
                        $client.Width,$client.Height,($viewport.X - $client.X),($viewport.Y - $client.Y),$viewport.Width,$viewport.Height
                }
                $region = $original.Region
                $bounds = [Drawing.Rectangle]::new(0,0,$original.Image.Width,$original.Image.Height)
                $crop = $failed -and $region.Width -gt 0 -and $region.Height -gt 0 -and $bounds.Contains($region)
            }
            if ($original.CropOnly -and -not $crop) { throw '诊断截图的局部范围超出画面。' }
            $previewFrame = if ($original -and -not $original.CropOnly) {
                if ($crop) { $original }
                elseif ($context -and -not [object]::ReferenceEquals($context.Source,$original.Source)) { $context }
            }
            foreach ($lossless in $true,$false) {
                $frame = if ($lossless) { $original } else { $previewFrame }
                if (-not $frame) { continue }
                $label = $frame.Page -replace '[^\p{L}\p{N}-]', '-'
                if ($crop) {
                    $label += if ($lossless) { '-Crop' } else { '-Preview' }
                }
                $extension = if ($lossless) { 'png' } else { 'jpg' }
                $State.Sequence++
                $filename = '{0:D5}-{1}-{2:HHmmssfff}-{3}x{4}.{5}' -f
                    $State.Sequence,$label,$frame.Captured,$frame.Client.Width,$frame.Client.Height,$extension
                $path = Join-Path $State.Directory $filename
                $saved = $frame.Image
                if ($lossless -and $crop) { $saved = $frame.Image.Clone($region,$frame.Image.PixelFormat) }
                elseif (-not $lossless) {
                    $limit = if ($crop) { 960 } else { 1280 }
                    $width = [Math]::Min($limit, $frame.Image.Width)
                    $height = [Math]::Max(1, [int][Math]::Round($frame.Image.Height * $width / $frame.Image.Width))
                    $saved = [Drawing.Bitmap]::new($frame.Image,$width,$height)
                }
                try {
                    $format = if ($lossless) { [Drawing.Imaging.ImageFormat]::Png } else { [Drawing.Imaging.ImageFormat]::Jpeg }
                    $saved.Save($path,$format)
                }
                finally {
                    if (-not [object]::ReferenceEquals($saved,$frame.Image)) { $saved.Dispose() }
                }
                $files.Add($filename)
                if ($lossless -and $crop) {
                    $location = "识别画面 $($bounds.Width)x$($bounds.Height)，无损局部图 x=$($region.X), y=$($region.Y), w=$($region.Width), h=$($region.Height)。"
                }
            }
        }
        catch { $saveError = "保存截图失败。$($_.Exception.GetBaseException().Message)" }
        $photos = if ($files.Count) { "截图 $($files -join '、')。" }
        $message = (@($State.Subject,$Failure,$detail,$layout,$location,$photos,$saveError) | Where-Object { $_ }) -join ' '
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

function Format-NikkeCaptureStop {
    param($Stop,$Request,[string]$Phase,[string]$Step,[int]$Processed,[int]$Selected)
    $event = if ($Request -and (-not $Stop -or $Stop.Source -ceq 'CancellationRequest')) { $Request } else { $Stop }
    $time = if ($event.Time) { $event.Time } else { [DateTimeOffset]::Now }
    $source = switch -CaseSensitive ($event.Source) {
        'F8' { 'F8' }
        'StopButton' { '界面停止按钮' }
        'WindowClose' { '关闭窗口' }
        'InternalCancellation' { '采集任务内部取消' }
        default { '取消请求' }
    }
    $line = '{0:HH:mm:ss.fff} 停止来源「{1}」。阶段「{2}」。最后步骤「{3}」。已处理妮姬 {4}/{5}。' -f $time,$source,$Phase,$Step,$Processed,$Selected
    if ($Stop.Detail) { $line += ' 原始异常 ' + ($Stop.Detail -replace '\s+', ' ') }
    return $line
}

function Add-NikkeRoleFailureDiagnostics {
    param([Collections.Generic.List[string]]$Messages,$Skipped)
    foreach ($skip in $Skipped) {
        if ($skip.reason -notin @('read_error','unconfirmed')) { continue }
        $detail = if ($skip.detail) { $skip.detail } else { '识别失败。' }
        $failure = "妮姬「$($skip.name)」 $detail"
        if (-not $Messages.Where({ $_.Contains($failure) },'First').Count) {
            $Messages.Add(('{0:HH:mm:ss.fff} {1}' -f [DateTimeOffset]::Now,$failure))
        }
    }
}

function Set-NikkeDiagnosticOutcome {
    param($Run, $Session, [string]$Status, [string]$Code, $StopRequest)
    if ($Run) {
        $Run.Outcome = [ordered]@{ status = $Status; code = $Code; capture = $Session; stopRequest = $StopRequest }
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
    $report = [ordered]@{
        version = [string]$Run.Version; started = $Run.Started.ToString('o'); selected = $Run.Names
        skippedBeforeCapture = $Run.SkippedNames; resourceCapture = $Run.Resources; outcome = $Run.Outcome
    }
    [IO.File]::WriteAllText((Join-Path $Run.Directory 'result.json'),(ConvertTo-Json -InputObject $report -Depth 14 -Compress),$utf8)
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $temporary = Join-Path ([IO.Path]::GetDirectoryName($target)) ('nikke-archive-' + [Guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [IO.Compression.ZipFile]::CreateFromDirectory($Run.Directory,$temporary,[IO.Compression.CompressionLevel]::Optimal,$false)
        if ([IO.File]::Exists($target)) { [IO.File]::Replace($temporary,$target,[NullString]::Value) }
        else { [IO.File]::Move($temporary,$target) }
    }
    finally { if ([IO.File]::Exists($temporary)) { [IO.File]::Delete($temporary) } }
}

function Save-NikkeClosedDiagnosticArchive {
    param($Run,[string]$Directory,[string[]]$Messages)
    if (-not $Run) { return }
    [void][IO.Directory]::CreateDirectory($Directory)
    Save-NikkeDiagnosticArchive $Run (Join-Path $Directory 'NIKKE-diagnostic-last-stop.zip') $Messages
}
