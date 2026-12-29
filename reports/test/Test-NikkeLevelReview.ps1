[CmdletBinding()]
param([string]$Frames,[switch]$FixturesOnly)
$ErrorActionPreference = 'Stop'
if (-not $Frames) { $Frames = Join-Path $PSScriptRoot 'frames' }
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\CaptureDiagnostics.ps1')
. (Join-Path $project 'src\Navigation.ps1')
. (Join-Path $project 'src\Recognition.ps1')
. (Join-Path $project 'src\AccountResources.ps1')
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Assert-Reading($Actual, $Expected, [string]$Name) {
    if (($Actual -join '/') -cne ($Expected -join '/')) { throw "$Name 预期 $Expected，实测 $($Actual -join '/')。" }
}

function Assert-Refused([scriptblock]$Read,[string]$Pattern) {
    $output = [Collections.Generic.List[object]]::new()
    try { & $Read | ForEach-Object { $output.Add($_) } }
    catch {
        if ($_.Exception.Message -notmatch $Pattern -or $output.Count) { throw }
        return
    }
    throw "预期拒读 $Pattern，实际输出 $($output -join '/')。"
}

function New-TestFrame($Image,$Id) {
    $area = [Drawing.Rectangle]::new(0,0,2560,1440)
    $frame = [pscustomobject]@{ FrameId=$Id; Image=$Image; Client=$area; Viewport=$area; Window=1 }
    $frame | Add-Member ScriptMethod Dispose {}
    return $frame
}

function Copy-RateCrop($Image) {
    $zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $Frames 'v056-outpost\outpost-10726.zip'))
    try {
        $stream = ($zip.Entries | Where-Object Name -Like '26a6*.png').Open()
        $buffer = [IO.MemoryStream]::new()
        try {
            $stream.CopyTo($buffer)
            $buffer.Position = 0
            $crop = [Drawing.Bitmap]::new($buffer)
            $g = [Drawing.Graphics]::FromImage($Image)
            try {
                $area = [Drawing.Rectangle]::new(1315,615,$crop.Width,$crop.Height)
                $g.DrawImage($crop,$area,0,0,$crop.Width,$crop.Height,[Drawing.GraphicsUnit]::Pixel)
            }
            finally { $g.Dispose(); $crop.Dispose() }
        }
        finally { $buffer.Dispose(); $stream.Dispose() }
    }
    finally { $zip.Dispose() }
}

function Paint-Box($Image, $Color, $X, $Y, $W, $H) {
    $canvas = [Drawing.Graphics]::FromImage($Image)
    $brush = [Drawing.SolidBrush]::new($Color)
    try { $canvas.FillRectangle($brush,$X,$Y,$W,$H) }
    finally { $canvas.Dispose(); $brush.Dispose() }
}

# Deterministic stroke fixtures, not production font samples.
function Paint-Digit($Image,[string]$Digit,$X,$Y,$Size,$White=255) {
    $ink = [Drawing.Color]::FromArgb($White,$White,$White)
    $t = [int][Math]::Floor($Size/6)
    $half = [int]($Size/2)
    if ($Digit -eq '1') {
        Paint-Box $Image $ink $X $Y ($t*2) $t
        Paint-Box $Image $ink ($X+$t) $Y $t $Size
        return
    }
    $patterns = @{ '0'='abcdef'; '2'='abdeg'; '3'='abcdg'; '4'='bcfg'; '5'='acdfg'; '6'='acdefg'; '7'='abc'; '8'='abcdefg'; '9'='abcdfg' }
    $bars = @{
        a=@(0,0,$Size,$t); b=@(($Size-$t),0,$t,$half); c=@(($Size-$t),$half,$t,$half)
        d=@(0,($Size-$t),$Size,$t); e=@(0,$half,$t,$half); f=@(0,0,$t,$half)
        g=@(0,($half-[int]($t/2)),$Size,$t)
    }
    foreach ($key in $patterns[$Digit].ToCharArray()) {
        $bar = $bars[[string]$key]
        Paint-Box $Image $ink ($X+$bar[0]) ($Y+$bar[1]) $bar[2] $bar[3]
    }
}

function Set-TestTitle($Image,[string]$Level) {
    Paint-Box $Image ([Drawing.Color]::DodgerBlue) 1043 215 132 45
    $x = 1047
    foreach ($digit in $Level.ToCharArray()) {
        Paint-Digit $Image $digit $x 226 24
        if ($digit -eq '1') { $x += 12 } else { $x += 28 }
    }
}

function Set-TestNumber($Image,$Field,[string]$Digits) {
    $label = $script:NikkeRateFields[$Field]
    $right = @(1423,1564,1568)[$Field]
    $ink = @([Drawing.Color]::Gold,[Drawing.Color]::Blue,[Drawing.Color]::Red)[$Field]
    $top = @(652,652,716)[$Field]
    Paint-Box $Image ([Drawing.Color]::Black) $label.Area.Left $label.Area.Top ($right-$label.Area.Left) $label.Area.Height
    for ($i=$Digits.Length-1; $i -ge 0; $i--) {
        $sample = $script:NikkeRateDigits.([string]$Digits[$i])[0]
        $width = [int][Math]::Round($sample.aspect*16)
        $right -= $width+2
        foreach ($y in 0..15) {
            for ($x=0;$x -lt $width;$x++) {
                $col = [int][Math]::Floor(($x+.5)*12/$width)
                if ($sample.shape[$y*12+$col] -eq '1') { $Image.SetPixel(($right+$x),($top+$y),$ink) }
            }
        }
    }
}

function Move-TestPanel($Image,$X,$Y,$Min=0,[switch]$Jpeg){
    $rect = [Drawing.Rectangle]::new(2080,950,450,345)
    $panel = $Image.Clone($rect,$Image.PixelFormat)
    $canvas = [Drawing.Graphics]::FromImage($Image)
    $buffer = [IO.MemoryStream]::new()
    try {
        $canvas.FillRectangle([Drawing.Brushes]::White,$rect)
        if ($Jpeg) {
            $panel.Save($buffer,[Drawing.Imaging.ImageFormat]::Jpeg)
            $buffer.Position = 0
            $panel.Dispose()
            $panel = [Drawing.Bitmap]::new($buffer)
        }
        $rect.Offset($X,$Y)
        $canvas.DrawImage($panel,$rect,0,0,450,345,[Drawing.GraphicsUnit]::Pixel)
        if ($Min) {
            $brush = [Drawing.SolidBrush]::new([Drawing.Color]::FromArgb($Min,255,255,255))
            try { $canvas.FillRectangle($brush,$rect) } finally { $brush.Dispose() }
        }
    }
    finally { $canvas.Dispose(); $panel.Dispose(); $buffer.Dispose() }
}

function Test-RateReview {
    $im = [Drawing.Bitmap]::new((Join-Path $Frames 'v019-resources\live-outpost.png'))
    $table = $script:NikkeOutpostTable
    try {
        Assert-Reading $table.cnVerifiedFull '536/554/571/588/589' '随包实测等级'
        $verified = [ordered]@{}
        $rates = Read-NikkeOutpostRates $im
        Confirm-NikkeOutpostRates $im $rates $verified
        Assert-Reading $verified.levels '589/589' '防御等级'
        Assert-Reading $verified.reason 'matched' '历史截图已核对'
        Assert-Reading $rates.Values '1081/10963/107' '原图'
        if ((Import-NikkeOutpostTable $PSCommandPath) -or (Import-NikkeOutpostTable '')) { throw '错误表格被接受。' }
        $script:NikkeOutpostTable = $null
        Assert-Reading (Read-NikkeOutpostRates $im).Values '1081/10963/107' '无表格'
        $withoutUnit = $im.Clone()
        try {
            Paint-Box $withoutUnit ([Drawing.Color]::Black) 1575 710 15 27
            Assert-Refused { Read-NikkeOutpostRates $withoutUnit } '单位'
        }
        finally { $withoutUnit.Dispose() }
        & {
            # A shifted label cannot overrule a conflicting primary read.
            $shifted = $im.Clone()
            $canvas = [Drawing.Graphics]::FromImage($shifted)
            try {
                $canvas.DrawImage($im,[Drawing.Rectangle]::new(1320,615,285,150),1315,615,285,150,[Drawing.GraphicsUnit]::Pixel)
            }
            finally { $canvas.Dispose() }
            try {
                Assert-Reading (Read-NikkeOutpostRates $shifted).Values '1081/10963/107' '无表格且右移'
                function Read-NikkeRateLabel { return '108/M' }
                Assert-Refused { Read-NikkeOutpostRates $shifted } '完整标签复核'
            }
            finally { $shifted.Dispose() }
        }
        $script:NikkeOutpostTable = $table

        # Reuse only the rate crop. Its archive has no defense title.
        Copy-RateCrop $im
        foreach ($level in 536,554,571) {
            Set-TestTitle $im $level
            foreach ($t in 165,205) { Assert-Reading ([NikkeCollector.LevelVision]::OutpostLevel($im,$t)) $level '合成等级' }
        }
        $diag = Join-Path $Frames ('level-review-'+[guid]::NewGuid().ToString('N'))
        $script:NikkeCaptureDiagnostics = @{ Directory=$diag; Sequence=0 }
        try {
            Assert-Reading (Read-NikkeOutpostRates $im (New-TestFrame $im 101)).Values '1060/10726/105' '571'
            $last = Get-Content $script:NikkeCaptureDiagnostics.ObservationPath -Encoding UTF8 -Tail 1 | ConvertFrom-Json
            Assert-Reading @($last.frameId,$last.read.reason,$last.images.Count) '101/matched/4' '基地诊断'
            if (-not $last.read.attempts.battleData[0].threshold -or $null -eq $last.read.elapsedMs) { throw '缺少读数诊断。' }
        }
        finally { $script:NikkeCaptureDiagnostics = $null }
        $rates = [ordered]@{ credit=1060; battleData=1072; coreDust=105 }
        Confirm-NikkeOutpostRates $im $rates @{}
        Assert-Reading $rates.battleData 10726 '战斗数据辑完整标签'
        Set-TestTitle $im 536
        foreach ($i in 0..2) { Set-TestNumber $im $i @(1019,10261,102)[$i] }
        $rates = [ordered]@{ credit=1019; battleData=10261; coreDust=10 }
        $trace = @{}
        Confirm-NikkeOutpostRates $im $rates $trace
        Assert-Reading @($rates.coreDust,$trace.original,$trace.reason) '102/10/confirmed-by-labels' '漏末位'
        $rates.coreDust = 10
        Assert-Refused { Confirm-NikkeOutpostRates $im @{credit=1019;coreDust=10} @{} } '不完整'
        Assert-Refused { Confirm-NikkeOutpostRates $im @{credit=1019;battleData=1026;coreDust=10} @{} } '多项'
        $trace = @{}
        Confirm-NikkeOutpostRates $im @{credit=637;battleData=7076;coreDust=70} $trace
        Assert-Reading $trace.reason 'base-rates' '基础加成'
        # Replace H with the real M silhouette, in the same ink as the core dust.
        $bad = $im.Clone()
        try {
            Paint-Box $bad ([Drawing.Color]::Black) 1575 710 13 27
            foreach ($x in 1574..1583) {
                foreach ($y in 652..669) {
                    $p = $bad.GetPixel($x,$y)
                    if ($p.B-$p.R -ge 115) { $bad.SetPixel(($x+2),($y+64),[Drawing.Color]::Red) }
                }
            }
            Assert-Reading (Read-NikkeRateLabel $bad $script:NikkeRateFields[2] 115) '102/M' '错单位样张'
            Assert-Refused { Confirm-NikkeOutpostRates $bad $rates @{} } '无法交叉确认'
            $bad.Dispose()
            $bad = $im.Clone()
            Paint-Box $bad ([Drawing.Color]::Black) 1377 646 70 29
            Assert-Refused { Confirm-NikkeOutpostRates $bad $rates @{} } '无法交叉确认'
        }
        finally { $bad.Dispose() }
        & {
            function Read-NikkeRateLabel($Image,$Field,$Strength) {
                if ($Field.Key -eq 'coreDust' -and $Strength -eq 115) { return '10/H' }
                return @{credit='1019/M';battleData='10261/M';coreDust='102/H'}[$Field.Key]
            }
            Assert-Refused { Confirm-NikkeOutpostRates $im $rates @{} } '无法交叉确认'
        }

        # Keep only one usable label per frame. Even two eligible frames must fail.
        $weak = $im.Clone()
        try {
            foreach ($x in 1569..1585) {
                foreach ($y in 710..737) {
                    $p = $weak.GetPixel($x,$y)
                    $c = if ($p.R-$p.G -ge 115) { 107 } else { 0 }
                    $weak.SetPixel($x,$y,[Drawing.Color]::FromArgb($c,0,0))
                }
            }
            $retryPage = [pscustomobject]@{ Frame=(New-TestFrame $weak 103); Page='Outpost' }
            $page = [pscustomobject]@{ Frame=(New-TestFrame $weak 102); Page='Outpost' }
            $seen = [Collections.Generic.List[int]]::new()
            function Wait-NikkePage { return $retryPage }
            Assert-Refused {
                Read-NikkeResourcePageData $page ([Threading.CancellationToken]::None) {
                    param($observed)
                    $seen.Add($observed.Frame.FrameId)
                    $log = @{}
                    try { Confirm-NikkeOutpostRates $observed.Frame.Image $rates $log }
                    finally {
                        $votes = @($log.labels.coreDust | Where-Object { $_.label -ceq '102/H' })
                        Assert-Reading $votes.Count 1 '单帧有效票数'
                    }
                }
            } '无法交叉确认'
            Assert-Reading $seen '102/103' '重新取帧'
            Assert-Reading $rates.coreDust 10 '拒读未改原值'
        }
        finally { $weak.Dispose() }

        foreach ($i in 0..2) { Set-TestNumber $im $i @(1000,10000,100)[$i] }
        Assert-Reading (Read-NikkeOutpostRates $im).Values '1000/10000/100' '部分加成'
        Paint-Box $im ([Drawing.Color]::Black) 975 164 289 103
        foreach ($i in 0..2) { Set-TestNumber $im $i @(1041,10514,104)[$i] }
        Assert-Reading (Read-NikkeOutpostRates $im).Values '1041/10514/104' '无标题合成数字'
    }
    finally { $im.Dispose(); $script:NikkeOutpostTable = $table }
    '基地产出、同帧复核、单位和跨帧拒读通过。'
}

function Test-ResampledNine($Image) {
    # The left gap in the 9 survived both resizes, but template 8 won at 185.
    $view = [Drawing.Rectangle]::new(2072,880,472,436)
    foreach ($ratio in .75,1.5) {
        $small = [Drawing.Bitmap]::new([int]($view.Width*$ratio),[int]($view.Height*$ratio))
        $copy = $Image.Clone()
        $a = [Drawing.Graphics]::FromImage($small)
        $b = [Drawing.Graphics]::FromImage($copy)
        try {
            foreach ($g in $a,$b) {
                $g.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
                $g.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
            }
            $a.DrawImage($Image,[Drawing.Rectangle]::new(0,0,$small.Width,$small.Height),$view,[Drawing.GraphicsUnit]::Pixel)
            $b.DrawImage($small,$view,0,0,$small.Width,$small.Height,[Drawing.GraphicsUnit]::Pixel)
            Assert-Reading (Read-NikkeSkills $copy 0) '7/9/4' '缩放后 9 与 8'
        }
        finally { $a.Dispose(); $b.Dispose(); $small.Dispose(); $copy.Dispose() }
    }
}

function Test-SkillReview {
    foreach ($case in @(
        @('001','10/7/10',0), @('065','1/1/1',0), @('041','7/9/4',100)
    )) {
        $im = [Drawing.Bitmap]::new((Join-Path $Frames "v011-full-1440\$($case[0])-Skills.png"))
        try {
            Assert-Reading (Read-NikkeSkills $im 0) $case[1] '固定框'
            if ($case[0] -eq '041') { Test-ResampledNine $im }
            Move-TestPanel $im 20 18 $case[2] -Jpeg
            $script:NikkeDiagnosticReads = [Collections.Generic.List[object]]::new()
            Assert-Reading (Read-NikkeSkills $im 0) $case[1] '偏移与压缩'
            $layout = @($script:NikkeDiagnosticReads | Where-Object method -eq 'skill-layout')
            if ($layout.Count -ne 1 -or ($case[2] -and $layout[0].thresholds.Count -lt 2)) { throw '未触发完整布局复核。' }
            $script:NikkeDiagnosticReads = $null
            Paint-Box $im ([Drawing.Color]::White) 2320 1000 180 240
            Assert-Refused { Read-NikkeSkills $im 0 } '无法确认'
        }
        finally { $script:NikkeDiagnosticReads = $null; $im.Dispose() }
    }
    $im = [Drawing.Bitmap]::new((Join-Path $Frames 'v011-full-1440\002-Skills.png'))
    $first = [Drawing.Rectangle]::new(2230,1086,30,17)
    try {
        foreach ($digit in 6,8) {
            Paint-Box $im ([Drawing.Color]::Black) 2238 1086 22 17
            Paint-Digit $im $digit 2239 1086 16
            Assert-Reading (Read-NikkeSkillLevel $im $first 1) 10 '确认两位数字'
        }
        foreach ($digit in 7,2,3) {
            Paint-Box $im ([Drawing.Color]::Black) 2230 1086 30 17
            Paint-Digit $im $digit 2236 1086 16 180
            $script:NikkeDiagnosticReads = [Collections.Generic.List[object]]::new()
            Assert-Reading (Read-NikkeSkills $im 0) "$digit/10/10" '低亮度笔画'
            $decisions = @($script:NikkeDiagnosticReads | Where-Object method -eq 'skill-decision')
            Assert-Reading $decisions[0].reason 'repeated-glyph' '原框复读'
            $script:NikkeDiagnosticReads = $null
        }
        & {
            function Read-NikkeOcr { [pscustomobject]@{Text='2'} }
            Assert-Refused { Read-NikkeSkills $im 0 } '冲突'
        }
        & {
            function Read-NikkeOcr { [pscustomobject]@{Text='18'} }
            Assert-Reading (Read-NikkeSkillLevel $im $first 1) 3 '单字形不能按两位数处理'
        }
        & {
            function Read-NikkeSkillCandidate { @{single=$true} }
            function Read-NikkeOcr($Image,$Area,$Scale) { [pscustomobject]@{Text=$(if ($Scale -le $limit) {'3'} else {''})} }
            $limit = 3
            Assert-Refused { Read-NikkeSkillLevel $im $first 1 } '无法确认'
            $limit = 4
            Assert-Reading (Read-NikkeSkillLevel $im $first 1) 3 '多尺度 OCR'
        }
        # A remaining first digit, a white border, or a filled block is not a 10.
        Paint-Box $im ([Drawing.Color]::Black) 2230 1086 30 17
        Paint-Digit $im 1 2230 1086 16
        Assert-Refused { Read-NikkeSkillLevel $im $first 1 } '无法确认'
        Paint-Box $im ([Drawing.Color]::White) 2257 1086 2 17
        Assert-Refused { Read-NikkeSkillLevel $im $first 1 } '无法确认'
        Paint-Box $im ([Drawing.Color]::White) 2239 1086 18 17
        Assert-Refused { Read-NikkeSkillLevel $im $first 1 } '无法确认'
    }
    finally { $script:NikkeDiagnosticReads = $null; $im.Dispose() }
    $im = [Drawing.Bitmap]::new((Join-Path $Frames 'v011-full-1440\026-Skills.png'))
    try {
        Paint-Box $im ([Drawing.Color]::Black) 2230 1191 30 17
        Paint-Digit $im 8 2236 1191 16
        Assert-Reading (Read-NikkeSkills $im 0) '10/8/7' '单字 8'
        Paint-Box $im ([Drawing.Color]::Black) 2393 1155 47 23
        $shape = $script:GlyphProfiles.skillLargeEight.shape
        foreach ($y in 0..21) {
            foreach ($x in 0..25) {
                $pos = [Math]::Floor(($y+.5)*16/22)*12+[Math]::Floor(($x+.5)*12/26)
                if ($shape[$pos] -eq '1') { $im.SetPixel((2402+$x),(1156+$y),[Drawing.Color]::White) }
            }
        }
        Paint-Box $im ([Drawing.Color]::White) 2393 1155 2 2
        $script:NikkeCaptureDiagnostics = @{ Directory=(Join-Path $Frames ('skill-review-'+[guid]::NewGuid().ToString('N'))); Sequence=0 }
        Assert-Reading (Read-NikkeSkills $im 0 (New-TestFrame $im 104)) '10/8/8' '大号 8 与独立亮斑'
        $last = Get-Content $script:NikkeCaptureDiagnostics.ObservationPath -Encoding UTF8 -Tail 1 | ConvertFrom-Json
        Assert-Reading @($last.frameId,$last.field,$last.images.Count,$last.read[-1].value) '104/技能 3/1/8' '技能诊断'
        if ($null -eq $last.read[-1].elapsedMs -or $last.read[0].threshold -ne 185) { throw '缺少技能诊断。' }
    }
    finally { $script:NikkeCaptureDiagnostics = $null; $im.Dispose() }
    '技能定位、笔画、两位数、低亮度、亮斑与冲突拒读通过。'
}

if (-not $FixturesOnly) {
    Test-RateReview
    Test-SkillReview
}
