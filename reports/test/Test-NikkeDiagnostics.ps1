$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\CaptureDiagnostics.ps1')
. (Join-Path $project 'src\CaptureSession.ps1')
. (Join-Path $project 'src\Search.ps1')
$run = New-NikkeDiagnosticRun ([version]'0.3.7') 18 $true
$captureRoot = Join-Path $PSScriptRoot ('frames\diagnostics-' + [Guid]::NewGuid().ToString('N'))
$file = Join-Path $captureRoot 'NIKKE-diagnostic-last-stop.zip'
$null = New-Item -ItemType Directory -Path (Split-Path $file) -Force
$image = [Drawing.Bitmap]::new(1400,800)
$searchImage = [Drawing.Bitmap]::new(2560,1440)
$color = [Drawing.Color]::FromArgb(13,75,201)
$image.SetPixel(20,20,$color)
$searchImage.SetPixel(1050,410,$color)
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

        $script:NikkeCaptureDiagnostics = $characters
        Start-NikkeDiagnosticScope $characters '搜索「莉贝雷利奥」'
        $searchFrame = @{ Image = $searchImage; Client = [Drawing.Rectangle]::new(0,0,1920,1080) }
        Write-NikkeSearchInputEvidence $searchFrame '预期「莉贝雷利奥」。输入方式 Unicode 模拟按键。搜索框 OCR「?????」。'
        Complete-NikkeDiagnosticScope $characters '搜索输入未确认时停止采集。'

        Start-NikkeDiagnosticScope $resources '读取防御前哨基地'
        Write-NikkeDiagnosticFrame $resources $frame 'Read-Outpost' -Failure -Region $region
        Complete-NikkeDiagnosticScope $resources '产出无法确认。'
        Start-NikkeDiagnosticScope $resources '等待原物品栏'
        Write-NikkeDiagnosticFrame $resources $frame 'Inventory'
        Write-NikkeDiagnosticFrame $resources $frame 'Waiting-Inventory' -Failure
        Complete-NikkeDiagnosticScope $resources '页面无法确认。'
    } 6>&1)
    if ($entries.Count -ne 4 -or @($entries | Where-Object { 'NikkeDiagnostic' -in $_.Tags }).Count -ne 4) {
        throw '诊断流应只包含四项失败证据。'
    }
    $requestTime = [DateTimeOffset]::new(2026,12,10,13,33,53,411,[TimeSpan]::FromHours(8))
    $cancelled = [Threading.CancellationTokenSource]::new()
    try {
        $cancelled.Cancel()
        $interrupted = Invoke-NikkeCaptureSession { throw '取消后仍尝试启动采集。' } @('莉贝雷利奥') -Cancellation $cancelled.Token 6>$null
    } finally { $cancelled.Dispose() }
    $button = @{ Source = 'StopButton'; Time = $requestTime }
    $close = @{ Source = 'WindowClose'; Time = $requestTime }
    $buttonLog = Format-NikkeCaptureStop $interrupted.Stop $button '妮姬采集' '核对搜索框中的「莉贝雷利奥」' 0 31
    $closeLog = Format-NikkeCaptureStop $interrupted.Stop $close '资源采集' '读取仓库' 12 12
    $internal = Invoke-NikkeCaptureSession { throw [Threading.Tasks.TaskCanceledException]::new('模拟输入任务中止') } @('莉贝雷利奥') 6>$null
    $internalLog = Format-NikkeCaptureStop $internal.Stop $null '妮姬采集' '打开搜索页' 0 31
    if ($buttonLog -cnotmatch '^13:33:53.411.*界面停止按钮.*妮姬采集.*核对搜索框.*0/31' -or
        $closeLog -cnotmatch '关闭窗口.*资源采集.*读取仓库.*12/12' -or
        $internalLog -cnotmatch '采集任务内部取消.*TaskCanceledException.*模拟输入任务中止') {
        throw '停止日志缺少来源、触发时间、最后步骤、数量或原始内部异常。'
    }
    $messages = [Collections.Generic.List[string]]::new()
    $messages.AddRange([string[]](@($entries | ForEach-Object MessageData) + @($buttonLog)))
    $skipped = @(
        @{ name = '索林：霜之旅票'; reason = 'read_error'; detail = '第 2 个技能无法确认。' }
        @{ name = '模拟身份异常'; reason = 'unconfirmed'; detail = '详情姓名与目标不一致。' }
        @{ name = '模拟普通跳过'; reason = 'not_in_roster'; detail = '已拥有列表中未找到该角色名称。' }
    )
    Add-NikkeRoleFailureDiagnostics $messages $skipped
    Add-NikkeRoleFailureDiagnostics $messages $skipped
    Save-NikkeClosedDiagnosticArchive $run $captureRoot ($messages.ToArray() + '上一份日志')
    Save-NikkeClosedDiagnosticArchive $run $captureRoot $messages.ToArray()
    $zip = [IO.Compression.ZipFile]::OpenRead($file)
    try {
        if ($zip.Entries.Count -ne 9 -or -not $zip.GetEntry('run.txt') -or -not $zip.GetEntry('capture.log') -or
            -not $zip.GetEntry('result.json')) {
            throw '诊断包缺少本轮结果、运行清单、日志或原有失败证据。'
        }
        $crops = @($zip.Entries | Where-Object FullName -match '^(characters[/\\]00001-Read-Skills|resources[/\\]00001-Read-Outpost)-Crop-.*-1400x800\.png$')
        $previews = @($zip.Entries | Where-Object FullName -match '^(characters[/\\]00002-Read-Skills|resources[/\\]00002-Read-Outpost)-Preview-.*-1400x800\.jpg$')
        $original = $zip.Entries | Where-Object FullName -match '^resources[/\\]00003-Waiting-Inventory-.*-1400x800\.png$'
        $search = @($zip.Entries | Where-Object FullName -match 'SearchInputMismatch')
        if ($crops.Count -ne 2 -or $previews.Count -ne 2 -or -not $original -or $search.Count -ne 1 -or
            $search[0].FullName -cnotmatch '^characters[/\\]00003-SearchInputMismatch-Crop-.*-1920x1080\.png$') {
            throw '诊断包未按采集阶段保存失败截图和必要的上下文图片。'
        }
        foreach ($entry in ($crops + $previews + $original + $search)) {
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
                    if ($entry -in $search -and ($saved.Width -ne 590 -or $saved.Height -ne 74 -or
                        $saved.GetPixel(76,29).ToArgb() -ne $color.ToArgb())) { throw '搜索框局部图范围或像素不符。' }
                }
                finally { $saved.Dispose() }
            }
            finally { $stream.Dispose() }
        }
        $reader = [IO.StreamReader]::new($zip.GetEntry('capture.log').Open())
        try { $text = $reader.ReadToEnd() } finally { $reader.Dispose() }
        if (@([regex]::Matches($text,'索林：霜之旅票.*第 2 个技能')).Count -ne 1 -or
            @([regex]::Matches($text,'模拟身份异常.*详情姓名与目标不一致')).Count -ne 1 -or
            $text -cnotmatch '防御前哨基地.*产出无法确认' -or
            @([regex]::Matches($text,'识别画面 1400x800，无损局部图 x=16, y=14, w=67, h=44')).Count -ne 2 -or
            $text -cnotmatch '搜索输入未确认时停止采集.*莉贝雷利奥.*Unicode 模拟按键.*\?{5}' -or
            $text -cnotmatch '13:33:53.411.*停止来源「界面停止按钮」.*核对搜索框.*0/31' -or
            $text -match '成功的妮姬|下一名妮姬|SupersededContext|模拟普通跳过|上一份日志') { throw '诊断日志缺少失败原因或混入其他运行记录。' }
    }
    finally { $zip.Dispose() }
}
finally {
    $image.Dispose()
    $searchImage.Dispose()
    Remove-NikkeDiagnosticRun $run
}
if (Test-Path -LiteralPath $run.Directory) { throw '本轮诊断暂存目录未清理。' }
'诊断 ZIP 验证通过，覆盖旧的妮姬及资源证据、仅保存搜索框局部图、停止来源和进度、内部取消异常。'
