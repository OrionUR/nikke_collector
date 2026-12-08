$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\CaptureDiagnostics.ps1')
$run = New-NikkeDiagnosticRun ([version]'0.3.4') 18 $true
$file = Join-Path $PSScriptRoot ('frames\diagnostics-' + [Guid]::NewGuid().ToString('N') + '.zip')
$null = New-Item -ItemType Directory -Path (Split-Path $file) -Force
$image = [Drawing.Bitmap]::new(1400,800)
$color = [Drawing.Color]::FromArgb(13,75,201)
$image.SetPixel(20,20,$color)
try {
    $characters = @{ Directory = (Join-Path $run.Directory 'characters'); Sequence = 0; WriteFailed = $false }
    $resources = @{ Directory = (Join-Path $run.Directory 'resources'); Sequence = 0; WriteFailed = $false }
    [void][IO.Directory]::CreateDirectory($characters.Directory)
    [void][IO.Directory]::CreateDirectory($resources.Directory)
    $frame = @{ Image = $image; Client = [Drawing.Rectangle]::new(0,0,1400,800) }
    $context = @{ Image = $image; Client = $frame.Client }
    $entries = @(& {
        Start-NikkeDiagnosticScope $characters '采集成功的妮姬'
        Write-NikkeDiagnosticFrame $characters $frame 'SuccessfulRole'
        Start-NikkeDiagnosticScope $characters '妮姬「索林：霜之旅票」'
        Write-NikkeDiagnosticFrame $characters $frame 'SupersededContext'
        Write-NikkeDiagnosticFrame $characters $context 'Equipment'
        Write-NikkeDiagnosticFrame $characters $frame 'Read-Skills' -Failure
        Complete-NikkeDiagnosticScope $characters '第 2 个技能无法确认。'
        Start-NikkeDiagnosticScope $characters '下一名妮姬'
        Write-NikkeDiagnosticFrame $characters $frame 'NextSuccessfulRole'
        Complete-NikkeDiagnosticScope $characters

        Start-NikkeDiagnosticScope $resources '读取防御前哨基地'
        Write-NikkeDiagnosticFrame $resources $frame 'Outpost'
        Write-NikkeDiagnosticFrame $resources $frame 'Read-Outpost' -Failure
        Complete-NikkeDiagnosticScope $resources '产出无法确认。'
    } 6>&1)
    if ($entries.Count -ne 2 -or @($entries | Where-Object { 'NikkeDiagnostic' -in $_.Tags }).Count -ne 2) {
        throw '诊断流应只包含两项失败。'
    }
    Save-NikkeDiagnosticArchive $run $file @($entries | ForEach-Object { $_.MessageData })
    $zip = [IO.Compression.ZipFile]::OpenRead($file)
    try {
        if ($zip.Entries.Count -ne 5 -or -not $zip.GetEntry('run.txt') -or -not $zip.GetEntry('capture.log')) {
            throw '诊断包应包含清单、日志、两张失败截图和一个上下文预览。'
        }
        $failure = $zip.Entries | Where-Object FullName -match '^characters[/\\]00001-Read-Skills-.*-1400x800\.png$'
        $preview = $zip.Entries | Where-Object FullName -match '^characters[/\\]00002-Equipment-.*-1400x800\.jpg$'
        if (-not $failure -or -not $preview -or
            -not ($zip.Entries.FullName -match '^resources[/\\]00001-Read-Outpost-.*-1400x800\.png$')) {
            throw '诊断包未按采集阶段保存失败截图和必要的上下文图片。'
        }
        foreach ($entry in $failure,$preview) {
            $stream = $entry.Open()
            try {
                $saved = [Drawing.Bitmap]::new($stream)
                try {
                    if ($entry -eq $failure -and ($saved.Width -ne $image.Width -or $saved.GetPixel(20,20).ToArgb() -ne $color.ToArgb())) {
                        throw '失败截图没有保留原始像素。'
                    }
                    if ($entry -eq $preview -and $saved.Width -ne 1280) { throw '上下文图片未缩小。' }
                }
                finally { $saved.Dispose() }
            }
            finally { $stream.Dispose() }
        }
        $reader = [IO.StreamReader]::new($zip.GetEntry('capture.log').Open())
        try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if ($text -cnotmatch '索林：霜之旅票.*第 2 个技能' -or $text -cnotmatch '防御前哨基地.*产出无法确认' -or
            $text -match '成功的妮姬|下一名妮姬|SupersededContext') { throw '诊断日志缺少失败原因或混入成功记录。' }
    }
    finally { $zip.Dispose() }
}
finally {
    $image.Dispose()
    Remove-NikkeDiagnosticRun $run
}
if (Test-Path -LiteralPath $run.Directory) { throw '本轮诊断暂存目录未清理。' }
'诊断 ZIP 验证通过，包含两项失败日志、原始失败截图和去重后的上下文预览。'
