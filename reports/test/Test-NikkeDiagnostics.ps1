$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\CaptureDiagnostics.ps1')
$run = New-NikkeDiagnosticRun ([version]'0.3.7') 18 $true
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
    $region = [Drawing.Rectangle]::new(16,14,67,44)
    $entries = @(& {
        Start-NikkeDiagnosticScope $characters '采集成功的妮姬'
        Write-NikkeDiagnosticFrame $characters $frame 'SuccessfulRole'
        Start-NikkeDiagnosticScope $characters '妮姬「索林：霜之旅票」'
        Write-NikkeDiagnosticFrame $characters $frame 'SupersededContext'
        Write-NikkeDiagnosticFrame $characters $context 'Equipment'
        Write-NikkeDiagnosticFrame $characters $frame 'Read-Skills' -Failure -Region $region
        Complete-NikkeDiagnosticScope $characters '第 2 个技能无法确认。'
        Start-NikkeDiagnosticScope $characters '下一名妮姬'
        Write-NikkeDiagnosticFrame $characters $frame 'NextSuccessfulRole'
        Complete-NikkeDiagnosticScope $characters

        Start-NikkeDiagnosticScope $resources '读取防御前哨基地'
        Write-NikkeDiagnosticFrame $resources $frame 'Read-Outpost' -Failure -Region $region
        Complete-NikkeDiagnosticScope $resources '产出无法确认。'
        Start-NikkeDiagnosticScope $resources '等待原物品栏'
        Write-NikkeDiagnosticFrame $resources $frame 'Inventory'
        Write-NikkeDiagnosticFrame $resources $frame 'Waiting-Inventory' -Failure
        Complete-NikkeDiagnosticScope $resources '页面无法确认。'
    } 6>&1)
    if ($entries.Count -ne 3 -or @($entries | Where-Object { 'NikkeDiagnostic' -in $_.Tags }).Count -ne 3) {
        throw '诊断流应只包含三项失败。'
    }
    Save-NikkeDiagnosticArchive $run $file @($entries | ForEach-Object { $_.MessageData })
    $zip = [IO.Compression.ZipFile]::OpenRead($file)
    try {
        if ($zip.Entries.Count -ne 7 -or -not $zip.GetEntry('run.txt') -or -not $zip.GetEntry('capture.log')) {
            throw '诊断包应包含清单、日志、两组局部图与缩略图，以及一张页面失败整图。'
        }
        $crops = @($zip.Entries | Where-Object FullName -match '^(characters[/\\]00001-Read-Skills|resources[/\\]00001-Read-Outpost)-Crop-.*-1400x800\.png$')
        $previews = @($zip.Entries | Where-Object FullName -match '^(characters[/\\]00002-Read-Skills|resources[/\\]00002-Read-Outpost)-Preview-.*-1400x800\.jpg$')
        $original = $zip.Entries | Where-Object FullName -match '^resources[/\\]00003-Waiting-Inventory-.*-1400x800\.png$'
        if ($crops.Count -ne 2 -or $previews.Count -ne 2 -or -not $original) {
            throw '诊断包未按采集阶段保存失败截图和必要的上下文图片。'
        }
        foreach ($entry in ($crops + $previews + $original)) {
            $stream = $entry.Open()
            try {
                $saved = [Drawing.Bitmap]::new($stream)
                try {
                    if ($entry -in $crops -and ($saved.Size -ne $region.Size -or
                        $saved.GetPixel((20 - $region.X),(20 - $region.Y)).ToArgb() -ne $color.ToArgb())) {
                        throw '局部图的范围或原始像素不符。'
                    }
                    if ($entry -eq $original -and ($saved.Size -ne $image.Size -or $saved.GetPixel(20,20).ToArgb() -ne $color.ToArgb())) {
                        throw '页面失败截图未保留整张原图。'
                    }
                    if ($entry -in $previews -and $saved.Width -ne 960) { throw '页面缩略图尺寸不符。' }
                }
                finally { $saved.Dispose() }
            }
            finally { $stream.Dispose() }
        }
        $reader = [IO.StreamReader]::new($zip.GetEntry('capture.log').Open())
        try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if ($text -cnotmatch '索林：霜之旅票.*第 2 个技能' -or $text -cnotmatch '防御前哨基地.*产出无法确认' -or
            @([regex]::Matches($text,'识别画面 1400x800，无损局部图 x=16, y=14, w=67, h=44')).Count -ne 2 -or
            $text -match '成功的妮姬|下一名妮姬|SupersededContext') { throw '诊断日志缺少失败原因或混入成功记录。' }
    }
    finally { $zip.Dispose() }
}
finally {
    $image.Dispose()
    Remove-NikkeDiagnosticRun $run
}
if (Test-Path -LiteralPath $run.Directory) { throw '本轮诊断暂存目录未清理。' }
'诊断 ZIP 验证通过，妮姬和资源字段保留无损局部图及缩略图，页面失败保留整帧。'
