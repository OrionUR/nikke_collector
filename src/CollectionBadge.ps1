function Read-NikkeCollectionBadge {
    param([Drawing.Bitmap]$Image)

    $stars = [NikkeCollector.Raster]::CountFavoriteStars($Image)
    if ($null -ne $script:NikkeDiagnosticReads) {
        $script:NikkeDiagnosticReads.Add([ordered]@{ method = 'favorite-stars'; stars = $stars })
    }
    if ($stars) { return [ordered]@{ type = 'favorite'; stage = $stars } }

    $quality = [NikkeCollector.Raster]::CollectionBadgeQuality($Image)
    if ($null -ne $script:NikkeDiagnosticReads) {
        $script:NikkeDiagnosticReads.Add([ordered]@{ method = 'badge-color'; quality = $quality })
    }
    if (-not $quality) { throw [FormatException]::new('无法确认收藏品阶段徽标的颜色。') }

    $reads = [Collections.Generic.List[string]]::new()
    foreach ($area in @(,@(1074,967,96,32) + ,@(1072,965,112,36))) {
        $numbers = @(foreach ($mode in @(@(3,'Light'),@(4,'Light'),@(2,'Light'),@(3,'Original'),@(4,'Original'))) {
            $stage = Read-NikkeText $Image $area $mode[0] $mode[1]
            if ($stage) { $reads.Add($stage) }
            if ($stage -cmatch '^[,.:·]*([0-9A-Za-zØ〇ƷЗз丨|]{1,2})(?![0-9A-Za-zØ〇ƷЗз丨|])') {
                $number = ConvertFrom-NikkeNumberText $Matches[1]
                if ($number -cmatch '^(1[0-5]|[0-9])$') { [int]$number }
            }
        })
        if ($numbers.Count -ge 2 -and @($numbers | Select-Object -Unique).Count -eq 1) {
            return [ordered]@{ type = $quality; stage = $numbers[0] }
        }
    }
    $log = ($reads | Select-Object -Unique) -join ' / '
    throw [FormatException]::new("无法确认收藏品阶段数字（$log）。")
}
