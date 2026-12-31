[CmdletBinding()]
param([string]$Diagnostic, [string]$ProjectRoot)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Test-NikkeLevelReview.ps1') -FixturesOnly
. (Join-Path $PSScriptRoot 'OutpostFixtures.ps1')
if ($ProjectRoot) {
    $project = (Get-Item -LiteralPath $ProjectRoot).FullName
    . (Join-Path $project 'src\AccountResources.ps1')
}
. (Join-Path $project 'src\CatalogPicker.ps1')
. (Join-Path $project 'src\DataCode.ps1')
Add-Type -AssemblyName PresentationFramework
$work = Join-Path $Frames ('outpost-proof-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($work)
$store = Join-Path $work 'proof'
$table = $script:NikkeOutpostTable
Assert-Reading $table.rates.Count 800 '参考表完整'
foreach ($lv in 300..800) {
    $row = Get-NikkeOutpostReference $lv $store
    if ($row.verified -ne ($lv -in 536,554,571,588,589)) { throw "不可预置信任 $lv。" }
    if ($row.full.Count -ne 3 -or $row.base.Count -ne 3) { throw "$lv 缺项。" }
    if ($lv -ge 533) { Assert-Reading @(Get-NikkePredictedRates $lv)[3..5] $row.full.Values "等级 $lv 公式回算" }
}
Assert-Reading (Get-NikkeOutpostReference 300).full.Values '722/6731/65' '重点范围下界'
Assert-Reading (Get-NikkeOutpostReference 315).full.Values '741/6969/67' '争议等级按国服参考'
Assert-Reading (Get-NikkeOutpostReference 800).full.Values '1320/13643/125' '表尾'
Assert-Reading (Get-NikkeOutpostReference 801).full.Values '1321/13656/125' '外推'
Assert-Reading (Get-NikkeOutpostReference 1000).full.Values '1541/16055/141' '四位等级外推'
if ((Get-NikkeOutpostReference 0) -or (Get-NikkeOutpostReference 10000)) { throw '错误等级被接受。' }

$im = [Drawing.Bitmap]::new((Join-Path $Frames 'v019-resources\live-outpost.png'))
try {
    $notice=@{}
    Assert-Reading (Read-NikkeOutpostRates $im $null $notice $store).Values '1081/10963/107' '589 正常'
    if ($notice.correction) { throw '正常时不应提示校正。' }
    foreach ($lv in 300,315,800,801,1000) {
        Set-TestTitle $im $lv
        foreach ($t in 165,205) { Assert-Reading ([NikkeCollector.LevelVision]::OutpostLevel($im,$t)) $lv "合成等级 $lv" }
    }
    # A corrected frame must not count as a verification, even above 800.
    Set-TestTitle $im 801
    Assert-Reading (Read-NikkeOutpostRates $im $null $notice $store).Values '1321/13656/125' '首次不吻合按等级校正'
    Assert-Reading $notice.correction.items.Count 3 '列出三项校正'
    if ((Get-NikkeOutpostReference 801 $store).verified) { throw '首次不吻合被提升。' }
    Copy-RateCrop $im
    $expected = @(1321,13656,125)
    foreach ($i in 0..2) { Set-TestNumber $im $i $expected[$i] }
    Assert-Reading (Read-NikkeOutpostRates $im $null $notice $store).Values $expected '801 首次独立吻合'
    $verified = Get-NikkeOutpostReference 801 $store
    Assert-Reading $verified.proof 'local' '实测落盘'
    if ($notice.correction) { throw '独立命中不应提示校正。' }
    Set-TestNumber $im 0 '1301'
    Assert-Reading (Read-NikkeOutpostRates $im $null $notice $store).Values $expected '已实测优先'
    if ($notice.correction) { throw '已验证等级重复核对了产出。' }
    & {
        function Read-NikkeOutpostLabels { throw '已验证等级不应调用产出识别。' }
        Assert-Reading (Read-NikkeOutpostRates $im $null $notice $store).Values $expected '直接复用本机实测'
    }
    $unverified = Join-Path $work 'fresh'
    $notice=@{}
    Assert-Reading (Read-NikkeOutpostRates $im $null $notice $unverified).Values $expected '同等级新存储'
    Assert-Reading @($notice.correction.level,$notice.correction.items[0].name,$notice.correction.items[0].value) '801/信用点/1321' '单项校正'
    if (-not $notice.correction -or (Get-NikkeOutpostReference 801 $unverified).verified) { throw '跨目录污染。' }
    [IO.File]::WriteAllText($verified.path,'cn/full/1/other/801/1321/13656/125')
    if ((Get-NikkeOutpostReference 801 $store).verified) { throw '过期记录被接受。' }
    Set-TestNumber $im 0 '1321'
    Assert-Reading (Read-NikkeOutpostRates $im $null $notice $store).Values $expected '重新核验'
    if (-not (Get-NikkeOutpostReference 801 $store).verified) { throw '无法替换过期记录。' }
    $invalidStore = Join-Path $work 'not-a-directory'
    [IO.File]::WriteAllText($invalidStore,'test')
    Assert-Reading (Read-NikkeOutpostRates $im $null $notice $invalidStore).Values $expected '无法保存实测时保留读数'
    if ((Get-NikkeOutpostReference 801 $invalidStore).verified) { throw '未写入成功仍被标为通过。' }
    $faint = $im.Clone()
    try {
        Paint-Box $faint ([Drawing.Color]::Black) 1575 710 14 27
        Assert-Refused { Read-NikkeOutpostLabels $faint } '单位'
        Assert-Reading (Read-NikkeOutpostRates $faint $null $notice $unverified).Values $expected '缺单位按等级录入'
        if (-not $notice.correction -or (Get-NikkeOutpostReference 801 $unverified).verified) { throw '缺单位不允许实测通过。' }
    } finally { $faint.Dispose() }
    foreach ($i in 0..2) { Set-TestNumber $im $i @(1100,12000,108)[$i] }
    Assert-Reading (Read-NikkeOutpostLabels $im).Values '1100/12000/108' '原始非满加成'
    Assert-Reading (Read-NikkeOutpostRates $im $null $notice $unverified).Values $expected '按满加成口径录入'
    if ($notice.correction.items.Count -ne 3 -or (Get-NikkeOutpostReference 801 $unverified).verified) { throw '校正误标实测。' }
} finally { $im.Dispose() }
'参考表、外推、首次独立验证、重载、冲突、失效与加成检查通过。'

# Load just the dialog setup. No top-level startup, online checks, hotkeys
# or native SaveFileDialog are invoked in a replay.
$ast = [Management.Automation.Language.Parser]::ParseFile((Join-Path $project 'NikkeCollector.ps1'),[ref]$null,[ref]$null)
$definition = $ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq 'Initialize-NikkeOutpostCorrection' }
. ([scriptblock]::Create($definition.Extent.Text))
function Save-NikkeCaptureDiagnostic {
    param($Owner,[switch]$PassThru)
    if (-not $PassThru -or $Owner -ne $window) { throw '诊断包窗口父子关系不正确。' }
    if ($script:cancelSave) { return }
    Save-NikkeDiagnosticArchive $script:diagnosticRun $destination @('回放')
    return [IO.Path]::GetFileName($destination)
}
if (-not $Diagnostic) { '未指定实拍包，跳过 588 级实拍回放。'; return }
foreach ($id in 116,117) {
    $im=Get-OutpostDiagnosticFrame $Diagnostic $id
    $previousVerified=$table.cnVerifiedFull
    $table.cnVerifiedFull=@($previousVerified | Where-Object { $_ -ne 588 })
    $script:diagnosticRun=New-NikkeDiagnosticRun ([version]'0.6.0') 0 $true
    $script:NikkeCaptureDiagnostics=@{Directory=(Join-Path $script:diagnosticRun.Directory 'resources'); Sequence=0}
    try {
        $notice=@{}
        $rates=Read-NikkeOutpostRates $im (New-TestFrame $im $id) $notice $store
        Assert-Reading $rates.Values '1080/10950/107' "实拍帧 $id"
        Assert-Reading $notice.correction.items.name '信用点/战斗数据辑' '仅提示异常项目'
        $record = Get-Content $script:NikkeCaptureDiagnostics.ObservationPath -Encoding UTF8 -Tail 1 | ConvertFrom-Json
        Assert-Reading @($record.frameId,$record.read.reason,$record.images.Count,$record.read.primary.credit) "$id/corrected-by-level/4/1000" '同帧原始诊断'
        Assert-Reading $record.read.strokes.credit.stroke '?080/?080' '信用点中横'
        Assert-Reading $record.read.strokes.battleData.stroke '?0950/?0950' '战斗数据辑中横与侧边'
        if ((Get-NikkeOutpostReference 588 $store).verified) { throw '校正值被误用作实测证据。' }
        $result=[pscustomobject]@{outpost=$rates;synchronizerLevel=582;materials=@{credit=1;battleData=2;coreDust=3};consumables=@()}
        $code=New-NikkeResourceCode $result
        $result | Add-Member NoteProperty outpostCorrection $notice.correction
        Assert-Reading (New-NikkeResourceCode $result) $code '提示数据不改变资源码'
        if ($code -cnotlike 'NKR1.*') { throw '校正未产生资源码。' }
        Set-NikkeDiagnosticOutcome $script:diagnosticRun @{Resources=$result} '采集完成' $code $null
        $destination=Join-Path $work "replay-$id.zip"
        $window=Read-NikkeWindow (Join-Path $project 'src\NikkeOutpostCorrection.xaml')
        Initialize-NikkeOutpostCorrection $window $notice.correction
        $window.Content.Measure([Windows.Size]::new(480,[double]::PositiveInfinity))
        $window.Content.Arrange([Windows.Rect]::new(0,0,480,$window.Content.DesiredSize.Height))
        $window.Content.UpdateLayout()
        Assert-Reading $window.FindName('CorrectionItems').ItemsSource.Value '588 级/1080/10950' '校正明细'
        if ($id -eq 116) {
            $preview = [Windows.Media.Imaging.RenderTargetBitmap]::new(480,[int]$window.Content.DesiredSize.Height,96,96,[Windows.Media.PixelFormats]::Pbgra32)
            $preview.Render($window.Content)
            $encoder = [Windows.Media.Imaging.PngBitmapEncoder]::new()
            $encoder.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($preview))
            $file = [IO.File]::Create((Join-Path $work 'correction.png'))
            try { $encoder.Save($file) } finally { $file.Dispose() }
        }
        $button=$window.FindName('SaveCorrection')
        $script:cancelSave=$true
        $button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        if (Test-Path -LiteralPath $destination) { throw '取消保存产生了文件。' }
        $script:cancelSave=$false
        $button.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        Assert-Reading $window.FindName('SavedPanel').Visibility 'Visible' '保存完成'
        Assert-Reading $window.FindName('SavedFile').Text "replay-$id.zip" '保存文件名'
        $saved = [IO.Compression.ZipFile]::OpenRead($destination)
        try {
            $files=@($saved.Entries | ForEach-Object {$_.FullName.Replace('\','/')})
            foreach ($file in @('result.json','resources/observations.jsonl') + @($record.images.file)) {
                if ($file -notin $files) { throw "缺少 $file" }
            }
        } finally { $saved.Dispose() }
        "588 级第 $id 帧的原始笔画、校正明细、保存诊断 ZIP 和资源码通过。"
    } finally {
        $im.Dispose()
        $table.cnVerifiedFull=$previousVerified
        if ($window) { $window.Close() }
        $script:NikkeCaptureDiagnostics=$null
        Remove-NikkeDiagnosticRun $script:diagnosticRun
    }
}
