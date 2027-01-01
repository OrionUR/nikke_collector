$script:NikkeMaterialNames = [ordered]@{
    credit = '信用点'
    battleData = '战斗数据辑'
    coreDust = '芯尘'
}
$script:NikkeBoxNames = [ordered]@{
    thirtyDay = '30天成长补给箱'
    challenger = '挑战者成长宝箱'
    arkSupplyI = '方舟官方补给物资 I'
    creditBox = '信用点盒'
    battleDataBox = '战斗数据辑盒'
    coreDustBox = '芯尘盒'
    growthSet = '成长套组'
}
$script:NikkeTimedBoxes = @('creditBox','battleDataBox','coreDustBox','growthSet')
$script:NikkeMaterialColors = @{ credit='Gold'; battleData='Blue'; coreDust='Red' }
$script:NikkeIconProfiles = $null
$script:NikkeQuantityPattern = '[0-9]{1,15}|[0-9]{1,3}(?:,[0-9]{3}){1,4}'
$script:NikkeSyncDigits = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'synchronizer-digits.json') -Raw -Encoding UTF8 |
    ConvertFrom-Json
$script:NikkeRateDigits = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'resource-digits.json') -Raw -Encoding UTF8 |
    ConvertFrom-Json
. (Join-Path $PSScriptRoot 'OutpostReview.ps1')
$script:NikkeInventoryDiagnosticRegions = @(
    [Drawing.Rectangle]::new(0,28,140,48),
    [Drawing.Rectangle]::new(900,117,556,177)
)

function Get-NikkeResourcePage {
    param([Drawing.Bitmap]$Image, [string]$Expected, [ref]$FailureDetail, [ref]$FailureRegions)
    switch ($Expected) {
        'ResourceLobby' {
            if (-not [NikkeCollector.ResourceVision]::HasLobbyUnderline($Image)) {
                if ($null -ne $FailureDetail) { $FailureDetail.Value = '大厅底部的选中标志未通过校验。' }
                return
            }
            $arkReads = ''
            if (-not (Test-NikkeLobbyArk $Image ([ref]$arkReads))) {
                if ($null -ne $FailureDetail) { $FailureDetail.Value = "大厅「方舟」校验失败。OCR $arkReads。" }
                return
            }
            $reads = [Collections.Generic.List[string]]::new()
            foreach ($mode in @(,@(@(1377,1369,95,35),4,'Original') +
                                 ,@(@(1377,1369,95,35),3,'Dark') +
                                 ,@(@(1362,1370,115,32),4,'Original'))) {
                $read = Read-NikkeText $Image $mode[0] $mode[1] $mode[2]
                if ($read -ceq '物品栏') { return [pscustomobject]@{ Page = $Expected } }
                $reads.Add("「$read」")
            }
            $tight = Read-NikkeText $Image @(1377,1375,90,30) 4
            if ($tight -cmatch '^物品栏\p{P}*$') {
                return [pscustomobject]@{ Page = $Expected }
            }
            $reads.Add("「$tight」")
            if ($null -ne $FailureDetail) { $FailureDetail.Value = "大厅「物品栏」校验失败。OCR $($reads -join ' / ')。" }
        }
        'Outpost' {
            $banner = $Image.GetPixel(1551,184)
            if ($banner.B -gt 155 -and $banner.B - $banner.R -gt 80 -and
                (Test-NikkeText $Image @(975,164,289,57) '防御前哨基地')) {
                return [pscustomobject]@{ Page = $Expected }
            }
        }
        'InventoryDetail' {
            if ($Image.GetPixel(138,110).GetBrightness() -ge 0.53) { return }
            $closeY = [NikkeCollector.ResourceVision]::FindItemClose($Image)
            if ($closeY) { return [pscustomobject]@{ Page = $Expected; CloseY = $closeY } }
        }
        default {
            $active = @(foreach ($tab in @(
                @{ Name = 'Consumables'; X = 950 },
                @{ Name = 'Materials'; X = 1080 },
                @{ Name = 'EquipmentTab'; X = 1216 },
                @{ Name = 'CollectionTab'; X = 1350 }
            )) {
                $pixel = $Image.GetPixel($tab.X, 231)
                if ($pixel.R -lt 95 -and $pixel.G -gt 120 -and $pixel.B -gt 155) { $tab.Name }
            })
            $titles = @(Read-NikkeText $Image @(0,28,140,48) 3)
            if ('物品栏' -cnotin $titles) { $titles += Read-NikkeText $Image @(0,28,140,48) 4 }
            if ('物品栏' -cnotin $titles -and $active.Count -eq 1) {
                $titles += Read-NikkeText $Image @(0,18,198,64) 2
            }
            $tabReads = if ($active.Count) { $active -join ' / ' } else { '无' }
            if ('物品栏' -cnotin $titles) {
                if ($null -ne $FailureDetail) {
                    $FailureDetail.Value = "物品栏标题未通过校验。OCR「$($titles -join ' / ')」，高亮页签「$tabReads」。"
                }
                return
            }
            if ($null -ne $FailureRegions) { $FailureRegions.Value = $script:NikkeInventoryDiagnosticRegions }
            if ($active.Count -ne 1 -or ($Expected -ne 'Inventory' -and $active[0] -cne $Expected)) {
                if ($null -ne $FailureDetail) {
                    $FailureDetail.Value = "物品栏页签未通过校验。预期「$Expected」，高亮页签「$tabReads」，标题 OCR「$($titles -join ' / ')」。"
                }
                return
            }
            $selected = $active[0]
            $description = @()
            $heading = @()
            $label = @()
            if ($selected -cin 'Consumables','Materials') {
                $caption = if ($selected -ceq 'Consumables') { '消耗' } else { '材料' }
                $area = @(932,184,63,25)
                $description = @(Read-NikkeText $Image $area 4)
                if ($description[0] -notlike "*$caption*") { $description += Read-NikkeText $Image $area 4 Dark }
                if (-not ($description -like "*$caption*")) {
                    $heading = @(Read-NikkeText $Image @(907,123,140,57) 3)
                    if ('库存' -cnotin $heading) { $heading += Read-NikkeText $Image @(907,123,140,57) 4 Light }
                    if ('库存' -cnotin $heading) {
                        $labelArea = if ($selected -ceq 'Consumables') { @(966,247,48,21) } else { @(1090,241,68,32) }
                        $label = @(Read-NikkeText $Image $labelArea 3)
                        if ($caption -cnotin $label) { $label += Read-NikkeText $Image $labelArea 4 Dark }
                    }
                    $popup = Get-NikkeResourcePage $Image 'InventoryDetail'
                    if ($popup -or ('库存' -cnotin $heading -and $caption -cnotin $label)) {
                        if ($null -ne $FailureDetail) {
                            $FailureDetail.Value = "物品栏标题 OCR「$($titles -join ' / ')」，高亮页签「$selected」，说明 OCR「$($description -join ' / ')」，库存标题 OCR「$($heading -join ' / ')」，页签 OCR「$($label -join ' / ')」，物品详情弹窗 $([bool]$popup)。"
                        }
                        return
                    }
                }
            }
            return [pscustomobject]@{
                Page = $Expected; Tab = $selected
                InventoryEvidence = [ordered]@{ title = $titles; highlightedTab = $selected; description = $description; heading = $heading; tabText = $label }
            }
        }
    }
}

function Test-NikkeSupplyNumber {
    param([Drawing.Bitmap]$Image, [int]$Top)
    $area = [Drawing.Rectangle]::new(1140,$Top,280,45)
    $glyphs = @([NikkeCollector.Glyphs]::SegmentDarkText($Image,$area,130) |
        Where-Object { $_.Bounds.Height -ge 10 })
    if ($glyphs.Count -lt 2) { return $false }
    $last = $glyphs[-1].Bounds
    $before = $glyphs[-2].Bounds
    return $last.Width -in 3..7 -and $last.Height -in 16..24 -and
        $last.Left - $before.Right -ge 6 -and $before.Width -ge 16
}

# On a small window OCR often loses the title or a character in 持有数.
# Locate the three-character label, colon and numeric run on the second
# line before allowing a damaged prefix to supply a quantity vote.
function Get-NikkeStockDigitCount {
    param([Drawing.Bitmap]$Image,[int]$Top)
    $area = [Drawing.Rectangle]::new(1028,($Top+45),504,43)
    $counts = @(foreach ($t in 186,192,198,204) {
        $glyphs = @([NikkeCollector.Glyphs]::SegmentDarkText($Image,$area,$t) | Where-Object { $_.Bounds.Height -ge 8 })
        if ($glyphs.Count -lt 5) { continue }
        $boxes = $glyphs.Bounds
        $colon = @(3..5 | Where-Object { $_ -lt $boxes.Count-1 -and $boxes[$_].Width -le 6 -and $boxes[$_].Height -in 9..14 })
        if ($colon.Count -ne 1) { continue }
        $i = $colon[0]
        if (($boxes[$i].Left - $boxes[0].Left) -notin 63..70 -or
            ($boxes[$i+1].Left - $boxes[$i].Right) -notin 5..13 -or
            [Math]::Abs($boxes[0].Left + $boxes[-1].Right - 2560) -gt 10) { continue }
        $digits = $boxes[($i+1)..($boxes.Count-1)]
        if (@($digits | Where-Object { $_.Height -notin 14..20 -or $_.Width -notin 6..13 }).Count) { continue }
        $digits.Count
    })
    if ($counts.Count -ge 2 -and @($counts | Select-Object -Unique).Count -eq 1) { return $counts[0] }
}

function Read-NikkeStockLine {
    param([Drawing.Bitmap]$Image,[int]$Top,$Previous)
    $count = Get-NikkeStockDigitCount $Image $Top
    if (-not $count) { return }
    $scales = [Collections.Generic.HashSet[int]]::new()
    $value = $Previous
    foreach ($area in @(@(1120,($Top+45),320,43),@(1028,($Top+47),504,41),@(1180,($Top+47),200,36))) {
        foreach ($scale in 1,2,3,4,5) {
            $line = Read-NikkeText $Image $area $scale
            if ($line -cnotmatch '^([^:0-9]{1,5}):(.{1,15})$' -or $Matches[2].Length -ne $count) { continue }
            if ($Matches[1].IndexOfAny([char[]]'持有数') -lt 0) { continue }
            $number = ConvertFrom-NikkeQuantity $Matches[2] -Plain
            if ($null -eq $number) { continue }
            if ($null -ne $value -and $value -ne $number) { throw "持有数读数冲突（$value / $number）。" }
            $value = $number
            [void]$scales.Add($scale)
        }
        if ($scales.Count -ge 2) {
            if ($null -ne $script:NikkeDiagnosticReads) {
                $script:NikkeDiagnosticReads.Add([ordered]@{method='stock-line';digits=$count;scales=@($scales);value=$value})
            }
            return $value
        }
    }
}

function ConvertFrom-NikkeQuantity {
    param([string]$Text,[switch]$Plain)
    $digits = ConvertFrom-NikkeNumberText $Text
    if ($Plain -and $digits.Contains(',')) { return }
    if ($digits -cmatch "^($script:NikkeQuantityPattern)$") { return [long]$digits.Replace(',','') }
}

function ConvertFrom-NikkeBoxName {
    param([string]$Name)
    if ($Name -cmatch '^成长套组[:：]?([^:：]{1,3})[Hh]$') {
        $hours = ConvertFrom-NikkeNumberText $Matches[1]
        if ($hours -cmatch '^[1-9][0-9]{0,2}$') { return "成长套组:${hours}H" }
    }
    if ($Name -cmatch '^(.{2})[天夭]成长补给箱$' -and (ConvertFrom-NikkeNumberText $Matches[1]) -ceq '30') {
        return '30天成长补给箱'
    }
    return $Name -creplace '^方舟官方补给物资[丨Il1|]$', '方舟官方补给物资I'
}

function Read-NikkeBoxTitle {
    param([Drawing.Bitmap]$Image,[int]$Top,[string]$ExpectedKind)
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $scales = [Collections.Generic.HashSet[int]]::new()
    foreach ($area in @(@(1120,$Top,320,45),@(1028,$Top,504,43))) {
        foreach ($scale in 1,2,3,4,5) {
            $name = Read-NikkeText $Image $area $scale
            $name = ConvertFrom-NikkeBoxName $name
            $kind = Get-NikkeResourceKind $name
            if (-not $kind) { continue }
            if ($ExpectedKind -and $ExpectedKind -cne $kind) { throw "物品栏图标与详情不符（$name）。" }
            [void]$names.Add($name)
            [void]$scales.Add($scale)
        }
        if ($names.Count -gt 1) { throw "物品名称或规格冲突（$($names -join ' / ')）。" }
        if ($scales.Count -ge 2) { return @($names)[0] }
    }
}

function Read-NikkeMaterialText {
    param($Detail)
    $image = $Detail.Frame.Image
    $top = $Detail.CloseY + 224
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $values = [Collections.Generic.HashSet[long]]::new()
    $scales = [Collections.Generic.HashSet[int]]::new()
    # A readable whole panel can veto a conflicting quantity. It does not
    # provide extra votes for the independent quantity line.
    $panel = @(1028,$top,504,88)
    foreach ($scale in 4,3,5) {
        $text = Read-NikkeText $image $panel $scale Original
        if ($text -cmatch '^(?<title>.*?)持有数:?(?<digits>.*)$') {
            [void]$names.Add($Matches.title)
            $quantity = ConvertFrom-NikkeQuantity $Matches.digits
            if ($null -ne $quantity) { [void]$values.Add($quantity) }
        }
        else { [void]$names.Add($text) }
    }
    $line = Read-NikkeText $image @(1180,$top,200,48) 1 Original
    if ($line -cmatch '^[\u4e00-\u9fff]{2,}$' -and $names.Contains($line) -and
        $line -cnotin $script:NikkeMaterialNames.Values) {
        throw "整块和单行均读到其他物品「$line」。"
    }
    [void]$names.Add($line)
    $name = $null
    foreach ($title in $names) {
        if ((Get-NikkeResourceKind $title) -or $title -cmatch '^(芯尘|信用点|战斗数据辑)盒') {
            throw "材料详情出现消耗品标题「$title」。"
        }
        if (-not (Get-NikkeResourceKind $title -Materials)) { continue }
        if ($name -and $name -cne $title) { throw "物品名称或规格冲突（$name / $title）。" }
        $name = $title
    }
    foreach ($area in @(@(1120,($top + 45),320,43),@(1028,($top + 47),504,41))) {
        foreach ($scale in 1,2,3,4) {
            $text = Read-NikkeText $image $area $scale Original
            if ($text -cnotmatch '^持有数:?(.{1,19})$') { continue }
            $quantity = ConvertFrom-NikkeQuantity $Matches[1]
            if ($null -eq $quantity) { continue }
            [void]$values.Add($quantity)
            [void]$scales.Add($scale)
        }
        if ($values.Count -gt 1) { throw "持有数读数冲突（$($values -join ' / ')）。" }
        if ($scales.Count -ge 2) {
            if ($null -ne $script:NikkeDiagnosticReads) {
                $script:NikkeDiagnosticReads.Add([ordered]@{ method='material-text'; title=$name; scales=@($scales) })
            }
            return [pscustomobject]@{ Name=$name; Quantity=@($values)[0] }
        }
    }
    $fallback = Read-NikkeStockLine $image $top @($values)[0]
    if ($null -ne $fallback) { return [pscustomobject]@{ Name=$name; Quantity=$fallback } }
    throw "无法确认物品名称或持有数（$text）。"
}

function Read-NikkeInventoryDetail {
    param($Detail, [switch]$RequireResource, [switch]$Materials, [string]$ExpectedKind)
    if ($Materials) { return Read-NikkeMaterialText $Detail }
    $area = @(1028,($Detail.CloseY + 224),504,88)
    $candidate = $null
    $confirmedName = $null
    $arkSupplyCandidate = $false
    $incompleteGrowthSet = $null
    $arkSupplyTitlePattern = '^方舟官方补给物资[丨Il1|]$'
    $scales = [Collections.Generic.HashSet[int]]::new()
    $quantity = $null
    foreach ($spec in @(@(4,'Original'),@(3,'Original'),@(5,'Original'),@(3,'SoftDark'),@(4,'SoftDark'))) {
        if ($spec[1] -eq 'SoftDark' -and $scales.Count -ge 2 -and $confirmedName) { break }
        $text = Read-NikkeText $Detail.Frame.Image $area $spec[0] $spec[1]
        if ($text -notmatch "^(?<name>[^:]{2,36}?(?::[^:]{1,4})?)持有数:?(?<quantity>.{1,19})$") { continue }
        $value = ConvertFrom-NikkeQuantity $Matches.quantity
        if ($null -eq $value) { continue }
        $name = ConvertFrom-NikkeBoxName $Matches.name
        if ($null -ne $quantity -and $quantity -ne $value) { throw "持有数读数冲突（$quantity / $value）。" }
        $quantity = $value
        [void]$scales.Add($spec[0])
        $candidate = $name
        if (Get-NikkeResourceKind $name) {
            if ($confirmedName -and $name -cne $confirmedName) { throw "物品名称或规格冲突（$confirmedName / $name）。" }
            $confirmedName = $name
        }
        elseif ($name -cmatch '^方舟官方补给物资[《》]?$') { $arkSupplyCandidate = $true }
        elseif ($name -clike '成长套组*') { $incompleteGrowthSet = $name }
    }
    if (($scales.Count -lt 2 -or -not $confirmedName) -and $ExpectedKind) {
        $title = Read-NikkeBoxTitle $Detail.Frame.Image $area[1] $ExpectedKind
        if ($title -and $confirmedName -and $title -cne $confirmedName) { throw '物品名称或规格冲突。' }
        if ($title) { $confirmedName = $title }
    }
    if ($scales.Count -lt 2) {
        if ($confirmedName) { $quantity = Read-NikkeStockLine $Detail.Frame.Image $area[1] $quantity }
        if (-not $confirmedName -or $null -eq $quantity) { throw "无法确认物品名称或持有数（$text）。" }
    }
    if ($arkSupplyCandidate -and -not $confirmedName -and $ExpectedKind -in '','arkSupplyI') {
        if ($null -ne $script:NikkeDiagnosticReads) {
            $script:NikkeDiagnosticReads.Add([ordered]@{ method='inventory-title-review' })
        }
        $titleArea = @($area[0],$area[1],$area[2],43)
        foreach ($scale in 3,4,5) {
            if ((Read-NikkeText $Detail.Frame.Image $titleArea $scale) -cmatch $arkSupplyTitlePattern) {
                $confirmedName = '方舟官方补给物资I'
                break
            }
        }
        if (-not $confirmedName -and $ExpectedKind -ceq 'arkSupplyI') {
            $center = @(1140,$area[1],280,50)
            $hits = 0
            foreach ($scale in 1,3,5) {
                if ((Read-NikkeText $Detail.Frame.Image $center $scale) -cmatch $arkSupplyTitlePattern) { $hits++ }
            }
            if ($hits -ge 2) { $confirmedName = '方舟官方补给物资I' }
        }
    }
    if ($confirmedName -ceq '方舟官方补给物资I' -and -not (Test-NikkeSupplyNumber $Detail.Frame.Image $area[1])) {
        throw '无法确认方舟官方补给物资的末尾编号。'
    }
    if ($RequireResource -and -not $confirmedName -and $incompleteGrowthSet) {
        throw "无法确认成长套组的小时数（$incompleteGrowthSet）。"
    }
    if ($confirmedName) { $candidate = $confirmedName }
    return [pscustomobject]@{ Name=$candidate; Quantity=$quantity }
}

function Get-NikkeResourceKind {
    param([string]$Name, [switch]$Materials)
    if ($Materials) {
        foreach ($entry in $script:NikkeMaterialNames.GetEnumerator()) {
            if ($Name -ceq $entry.Value) { return $entry.Key }
        }
        return
    }
    if ($Name -cmatch '^成长套组[:：]?[1-9]\d{0,2}[Hh]$') { return 'growthSet' }
    foreach ($entry in $script:NikkeBoxNames.GetEnumerator()) {
        if ($entry.Key -ceq 'growthSet') { continue }
        if ($Name -ceq ($entry.Value -replace '\s+', '')) { return $entry.Key }
    }
}

function Read-NikkeHourBadge {
    param([Drawing.Bitmap]$Image,[int[]]$Area)
    # Compare the whole hour label, including its numeral and 小时. Only
    # known resource boxes use this path, never arbitrary inventory tiles.
    if ($Area[2] -eq 63 -and $Area[3] -eq 23) {
        $r = [Drawing.Rectangle]::new(($Area[0]+6),($Area[1]+5),38,15)
        $profiles = $script:NikkeLabelProfiles.list
    } elseif ($Area[2] -eq 68 -and $Area[3] -eq 29) {
        $r = [Drawing.Rectangle]::new(($Area[0]+2),($Area[1]+5),45,18)
        $profiles = $script:NikkeLabelProfiles.hours
    } else { return }
    $scores = @(foreach ($profile in $profiles.PSObject.Properties) {
        $d = [NikkeCollector.Raster]::LabelDistance($Image,$r,[Convert]::FromBase64String($profile.Value))
        [pscustomobject]@{hour=[int]$profile.Name; distance=$d}
    })
    $top = @($scores | Sort-Object distance)
    if ($top.Count -gt 1 -and $top[0].distance -lt 0.112 -and
        $top[1].distance - $top[0].distance -gt 0.006) { return $top[0].hour }
}

function Read-NikkeBoxHours {
    param([Drawing.Bitmap]$Image, [int[]]$Area, [switch]$Optional, [switch]$KnownBox, [int]$ExpectedHours)
    $partial = [Collections.Generic.List[int]]::new()
    $variants = @(@(4,'Original'),@(3,'Original'),@(5,'Original'))
    if ($KnownBox) { $variants += @(@(4,'Dark'),@(3,'Dark'),@(5,'Dark'),@(2,'Dark')) }
    foreach ($spec in $variants) {
        $text = Read-NikkeText $Image $Area $spec[0] $spec[1]
        if ($text -cnotmatch '^(.{1,2})(小时|小的?|刂[明叨谢]?)$') { continue }
        $complete = $Matches[2] -ceq '小时'
        if (-not ($KnownBox -or $complete)) { continue }
        $hours = ConvertFrom-NikkeNumberText $Matches[1]
        if ($hours -cnotmatch '^[1-9][0-9]?$') { continue }
        if ($complete -and $text -ceq "${hours}小时" -and -not $partial.Count) { return [int]$hours }
        $partial.Add([int]$hours)
    }
    $values = @($partial | Select-Object -Unique)
    if ($partial.Count -ge 2 -and $values.Count -eq 1) { return $values[0] }
    # For an unreadable popup, require a matching list badge as well.
    if ($KnownBox -and ($Optional -or $ExpectedHours) -and $values.Count -le 1) {
        $badge = Read-NikkeHourBadge $Image $Area
        if ($badge -and ($Optional -or $badge -eq $ExpectedHours) -and
            (-not $values.Count -or $badge -eq $values[0])) { return $badge }
    }
    if (-not $Optional) { throw "无法确认资源盒小时数（$text）。" }
}

function Read-NikkeSynchronizerLevel {
    param([Drawing.Bitmap]$Image)
    # Only the gold level is eligible. The white LV prefix and /200 cap are outside its ink mask.
    $area = [Drawing.Rectangle]::new(2167,320,124,47)
    $strengths = [NikkeCollector.ResourceVision]::DigitThresholds($Image,$area,'Gold')
    $trace = [ordered]@{method='synchronizer-decision'; thresholds=$strengths; reason='segmentation'; value=$null}
    if ($null -ne $script:NikkeDiagnosticReads) { $script:NikkeDiagnosticReads.Add($trace) }
    if (-not $strengths.Count) { throw '同步器等级的金色笔画对比度不足。' }
    $digits = [NikkeCollector.ResourceVision]::Digits($Image,$area,'Gold',$strengths[1],13)
    if ($digits.Count -notin 1..5 -or $digits[0].Bounds.Left -le $area.Left -or
        $digits[-1].Bounds.Right -ge $area.Right) { throw '无法定位首位妮姬等级栏的金色数字。' }
    $left = $digits[0].Bounds.X - 5
    $top = ($digits.Bounds.Y | Measure-Object -Minimum).Minimum - 4
    $right = $digits[-1].Bounds.Right + 4
    $bottom = ($digits.Bounds.Bottom | Measure-Object -Maximum).Maximum + 5
    $label = @($left,$top,($right - $left),($bottom - $top))
    $evidence = Get-NikkeDigitEvidence $Image $area $digits $strengths $script:NikkeSyncDigits
    $trace.positions = $evidence
    $votes = [Collections.Generic.List[string]]::new()
    $seen = [Collections.Generic.List[string]]::new()
    $conflicts = [Collections.Generic.List[string]]::new()
    $trace.reason = 'insufficient'
    $modes = @(@(4,'Original'),@(4,'Dark'),@(3,'Original'),@(5,'Original'),@(3,'SoftDark'))
    $modes += @(@(2,'Original'),@(2,'Dark'),@(3,'Dark'),@(4,'SoftDark'),@(4,'Original'))
    $scales = [Collections.Generic.HashSet[int]]::new()
    $inks = [Collections.Generic.HashSet[string]]::new()
    $extended = $false
    $weakRepair = $false
    for ($pass=0; $pass -lt $modes.Count; $pass++) {
        if ($pass -eq 5) {
            # A correction without full stroke consensus needs extra scales
            # and an independent complete numeric reading.
            if ($conflicts.Count -or ($votes.Count -ge 2 -and -not $weakRepair)) { break }
            $extended = $true
        }
        $spec = $modes[$pass]
        if ($pass -eq 9) { $label = @(($left-2),($top-2),($right-$left+4),($bottom-$top+4)) }
        $text = Read-NikkeText $Image $label $spec[0] $spec[1]
        if (-not $text) { continue }
        $seen.Add($text)
        if ($text.Length -ne $digits.Count) { continue }
        # Reject partial strings (e.g. "04,") before any digit may veto a reading.
        $candidate = ConvertFrom-NikkeNumberText ($text -creplace '[日旦]','8' -creplace '囗','0')
        if ($candidate -cnotmatch '^[1-9][0-9]*$') { continue }
        $weak = $false
        $complete = $true
        for ($i=0; $i -lt $digits.Count; $i++) {
            $position = $evidence[$i]
            $verified = $position.confirmed
            $needed = [string]$candidate[$i]
            if ($text[$i] -cne $candidate[$i]) {
                # A replacement needs its own pixel evidence. This also prevents
                # a weak middle stroke in an 8 being read as D or O.
                if ($verified -cne $needed) {
                    if ($verified -or $needed -in '0','8' -or $position.template -cne $needed -or
                        $position.raw -cnotin $needed,'?') { $complete=$false; break }
                    $weak = $true
                }
            }
            elseif ($verified -and $verified -cne $needed) {
                $conflicts.Add($text)
                $complete=$false
                break
            }
        }
        if ($complete) {
            if ($weak) { $weakRepair = $true }
            $votes.Add($candidate)
            [void]$scales.Add($spec[0])
            [void]$inks.Add($spec[1])
        }
    }
    $trace.extended = $extended
    $trace.weakRepair = $weakRepair
    $trace.votes = $votes.ToArray()
    $trace.conflicts = $conflicts.ToArray()
    # Never splice unrelated partial OCR strings into a level.
    if ($votes.Count -ge 2 -and @($votes | Select-Object -Unique).Count -eq 1 -and
        (-not $weakRepair -or ($extended -and $seen.Contains($votes[0]))) -and
        (-not $extended -or ($votes.Count -ge 3 -and $scales.Count -ge 2 -and $inks.Count -ge 2 -and -not $conflicts.Count))) {
        $direct = @($seen | Where-Object {$_ -ceq $votes[0]}).Count
        # Only an isolated outlier disproved by the pixels can be dropped.
        # Repaired strings alone cannot overrule a different all-numeric read.
        if (-not $conflicts.Count -or ($conflicts.Count -eq 1 -and
            ($direct -ge 2 -or ($votes.Count -ge 3 -and $conflicts[0] -cmatch '[D囗日旦]')))) {
            $trace.value = [int]$votes[0]
            $trace.reason = if ($direct -ge 2 -and -not $conflicts.Count) { 'ocr' } else { 'pixel-review' }
            return $trace.value
        }
    }
    if ($conflicts.Count) { $trace.reason='stroke-conflict' }
    elseif (@($votes | Select-Object -Unique).Count -gt 1) { $trace.reason='ocr-conflict' }
    throw "无法确认首位妮姬的同步器等级（$($seen -join ' / ')）。"
}

function Read-NikkeOutpostRates {
    param([Drawing.Bitmap]$Image, $Frame, $Notice, [string]$Store)
    if ($null -ne $Notice) { $Notice.correction=$null }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $review = [ordered]@{ reason='unknown-level'; assisted=[ordered]@{} }
    $rates = $null
    $status = 'error'
    try {
        $row = Get-NikkeOutpostContext $Image $review $Store
        if ($row.verified) {
            $review.reason = 'verified-level'
            $rates = $row.full
        } elseif ($row) {
            $observed = Read-NikkeOutpostLabels $Image $Frame $review
            Confirm-NikkeOutpostRates $Image $observed $review $row
            $rates = $row.full
        } elseif ($review.reason -eq 'table-unavailable') {
            $rates = Read-NikkeOutpostLabels $Image $Frame $review
            foreach ($field in $script:NikkeRateFields) {
                if (-not (Test-NikkeRateAgreement $Image $field $rates[$field.Key] $review.boundaries[$field.Key].labels)) {
                    throw '产出表不可用，无法通过完整标签复核。'
                }
            }
        } else {
            throw '无法确认前哨基地防御等级，请保持基地标题清晰可见。'
        }
        if ($review.assisted.Count -and $null -ne $Notice) {
            $items = @(foreach ($field in $script:NikkeRateFields) {
                $key=$field.Key
                if ($review.assisted.Contains($key)) {
                    [pscustomobject]@{name=$script:NikkeMaterialNames[$key]; value=$rates[$key]; unit=$field.Unit; method=$review.assisted[$key]}
                }
            })
            $Notice.correction = [pscustomobject]@{level=$row.level;items=$items}
        }
        $status = 'read'
        return $rates
    }
    finally {
        if ($script:NikkeCaptureDiagnostics) {
            $review.elapsedMs = [Math]::Round($timer.Elapsed.TotalMilliseconds,2)
            $regions = @($script:NikkeOutpostTitle) + @($script:NikkeRateFields.Label)
            Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics '防御等级与产出复核' $status $review $rates $Frame $regions -Image $Image
        }
    }
}

function Open-NikkeInventoryCard {
    param($Inventory, [Drawing.Rectangle]$Card, [Threading.CancellationToken]$Cancellation)
    Move-NikkePage $Inventory @(($Card.X + 52),($Card.Y + 50)) 'InventoryDetail' $Cancellation
}

function Close-NikkeInventoryCard {
    param($Detail, [string]$Tab, [Threading.CancellationToken]$Cancellation)
    Move-NikkePage $Detail @(1595,$Detail.CloseY) $Tab $Cancellation
}

function Get-NikkeInventoryProfiles {
    if ($script:NikkeIconProfiles) { return $script:NikkeIconProfiles }
    $data = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'resource-icons.json') -Raw -Encoding UTF8 |
        ConvertFrom-Json
    $profiles = @{}
    foreach ($tab in $data.PSObject.Properties) {
        $profiles[$tab.Name] = @(
            foreach ($item in $tab.Value.PSObject.Properties) {
                foreach ($sample in $item.Value) {
                    [pscustomobject]@{ Kind = $item.Name; Pixels = [Convert]::FromBase64String($sample) }
                }
            }
        )
    }
    $script:NikkeIconProfiles = $profiles
    return $profiles
}

function Get-NikkeMaterialIconArea {
    param([int]$CloseY)
    [Drawing.Rectangle]::new(1214,($CloseY + 67),134,136)
}

function Get-NikkeMaterialIconMatch {
    param([byte[]]$Signature)
    $profiles = Get-NikkeInventoryProfiles
    $distances = @{}
    $overlaps = @{}
    # Compare with boxes too. Multiple profiles of one kind are not competing items.
    foreach ($profile in $profiles.Materials + $profiles.Consumables) {
        $kind = $profile.Kind
        $distance = [NikkeCollector.ResourceVision]::IconDistance($Signature,$profile.Pixels)
        if (-not $distances.ContainsKey($kind) -or $distance -lt $distances[$kind]) {
            $distances[$kind] = $distance
        }
        if ($script:NikkeMaterialColors.ContainsKey($kind)) {
            $score = [NikkeCollector.ResourceVision]::MaterialColorOverlap($Signature,$profile.Pixels,$script:NikkeMaterialColors[$kind])
            $overlaps[$kind] = [Math]::Max($score,[double]$overlaps[$kind])
        }
    }
    $art = @($distances.GetEnumerator() | Sort-Object Value)
    $color = @($overlaps.GetEnumerator() | Sort-Object Value -Descending)
    $accepted = $art.Count -ge 2 -and $color.Count -ge 2 -and $art[0].Key -ceq $color[0].Key -and
        $art[0].Value -lt 0.08 -and $art[1].Value - $art[0].Value -ge 0.04 -and
        $color[0].Value -ge 0.50 -and $color[0].Value - $color[1].Value -ge 0.25
    [pscustomobject]@{
        kind=$art[0].Key; distance=$art[0].Value; nextKind=$art[1].Key; nextDistance=$art[1].Value
        colorKind=$color[0].Key; overlap=$color[0].Value; nextOverlap=$color[1].Value; accepted=$accepted
    }
}

function Find-NikkeInventoryKind {
    param([byte[]]$Signature, [object[]]$Profiles)
    $bestDistance = 0.08
    $best = $null
    foreach ($profile in $Profiles) {
        $distance = [NikkeCollector.ResourceVision]::IconDistance($Signature, $profile.Pixels)
        if ($distance -lt $bestDistance) {
            $bestDistance = $distance
            $best = $profile.Kind
        }
    }
    return $best
}

function Test-NikkeInventoryRowsOverlap {
    param([object[]]$Previous, [object[]]$Current)
    foreach ($before in $Previous) {
        foreach ($after in $Current) {
            if ([NikkeCollector.ResourceVision]::IconDistance($before, $after) -lt 0.04) { return $true }
        }
    }
    return $false
}

function Test-NikkeSameInventoryView {
    param([object[]]$Previous, [object[]]$Current)
    if ($Previous.Count -ne $Current.Count) { return $false }
    for ($i = 0; $i -lt $Current.Count; $i++) {
        $before = $Previous[$i]
        $after = $Current[$i]
        if ([Math]::Abs($before.Card.X - $after.Card.X) -gt 1 -or [Math]::Abs($before.Card.Y - $after.Card.Y) -gt 1 -or
            [NikkeCollector.ResourceVision]::IconDistance($before.Signature, $after.Signature) -ge 0.04) {
            return $false
        }
    }
    return $true
}

function Read-NikkeResourcePageData {
    param(
        $Page, [Threading.CancellationToken]$Cancellation, [scriptblock]$Read,
        [Drawing.Rectangle]$Region = [Drawing.Rectangle]::Empty,
        [Drawing.Rectangle[]]$EvidenceRegions
    )
    if (-not $PSBoundParameters.ContainsKey('EvidenceRegions') -and $Region.Width -gt 0) {
        $EvidenceRegions = @($Region)
    }
    $readPage = {
        param($observed)
        if ($script:NikkeCaptureDiagnostics) {
            $field = switch ($observed.Page) {
                'InventoryDetail' { '物品名称、数量与规格' }
                'Outpost' { '前哨基地产出' }
                'Equipment' { '同步器等级' }
                default { $observed.Page }
            }
            return Invoke-NikkeDiagnosticRead $script:NikkeCaptureDiagnostics $field $observed $EvidenceRegions $Read
        }
        return & $Read $observed
    }
    try { return & $readPage $Page }
    catch {
        $first = $_.Exception.GetBaseException()
        if ($first -is [OperationCanceledException]) { throw }
        Assert-NikkeRunning $Cancellation
        $retry = $null
        $evidence = $Page.Frame
        try {
            $retry = Wait-NikkePage $Page.Frame.Window $Page.Page $Cancellation -SameRole $Page.Signature -Quick -NoDiagnostic
            if (-not $retry -or -not (Test-NikkeFrameGeometry $retry.Frame $Page.Frame) -or $retry.CloseY -ne $Page.CloseY -or
                ($Page.Page -eq 'InventoryDetail' -and -not (Test-NikkeResumeFrame $Page $retry.Frame))) {
                throw "$($first.Message) 重试时无法确认原读取页面。"
            }
            $evidence = $retry.Frame
            return & $readPage $retry
        }
        catch {
            $cause = $_.Exception.GetBaseException()
            if (-not $Cancellation.IsCancellationRequested -and $cause -isnot [OperationCanceledException]) {
                $cause.Data['NikkeResourceReadFailure'] = $true
            }
            if ($script:NikkeCaptureDiagnostics -and -not $Cancellation.IsCancellationRequested -and $cause -isnot [OperationCanceledException]) {
                $detail = if ($retry -and $first.Message -ne $cause.Message) { "首次读取。$($first.Message)" }
                $failedRegion = if ($retry -and [object]::ReferenceEquals($evidence,$retry.Frame)) { $Region }
                    else { [Drawing.Rectangle]::Empty }
                $crops = if ($failedRegion.Width -gt 0) {
                    if ($EvidenceRegions.Count) { $EvidenceRegions } else { $failedRegion }
                }
                Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $evidence "Read-$($Page.Page)" -Failure -Detail $detail -Regions $crops
            }
            throw
        }
        finally { if ($retry) { $retry.Frame.Dispose() } }
    }
}

function Read-NikkeInventoryItem {
    param($Detail, $Candidate, [switch]$Materials)
    if ($Materials) {
        $area = Get-NikkeMaterialIconArea $Detail.CloseY
        $popup = Get-NikkeMaterialIconMatch ([NikkeCollector.ResourceVision]::DescribeDetailIcon($Detail.Frame.Image,$area))
        $list = $Candidate.MaterialIcon
        if ($null -ne $script:NikkeDiagnosticReads) {
            $script:NikkeDiagnosticReads.Add([ordered]@{ method='material-icons'; list=$list; popup=$popup })
        }
        if (-not $list.accepted -or -not $popup.accepted -or $list.kind -cne $Candidate.Kind -or
            $popup.kind -cne $list.kind) {
            throw "无法同时确认材料列表与详情图标的图案和颜色（$($Candidate.Kind) / $($popup.kind)）。"
        }
    }
    $record = Read-NikkeInventoryDetail $Detail -RequireResource -Materials:$Materials -ExpectedKind $Candidate.Kind
    $kind = Get-NikkeResourceKind $record.Name -Materials:$Materials
    if ($Materials -and -not $record.Name) { $kind = $popup.kind }
    $names = if ($Materials) { $script:NikkeMaterialNames } else { $script:NikkeBoxNames }
    if ($Candidate.Kind -and $Candidate.Kind -cne $kind) {
        throw "物品栏图标与详情不符。预期「$($names[$Candidate.Kind])」，实际读到「$($record.Name)」。"
    }
    if (-not $kind) { return }

    # 补读时也要从同一张详情图中取得规格和数量。
    $hours = $null
    if ($kind -eq 'growthSet') {
        $hours = [int]([regex]::Match($record.Name, '(?i)\d+(?=H$)').Value)
    }
    elseif ($kind -in $script:NikkeTimedBoxes) {
        $hours = Read-NikkeBoxHours $Detail.Frame.Image @(1263,($Detail.CloseY + 83),68,29) -KnownBox -ExpectedHours $Candidate.Hours
    }
    if ($Candidate.Hours -and $Candidate.Hours -ne $hours) {
        throw "$($record.Name) 的小时数不一致。列表 $($Candidate.Hours) 小时，详情 $hours 小时。"
    }
    [pscustomobject]@{ kind = $kind; name = $names[$kind]; hours = $hours; quantity = $record.Quantity }
}

function Test-NikkeEmptyInventory {
    param([Drawing.Bitmap]$Image)
    $area = @(880,560,800,440)
    $text = Read-NikkeText $Image $area 2
    return $text -cin '暂无物品','没有物品','暂无道具','没有道具' -and (Read-NikkeText $Image $area 3) -ceq $text
}

function Read-NikkeInventoryTab {
    param($Page, [object[]]$Profiles, [Threading.CancellationToken]$Cancellation)
    $tab = $Page.Page
    $window = $Page.Frame.Window
    $isMaterials = $tab -eq 'Materials'
    $items = [ordered]@{}
    $previousRows = @()
    $previousTiles = @()
    $current = $null
    try {
        Invoke-NikkeInput $Page $Cancellation {
            param($frame)
            [NikkeCollector.Desktop]::Scroll($frame, 2200, 725, 40)
        }
        for ($pass = 0; $pass -lt 100; $pass++) {
            Assert-NikkeRunning $Cancellation
            Start-Sleep -Milliseconds 800
            $empty = $false
            foreach ($attempt in 0,1) {
                $current = Wait-NikkePage $window $tab $Cancellation
                $image = $current.Frame.Image
                $complete = $false
                $cards = [NikkeCollector.ResourceVision]::LocateInventory($image,[ref]$complete)
                if ($complete) { break }
                $blank = $pass -eq 0 -and -not $cards.Length -and (Test-NikkeEmptyInventory $image)
                if ($script:NikkeCaptureDiagnostics) {
                    $read = [ordered]@{ tab=$tab; pass=$pass; attempt=$attempt; count=$cards.Length; empty=$blank }
                    Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics '物品栏网格' 'observed' $read $null $current.Frame ([Drawing.Rectangle]::new(94,315,2370,936))
                }
                if ($attempt) {
                    if ($empty -and $blank) { return $items }
                    throw [FormatException]::new('重新取帧后仍无法确认物品栏卡片排列或空库存提示。')
                }
                $empty = $blank
                $current.Frame.Dispose()
                $current = $null
                Start-Sleep -Milliseconds 250
            }
            $tiles = @($cards | ForEach-Object {
                [pscustomobject]@{ Card = $_; Signature = [NikkeCollector.ResourceVision]::DescribeIcon($image, $_) }
            })
            $rows = @($tiles | Where-Object { $_.Card.X -eq $cards[0].X } | ForEach-Object { ,$_.Signature })
            if ($previousRows.Count -and -not (Test-NikkeInventoryRowsOverlap $previousRows $rows)) {
                throw [FormatException]::new('滚动物品栏后没有确认相邻列表的重叠项。')
            }
            # 最后一张完整卡片下方可能还有半行，通过滚动前后的位置和图标确认到底。
            if (Test-NikkeSameInventoryView $previousTiles $tiles) { return $items }
            $previousTiles = $tiles
            $previousRows = $rows
            $candidates = @(
                foreach ($tile in $tiles) {
                    Assert-NikkeRunning $Cancellation
                    $card = $tile.Card
                    $kind = Find-NikkeInventoryKind $tile.Signature $Profiles
                    $hours = $null
                    if (-not $isMaterials -and (-not $kind -or $kind -in $script:NikkeTimedBoxes)) {
                        $hours = Read-NikkeBoxHours $image @(($card.X + 32),($card.Y + 12),63,23) -Optional -KnownBox:([bool]$kind)
                    }
                    if ($kind -or $hours) { [pscustomobject]@{ Card=$card; Kind=$kind; Hours=$hours; MaterialIcon=$null } }
                }
            )
            foreach ($candidate in $candidates) {
                if ($isMaterials) {
                    # A highlight may obscure a list card after the previous popup closes.
                    # Refresh the list itself before clicking. A new popup can't fix that evidence.
                    foreach ($attempt in 0,1) {
                        $signature = [NikkeCollector.ResourceVision]::DescribeIcon($current.Frame.Image,$candidate.Card)
                        $match = Get-NikkeMaterialIconMatch $signature
                        if ($match.accepted -and $match.kind -ceq $candidate.Kind) {
                            $candidate.MaterialIcon = $match
                            break
                        }
                        if ($script:NikkeCaptureDiagnostics) {
                            Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics '材料列表图标' 'error' $match $candidate.Kind $current.Frame $candidate.Card
                        }
                        if ($attempt) { throw [FormatException]::new('重新取帧后仍无法确认材料列表图标及颜色。') }
                        Start-Sleep -Milliseconds 250
                        $next = Wait-NikkePage $window $tab $Cancellation -Quick
                        $previous = $current
                        $current = $next
                        try {
                            if (-not (Test-NikkeResumeFrame $previous $current.Frame)) {
                                throw [FormatException]::new('复核图标时材料列表已变化。')
                            }
                        }
                        finally { $previous.Frame.Dispose() }
                    }
                }
                if ($script:NikkeCaptureDiagnostics) {
                    $cardRead = [ordered]@{ tab = $tab; kind = $candidate.Kind; hours = $candidate.Hours }
                    if ($isMaterials) { $cardRead.icon = $candidate.MaterialIcon }
                    Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics '物品候选' 'observed' $cardRead $null $current.Frame $candidate.Card
                }
                $detail = Open-NikkeInventoryCard $current $candidate.Card $Cancellation
                try {
                    $details = @([Drawing.Rectangle]::new(1028,($detail.CloseY + 224),504,88))
                    if ($isMaterials) { $details += Get-NikkeMaterialIconArea $detail.CloseY }
                    if (-not $isMaterials -and (-not $candidate.Kind -or $candidate.Kind -in $script:NikkeTimedBoxes)) {
                        $details += [Drawing.Rectangle]::new(1263,($detail.CloseY + 83),68,29)
                    }
                    $item = Read-NikkeResourcePageData $detail $Cancellation {
                        param($observed)
                        $record = Read-NikkeInventoryItem $observed $candidate -Materials:$isMaterials
                        if (-not $record) { return }
                        $key = "$($record.kind)/$($record.hours)"
                        if ($items.Contains($key) -and $items[$key].quantity -ne $record.Quantity) {
                            throw "$($record.name) 的两个相同规格库存读数不一致。"
                        }
                        $record
                    } -Region ([Drawing.Rectangle]::new(1005,($detail.CloseY + 63),555,271)) -EvidenceRegions $details
                    if ($item) { $items["$($item.kind)/$($item.hours)"] = $item }
                    $next = Close-NikkeInventoryCard $detail $tab $Cancellation
                    $current.Frame.Dispose()
                    $current = $next
                }
                finally { $detail.Frame.Dispose() }
            }
            if ($isMaterials -and $items.Count -eq $script:NikkeMaterialNames.Count) {
                return $items
            }
            Invoke-NikkeInput $current $Cancellation {
                param($frame)
                [NikkeCollector.Desktop]::Scroll($frame, 2200, 725, -1)
            }
            $current.Frame.Dispose()
            $current = $null
        }
        throw '物品栏滚动遍历没有到达末尾。'
    }
    finally { if ($current) { $current.Frame.Dispose() } }
}

function Move-NikkeAccountPage {
    param($Page, [int[]]$Point, [string]$Destination, [Threading.CancellationToken]$Cancellation)
    $next = Move-NikkePage $Page $Point $Destination $Cancellation
    $Page.Frame.Dispose()
    return $next
}

function Invoke-NikkeAccountCapture {
    param([Threading.CancellationToken]$Cancellation, [scriptblock]$OnProgress)
    $profiles = Get-NikkeInventoryProfiles
    $window = Wait-NikkeForegroundGame $Cancellation
    & $OnProgress '已识别前台 NIKKE，正在打开防御前哨基地'
    $page = Wait-NikkePage $window 'ResourceLobby' $Cancellation -TimeoutSeconds 30
    try {
        $page = Move-NikkeAccountPage $page @(715,1196) 'Outpost' $Cancellation
        $outpostNotice = @{}
        $proofStore = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'NikkeCollector\outpost-cn-full'
        $outpost = Read-NikkeResourcePageData $page $Cancellation {
            param($observed)
            Read-NikkeOutpostRates $observed.Frame.Image $observed.Frame $outpostNotice $proofStore
        } -Region ([Drawing.Rectangle]::new(1315,615,285,150)) -EvidenceRegions @()
        $page = Move-NikkeAccountPage $page @(1602,176) 'ResourceLobby' $Cancellation

        & $OnProgress '正在读取物品栏的消耗和材料'
        $page = Move-NikkeAccountPage $page @(1424,1328) 'Inventory' $Cancellation
        if ($page.Tab -eq 'Consumables') { $page.Page = 'Consumables' }
        else { $page = Move-NikkeAccountPage $page @(973,255) 'Consumables' $Cancellation }
        $boxes = Read-NikkeInventoryTab $page $profiles.Consumables $Cancellation
        $page = Move-NikkeAccountPage $page @(1104,255) 'Materials' $Cancellation
        $materials = Read-NikkeInventoryTab $page $profiles.Materials $Cancellation
        $page = Move-NikkeAccountPage $page @(1280,1328) 'ResourceLobby' $Cancellation

        & $OnProgress '正在读取妮姬列表首位角色的同步器等级'
        $page = Move-NikkeAccountPage $page @(995,1323) 'List' $Cancellation
        if ($page.SearchOpen) { $page = Move-NikkeAccountPage $page @(939,292) 'PlainList' $Cancellation }
        Start-Sleep -Milliseconds 2000
        $page = Move-NikkeAccountPage $page @(185,536) 'Equipment' $Cancellation
        $level = Read-NikkeResourcePageData $page $Cancellation {
            param($observed)
            Read-NikkeSynchronizerLevel $observed.Frame.Image
        } -Region ([Drawing.Rectangle]::new(2145,302,174,84))
        $page = Move-NikkeAccountPage $page @(220,1355) 'ResourceLobby' $Cancellation
        Assert-NikkeRunning $Cancellation
        return [pscustomobject]@{
            synchronizerLevel = $level
            outpost = $outpost
            outpostCorrection = $outpostNotice.correction
            materials = [pscustomobject]@{
                credit = $materials['credit/'].quantity
                battleData = $materials['battleData/'].quantity
                coreDust = $materials['coreDust/'].quantity
            }
            consumables = @($boxes.Values | Sort-Object kind, hours)
        }
    }
    finally { $page.Frame.Dispose() }
}
