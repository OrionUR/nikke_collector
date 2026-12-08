$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\CaptureDiagnostics.ps1')
$run = New-NikkeDiagnosticRun ([version]'0.1.12') 18 $true
$file = Join-Path $PSScriptRoot ('frames\diagnostics-' + [Guid]::NewGuid().ToString('N') + '.zip')
$null = New-Item -ItemType Directory -Path (Split-Path $file) -Force
$image = [Drawing.Bitmap]::new(40,32)
try {
    $phase = Join-Path $run.Directory 'characters'
    [void][IO.Directory]::CreateDirectory($phase)
    $writer = @{ Directory = $phase; Sequence = 0; WriteFailed = $false }
    $frame = @{ Image = $image; Client = [Drawing.Rectangle]::new(0,0,2560,1440) }
    Write-NikkeDiagnosticFrame $writer $frame 'SearchQuery'
    Write-NikkeDiagnosticFrame $writer $frame 'Waiting-Equipment' -Failure
    Save-NikkeDiagnosticArchive $run $file @('正在搜索 莉贝雷利奥','等待装备页超时')
    $zip = [IO.Compression.ZipFile]::OpenRead($file)
    try {
        if ($zip.Entries.Count -ne 4 -or -not $zip.GetEntry('run.txt') -or -not $zip.GetEntry('capture.log')) {
            throw '诊断包未包含运行信息和日志。'
        }
        if (-not ($zip.Entries.FullName -match '^characters[/\\]00001-SearchQuery-.*-2560x1440\.jpg$') -or
            -not ($zip.Entries.FullName -match '^characters[/\\]00002-Waiting-Equipment-.*-2560x1440\.png$')) {
            throw '诊断包未同时保存常规页面和失败图片。'
        }
        $reader = [IO.StreamReader]::new($zip.GetEntry('capture.log').Open())
        try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if ($text -cnotmatch '莉贝雷利奥' -or $text -cnotmatch '等待装备页超时') { throw '日志编码或顺序无法复核。' }
    }
    finally { $zip.Dispose() }
}
finally {
    $image.Dispose()
    Remove-NikkeDiagnosticRun $run
}
if (Test-Path -LiteralPath $run.Directory) { throw '本轮诊断暂存目录未清理。' }
'诊断 ZIP 验证通过，包含 UTF-8 日志、运行信息、常规截图和失败截图。'
