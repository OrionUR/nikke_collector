[CmdletBinding()]
param([string]$Frames, [string]$ProjectRoot)
$ErrorActionPreference = 'Stop'
if (-not $Frames) { $Frames=Join-Path $PSScriptRoot 'frames' }
if (-not $ProjectRoot) { $ProjectRoot=Split-Path (Split-Path $PSScriptRoot) }
foreach ($file in 'Initialize','Navigation','Recognition','AccountResources') {
    . (Join-Path $ProjectRoot "src\$file.ps1")
}
. (Join-Path $PSScriptRoot 'ResourceFixtures.ps1')
$cases=[Collections.Generic.List[object]]::new()
$sha=[Security.Cryptography.SHA256]::Create()
$plates=[Collections.Generic.List[object]]::new()
$parts=@{}

function Open-ConfirmedImage($Record,[string]$Id) {
    $image=[Drawing.Bitmap]::new(2560,1440)
    $graphics=[Drawing.Graphics]::FromImage($image)
    try {
        $key=[Text.Encoding]::UTF8.GetBytes("$($Record.field)/$($Record.pictures.hash -join '/')")
        if ([BitConverter]::ToString($sha.ComputeHash($key)).Replace('-','') -ine $Id) { throw '样本索引不匹配。' }
        foreach ($pic in $Record.pictures) {
            $bytes=[Convert]::FromBase64String($pic.png)
            if ([BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-','') -ine $pic.hash) { throw '裁图校验失败。' }
            $stream=[IO.MemoryStream]::new($bytes)
            try {
                $crop=[Drawing.Bitmap]::new($stream)
                try {
                    if ($crop.Width -ne $pic.area[2] -or $crop.Height -ne $pic.area[3]) { throw '裁图尺寸不匹配。' }
                    $dest=[Drawing.Rectangle]::new($pic.area[0],$pic.area[1],$crop.Width,$crop.Height)
                    $graphics.DrawImage($crop,$dest,0,0,$crop.Width,$crop.Height,[Drawing.GraphicsUnit]::Pixel)
                } finally { $crop.Dispose() }
            } finally { $stream.Dispose() }
        }
        return $image
    } catch { $image.Dispose(); throw }
    finally { $graphics.Dispose() }
}

function Test-SmallOutpost($Image) {
    $store=Join-Path $Frames ('outpost-606-'+[guid]::NewGuid().ToString('N'))
    $reference=Get-NikkeOutpostReference 606 $store
    $result=@{outpost=$reference.full; synchronizerLevel=560;consumables=@();materials=@{credit=1;battleData=2;coreDust=3}}
    $expected=New-NikkeResourceCode $result
    # Verify the unreliable reads before obtaining clean, independent proof.
    foreach ($width in 1350,1360,1370,1280,1366,2560) {
        $view=Get-FixtureView $Image $width
        try {
            $notice=@{}
            $result.outpost=Read-NikkeOutpostRates $view $null $notice $store
            if (($result.outpost.Values -join '/') -cne '1100/11185/109' -or
                (New-NikkeResourceCode $result) -cne $expected) { throw "606 级 $width 宽资源码错误。" }
            $verified=(Get-NikkeOutpostReference 606 $store).verified
            if ($reference.verified) {
                if ($notice.correction) { throw '内置校验记录被忽略。' }
            } elseif ($width -lt 2560) {
                if ($notice.correction.level -ne 606 -or $verified) { throw "606 级 $width 宽校正或实测标记错误。" }
            } elseif ($notice.correction -or -not $verified) { throw '606 级原图没有独立通过校验。' }
        } finally { $view.Dispose() }
    }
    & {
        function Read-NikkeOutpostLabels { throw '已校验等级不应重复读取产出。' }
        $notice=@{}
        $result.outpost=Read-NikkeOutpostRates $Image $null $notice $store
        if ($notice.correction -or (New-NikkeResourceCode $result) -cne $expected) { throw '606 级复用校验记录失败。' }
    }
    '606 级缩放校正、正常读取、校验记录复用和资源码一致性验证通过。'
}

function Measure-DigitCase($Image,$Record,$Id,$Kind,$Width,$Shift='0,0') {
    $script:NikkeDiagnosticReads=[Collections.Generic.List[object]]::new()
    $value=$reason=$null
    $timer=[Diagnostics.Stopwatch]::StartNew()
    try {
        $value=switch -Regex ($Record.field) {
            '^Synchronizer$' { Read-NikkeSynchronizerLevel $Image }
            '^Outpost$' {
                $rates=Read-NikkeOutpostRates $Image
                $lv=[NikkeCollector.LevelVision]::OutpostLevel($Image,165)
                (@($lv)+@($rates.Values)) -join '/'
            }
            '^Skill([123])$' {
                $a=$Record.pictures[0].area
                Read-NikkeSkillLevel $Image ([Drawing.Rectangle]::new($a[0],$a[1],$a[2],$a[3])) ([int]$Matches[1]) -Located
            }
            '^(Material|Consumable)$' {
                $detail=[pscustomobject]@{Frame=@{Image=$Image}; CloseY=($Record.pictures[0].area[1]-224)}
                (Read-NikkeInventoryDetail $detail -RequireResource -Materials:($Record.field -eq 'Material')).Quantity
            }
            default { throw [ArgumentException]::new('未知回放字段。') }
        }
    } catch [System.Management.Automation.RuntimeException],[InvalidOperationException],[FormatException] {
        if ($_.Exception -is [System.Management.Automation.RuntimeException] -and $_.FullyQualifiedErrorId -cne $_.Exception.Message) { throw }
        $reason=$_.Exception.GetBaseException().Message
    } finally {
        $timer.Stop()
        $log=$script:NikkeDiagnosticReads
        $script:NikkeDiagnosticReads=$null
    }
    $want=$Record.expected
    $status=if ($null -eq $value) {
        if ($want -eq 'reject') { 'blocked' } else { 'refused' }
    } elseif ("$value" -ceq "$want") { 'ok' } else { 'wrong' }
    $decision=$log | Where-Object method -eq 'synchronizer-decision' | Select-Object -First 1
    $first=$log | Where-Object method -eq 'ocr' | Select-Object -First 1
    $firstHit=$null
    if ($Record.field -eq 'Synchronizer' -and $want -ne 'reject') {
        $firstHit=[bool]($first -and ($first.text -replace '\s+','') -ceq "$want")
    }
    $cases.Add([pscustomobject]@{
        suite=$Record.field; source=$Id; kind=$Kind; width=$Width; shift=$Shift
        expected=$want; actual=$value; result=$status; firstOcr=$firstHit
        reason=$(if ($reason) { $reason } else { $decision.reason }); ms=[Math]::Round($timer.Elapsed.TotalMilliseconds,2)
    })
}

# Preserve actual glyph pixels and their sloping baseline. No generated image
# is used for template calibration or counted as an independent capture.
function Add-GoldGlyphs($Plate) {
    $region=[Drawing.Rectangle]::new(2167,320,124,47)
    $glyphs=[NikkeCollector.ResourceVision]::Digits($Plate.image,$region,'Gold',90,13)
    if ($glyphs.Count -ne 3) { throw '组合样本缺少金色字形。' }
    for ($i=0; $i -lt 3; $i++) {
        $key=[string]$Plate.expected[$i]
        $b=$glyphs[$i].Bounds
        if (-not $parts.ContainsKey($key)) {
            $part=[Drawing.Rectangle]::new(($b.X-2),($b.Y-3),21,28)
            $parts[$key]=$Plate.image.Clone($part,[Drawing.Imaging.PixelFormat]::Format32bppRgb)
        }
    }
}

function Measure-Scaled($Plate,[int]$Width,$Kind) {
    $view=Get-FixtureView $Plate.image $Width
    try { Measure-DigitCase $view $Plate $Plate.id $Kind $Width }
    finally { $view.Dispose() }
}

try {
    $directory=Join-Path $Frames 'confirmed-digits'
    $fixtures=if (Test-Path -LiteralPath $directory) { Get-ChildItem -LiteralPath $directory -Filter '*.json' -File | Sort-Object Name }
    if (-not $fixtures) { Write-Warning '本机未收录已确认的诊断裁图，只能运行通用样本。' }
    foreach ($file in $fixtures) {
        $record=Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        $image=Open-ConfirmedImage $record $file.BaseName
        try {
            Measure-DigitCase $image $record $file.BaseName confirmed $record.width
            if ($record.field -eq 'Outpost' -and $record.expected -ceq '606/1100/11185/109') {
                Test-SmallOutpost $image
            }
            if ($record.field -eq 'Synchronizer' -and $record.expected -ne 'reject') {
                $plates.Add(@{id=$file.BaseName; image=$image.Clone(); field='Synchronizer'; expected=$record.expected})
            }
        } finally { $image.Dispose() }
    }
    foreach ($name in 'live-first-detail','detail') {
        $path=Join-Path $Frames "v019-resources\$name.png"
        $plates.Add(@{id=(Get-FileHash -LiteralPath $path).Hash; image=[Drawing.Bitmap]::new($path); field='Synchronizer'; expected='582'})
    }
    $widths=@(1280,1366,1440,1536,1600,1728,1920,2048,2133,2304,2414,2469,2560,2880,3200,3840) +
        @(0..39 | ForEach-Object { 1288+32*$_ })
    foreach ($plate in $plates) {
        foreach ($w in $widths) { Measure-Scaled $plate $w scaled }
    }

    $base=$plates | Where-Object expected -eq '560' | Select-Object -First 1
    if (-not $base) { Write-Warning '缺少 560 级原始裁图，未生成字形组合。' }
    if ($base) {
        $second=$plates | Where-Object expected -eq '582' | Select-Object -First 1
        Add-GoldGlyphs $base
        Add-GoldGlyphs $second
        foreach ($a in ($parts.Keys | Sort-Object)) {
            foreach ($b in ($parts.Keys | Sort-Object)) {
                $composite=$base.image.Clone()
                try {
                    $g=[Drawing.Graphics]::FromImage($composite)
                    try {
                        $g.DrawImageUnscaled($parts[$a],2194,332)
                        $g.DrawImageUnscaled($parts[$b],2216,330)
                    } finally { $g.Dispose() }
                    $case=@{field='Synchronizer';id="$($base.id)+$($second.id)";image=$composite;expected="5$a$b"}
                    foreach ($w in 1366,1920,2414,2560,3840) { Measure-Scaled $case $w generated }
                    foreach ($dx in -2,2) {
                        $shifted=[Drawing.Bitmap]::new(2560,1440)
                        try {
                            $dy=[int]($dx/2)
                            $g=[Drawing.Graphics]::FromImage($shifted)
                            try { $g.DrawImageUnscaled($composite,$dx,$dy) } finally { $g.Dispose() }
                            Measure-DigitCase $shifted $case $case.id shifted 2560 "$dx,$dy"
                        } finally { $shifted.Dispose() }
                    }
                } finally { $composite.Dispose() }
            }
        }
    }
} finally {
    foreach ($plate in $plates) { $plate.image.Dispose() }
    foreach ($image in $parts.Values) { $image.Dispose() }
    $sha.Dispose()
}

$summary=@(foreach ($group in $cases | Group-Object kind) {
    [pscustomobject]@{kind=$group.Name; count=$group.Count; ok=@($group.Group|Where-Object result -eq 'ok').Count
        blocked=@($group.Group|Where-Object result -eq 'blocked').Count
        refused=@($group.Group|Where-Object result -eq 'refused').Count
        wrong=@($group.Group|Where-Object result -eq 'wrong').Count}
})
$summary | Format-Table -AutoSize
[pscustomobject]@{summary=$summary;cases=$cases} | ConvertTo-Json -Depth 6 |
    Set-Content -LiteralPath (Join-Path $Frames 'recognition-Digits.json') -Encoding UTF8
$failed=@($cases | Where-Object { $_.result -in 'wrong','refused' })
if ($failed.Count) {
    $failed | Select-Object -First 10 suite,kind,width,shift,expected,actual,reason | Format-Table -AutoSize
    throw "$($failed.Count) 项数字回归未通过。"
}
