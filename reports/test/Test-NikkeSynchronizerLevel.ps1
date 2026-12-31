[CmdletBinding()]
param([string]$Diagnostic, [string]$ProjectRoot)
$ErrorActionPreference = 'Stop'
if (-not $ProjectRoot) { $ProjectRoot = Split-Path (Split-Path $PSScriptRoot) }
. (Join-Path $ProjectRoot 'src\Initialize.ps1')
. (Join-Path $ProjectRoot 'src\AccountResources.ps1')
. (Join-Path $PSScriptRoot 'ResourceFixtures.ps1')

function Assert-LevelVote([Drawing.Bitmap]$Image, [string[]]$Texts, [int]$Expected) {
    # Mock only the five OCR responses. Segmentation and stroke checks use the actual pixels.
    $answers = [Collections.Generic.Queue[string]]::new($Texts)
    function Read-NikkeText { $answers.Dequeue() }
    try { $value = Read-NikkeSynchronizerLevel $Image }
    catch {
        if ($Expected -or $_.Exception.Message -notlike '无法确认首位妮姬的同步器等级*') { throw }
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
    if (($rows.frameId -join ',') -cne '110,111') { throw '需要 560 级诊断包的首次和重试两帧。' }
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
                $g.DrawImageUnscaled($crop,2145,302)
            }
            finally { $g.Dispose(); $crop.Dispose() }
            foreach ($width in 2560,1920,3840) {
                $view = Get-FixtureView $image $width
                try {
                    $level = Read-NikkeSynchronizerLevel $view
                    if ($level -ne 560) { throw "第 $($row.frameId) 帧 $width px 同步器等级为 $level。" }
                }
                finally { $view.Dispose() }
            }
            "第 $($row.frameId) 帧原图和两组缩放样张均为 560 级。"
        }
        finally { $image.Dispose(); $stream.Dispose() }
    }
}
finally { $zip.Dispose() }
