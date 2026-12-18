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

function Read-NikkeInventoryDetail {
    param($Detail, [switch]$RequireResource, [switch]$Materials)
    $area = @(1028,($Detail.CloseY + 224),504,88)
    $candidate = $null
    $arkSupplyCandidate = $null
    $incompleteGrowthSet = $null
    $arkSupplyTitlePattern = '^方舟官方补给物资[丨Il1|]$'
    foreach ($spec in @(@(4,'Original'),@(3,'Original'),@(3,'SoftDark'),@(4,'SoftDark'),@(5,'Original'))) {
        $text = Read-NikkeText $Detail.Frame.Image $area $spec[0] $spec[1]
        if ($text -notmatch '^(?<name>[^:]{2,36}?(?::[^:]{1,4})?)持有数:?(?<quantity>\d[\d,]{0,14})$') { continue }
        $quantity = [long]($Matches.quantity -replace ',', '')
        $name = $Matches.name -creplace '^30夭(?=成长补给箱$)', '30天'
        $name = $name -creplace $arkSupplyTitlePattern, '方舟官方补给物资I'
        $name = $name -creplace '^成长套组:[丨Il]H$', '成长套组:1H'
        $candidate = [pscustomobject]@{ Name = $name; Quantity = $quantity }
        if (-not $RequireResource -or (Get-NikkeResourceKind $name -Materials:$Materials)) { return $candidate }
        if (-not $Materials -and $name -cmatch '^方舟官方补给物资[《》]?$') { $arkSupplyCandidate = $candidate }
        if (-not $Materials -and $name -clike '成长套组*') { $incompleteGrowthSet = $name }
    }
    if ($arkSupplyCandidate) {
        # 整块识别会把末尾的 I 读成书名号，去掉持有数所在行再确认品名。
        $titleArea = @($area[0],$area[1],$area[2],43)
        foreach ($scale in 3,4,5) {
            if ((Read-NikkeText $Detail.Frame.Image $titleArea $scale) -cmatch $arkSupplyTitlePattern) {
                $arkSupplyCandidate.Name = '方舟官方补给物资I'
                return $arkSupplyCandidate
            }
        }
    }
    if ($incompleteGrowthSet) {
        throw "无法确认成长套组的小时数（$incompleteGrowthSet）。"
    }
    if ($candidate) { return $candidate }
    throw "无法确认物品名称或持有数（$text）。"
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

function Read-NikkeBoxHours {
    param([Drawing.Bitmap]$Image, [int[]]$Area, [switch]$Optional, [switch]$KnownBox)
    $partial = [Collections.Generic.List[int]]::new()
    $variants = @(@(4,'Original'),@(3,'Original'),@(5,'Original'))
    if ($KnownBox) { $variants += @(@(4,'Dark'),@(3,'Dark'),@(5,'Dark'),@(2,'Dark')) }
    foreach ($spec in $variants) {
        $text = Read-NikkeText $Image $Area $spec[0] $spec[1]
        if ($text -match '^(?<hours>[1-9]\d?)小时$') { return [int]$Matches.hours }
        if ($KnownBox -and $text -match '^(?<hours>[1-9]\d?)(?:小(?:的)?|刂[明叨谢]?)$') {
            $partial.Add([int]$Matches.hours)
        }
    }
    $values = @($partial | Select-Object -Unique)
    if ($partial.Count -ge 2 -and $values.Count -eq 1) { return $values[0] }
    if (-not $Optional) { throw "无法确认资源盒小时数（$text）。" }
}

function Read-NikkeSynchronizerLevel {
    param([Drawing.Bitmap]$Image)
    # The level is gold while the LV prefix and /200 suffix use white.
    $area = [Drawing.Rectangle]::new(2167,320,124,47)
    $digits = @([NikkeCollector.ResourceVision]::RateDigits($Image, $area, 'Gold', 90) |
        Where-Object { $_.Bounds.Height -ge 13 })
    if ($digits.Count -notin 1..5) { throw '无法定位首位妮姬等级栏的金色数字。' }
    $left = $digits[0].Bounds.X - 5
    $top = ($digits.Bounds.Y | Measure-Object -Minimum).Minimum - 4
    $right = $digits[-1].Bounds.Right + 4
    $bottom = ($digits.Bounds.Bottom | Measure-Object -Maximum).Maximum + 5
    $label = @($left,$top,($right - $left),($bottom - $top))
    $reads = foreach ($spec in @(@(4,'Original'),@(4,'Dark'),@(3,'Original'),@(5,'Original'),@(3,'SoftDark'))) {
        $text = Read-NikkeText $Image $label $spec[0] $spec[1]
        if ($text.Length -eq $digits.Count -and $text -match '^[1-9]\d*$') { [int]$text }
    }
    $ranks = @($reads | Group-Object | Sort-Object Count -Descending)
    if ($ranks.Count -and $ranks[0].Count -ge 2 -and
        ($ranks.Count -eq 1 -or $ranks[0].Count -gt $ranks[1].Count)) { return [int]$ranks[0].Name }
    throw "无法确认首位妮姬的同步器等级（$($reads -join ' / ')）。"
}

function Read-NikkeOutpostRates {
    param([Drawing.Bitmap]$Image, $Frame)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $rates = [ordered]@{}
    $review = [ordered]@{ reason='unconfirmed-number'; attempts=[ordered]@{} }
    $status = 'error'
    try {
        foreach ($entry in $script:NikkeRateFields) {
            $area = $entry.Area
            $reads = [Collections.Generic.List[string]]::new()
            $attempts = [Collections.Generic.List[object]]::new()
            $review.attempts[$entry.Key] = $attempts
            # Try stronger masks only when the established samples have not agreed.
            foreach ($strength in @(80,86,92) + $entry.AdditionalStrengths) {
                $attempt = [ordered]@{ threshold=$strength; value=$null }
                $attempts.Add($attempt)
                $digits = @([NikkeCollector.ResourceVision]::RateDigits($Image, $area, $entry.Ink, $strength) |
                    Where-Object { $_.Bounds.Height -ge 11 })
                if (-not $digits.Count) { continue }
                try {
                    $value = -join ($digits | ForEach-Object { Read-NikkeGlyph $_ $script:NikkeRateDigits })
                }
                catch { continue }
                $attempt.value = $value
                if ($reads.Contains($value)) {
                    $reads.Add($value)
                    $rates[$entry.Key] = [long]$value
                    break
                }
                $reads.Add($value)
            }
            $confirmed = $rates.Contains($entry.Key)
            if ($script:NikkeCaptureDiagnostics) {
                $field = "前哨基地/$($script:NikkeMaterialNames[$entry.Key])"
                $fieldStatus = if ($confirmed) { 'read' } else { 'error' }
                Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics $field $fieldStatus $reads.ToArray() $rates[$entry.Key] $Frame $area -Image $Image
            }
            if (-not $confirmed) {
                throw "无法确认前哨基地的 $($script:NikkeMaterialNames[$entry.Key]) 产出（$($reads -join ' / ')）。"
            }
        }
        Confirm-NikkeOutpostRates $Image $rates $review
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
    return $profiles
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
        if ($before.Card.X -ne $after.Card.X -or [Math]::Abs($before.Card.Y - $after.Card.Y) -gt 1 -or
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
    $record = Read-NikkeInventoryDetail $Detail -RequireResource -Materials:$Materials
    $kind = Get-NikkeResourceKind $record.Name -Materials:$Materials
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
        $hours = Read-NikkeBoxHours $Detail.Frame.Image @(1263,($Detail.CloseY + 83),68,29) -KnownBox
    }
    if ($Candidate.Hours -and $Candidate.Hours -ne $hours) {
        throw "$($record.Name) 的小时数不一致。列表 $($Candidate.Hours) 小时，详情 $hours 小时。"
    }
    [pscustomobject]@{ kind = $kind; name = $names[$kind]; hours = $hours; quantity = $record.Quantity }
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
            $current = Wait-NikkePage $window $tab $Cancellation
            $image = $current.Frame.Image
            $tiles = @([NikkeCollector.ResourceVision]::InventoryCards($image) | ForEach-Object {
                [pscustomobject]@{ Card = $_; Signature = [NikkeCollector.ResourceVision]::DescribeIcon($image, $_) }
            })
            if (-not $tiles.Count) {
                if ($pass -eq 0) { return $items }
                throw [FormatException]::new('滚动物品栏后无法确认物品卡片。')
            }
            $rows = @($tiles | Where-Object { $_.Card.X -eq 132 } | ForEach-Object { ,$_.Signature })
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
                    if ($kind -or $hours) { [pscustomobject]@{ Card = $card; Kind = $kind; Hours = $hours } }
                }
            )
            foreach ($candidate in $candidates) {
                if ($script:NikkeCaptureDiagnostics) {
                    $cardRead = [ordered]@{ tab = $tab; kind = $candidate.Kind; hours = $candidate.Hours }
                    Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics '物品候选' 'observed' $cardRead $null $current.Frame $candidate.Card
                }
                $detail = Open-NikkeInventoryCard $current $candidate.Card $Cancellation
                try {
                    $details = @([Drawing.Rectangle]::new(1028,($detail.CloseY + 224),504,88))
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
        $outpost = Read-NikkeResourcePageData $page $Cancellation {
            param($observed)
            Read-NikkeOutpostRates $observed.Frame.Image $observed.Frame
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
