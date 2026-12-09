[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Directory,
    [Parameter(Mandatory)][int[]]$Index,
    [ValidateRange(0,10000)][int]$CurrentIndex = 0,
    [switch]$CollectionName,
    [switch]$FullRecord,
    [ValidateRange(0,10000)][int]$LastIndex = 0,
    [switch]$ReturnToLobby,
    [string]$OrderReference,
    [string]$SampleReference
)
$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\Navigation.ps1')
. (Join-Path $project 'src\Recognition.ps1')
$folder = (Resolve-Path -LiteralPath $Directory).Path
$token = [Threading.CancellationToken]::None
$progress = { param($done,$message) [Console]::WriteLine($message) }
$start = 1
if ($CurrentIndex) {
    [NikkeCollector.Desktop]::UsePhysicalPixels()
    $start = $CurrentIndex
    $detail = Wait-NikkePage ([NikkeCollector.Desktop]::ForegroundGame()) 'Equipment' $token -Stable
    $saved = [Drawing.Bitmap]::new((Join-Path $folder ('{0:000}-Detail.png' -f $start)))
    try {
        $initial = Get-NikkePage $saved 'Equipment'
        if (-not [NikkeCollector.Raster]::SameRoleShape($initial.Signature, $detail.Signature)) {
            $detail.Frame.Dispose()
            throw "当前位置与第 $start 名的样张不同。"
        }
    }
    finally { $saved.Dispose() }
}
else {
    $list = Open-NikkeRoster $token $progress
    try {
        Start-Sleep -Milliseconds 1800
        $detail = Move-NikkePage $list @(185,536) 'Equipment' $token
    }
    finally { $list.Frame.Dispose() }
    if ($LastIndex) {
        $first = $detail
        try { $detail = Move-NikkePage $first @(44,777) 'Equipment' $token -PreviousRole $first.Signature }
        finally { $first.Frame.Dispose() }
        $start = $LastIndex
    }
}
$fileName = if ($FullRecord) { 'live-records.json' } elseif ($CollectionName) { 'live-collections.json' } else { 'live-names.json' }
$output = Join-Path $folder $fileName
$results = [ordered]@{}
if (Test-Path -LiteralPath $output) {
    $previous = Get-Content -LiteralPath $output -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($entry in $previous.PSObject.Properties) { $results[$entry.Name] = $entry.Value }
}
$completed = 0
$routeIssues = [Collections.Generic.List[string]]::new()
$order = $null
if ($OrderReference) {
    if (-not $SampleReference -or $start -ne 1) { throw '顺序复核需要首位角色和原始样张基准。' }
    $order = @( (Get-Content -LiteralPath $OrderReference -Raw -Encoding UTF8 | ConvertFrom-Json).characters )
    $samples = @( (Get-Content -LiteralPath $SampleReference -Raw -Encoding UTF8 | ConvertFrom-Json).characters )
    $positions = @{}
    for ($i = 0; $i -lt $samples.Count; $i++) { $positions[$samples[$i].name] = $i + 1 }
    $first = $detail.Signature
}
$limits = $Index | Measure-Object -Minimum -Maximum
$step = if ($start -le $limits.Minimum) { 1 } else { -1 }
if ($step -eq -1 -and $start -lt $limits.Maximum) {
    $detail.Frame.Dispose()
    throw '复测位置需要在全部目标之前或之后。'
}
$end = if ($order) { 10000 } elseif ($step -eq 1) { $limits.Maximum } else { $limits.Minimum }
$arrowX = if ($step -eq 1) { 2524 } else { 44 }
for ($position = $start; ; $position += $step) {
    $current = $detail
    try {
        $wrapped = $order -and $position -gt 1 -and [NikkeCollector.Raster]::SameRoleShape($first, $current.Signature)
        if ($order -and -not $wrapped) {
            $expectedName = $order[$position - 1].name
            $sourceIndex = if ($expectedName) { $positions[$expectedName] }
            $known = $false
            if ($sourceIndex) {
                $sample = [Drawing.Bitmap]::new((Join-Path $folder ('{0:000}-Detail.png' -f $sourceIndex)))
                try {
                    $shape = Get-NikkeRoleSignature $sample $current.OffsetY
                    $known = [NikkeCollector.Raster]::SameRoleShape($shape, $current.Signature)
                }
                finally { $sample.Dispose() }
            }
            if (-not $known) {
                $role = [pscustomobject]@{ Detail = $current; Skills = $current; ReturnDetail = $current }
                try {
                    $observedName = Read-NikkeRoleName $role $token
                    [Console]::WriteLine("顺序复核第 $position 名 $observedName")
                    if ($observedName -cne $expectedName) {
                        $routeIssues.Add("第 $position 名为 $observedName，预期 $expectedName。")
                    }
                }
                catch { $routeIssues.Add("第 $position 名姓名无法确认。$($_.Exception.Message)") }
            }
        }
        if ($position -in $Index -and $FullRecord) {
            $window = $current.Frame.Window
            $read = {
                param($role)
                $label = '{0:000}' -f $role.Index
                $record = Read-NikkeRecord $role $token
                $results[$label] = $record
                [Console]::WriteLine("$label $($record.name)")
            }
            $entry = $current
            $current = $null
            Invoke-NikkeRoleSequence -Detail $entry -Count $position -StartIndex $position -Cancellation $token -OnRole $read -OnProgress $progress
            $current = Wait-NikkePage $window 'Equipment' $token -Stable
            $completed++
        }
        elseif ($position -in $Index) {
            $label = '{0:000}' -f $position
            $detailImage = [Drawing.Bitmap]::new((Join-Path $folder "$label-Detail.png"))
            $skillImage = [Drawing.Bitmap]::new((Join-Path $folder "$label-Skills.png"))
            try {
                $existing = Get-NikkePage $detailImage 'Equipment'
                if (-not [NikkeCollector.Raster]::SameRoleShape($existing.Signature, $current.Signature)) {
                    throw "第 $position 名的实时属性与采集样张不同。"
                }
                $role = [pscustomobject]@{
                    Detail = [pscustomobject]@{ Frame = [pscustomobject]@{ Image = $detailImage } }
                    Skills = [pscustomobject]@{ Frame = [pscustomobject]@{ Image = $skillImage } }
                    ReturnDetail = $current
                }
                if ($CollectionName) {
                    $opened = Move-NikkePage $current @(68,264) 'Collection' $token
                    try {
                        Start-Sleep -Milliseconds 180
                        $alternate = Wait-NikkePage $current.Frame.Window 'Collection' $token
                        try {
                            try { $record = Read-NikkeCollection $opened.Frame.Image $opened.CollectionBadge }
                            catch { $record = Read-NikkeCollection $alternate.Frame.Image $alternate.CollectionBadge }
                            $results[$label] = $record
                            $completed++
                            [Console]::WriteLine("$label $($record.type) $($record.stage)")
                        }
                        catch {
                            [Console]::WriteLine("$label $($_.Exception.Message)")
                            $alternate.Frame.Image.Save((Join-Path $folder "$label-Collection-retest.png"))
                        }
                        finally { $alternate.Frame.Dispose() }
                        $back = Move-NikkePage $opened @(103,1358) 'Equipment' $token -SameRole $current.Signature
                        $current.Frame.Dispose()
                        $current = $back
                    }
                    finally { $opened.Frame.Dispose() }
                }
                else {
                    try {
                        $results[$label] = Read-NikkeRoleName $role $token
                        $completed++
                        [Console]::WriteLine("$label $($results[$label])")
                    }
                    catch { [Console]::WriteLine("$label $($_.Exception.Message)") }
                }
            }
            finally {
                $detailImage.Dispose()
                $skillImage.Dispose()
            }
        }
        if ($wrapped -or $position -eq $end) {
            if ($ReturnToLobby) {
                $list = Move-NikkePage $current @(100,1358) 'List' $token
                try {
                    $lobby = Move-NikkePage $list @(1280,1320) 'Lobby' $token
                    $lobby.Frame.Dispose()
                }
                finally { $list.Frame.Dispose() }
            }
            break
        }
        $detail = Move-NikkePage $current @($arrowX,777) 'Equipment' $token -PreviousRole $current.Signature
    }
    finally { if ($current) { $current.Frame.Dispose() } }
}
[IO.File]::WriteAllText($output, (ConvertTo-Json -InputObject $results -Depth 12) + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
if ($order) {
    $count = $position - [int][bool]$wrapped
    if (-not $wrapped -or $count -ne $order.Count) { $routeIssues.Add("实机 $count 名，预期 $($order.Count) 名。") }
    $check = [ordered]@{ count = $count; wrapped = [bool]$wrapped; issues = $routeIssues.ToArray() }
    [IO.File]::WriteAllText((Join-Path $folder 'live-order.json'), (ConvertTo-Json -InputObject $check) + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    [Console]::WriteLine("复核顺序 $count 名，差异 $($routeIssues.Count) 项。")
    foreach ($issue in $routeIssues) { [Console]::WriteLine($issue) }
    if ($routeIssues.Count) { exit 1 }
}
if ($completed -ne @($Index | Sort-Object -Unique).Count) { exit 1 }
