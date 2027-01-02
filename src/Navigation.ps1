$script:SlotPoints = [ordered]@{
    '头部' = @(2224,1031)
    '身躯' = @(2383,1045)
    '臂部' = @(2220,1174)
    '腿部' = @(2385,1190)
}
$script:GearBadgeAreas = [ordered]@{
    '头部' = @(2148,968,32,28)
    '身躯' = @(2324,976,32,28)
    '臂部' = @(2148,1114,32,28)
    '腿部' = @(2324,1126,32,28)
}
$script:GearIcons = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'equipment-icons.json') -Raw -Encoding UTF8 | ConvertFrom-Json
. (Join-Path $PSScriptRoot 'CaptureControls.ps1')

function Read-NikkeGearPart {
    param([Drawing.Bitmap]$Image, [int]$CloseY)
    $iconPart = $null
    $icon = [NikkeCollector.Glyphs]::DescribeMutedIcon($Image, [Drawing.Rectangle]::new(954, ($CloseY + 37), 47, 44))
    if ($icon) {
        $ranks = @(foreach ($entry in $script:GearIcons.PSObject.Properties) {
            $best = [double]::PositiveInfinity
            foreach ($sample in $entry.Value) {
                $best = [Math]::Min($best, [NikkeCollector.Glyphs]::Distance($icon, $sample.shape, $sample.aspect))
            }
            [pscustomobject]@{ Part = $entry.Name; Distance = $best }
        })
        $ranks = @($ranks | Sort-Object Distance | Select-Object -First 2)
        if ($ranks[0].Distance -lt 0.30 -and $ranks[1].Distance - $ranks[0].Distance -gt 0.08) {
            $iconPart = $ranks[0].Part
        }
    }
    $titles = [Collections.Generic.List[string]]::new()
    $area = @(1007,($CloseY+42),83,39)
    foreach ($scale in 3,5,4,2) {
        $title = Read-NikkeText $Image $area $scale SoftDark
        if ($title -cin $script:SlotPoints.Keys) {
            if (($iconPart -and $title -cne $iconPart) -or ($titles.Count -and $titles[0] -cne $title)) {
                # In transition, wait for the next frame instead of accepting the wrong slot.
                return
            }
            $titles.Add($title)
            if ($iconPart -or $titles.Count -ge 2) { return $title }
        }
        if ($iconPart -and $scale -eq 5) { break }
    }
    return $iconPart
}

function Get-NikkeRoleSignature {
    param([System.Drawing.Bitmap]$Image, [int]$OffsetY)
    return [NikkeCollector.Raster]::RoleShape($Image, $OffsetY)
}

function Test-NikkeOverload {
    param([System.Drawing.Bitmap]$Image, [string]$Part, [int]$OffsetY)
    $badge = $script:GearBadgeAreas[$Part]
    $area = [Drawing.Rectangle]::new($badge[0], ($badge[1] + $OffsetY), $badge[2], $badge[3])
    $tinted = [NikkeCollector.Raster]::CountPurple($Image, $area, $true)
    if ($tinted -gt 130) { return $true }
    # Resampling can turn red-purple pixels slightly blue. A plain purple
    # background is insufficient, even when the icon is otherwise visible.
    if ($tinted -lt 90 -or [NikkeCollector.Raster]::CountPurple($Image,$area) -lt 160) { return $false }
    $detail = @{ Frame=@{Image=$Image}; OffsetY=$OffsetY }
    try { $level = Read-NikkeGearCardLevel @{Detail=$detail} $Part }
    catch [System.Management.Automation.RuntimeException] {
        if ($_.FullyQualifiedErrorId -cne $_.Exception.Message) { throw }
        return $false
    }
    return $level -cmatch '^0[0-5]$'
}

function Assert-NikkeRunning {
    param([Threading.CancellationToken]$Cancellation)
    $Cancellation.ThrowIfCancellationRequested()
    if ([NikkeCollector.Desktop]::IsStopKeyDown()) {
        $stop = [OperationCanceledException]::new('已按 F8 停止采集。')
        $stop.Data['NikkeStopKey'] = 'F8'
        $stop.Data['NikkeStopTime'] = [DateTimeOffset]::Now
        throw $stop
    }
}

function Test-NikkeText {
    param(
        [System.Drawing.Bitmap]$Image,
        [int[]]$Area,
        [string[]]$Text,
        [switch]$RetryLargerOriginal,
        [ref]$FailedReads
    )
    $original = Read-NikkeText $Image $Area 2
    if ($original -cin $Text) { return $true }
    $light = Read-NikkeText $Image $Area 3 Light
    if ($light -cin $Text) { return $true }
    if ($RetryLargerOriginal) {
        $larger = Read-NikkeText $Image $Area 3
        if ($larger -cin $Text) { return $true }
    }
    if ($null -ne $FailedReads) {
        $FailedReads.Value = "2×原色「$original」，3×亮字「$light」"
        if ($RetryLargerOriginal) { $FailedReads.Value += "，3×原色「$larger」" }
    }
    return $false
}

function Test-NikkeLocationText {
    param([string]$Read, [string]$Expected)
    if (-not $Expected -or $Read.Length * 2 -lt $Expected.Length) { return $false }
    if ($Read -ceq $Expected) { return $true }

    # Count the longest ordered match, allowing OCR to insert or omit characters.
    $matchesByLength = [int[]]::new($Expected.Length + 1)
    foreach ($character in $Read.ToCharArray()) {
        $previousDiagonal = 0
        for ($i = 1; $i -lt $matchesByLength.Length; $i++) {
            $previousRow = $matchesByLength[$i]
            if ($character -ceq $Expected[$i - 1]) {
                $matchesByLength[$i] = $previousDiagonal + 1
            }
            else {
                $matchesByLength[$i] = [Math]::Max($previousRow, $matchesByLength[$i - 1])
            }
            $previousDiagonal = $previousRow
        }
    }
    return ($matchesByLength[-1] * 2 -ge $Expected.Length)
}

function Test-NikkeLobbyArk {
    param([Drawing.Bitmap]$Image, [ref]$FailedReads)

    $area = @(1792,949,114,59)
    $reads = [Collections.Generic.List[string]]::new()
    foreach ($mode in @(,@(2,'Original') + ,@(3,'Dark') + ,@(4,'Light') + ,@(4,'Original'))) {
        $read = Read-NikkeText $Image $area $mode[0] $mode[1]
        if ($read -ceq '方舟') { return $true }
        $reads.Add("「$read」")
    }
    if ($null -ne $FailedReads) { $FailedReads.Value = $reads -join ' / ' }
    return $false
}

function Test-NikkeListToggle {
    param([System.Drawing.Bitmap]$Image, [int]$X)
    $color = $Image.GetPixel($X, 270)
    return ($color.B - $color.R -gt 90 -and $color.G - $color.R -gt 65)
}

function Test-NikkeRosterLabel {
    param([Drawing.Bitmap]$Image,[switch]$Order)
    if ($Order) {
        $area = @(1481,269,104,44)
        if (Test-NikkeText $Image $area '战斗力') { return $true }
        $wide = @(1476,268,120,48)
        return ((Read-NikkeText $Image $area 3) -ceq '战斗力' -and
            (Read-NikkeText $Image $wide 4) -ceq '战斗力') -or
            ((Read-NikkeText $Image $area 1) -ceq '战斗力' -and
            (Read-NikkeText $Image $wide 3) -ceq '战斗力')
    }
    $area = @(15,32,92,36)
    if (Test-NikkeText $Image $area '妮姬') { return $true }
    return ((Read-NikkeText $Image $area 6) -ceq '妮姬' -or
        (Read-NikkeText $Image $area 4) -ceq '妮姬') -and
        (Read-NikkeText $Image @(0,25,140,54) 6) -ceq '妮姬'
}

function Get-NikkeDetailTabKeyword {
    param([string]$Text)
    $equipment = $Text.Contains('装备')
    $skills = $Text.Contains('技能')
    if ($equipment -eq $skills) { return }
    if ($equipment) { return '装备' }
    return '技能'
}

function Test-NikkeDetailTab {
    param([Drawing.Bitmap]$Image,[int[]]$Area,[string]$Expected)
    $wide = @($Area[0],($Area[1]-4),$Area[2],($Area[3]+8))
    # End the text crops before the blue info icon in both layouts.
    $textOnly = @($Area[0],$Area[1],69,$Area[3])
    $textTall = @($wide[0],$wide[1],69,$wide[3])
    $found = $false
    foreach ($sample in @(@($Area,4),@($Area,5),@($wide,3),@($textOnly,2),@($textTall,4))) {
        $tab = Get-NikkeDetailTabKeyword (Read-NikkeText $Image $sample[0] $sample[1])
        if (-not $tab) { continue }
        if ($tab -cne $Expected) { return $false }
        $found = $true
    }
    if ($found) { return $true }

    # At 6x both crop heights must independently confirm the same tab.
    return (Get-NikkeDetailTabKeyword (Read-NikkeText $Image $textOnly 6)) -ceq $Expected -and
        (Get-NikkeDetailTabKeyword (Read-NikkeText $Image $textTall 6)) -ceq $Expected
}

function Get-NikkePage {
    param([System.Drawing.Bitmap]$Image, [string]$Expected, [ref]$FailureDetail, [ref]$FailureRegions)
    switch ($Expected) {
        { $_ -in @('ResourceLobby','Inventory','Consumables','Materials','InventoryDetail','Outpost') } {
            return Get-NikkeResourcePage @PSBoundParameters
        }
        'Lobby' {
            $reads = ''
            if (-not (Test-NikkeLobbyArk $Image ([ref]$reads))) {
                if ($null -ne $FailureDetail) { $FailureDetail.Value = "大厅「方舟」校验失败。OCR $reads。" }
                return
            }
            $shop = Read-NikkeText $Image @(737,952,99,52)
            if ($shop -ceq '商店') { return [pscustomobject]@{ Page = $Expected } }
            $tasks = Read-NikkeText $Image @(2450,373,74,32) 3
            if ($tasks -ceq '任务') {
                return [pscustomobject]@{ Page = $Expected }
            }
            if ($null -ne $FailureDetail) { $FailureDetail.Value = "大厅商店和任务标志校验失败。OCR「$shop」 / 「$tasks」。" }
        }
        { $_ -in @('List','Search','PlainList') } {
            if ((Test-NikkeRosterLabel $Image) -and (Test-NikkeRosterLabel $Image -Order)) {
                $searchOpen = Test-NikkeListToggle $Image 909
                if (($Expected -eq 'Search' -and -not $searchOpen) -or
                    ($Expected -eq 'PlainList' -and $searchOpen)) { return }
                return [pscustomobject]@{ Page = $Expected; SearchOpen = $searchOpen }
            }
        }
        { $_ -in @('Equipment','Skills') } {
            $expectedTab = if ($Expected -eq 'Equipment') { '装备' } else { '技能' }
            $titleStyles = @(
                @{ Area = @(3,30,118,40); Scale = 2; Ink = 'Original' }
                @{ Area = @(3,30,118,40); Scale = 3; Ink = 'Light' }
                @{ Area = @(3,27,126,46); Scale = 3; Ink = 'Light' }
                @{ Area = @(17,38,91,28); Scale = 2; Ink = 'Original' }
            )
            $titleReads = [Collections.Generic.List[string]]::new()
            $titleConfirmed = $false
            foreach ($style in $titleStyles) {
                $title = Read-NikkeText $Image @style
                if (Test-NikkeLocationText $title '详细信息') { $titleConfirmed = $true; break }
                $titleReads.Add("「$title」")
            }
            if (-not $titleConfirmed) {
                if ($null -ne $FailureDetail) {
                    $collectionTitle = $titleReads | Where-Object { $_ -cin @('「收藏品」','「珍藏品」') } | Select-Object -First 1
                    $FailureDetail.Value = if ($collectionTitle) { "等待「$expectedTab」时看到${collectionTitle}页标题。" }
                        else { "详情辅助标题与「详细信息」的匹配不足 50%。OCR $($titleReads -join ' / ')。" }
                }
                return
            }

            $tabReads = [Collections.Generic.List[string]]::new()
            $tabConfirmed = $false
            foreach ($offsetY in @(0,-50)) {
                $label = @(2141,(929 + $offsetY),119,34)
                $light = Read-NikkeText $Image $label 3 Light
                $tab = Get-NikkeDetailTabKeyword $light
                $reads = "y=$($label[1]) 亮字「$light」"
                if (-not $tab) {
                    $original = Read-NikkeText $Image $label 2
                    $tab = Get-NikkeDetailTabKeyword $original
                    $reads += "原色「$original」"
                }
                if (-not $tab) {
                    $larger = Read-NikkeText $Image $label 3
                    $tab = Get-NikkeDetailTabKeyword $larger
                    $reads += "放大「$larger」"
                }
                if (($tab -and $tab -cne $expectedTab) -or
                    (-not $tab -and -not (Test-NikkeDetailTab $Image $label $expectedTab))) {
                    $tabReads.Add($reads)
                    continue
                }
                $tabConfirmed = $true
                $signature = Get-NikkeRoleSignature $Image $offsetY
                if (-not $signature) { continue }
                return [pscustomobject]@{
                    Page = $Expected
                    OffsetY = $offsetY
                    Signature = $signature
                }
            }
            if ($null -ne $FailureDetail) {
                $FailureDetail.Value = if ($tabConfirmed) { "已定位「$expectedTab」页签，右侧角色属性特征无法确认。" }
                    else { "未确认「$expectedTab」页签。OCR $($tabReads -join ' / ')。" }
            }
        }
        'Gear' {
            $closeMarks = @(85,118) + @(64..200 | Where-Object { $_ % 4 -eq 0 })
            foreach ($closeY in $closeMarks) {
                if (-not [NikkeCollector.Raster]::HasCloseMark($Image,1565,$closeY)) { continue }
                $part = Read-NikkeGearPart $Image $closeY
                if ($part -notin $script:SlotPoints.Keys) { continue }

                # Description height varies by equipment. Locate the effects heading inside the modal.
                $area = @(1192,618,218,482)
                foreach ($scale in 2,1,4) {
                    $reading = Read-NikkeOcr $Image $area $scale
                    if ($scale -eq 2) { $recognized = $reading }
                    foreach ($line in $reading.Lines) {
                        $heading = $line.Text -replace '\s+', ''
                        if ($heading -cnotmatch '^改造装.?效果$') { continue }
                        $word = $line.Words | Select-Object -First 1
                        $bounds = $word.BoundingRect
                        $headingY = $area[1] + [int][Math]::Round(($bounds.Y + $bounds.Height / 2.0) / $scale)
                        return [pscustomobject]@{
                            Page = $Expected; Part = $part; CloseY = $closeY
                            RowsY = @((94 + $headingY), (142 + $headingY), (190 + $headingY))
                        }
                    }
                }
                if ([NikkeCollector.Raster]::HasTierTitle($Image, $closeY) -and
                    ($recognized.Text -replace '\s+','') -match '装.能力值') {
                    return [pscustomobject]@{ Page = $Expected; Part = $part; CloseY = $closeY; RowsY = @() }
                }
            }
        }
        'Collection' {
            $badge = $null
            $previousReads = $script:NikkeDiagnosticReads
            $badgeReads = if ($script:NikkeCaptureDiagnostics) { ,([Collections.Generic.List[object]]::new()) }
            try {
                if ($null -ne $badgeReads) { $script:NikkeDiagnosticReads = $badgeReads }
                $badge = Read-NikkeCollectionBadge $Image
            }
            catch [FormatException] {
                $badgeFailure = $_.Exception.Message
                $titleReads = ''
                $titles = @('收藏品','珍藏品')
                # A visible title also lets us leave the page safely if its data cannot be read.
                if (-not (Test-NikkeText $Image @(9,30,102,43) $titles -RetryLargerOriginal -FailedReads ([ref]$titleReads))) {
                    if ($null -ne $FailureDetail) {
                        $FailureDetail.Value = "收藏品页面身份未确认。$badgeFailure 辅助标题 OCR $titleReads。"
                    }
                    return
                }
            }
            finally { $script:NikkeDiagnosticReads = $previousReads }
            $backReads = ''
            if (-not (Test-NikkeText $Image @(75,1336,77,49) '返回' -FailedReads ([ref]$backReads))) {
                $wideBack = Read-NikkeText $Image @(61,1329,92,59) 3
                if ($wideBack -cne '返回') {
                    if ($null -ne $FailureDetail) {
                        $FailureDetail.Value = "收藏品页「返回」按钮校验失败。OCR $backReads，3×加宽原色「$wideBack」。"
                    }
                    return
                }
            }
            return [pscustomobject]@{ Page = $Expected; CollectionBadge = $badge; CollectionReads = $badgeReads }
        }
    }
}

function Wait-NikkePage {
    param(
        [IntPtr]$Window,
        [string]$Expected,
        [Threading.CancellationToken]$Cancellation,
        [string]$Part,
        [string]$SameRole,
        [string]$PreviousRole,
        [switch]$Stable,
        [switch]$Quick,
        [double]$TimeoutSeconds = 9,
        [switch]$NoDiagnostic,
        $ResumeFrom
    )
    $limit = if ($Quick) { 2.4 } else { $TimeoutSeconds }
    $timeout = Start-NikkeCaptureClock
    $candidateSignature = $null
    $recordFailure = $script:NikkeCaptureDiagnostics -and -not $NoDiagnostic -and (-not $Quick -or $Expected -ne 'Search')
    $lastFrame = $null
    $wrongPart = $null
    $failureDetail = $null
    $failureRegions = $null
    $blocker = $null
    $detailTabArea = if ($Expected -in @('Equipment','Skills')) { [Drawing.Rectangle]::new(2141,879,119,84) }
    $canResume = {
        param($resumeFrame)
        if ($ResumeFrom -and -not (Test-NikkeFrameGeometry $resumeFrame $ResumeFrom.Frame)) { return $false }
        if ($detailTabArea -and [NikkeCollector.Desktop]::FindWindowObstruction($resumeFrame,$detailTabArea)) { return $false }
        if ($ResumeFrom -and $Expected -ceq $ResumeFrom.Page) {
            return Test-NikkeResumeFrame $ResumeFrom $resumeFrame
        }
        $page = Get-NikkePage $resumeFrame.Image $Expected
        if ($page -and (-not $Part -or $page.Part -ceq $Part) -and
            (-not $SameRole -or [NikkeCollector.Raster]::SameRoleShape($page.Signature,$SameRole)) -and
            (-not $PreviousRole -or -not [NikkeCollector.Raster]::SameRoleShape($page.Signature,$PreviousRole))) {
            return $true
        }
        if ($ResumeFrom -and (Test-NikkeResumeFrame $ResumeFrom $resumeFrame)) { return $true }
        # A confirmed Collection screen can be left through its Back button by role recovery.
        return ($Expected -ceq 'Skills' -and $ResumeFrom.Page -ceq 'Equipment' -and
            [bool](Get-NikkePage $resumeFrame.Image 'Collection'))
    }
    try {
        do {
            Assert-NikkeRunning $Cancellation
            $frame = Get-NikkeCaptureFrame $Window $Cancellation $canResume
            $accepted = $false
            try {
                $failureDetail = $null
                $failureRegions = $null
                $previousBlocker = $blocker
                $blocker = if ($detailTabArea) { [NikkeCollector.Desktop]::FindWindowObstruction($frame,$detailTabArea) }
                $observation = if ($blocker) {
                    $candidateSignature = $null
                    $failureDetail = "NIKKE 右侧识别区域被「$blocker」遮挡。请移开遮挡窗口。"
                    if (-not $NoDiagnostic -and $blocker -cne $previousBlocker) {
                        Write-Information -MessageData $failureDetail -InformationAction Continue
                    }
                } else {
                    Get-NikkePage $frame.Image $Expected -FailureDetail ([ref]$failureDetail) -FailureRegions ([ref]$failureRegions)
                }
                if ($null -ne $observation) {
                    if ($Part -and $observation.Part -cne $Part) {
                        if ($wrongPart -eq $observation.Part) { throw "打开了 $($observation.Part) 装备，预期为 $Part。" }
                        $wrongPart = $observation.Part
                        continue
                    }
                    $same = -not $SameRole -or [NikkeCollector.Raster]::SameRoleShape($observation.Signature, $SameRole)
                    $newRole = -not $PreviousRole -or -not [NikkeCollector.Raster]::SameRoleShape($observation.Signature, $PreviousRole)
                    if ($same -and $newRole) {
                        if (-not $Stable -or ($candidateSignature -and
                            [NikkeCollector.Raster]::SameRoleShape($candidateSignature, $observation.Signature))) {
                            $observation | Add-Member -NotePropertyName Frame -NotePropertyValue $frame
                            $resumed = Wait-NikkePausedFrame $observation $Cancellation
                            if ($resumed) {
                                $frame.Dispose()
                                $frame = $observation.Frame = $resumed
                                if ($Expected -eq 'Collection') {
                                    $observation.CollectionBadge = $null
                                    if ($observation.PSObject.Properties['CollectionReads']) { $observation.CollectionReads = $null }
                                }
                            }
                            if ($script:NikkeCaptureDiagnostics -and -not $NoDiagnostic -and -not $Quick -and $Expected -ne 'Search') {
                                $label = if ($Part) { "$Expected-$Part" } else { $Expected }
                                Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $frame $label
                                if ($observation.InventoryEvidence) {
                                    Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics '物品栏页面' 'confirmed' $observation.InventoryEvidence $observation.Tab $frame $script:NikkeInventoryDiagnosticRegions
                                }
                            }
                            $accepted = $true
                            return $observation
                        }
                        $candidateSignature = $observation.Signature
                        $failureDetail = '详情页尚未连续两次确认。'
                    }
                    else {
                        $candidateSignature = $null
                        $failureDetail = if (-not $same) { '详情页角色与点击前确认的角色不一致。' }
                            else { '详情页仍显示上一个角色。' }
                    }
                }
                if ($script:NikkeDiagnosticDirectory -and -not $NoDiagnostic -and $timeout.Elapsed.TotalSeconds -ge ($limit - 0.35)) {
                    $file = Join-Path $script:NikkeDiagnosticDirectory "等待失败-$Expected-$Part.png"
                    $frame.Image.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
                }
            }
            finally {
                if (-not $accepted) {
                    if ($recordFailure) {
                        if ($lastFrame) { $lastFrame.Dispose() }
                        $lastFrame = $frame
                    }
                    else { $frame.Dispose() }
                }
            }
            Start-Sleep -Milliseconds 200
        } while ($timeout.Elapsed.TotalSeconds -lt $limit)
        if ($lastFrame) {
            Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $lastFrame "Waiting-$Expected" -Failure -Detail $failureDetail -Regions $failureRegions
        }
    }
    catch {
        if ($lastFrame -and $_.Exception.GetBaseException() -isnot [OperationCanceledException]) {
            Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $lastFrame "Error-$Expected" -Failure -Detail $failureDetail -Regions $failureRegions
        }
        throw
    }
    finally { if ($lastFrame) { $lastFrame.Dispose() } }
    if ($Quick) { return }
    $description = @{
        Lobby = '大厅（方舟和商店或任务标志）'
        List = '妮姬列表（战斗力排序）'
        Search = '妮姬列表的姓名搜索'
        PlainList = '关闭搜索的妮姬列表'
        Equipment = '角色详情的装备页'
        Gear = "$Part 改造装备弹窗"
        Skills = '角色详情的技能页'
        Collection = '收藏品页'
        ResourceLobby = '带物品栏入口的大厅'
        Inventory = '物品栏'
        Consumables = '物品栏的消耗页'
        Materials = '物品栏的材料页'
        InventoryDetail = '物品详情弹窗'
        Outpost = '防御前哨基地'
    }
    if ($blocker) { throw "等待 $($description[$Expected]) 超时。$failureDetail" }
    $message = "等待 $($description[$Expected]) 超时。保留当前画面并停止点击。"
    if ($Expected -in 'Inventory','Consumables','Materials','InventoryDetail') {
        throw [FormatException]::new($message)
    }
    throw $message
}

function Move-NikkePage {
    param(
        $From,
        [int[]]$Point,
        [string]$To,
        [Threading.CancellationToken]$Cancellation,
        [string]$Part,
        [string]$SameRole,
        [string]$PreviousRole
    )
    $window = $From.Frame.Window
    $wait = @{
        Window = $window; Expected = $To; Cancellation = $Cancellation
        Part = $Part; SameRole = $SameRole; PreviousRole = $PreviousRole
        Stable = ($To -eq 'Equipment' -and ($PreviousRole -or $From.Page -in @('List','PlainList','Search')))
        ResumeFrom = $From
    }
    $attempts = if ($PreviousRole) { 1 } else { 2 }
    for ($attempt = 0; $attempt -lt $attempts; $attempt++) {
        $current = Wait-NikkePage $window $From.Page $Cancellation -Part $From.Part -SameRole $From.Signature -Quick -ResumeFrom $From
        if ($null -eq $current) {
            if ($attempt -eq 0) { throw "点击前无法确认页面（预期 $($From.Page)）。" }
            break
        }
        try {
            if (-not (Test-NikkeFrameGeometry $current.Frame $From.Frame)) {
                throw '游戏窗口位置、尺寸或有效画面在点击前发生了变化。'
            }
            $clickY = if ($current.Page -in @('Gear','InventoryDetail')) { $current.CloseY } else { $Point[1] }
            Invoke-NikkeInput $current $Cancellation {
                param($frame)
                [NikkeCollector.Desktop]::Click($frame, $Point[0], $clickY)
            }
        }
        finally { $current.Frame.Dispose() }
        Start-Sleep -Milliseconds 230
        if ($attempt -eq 0) {
            $destination = Wait-NikkePage @wait -Quick
            if ($destination) {
                if ($script:NikkeCaptureDiagnostics -and $To -ne 'Search') {
                    $label = if ($Part) { "$To-$Part" } else { $To }
                    Write-NikkeDiagnosticFrame $script:NikkeCaptureDiagnostics $destination.Frame $label
                }
                return $destination
            }
        }
    }
    Wait-NikkePage @wait
}

function Wait-NikkeForegroundGame {
    param([Threading.CancellationToken]$Cancellation)
    [NikkeCollector.Desktop]::UsePhysicalPixels()
    if ($script:NikkeCapturePause -and $script:NikkeCapturePause.Window -ne [IntPtr]::Zero) {
        return $script:NikkeCapturePause.Window
    }
    $start = [Diagnostics.Stopwatch]::StartNew()
    while (($window = [NikkeCollector.Desktop]::ForegroundGame()) -eq [IntPtr]::Zero) {
        Assert-NikkeRunning $Cancellation
        if ($start.Elapsed.TotalSeconds -ge 12) {
            throw '未检测到前台 NIKKE。请将已登录的游戏切到大厅并置于前台。'
        }
        Start-Sleep -Milliseconds 200
    }
    if ($script:NikkeCapturePause) { $script:NikkeCapturePause.TrackWindow($window) }
    return $window
}

function Open-NikkeRoster {
    param(
        [Threading.CancellationToken]$Cancellation,
        [scriptblock]$OnProgress,
        [scriptblock]$OnFrame
    )
    $window = Wait-NikkeForegroundGame $Cancellation
    & $OnProgress 0 '已识别前台 NIKKE，正在确认大厅'
    $lobby = Wait-NikkePage $window 'Lobby' $Cancellation -TimeoutSeconds 30
    try {
        if ($OnFrame) { & $OnFrame 0 'Lobby' $lobby.Frame.Image $lobby }
        return Move-NikkePage $lobby @(995,1323) 'List' $Cancellation
    }
    finally { $lobby.Frame.Dispose() }
}

function Invoke-NikkeNavigation {
    param(
        [ValidateRange(0,10000)][int]$Count = 0,
        [Threading.CancellationToken]$Cancellation,
        [scriptblock]$OnRole,
        [scriptblock]$OnProgress,
        [scriptblock]$OnFrame,
        [scriptblock]$OnSkip
    )
    $list = Open-NikkeRoster $Cancellation $OnProgress $OnFrame
    try {
        if ($list.SearchOpen) {
            $plainList = Move-NikkePage $list @(939,292) 'PlainList' $Cancellation
            $list.Frame.Dispose()
            $list = $plainList
        }
        & $OnProgress 0 '已打开妮姬列表，正在进入第一名角色'
        if ($OnFrame) { & $OnFrame 0 'List' $list.Frame.Image $list }
        # The list header appears before the game makes the roster cards clickable.
        Start-Sleep -Milliseconds 2000
        $detail = Move-NikkePage $list @(185,536) 'Equipment' $Cancellation
    }
    finally { $list.Frame.Dispose() }

    Invoke-NikkeRoleSequence $detail $Count $Cancellation $OnRole $OnProgress $OnFrame -OnSkip $OnSkip
}

function Invoke-NikkeRoleSequence {
    param(
        $Detail,
        [int]$Count,
        [Threading.CancellationToken]$Cancellation,
        [scriptblock]$OnRole,
        [scriptblock]$OnProgress,
        [scriptblock]$OnFrame,
        [int]$StartIndex = 1,
        [string]$FirstSignature,
        [scriptblock]$OnSkip
    )
    for ($index = $StartIndex; $index -le 10001; $index++) {
        $owned = [Collections.Generic.List[NikkeCollector.WindowFrame]]::new()
        $owned.Add($detail.Frame)
        try {
            $signature = $detail.Signature
            if ($FirstSignature -and [NikkeCollector.Raster]::SameRoleShape($signature, $FirstSignature)) {
                if ($Count -eq 0) {
                    & $OnProgress ($index - 1) "已回到首位角色，共读取 $($index - 1) 名"
                    return
                }
                throw "角色列表在读取 $($index - 1) 名后已回到第一名。"
            }
            if (-not $FirstSignature) { $FirstSignature = $signature }
            if ($index -eq 10001) { throw '遍历角色列表时未能回到第一名。' }
            if ($script:NikkeCaptureDiagnostics) { Start-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics "第 $index 名妮姬" }
            & $OnProgress ($index - 1) "正在读取第 $index 名角色"
            $detail = Invoke-NikkeRolePages $detail $index $Cancellation $owned $OnRole $OnFrame -OnSkip $OnSkip
            if ($Count -gt 0) {
                & $OnProgress $index "已完成 $index / $Count 名角色"
                if ($index -eq $Count) { return }
            }
            else { & $OnProgress $index "已读取 $index 名角色" }
            $detail = Move-NikkePage $detail @(2524,777) 'Equipment' $Cancellation -PreviousRole $signature
        }
        finally {
            foreach ($frame in $owned) { $frame.Dispose() }
        }
    }
}

function Get-NikkeRoleRecoveryPage {
    param($Frame, $Detail)
    if (-not (Test-NikkeFrameGeometry $Frame $Detail.Frame)) { return }
    $area = [Drawing.Rectangle]::new(2141,879,119,84)
    if (-not [NikkeCollector.Desktop]::FindWindowObstruction($Frame,$area)) {
        foreach ($expected in 'Equipment','Skills') {
            $page = Get-NikkePage $Frame.Image $expected
            if ($page -and [NikkeCollector.Raster]::SameRoleShape($page.Signature,$Detail.Signature)) { return $page }
        }
    }
    return Get-NikkePage $Frame.Image 'Collection'
}

function Restore-NikkeRoleEquipment {
    param($Detail, [Threading.CancellationToken]$Cancellation)
    $window = $Detail.Frame.Window
    $watch = Start-NikkeCaptureClock
    do {
        $frame = Get-NikkeCaptureFrame $window $Cancellation {
            param($resumeFrame)
            [bool](Get-NikkeRoleRecoveryPage $resumeFrame $Detail)
        }
        $keepFrame = $false
        try {
            $page = Get-NikkeRoleRecoveryPage $frame $Detail
            if ($page) {
                $page | Add-Member -NotePropertyName Frame -NotePropertyValue $frame
                if ($page.Page -ceq 'Equipment') {
                    $keepFrame = $true
                    return $page
                }
                $back = if ($page.Page -ceq 'Collection') { @(103,1358) } else { @(2088,(980 + $page.OffsetY)) }
                $restored = Move-NikkePage $page $back 'Equipment' $Cancellation -SameRole $Detail.Signature
                Write-Information -Tags 'NikkeDiagnostic' -MessageData (
                    "已从 $($page.Page) 返回原角色的装备页。"
                ) -InformationAction Continue
                return $restored
            }
        }
        finally { if (-not $keepFrame) { $frame.Dispose() } }
        [void]$Cancellation.WaitHandle.WaitOne(180)
    } while ($watch.Elapsed.TotalSeconds -lt 2.4)
}

function Invoke-NikkeRolePages {
    param(
        $Detail,
        [int]$Index,
        [Threading.CancellationToken]$Cancellation,
        [Collections.Generic.List[NikkeCollector.WindowFrame]]$Owned,
        [scriptblock]$OnRole,
        [scriptblock]$OnFrame,
        [string]$SelectedName,
        [scriptblock]$OnSkip
    )
    $window = $Detail.Frame.Window
    $signature = $Detail.Signature
    $role = [pscustomobject]@{
        Index = $index; Name = $SelectedName; Detail = $detail; Gear = [ordered]@{}
        Skills = $null; Collection = $null; ReturnDetail = $null
    }
    try {
        $offsetY = $detail.OffsetY
        if ($OnFrame) { & $OnFrame $index 'Detail' $detail.Frame.Image $detail }
        foreach ($part in $script:SlotPoints.Keys) {
            if (-not (Test-NikkeOverload $detail.Frame.Image $part $offsetY)) {
                $role.Gear[$part] = $null
                continue
            }
            $slot = $script:SlotPoints[$part]
            $gear = Move-NikkePage $detail @($slot[0], ($slot[1] + $offsetY)) 'Gear' $Cancellation -Part $part
            $owned.Add($gear.Frame)
            $role.Gear[$part] = $gear
            if ($OnFrame) { & $OnFrame $index $part $gear.Frame.Image $gear }
            if ($OnRole -and $gear.RowsY.Count) {
                # A second settled frame is available if a stroke is lost to the game's anti-aliasing.
                Start-Sleep -Milliseconds 140
                $alternate = Wait-NikkePage $window 'Gear' $Cancellation -Part $part -ResumeFrom $gear
                $owned.Add($alternate.Frame)
                if ([Math]::Abs($gear.RowsY[0] - $alternate.RowsY[0]) -gt 4) { throw '装备弹窗的布局在采集时发生了变化。' }
                $gear | Add-Member -NotePropertyName AlternateFrame -NotePropertyValue $alternate.Frame
            }
            $detail = Move-NikkePage $gear @(1565,$gear.CloseY) 'Equipment' $Cancellation -SameRole $signature
            $owned.Add($detail.Frame)
        }
        $role.Skills = Move-NikkePage $detail @(2088,(1069 + $offsetY)) 'Skills' $Cancellation -SameRole $signature
        $owned.Add($role.Skills.Frame)
        if ($OnFrame) { & $OnFrame $index 'Skills' $role.Skills.Frame.Image $role.Skills }
        if ([NikkeCollector.Raster]::HasEmptyCollection($role.Skills.Frame.Image)) {
            $detail = Move-NikkePage $role.Skills @(2088,(980 + $offsetY)) 'Equipment' $Cancellation -SameRole $signature
        }
        else {
            $role.Collection = Move-NikkePage $role.Skills @(68,264) 'Collection' $Cancellation
            $owned.Add($role.Collection.Frame)
            if ($OnFrame) { & $OnFrame $index 'Collection' $role.Collection.Frame.Image $role.Collection }
            if ($OnRole) {
                Start-Sleep -Milliseconds 180
                $alternate = Wait-NikkePage $window 'Collection' $Cancellation -ResumeFrom $role.Collection
                $owned.Add($alternate.Frame)
                $role.Collection | Add-Member -NotePropertyName AlternateFrame -NotePropertyValue $alternate.Frame
                $role.Collection | Add-Member -NotePropertyName AlternateBadge -NotePropertyValue $alternate.CollectionBadge
                $role.Collection | Add-Member -NotePropertyName AlternateReads -NotePropertyValue $alternate.CollectionReads
            }
            $detail = Move-NikkePage $role.Collection @(103,1358) 'Equipment' $Cancellation -SameRole $signature
        }
        $owned.Add($detail.Frame)
        $role.ReturnDetail = $detail
        if ($OnFrame) { & $OnFrame $index 'Return' $detail.Frame.Image $detail }
    }
    catch {
        $cause = $_.Exception.GetBaseException()
        if (-not $OnSkip -or $Cancellation.IsCancellationRequested -or $cause -is [OperationCanceledException]) { throw }
        $name = if ($SelectedName) { $SelectedName } else { "第 $Index 名妮姬" }
        & $OnSkip $name 'read_error' $cause.Message
        $recovered = Restore-NikkeRoleEquipment $Detail $Cancellation
        if (-not $recovered) { throw }
        $owned.Add($recovered.Frame)
        return $recovered
    }
    if ($OnRole) { & $OnRole $role }
    return $detail
}
