[CmdletBinding()]
param(
    [ValidateSet('All','Skills','Pages','Names','Grid','Rates','Items','Tactical','Scaled')][string]$Group='All',
    [string]$Frames, [string]$TacticalDirectory
)
# Fixture roots stay local. v058-evidence holds the original PNG crops from
# observations, without logs, account data or any executable archive entries.
$ErrorActionPreference='Stop'
if (-not $Frames) { $Frames = Join-Path $PSScriptRoot 'frames' }
$project = Split-Path (Split-Path $PSScriptRoot)
foreach ($file in 'Initialize','Navigation','Recognition','AccountResources') {
    . (Join-Path $project "src\$file.ps1")
}
. (Join-Path $PSScriptRoot 'ResourceFixtures.ps1')
$normalize = [NikkeCollector.Desktop].GetMethod('NormalizeFrame',[Reflection.BindingFlags]'NonPublic,Static')
$token = [Threading.CancellationToken]::None
$cases = [Collections.Generic.List[object]]::new()
$seen = @{}
$hashes = @{}
$resource = Join-Path $Frames 'v019-resources'
$evidence = Join-Path $Frames 'v058-evidence'
$full = Join-Path $Frames 'v011-full-1440'

function Measure-Fixture($File,$Suite,$Split,$Variant,$Expected,[scriptblock]$Read) {
    if (-not $hashes.ContainsKey($File)) { $hashes[$File] = (Get-FileHash -LiteralPath $File).Hash }
    $hash = $hashes[$File]
    if ($seen.ContainsKey($hash) -and $seen[$hash] -cne $Split) { throw "同一原图跨组 $File" }
    $seen[$hash] = $Split
    $key = "$Suite/$hash/$Variant"
    if ($seen.ContainsKey($key)) {
        if ($seen[$key] -cne $Expected) { throw "重复样本标签冲突 $File" }
        return
    }
    $seen[$key] = $Expected
    $actual = $null
    $message = $null
    $script:NikkeDiagnosticReads = [Collections.Generic.List[object]]::new()
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try { $actual = (& $Read) -join '/' }
    catch [System.Management.Automation.RuntimeException], [InvalidOperationException], [FormatException] {
        if ($_.Exception -is [System.Management.Automation.RuntimeException] -and $_.FullyQualifiedErrorId -cne $_.Exception.Message) { throw }
        $message = $_.Exception.Message
    }
    finally { $clock.Stop() }
    $again = @($script:NikkeDiagnosticReads | Where-Object {
        ($_.method -eq 'segments' -and $_.threshold -ne 185) -or
        ($_.method -eq 'skill-layout' -and $_.thresholds.Count -gt 1) -or
        $_.method -eq 'inventory-title-review' -or $_.method -eq 'outpost-label-review' -or
        ($_.method -eq 'ocr' -and (
            ($Suite -eq 'Page' -and ($_.area[0] -eq 17 -or ($_.area[0] -eq 2141 -and $_.ink -eq 'Original' -and $_.scale -eq 3))) -or
            ($Suite -like 'Name*' -and $_.area[2] -eq 285) -or
            ($Suite -in 'Supply','Quantity' -and $_.ink -eq 'SoftDark')
        ))
    }).Count -gt 0
    if ($Suite -eq 'Tactical') { $again=$true }
    $script:NikkeDiagnosticReads = $null
    $status = if (-not $actual) {
        if ($Expected -eq 'reject') { 'blocked' } else { 'refused' }
    } elseif ($Expected -eq 'reject' -or $actual -cne $Expected) { 'wrong' } else { 'ok' }
    $cases.Add([pscustomobject]@{ suite=$Suite; split=$Split; source=$hash; sample=[IO.Path]::GetFileName($File)
        variant=$Variant; expected=$Expected; actual=$actual; result=$status; reread=$again
        ms=[Math]::Round($clock.Elapsed.TotalMilliseconds,2); error=$message })
}

function Copy-FixturePanel($Image,[Drawing.Rectangle]$Area,$DX=0,$DY=0,$Jpeg=0) {
    $panel = $Image.Clone($Area,$Image.PixelFormat)
    $copy = $Image.Clone()
    $g = [Drawing.Graphics]::FromImage($copy)
    $buffer = [IO.MemoryStream]::new()
    try {
        $g.FillRectangle([Drawing.Brushes]::White,$Area)
        if ($Jpeg) {
            $panel.Save($buffer,[Drawing.Imaging.ImageFormat]::Jpeg)
            $buffer.Position=0
            $panel.Dispose()
            $panel=[Drawing.Bitmap]::new($buffer)
        }
        $Area.Offset($DX,$DY)
        $g.DrawImage($panel,$Area,0,0,$panel.Width,$panel.Height,[Drawing.GraphicsUnit]::Pixel)
        return $copy
    }
    finally { $g.Dispose(); $buffer.Dispose(); $panel.Dispose() }
}

function Open-FixtureCrop($File,$X,$Y) {
    $bmp = [Drawing.Bitmap]::new($File)
    $image = [Drawing.Bitmap]::new(2560,1440)
    $g = [Drawing.Graphics]::FromImage($image)
    try {
        $dest = [Drawing.Rectangle]::new($X,$Y,$bmp.Width,$bmp.Height)
        $g.DrawImage($bmp,$dest,0,0,$bmp.Width,$bmp.Height,[Drawing.GraphicsUnit]::Pixel)
        return $image
    }
    finally { $bmp.Dispose(); $g.Dispose() }
}

# Keep the raw recognition and rejection baselines independent of level lookup.
if ($Group -in 'All','Rates') {
    $region = [Drawing.Rectangle]::new(1315,615,285,150)
    foreach ($sample in @(
        @('live-outpost','1081/10963/107'),@('base-10726','1060/10726/105'),@('base-10752','1062/10752/106')
    )) {
        $isFull = $sample[0] -eq 'live-outpost'
        $split = if ($isFull) { 'baseline' } else { 'archive' }
        $path = if ($isFull) { Join-Path $resource 'live-outpost.png' } else { Join-Path $evidence "$($sample[0]).png" }
        $source = if ($isFull) { [Drawing.Bitmap]::new($path) } else { Open-FixtureCrop $path 1315 615 }
        try {
            foreach ($size in 2560,1920,3840) {
                $base = if ($isFull) { Resize-FixturePanel $source $size ([Drawing.Rectangle]::new(940,148,684,612)) }
                    else { $source.Clone() }
                $dy = if ($isFull) { 0 } elseif ($size -eq 1920) { -1 } elseif ($size -eq 3840) { 1 } else { 0 }
                try {
                    foreach ($dx in -6..6) {
                        $view = Copy-FixturePanel $base $region $dx $dy
                        try {
                            $label = if ($isFull) { "w$size-x$dx" } else { "y$dy-x$dx" }
                            Measure-Fixture $path Rate $split $label $sample[1] { (Read-NikkeOutpostLabels $view).Values }
                        }
                        finally { $view.Dispose() }
                    }
                }
                finally { $base.Dispose() }
            }
            if ($isFull) {
                foreach ($width in 1280,1366,1600,1920,2560,3840) {
                    $im = Get-FixtureView $source $width
                    try {
                        $target = if ($width -lt 1600) { 'reject' } else { $sample[1] }
                        Measure-Fixture $path RateFull $split "w$width" $target { (Read-NikkeOutpostLabels $im).Values }
                        if (((Read-NikkeOutpostRates $im).Values -join '/') -cne $sample[1]) {
                            throw "$width 宽的 589 级最终产出不正确。"
                        }
                        foreach ($dx in -6,-3,-1,0,3,6) {
                            $view = Copy-FixturePanel $im $region $dx 0 1
                            try {
                                Measure-Fixture $path RateJPEG $split "w$width-x$dx" reject { (Read-NikkeOutpostLabels $view).Values }
                                if (((Read-NikkeOutpostRates $view).Values -join '/') -cne $sample[1]) {
                                    throw "589 级压缩样本 $width / $dx 未恢复正确产出。"
                                }
                            }
                            finally { $view.Dispose() }
                        }
                    }
                    finally { $im.Dispose() }
                }
            }
        }
        finally { $source.Dispose() }
    }
}

if ($Group -in 'All','Skills','Names','Pages','Scaled') {
    $refs = (Get-Content -LiteralPath (Join-Path $full 'nikke-full-150.json') -Encoding UTF8 -Raw | ConvertFrom-Json).characters
    $reps = @(0..149 | Group-Object { $refs[$_].skills -join '/' } | ForEach-Object { [int]$_.Group[0]+1 })
    if ($refs.Count -ne 150 -or $reps.Count -ne 24) { throw '技能组合基线不完整。' }
}
if ($Group -in 'All','Names') {
    foreach ($id in 1..150) {
        $number = $id.ToString('000')
        $tabs = if ($id -eq 69) { 'Detail','Skills','Return' } else { 'Detail' }
        foreach ($tab in $tabs) {
            $path=Join-Path $full "$number-$tab.png"
            $im=[Drawing.Bitmap]::new($path)
            try {
                $expected = $refs[$id-1].name
                # The return frame has only 仆. It cannot establish a name on
                # its own. Its visual traits can still verify earlier fragments.
                $answer = if ($expected -in '艾玛','银华' -or $tab -eq 'Return') { 'reject' } else { $expected }
                $page = if ($tab -eq 'Skills') { 'Skills' } else { 'Equipment' }
                $p = Get-NikkePage $im $page
                if (-not $p) { throw "未判页 $path" }
                $p | Add-Member NoteProperty Frame ([pscustomobject]@{Image=$im;Window=[IntPtr]::Zero})
                $suite = if ($tab -eq 'Detail') { 'Name' } else { 'NameOtherTab' }
                $split = if ($reps -contains $id) { 'baseline' } else { 'holdout' }
                Measure-Fixture $path $suite $split $tab $answer {
                    Read-NikkeRoleName ([pscustomobject]@{Detail=$p}) $token -VerifySelection -VerifiedQuery $expected
                }
                if ($id -eq 69) {
                    if ($tab -eq 'Detail') {
                        $fragments = @(Read-NikkeNameFragment $im) + @(Read-NikkeNameFragment $im -Context)
                        $maids = @(Get-NikkeRepeatedFragmentPeers $fragments)
                        if ($maids.Count -ne 6) { throw '女仆候选未覆盖三个角色及其同名版本。' }
                    }
                    Measure-Fixture $path NameTraits $split $tab $expected {
                        (Read-NikkeIdentityEvidence $p $maids -RequireBoth).Name
                    }
                }
            }
            finally { $im.Dispose() }
        }
    }
}

if ($Group -in 'All','Pages') {
    foreach ($id in $reps) {
        foreach ($tab in 'Detail','Skills') {
            $path = Join-Path $full "$($id.ToString('000'))-$tab.png"
            $im = [Drawing.Bitmap]::new($path)
            try {
                foreach ($size in @(@(1280,720),@(1366,768),@(1600,900))) {
                    $client = [Drawing.Rectangle]::new(0,0,$size[0],$size[1])
                    $small = Resize-ResourceFixture $im $client.Width $client.Height
                    $frame = $normalize.Invoke($null,@([IntPtr]1,$client,$small))
                    try {
                        $expected = if ($tab -eq 'Skills') { 'Skills' } else { 'reject' }
                        Measure-Fixture $path Page baseline "$tab-$($size[0])" $expected {
                            (Get-NikkePage $frame.Image Skills).Page
                        }
                    }
                    finally { $frame.Dispose() }
                }
            }
            finally { $im.Dispose() }
        }
    }
}

if ($Group -in 'All','Skills') {
    $tests = @(@(0,0,0),@(-3,0,0),@(3,0,0),@(0,-2,0),@(0,2,0),@(0,3,0),@(0,-3,0),@(4,4,0),
        @(-4,-4,0),@(0,5,0),@(-6,0,0),@(6,0,0),@(20,18,1),@(-18,-16,1),@(0,0,1),@(2,2,1),@(-3,3,1),@(0,-4,1))
    $other = @(@(-2,-2,0),@(1,-3,1),@(-5,1,0),@(3,-1,1),@(0,-1,0),@(-1,2,1),@(1,-2,0))
    $next=0
    foreach ($id in 1..150) {
        $path=Join-Path $full "$($id.ToString('000'))-Skills.png"
        $im=[Drawing.Bitmap]::new($path)
        try {
            $p=Get-NikkePage $im Skills
            if (-not $p) { throw "技能页未确认 $path" }
            if ($reps -contains $id) {
                $split='baseline'
                $variants=$tests
                $region=[Drawing.Rectangle]::new(2080,(962+$p.OffsetY),450,336)
            } else {
                $split='holdout'
                $variants=,($other[$next % $other.Count])
                $next++
                $region=[Drawing.Rectangle]::new(2080,(972+$p.OffsetY),450,320)
            }
            foreach ($v in $variants) {
                $view=Copy-FixturePanel $im $region $v[0] $v[1] $v[2]
                try {
                    Measure-Fixture $path Skill $split ($v -join ',') ($refs[$id-1].skills -join '/') {
                        Read-NikkeSkills $view $p.OffsetY
                    }
                }
                finally { $view.Dispose() }
            }
        }
        finally { $im.Dispose() }
    }
}

if ($Group -in 'All','Grid') {
    $profiles = Get-NikkeInventoryProfiles
    $kinds = @{
        5='thirtyDay'; 8='challenger'; 9='arkSupplyI'; 10='creditBox'; 11='coreDustBox'
        12='coreDustBox'; 13='battleDataBox'; 14='battleDataBox'; 15='creditBox'; 16='creditBox'
        19='growthSet'; 20='growthSet'
    }
    $materials = @{ 1='battleData'; 2='credit'; 3='coreDust' }
    $hours = @{ 10=8; 11=2; 12=1; 13=2; 14=1; 15=2; 16=1 }
    foreach ($tab in 'Consumables','Materials') {
        $path = Join-Path $resource "live-$tab.png"
        $image = [Drawing.Bitmap]::new($path)
        if ($tab -eq 'Consumables') { $want=$kinds; $count=64 } else { $want=$materials; $count=90 }
        try {
            foreach ($width in 2560,1920,3840) {
                $base = Get-FixtureView $image $width
                try {
                    foreach ($dx in -6..6) {
                        $view=Copy-FixturePanel $base ([Drawing.Rectangle]::new(100,315,2370,935)) $dx
                        try {
                            Measure-Fixture $path Grid baseline "w$width-x$dx" "$count" {
                                $cards=[NikkeCollector.ResourceVision]::InventoryCards($view)
                                if ($cards.Count -ne $count) { return $cards.Count }
                                for ($i=0; $i -lt $count; $i++) {
                                    $card=$cards[$i]
                                    $icon=[NikkeCollector.ResourceVision]::DescribeIcon($view,$card)
                                    $actual=Find-NikkeInventoryKind $icon $profiles.$tab
                                    if ($actual -cne $want[$i]) { return "kind $i $actual" }
                                    if ($tab -eq 'Consumables' -and $hours.Contains($i)) {
                                        $h=Read-NikkeBoxHours $view @(($card.X+32),($card.Y+12),63,23) -Optional -KnownBox
                                        if ($h -ne $hours[$i]) { return "hour $i $h" }
                                    }
                                }
                                $cards.Count
                            }
                        }
                        finally { $view.Dispose() }
                    }
                }
                finally { $base.Dispose() }
            }
        }
        finally { $image.Dispose() }
    }
}

if ($Group -in 'All','Items') {
    $profiles = Get-NikkeInventoryProfiles
    $path = Join-Path $evidence 'item-10.png'
    $im = Open-FixtureCrop $path 1293 328
    try {
        Measure-Fixture $path ItemIcon archive '2041' 'arkSupplyI' {
            $sig = [NikkeCollector.ResourceVision]::DescribeIcon($im,[Drawing.Rectangle]::new(1293,328,104,104))
            Find-NikkeInventoryKind $sig $profiles.Consumables
        }
    }
    finally { $im.Dispose() }
    foreach ($sample in @(
        @('item-11',584,'57'),@('item-12',584,'57'),@('item-c9',584,'33'),
        @('item-7',397,'reject'),@('item-9',584,'reject')
    )) {
        $top=$sample[1]
        if ($sample[0] -eq 'item-c9') {
            $path=Join-Path $resource 'item-c9.png'
            $base=[Drawing.Bitmap]::new($path)
            $top=(Get-NikkePage $base InventoryDetail).CloseY+224
            $split='baseline'
        } else {
            $path=Join-Path $evidence "$($sample[0]).png"
            $base=Open-FixtureCrop $path 1028 $top
            $split='archive'
        }
        $tests=@('2560','1920','3840')
        if ($sample[0] -eq 'item-11') { $tests+=@('II','missing','wide') }
        try {
            foreach ($variant in $tests) {
                $number = $variant -match '^\d+$'
                $want = if ($number) { $sample[2] } else { 'reject' }
                $copy = if ($number) { Get-FixtureView $base ([int]$variant) } else { $base.Clone() }
                try {
                    if (-not $number) {
                        $g=[Drawing.Graphics]::FromImage($copy)
                        try {
                            switch ($variant) {
                                II { $g.DrawImage($base,[Drawing.Rectangle]::new(1397,$top,5,43),1388,$top,5,43,[Drawing.GraphicsUnit]::Pixel) }
                                missing { $g.FillRectangle([Drawing.Brushes]::White,1384,$top,20,44) }
                                wide { $g.FillRectangle([Drawing.Brushes]::Black,1388,603,12,20) }
                            }
                        }
                        finally { $g.Dispose() }
                    }
                    $detail=@{ Frame=@{ Image=$copy }; CloseY=$top-224 }
                    Measure-Fixture $path Supply $split $variant $want {
                        (Read-NikkeInventoryItem $detail @{ Kind='arkSupplyI' }).quantity
                    }
                }
                finally { $copy.Dispose() }
            }
        }
        finally { $base.Dispose() }
    }
    $labels=(Import-PowerShellDataFile (Join-Path $resource 'expected.psd1')).Quantity
    $boxes=@{ 'item-c10'=1; 'item-c11'=15; 'item-c13'=15; 'item-c15'=36 }
    $labels+=$boxes
    foreach ($file in $labels.Keys) {
        $path=Join-Path $resource "$file.png"
        $im=[Drawing.Bitmap]::new($path)
        try {
            $y=(Get-NikkePage $im InventoryDetail).CloseY
            $region=[Drawing.Rectangle]::new(1000,($y+211),560,120)
            foreach ($jpeg in 0,1) {
                $shifts = if ($jpeg) { -2..2 } else { -3..3 }
                foreach ($shift in $shifts) {
                    $copy=Copy-FixturePanel $im $region 0 $shift $jpeg
                    try {
                        $detail=@{ Frame=@{Image=$copy}; CloseY=$y }
                        Measure-Fixture $path Quantity baseline "y$shift-j$jpeg" "$($labels[$file])" {
                            (Read-NikkeInventoryDetail $detail -RequireResource -Materials:($file -like 'item-m*')).Quantity
                        }
                    }
                    finally { $copy.Dispose() }
                }
            }
        }
        finally { $im.Dispose() }
    }
}

if ($Group -in 'All','Scaled') {
    $batches = @(
        @('v011-full-1440',(Join-Path $full 'nikke-full-150.json')),
        @('v011-window-1080',(Join-Path $Frames 'v011-window-1080\nikke-five-1080.json')),
        @('navigation',(Join-Path $PSScriptRoot 'nikke-front-five-2026-12-07.json'))
    )
    foreach ($batch in $batches) {
        $labels=(Get-Content -LiteralPath $batch[1] -Encoding UTF8 -Raw | ConvertFrom-Json).characters
        $paths=@(Get-ChildItem -LiteralPath (Join-Path $Frames $batch[0]) -Filter '*-Skills.png' -File)
        if ($paths.Count -ne $labels.Count) { throw "截图数量与标签不符 $($batch[0])" }
        foreach ($file in $paths) {
            $id=[int]$file.BaseName.Split('-')[0]
            $split=if ($batch[0] -ne 'v011-full-1440') { 'independent' } elseif ($reps -contains $id) { 'baseline' } else { 'holdout' }
            $im=[Drawing.Bitmap]::new($file.FullName)
            try {
                $p=Get-NikkePage $im Skills
                if (-not $p -or -not $labels[$id-1].skills) { throw "未找到技能标签 $file" }
                foreach ($width in 2560,1920,3840) {
                    $view=Resize-FixturePanel $im $width ([Drawing.Rectangle]::new(2072,880,472,436))
                    try {
                        Measure-Fixture $file.FullName Scaled $split "w$width" ($labels[$id-1].skills -join '/') {
                            Read-NikkeSkills $view $p.OffsetY
                        }
                    }
                    finally { $view.Dispose() }
                }
            }
            finally { $im.Dispose() }
        }
    }
}

if ($Group -in 'All','Tactical') {
    & {
        if (-not $TacticalDirectory) { $TacticalDirectory=Join-Path $Frames 'v058-emma-1797786666717' }
        $sequence=@(0..29 | ForEach-Object { Get-Item -LiteralPath (Join-Path $TacticalDirectory "Cycle-$_.jpeg") })
        $cursor=@{ index=0; Elapsed=[timespan]::Zero; switchRole=$false }
        function Assert-NikkeRunning($Cancellation) { $Cancellation.ThrowIfCancellationRequested() }
        function Wait-NikkePausedFrame {}
        function Start-NikkeCaptureClock { $cursor }
        function Start-Sleep {}
        function Get-NikkeCaptureFrame {
            $index = $cursor.index++
            if ($index -ge $sequence.Count) { throw '缺少连续实拍帧。' }
            $cursor.Elapsed=$sequence[$index].LastWriteTimeUtc-$sequence[$initial].LastWriteTimeUtc
            $path = if ($cursor.switchRole -and $index -gt $initial) { Join-Path $full '082-Detail.png' } else { $sequence[$index].FullName }
            $frame=[pscustomobject]@{Image=[Drawing.Bitmap]::new($path);Window=[IntPtr]1}
            $frame | Add-Member ScriptMethod Dispose { $this.Image.Dispose() }
            return $frame
        }
        # Every starting offset belongs to the same recording.
        foreach ($initial in 0..8) {
            foreach ($mode in 'selection','sequential') {
                $cursor.index=$initial
                $frame=Get-NikkeCaptureFrame
                try {
                    $p=Get-NikkePage $frame.Image Equipment
                    if (-not $p) { throw '未能判定艾玛装备页。' }
                    $p | Add-Member NoteProperty Frame $frame
                    $role=[pscustomobject]@{Detail=$p}
                    $want='艾玛：战术升级'
                    Measure-Fixture $sequence[0].FullName Tactical archive "$mode-$initial" $want {
                        if ($mode -eq 'selection') { Read-NikkeRoleName $role $token -VerifySelection -VerifiedQuery $want }
                        else { Read-NikkeRoleName $role $token }
                    }
                    $cases[-1] | Add-Member NoteProperty frameSeconds ([Math]::Round($cursor.Elapsed.TotalSeconds,3))
                    if ($cursor.Elapsed.TotalSeconds -gt 8.5 -or $cursor.Elapsed.TotalSeconds -le 0) { throw '确认用时超限或时间戳无效。' }
                }
                finally { $frame.Dispose() }
            }
        }
        $initial=8
        $cursor.index=$initial
        $cursor.switchRole=$true
        $frame=Get-NikkeCaptureFrame
        try {
            $p=Get-NikkePage $frame.Image Equipment
            $p | Add-Member NoteProperty Frame $frame
            try { $null=Read-NikkeRoleName @{Detail=$p} $token; throw '换人后仍接受了结果。' }
            catch { if ($_.Exception.Message -notmatch '身份发生变化') { throw } }
        }
        finally { $frame.Dispose() }
    }
}

if (-not $cases.Count) { throw '未执行样本。' }
$summary = foreach ($bucket in ($cases | Group-Object suite,split)) {
    $rows = $bucket.Group
    $times = @($rows.ms | Sort-Object)
    [pscustomobject]@{
        group=$bucket.Name; sources=@($rows.source | Sort-Object -Unique).Count; count=$rows.Count
        ok=@($rows | Where-Object result -eq 'ok').Count
        blocked=@($rows | Where-Object result -eq 'blocked').Count
        wrong=@($rows | Where-Object result -eq 'wrong').Count
        refused=@($rows | Where-Object result -eq 'refused').Count
        reread=@($rows | Where-Object reread).Count
        p50=$times[[Math]::Ceiling($times.Count*.5)-1]; p95=$times[[Math]::Ceiling($times.Count*.95)-1]
    }
}
$summary | Format-Table -AutoSize
$out = Join-Path $Frames "recognition-$Group.json"
[pscustomobject]@{ summary=$summary; cases=$cases } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $out -Encoding UTF8
$failed = @($cases | Where-Object result -in 'wrong','refused')
if ($failed.Count) {
    $failed | Select-Object -First 10 sample,variant,expected,actual,error | Format-Table -AutoSize
    throw "$($failed.Count) 项未通过。$out"
}
if ($Group -eq 'All') {
    & (Join-Path $PSScriptRoot 'Test-NikkeSynchronizerLevel.ps1')
    & (Join-Path $PSScriptRoot 'Test-NikkeDigitRecognition.ps1') -Frames $Frames
    & (Join-Path $PSScriptRoot 'Export-NikkeRecognitionCoverage.ps1') -Frames $Frames
}
