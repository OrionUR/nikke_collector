[CmdletBinding()]
param([string]$Diagnostic, [string]$ProjectRoot, [ValidateSet(560,564)][int]$ExpectedLevel=560)
$ErrorActionPreference = 'Stop'
if (-not $ProjectRoot) { $ProjectRoot = Split-Path (Split-Path $PSScriptRoot) }
. (Join-Path $ProjectRoot 'src\Initialize.ps1')
. (Join-Path $ProjectRoot 'src\AccountResources.ps1')
. (Join-Path $PSScriptRoot 'ResourceFixtures.ps1')

function Assert-LevelVote([Drawing.Bitmap]$Image, [string[]]$Texts, [int]$Expected) {
    # Mock only OCR responses, including the optional extra scales. Segmentation and stroke checks use the actual pixels.
    $answers = [Collections.Generic.Queue[string]]::new($Texts)
    function Read-NikkeText { if ($answers.Count) { $answers.Dequeue() } else { '' } }
    try { $value = Read-NikkeSynchronizerLevel $Image }
    catch {
        if ($Expected -or $_.Exception.Message -notmatch '^(无法确认首位妮姬的同步器等级|同步器等级的金色笔画对比度不足)') { throw }
        return
    }
    if (-not $Expected -or $value -ne $Expected) { throw "OCR $($Texts -join '/') 期望 $Expected，实际 $value。" }
}

# Gold 110 with a white /200 suffix. A faint middle stroke must veto a zero too.
$sample = [Drawing.Bitmap]::new(2560,1440)
$g = [Drawing.Graphics]::FromImage($sample)
$faint = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(115,90,40))
try {
    $g.Clear([Drawing.Color]::Black)
    foreach ($x in 2176,2189) { $g.FillRectangle([Drawing.Brushes]::Gold,$x,333,4,22) }
    $g.FillRectangle([Drawing.Brushes]::Gold,2202,333,16,22)
    $g.FillRectangle([Drawing.Brushes]::Black,2205,336,10,16)
    $g.DrawString('/200',[Drawing.SystemFonts]::DefaultFont,[Drawing.Brushes]::White,2220,334)
    Assert-LevelVote $sample @('11D','11囗','11D','','') 110
    Assert-LevelVote $sample @('110','11D','11囗','','') 110
    Assert-LevelVote $sample @('11O','11d','11o','','') 110
    Assert-LevelVote $sample @('11D','11O','118','','') 0
    Assert-LevelVote $sample @('110','','','','','110','110') 110
    Assert-LevelVote $sample @('110','','','','','110') 0
    Assert-LevelVote $sample @('11D','','','','') 0
    Assert-LevelVote $sample @('11D','11D','12囗','','') 0
    Assert-LevelVote $sample @('11D','11囗','118','','') 0
    Assert-LevelVote $sample @('1D','1D','11D/200','11D/200','') 0
    Assert-LevelVote $sample @('1D0','1D0','D10','D10','') 0
    $g.FillRectangle($faint,2205,342,10,4)
    Assert-LevelVote $sample @('11D','11囗','11D','','') 0
    $g.FillRectangle([Drawing.Brushes]::Gold,2205,342,10,4)
    Assert-LevelVote $sample @('11D','11囗','11D','','') 0
    Assert-LevelVote $sample @('118','118','11囗','11D','') 118
    Assert-LevelVote $sample @('118','118','110','118','') 118
    Assert-LevelVote $sample @('118','118','110','110','') 0
    Assert-LevelVote $sample @('110','110','110','110','110') 0
    Assert-LevelVote $sample @('11日','11旦','118','','') 118

    $area=[Drawing.Rectangle]::new(2167,320,124,47)
    $normal=[NikkeCollector.ResourceVision]::DigitThresholds($sample,$area,'Gold')
    $g.Clear([Drawing.Color]::Black)
    $brush=[Drawing.SolidBrush]::new([Drawing.Color]::FromArgb(166,129,21))
    try {
        foreach ($x in 2176,2189) { $g.FillRectangle($brush,$x,333,4,22) }
        $g.FillRectangle($brush,2202,333,16,22)
        $g.FillRectangle([Drawing.Brushes]::Black,2205,336,10,16)
        $dim=[NikkeCollector.ResourceVision]::DigitThresholds($sample,$area,'Gold')
        if ($dim.Count -ne 4 -or $dim[1] -ge $normal[1]) { throw '低亮度下未调整分割阈值。' }
        Assert-LevelVote $sample @('11D','11囗','11D','','') 110
    } finally { $brush.Dispose() }
    $g.Clear([Drawing.Color]::Black)
    $g.FillRectangle([Drawing.Brushes]::Red,2215,333,18,22)
    $g.DrawString('/200',[Drawing.SystemFonts]::DefaultFont,[Drawing.Brushes]::White,2240,334)
    Assert-LevelVote $sample @('200','200','200','200','200') 0

    # Same top and bottom, different openings. Test the pixel reader without OCR.
    foreach ($digit in '0','5','6','8','9') {
        $g.Clear([Drawing.Color]::Black)
        $g.FillRectangle([Drawing.Brushes]::Gold,2202,333,16,22)
        $g.FillRectangle([Drawing.Brushes]::Black,2205,336,10,16)
        if ($digit -ne '0') { $g.FillRectangle([Drawing.Brushes]::Gold,2205,342,10,4) }
        if ($digit -in '5','6') { $g.FillRectangle([Drawing.Brushes]::Black,2215,336,3,6) }
        if ($digit -in '5','9') { $g.FillRectangle([Drawing.Brushes]::Black,2202,346,3,6) }
        $glyph=[NikkeCollector.ResourceVision]::Digits($sample,$area,'Gold',90,13)[0]
        if ([string][NikkeCollector.ResourceVision]::RateStroke($sample,$glyph,'Gold') -cne $digit) {
            throw "$digit 原始开口或笔画不符。"
        }
    }
    '已验证末位 0、正常数字、读数冲突、位数、白色后缀及中横笔画。'
}
finally { $faint.Dispose(); $g.Dispose(); $sample.Dispose() }

if (-not $Diagnostic) { return }
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead((Get-Item -LiteralPath $Diagnostic).FullName)
try {
    $entries = @{}
    foreach ($entry in $zip.Entries) { $entries[$entry.FullName.Replace('\','/')] = $entry }
    $reader = [IO.StreamReader]::new($entries['resources/observations.jsonl'].Open())
    try {
        $rows = @(while ($null -ne ($line = $reader.ReadLine())) {
            $row = $line | ConvertFrom-Json
            if ($row.field -ceq '同步器等级') { $row }
        })
    }
    finally { $reader.Dispose() }
    $ids = if ($ExpectedLevel -eq 560) { '110,111' } else { '405,406' }
    if (($rows.frameId -join ',') -cne $ids) { throw "需要 $ExpectedLevel 级诊断包的首次和重试两帧。" }
    $widths = @(1280,1366,1440,1536,1600,1728,1920,2048,2133,2304,2414,2469,2560,2880,3200,3840)
    $widths += @(0..39 | ForEach-Object { 1288 + 32 * $_ })
    foreach ($row in $rows) {
        $ref = $row.images[0]
        $stream = $entries[$ref.file].Open()
        $image = [Drawing.Bitmap]::new(2560,1440)
        try {
            $crop = [Drawing.Bitmap]::new($stream)
            $g = [Drawing.Graphics]::FromImage($image)
            try {
                if (($ref.area -join ',') -ne '2145,302,174,84' -or $crop.Width -ne 174 -or $crop.Height -ne 84) {
                    throw '同步器等级截图尺寸或位置不符。'
                }
                # Crops can be 144 DPI. Copy the stored pixels without DPI scaling.
                $g.DrawImage($crop,[Drawing.Rectangle]::new(2145,302,174,84),0,0,174,84,[Drawing.GraphicsUnit]::Pixel)
            }
            finally { $g.Dispose(); $crop.Dispose() }
            if ($ExpectedLevel -eq 564) {
                Assert-LevelVote $image @('s64','564','','','','564') 564
                Assert-LevelVote $image @('s64','564','','','','04,','564') 564
                Assert-LevelVote $image @('s64','564','','','') 0
                Assert-LevelVote $image @('s64','S64','','','','s64') 0
                Assert-LevelVote $image @('S64','','','','') 0
                Assert-LevelVote $image @('s64','564','584','','') 0
            } else {
                Assert-LevelVote $image @('56D','56O','560','','') 560
            }
            foreach ($width in $widths) {
                $view = Get-FixtureView $image $width
                try {
                    $level = Read-NikkeSynchronizerLevel $view
                    if ($level -ne $ExpectedLevel) { throw "第 $($row.frameId) 帧 $width px 同步器等级为 $level。" }
                }
                finally { $view.Dispose() }
            }
            "第 $($row.frameId) 帧在 $($widths.Count) 种宽度下均为 $ExpectedLevel 级。"
        }
        finally { $image.Dispose(); $stream.Dispose() }
    }
}
finally { $zip.Dispose() }
