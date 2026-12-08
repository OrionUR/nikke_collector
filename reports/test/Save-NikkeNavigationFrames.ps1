[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Directory,
    [ValidateRange(0,10000)][int]$Count = 5,
    [switch]$ReturnToLobby,
    [switch]$ListOnly,
    [switch]$Compact,
    [ValidateRange(0,10000)][int]$ResumeIndex = 0,
    [string]$Reference
)
$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\Navigation.ps1')
$target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Directory)
[IO.Directory]::CreateDirectory($target) | Out-Null
$script:NikkeDiagnosticDirectory = $target
if ($ReturnToLobby) {
    [NikkeCollector.Desktop]::UsePhysicalPixels()
    $token = [Threading.CancellationToken]::None
    $game = [NikkeCollector.Desktop]::ForegroundGame()
    $frame = [NikkeCollector.Desktop]::Capture($game)
    $page = $null
    try {
        foreach ($expected in @('Lobby','List','Gear','Collection','Equipment','Skills')) {
            $page = Get-NikkePage $frame.Image $expected
            if ($page) { break }
        }
        if (-not $page) { throw '测试准备失败，无法识别当前游戏页面。' }
        $page | Add-Member -NotePropertyName Frame -NotePropertyValue $frame
        if ($page.Page -eq 'Gear') {
            $page = Move-NikkePage $page @(1565,$page.CloseY) 'Equipment' $token
            $frame.Dispose()
            $frame = $page.Frame
        }
        if ($page.Page -eq 'Collection') {
            $page = Move-NikkePage $page @(103,1358) 'Equipment' $token
            $frame.Dispose()
            $frame = $page.Frame
        }
        if ($page.Page -in 'Equipment','Skills') {
            $page = Move-NikkePage $page @(100,1358) 'List' $token
            $frame.Dispose()
            $frame = $page.Frame
        }
        if ($page.Page -eq 'List') {
            $lobby = Move-NikkePage $page @(1280,1320) 'Lobby' $token
            $lobby.Frame.Dispose()
            Start-Sleep -Milliseconds 600
        }
    }
    finally { $frame.Dispose() }
}
$saveFrame = {
    param($index, $key, $image, $observation)
    $fileName = '{0:000}-{1}.png' -f $index,$key
    $file = Join-Path $target $fileName
    if (-not $Compact -or $index -eq 0) {
        $image.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
        if ($key -eq 'Lobby') {
            [Console]::WriteLine("实际内容尺寸 $($observation.Frame.Client.Width)×$($observation.Frame.Client.Height)")
        }
        return
    }
    $areas = switch ($key) {
        { $_ -in @('Detail','Skills','Return') } {
            [Drawing.Rectangle]::new(0,20,151,58)
            [Drawing.Rectangle]::new(18,214,105,133)
            [Drawing.Rectangle]::new(2033,221,514,1097)
        }
        'Collection' {
            [Drawing.Rectangle]::new(0,20,151,58)
            [Drawing.Rectangle]::new(813,250,931,1067)
            [Drawing.Rectangle]::new(0,1322,173,84)
        }
        default { [Drawing.Rectangle]::new(912,38,741,1334) }
    }
    $sample = [Drawing.Bitmap]::new($image.Width, $image.Height, [Drawing.Imaging.PixelFormat]::Format32bppRgb)
    try {
        $draw = [Drawing.Graphics]::FromImage($sample)
        try {
            foreach ($rectangle in $areas) {
                $crop = $image.Clone($rectangle, [Drawing.Imaging.PixelFormat]::Format32bppRgb)
                try { $draw.DrawImageUnscaled($crop, $rectangle.X, $rectangle.Y) }
                finally { $crop.Dispose() }
            }
        }
        finally { $draw.Dispose() }
        $sample.Save($file, [Drawing.Imaging.ImageFormat]::Png)
    }
    finally { $sample.Dispose() }
}.GetNewClosure()
$progress = {
    param($completed, $message)
    [Console]::WriteLine($message)
}
$reader = $null
$capture = $saveFrame
if ($Reference) {
    . (Join-Path $project 'src\Recognition.ps1')
    $expected = @( (Get-Content -LiteralPath $Reference -Raw -Encoding UTF8 | ConvertFrom-Json).characters )
    $results = [Collections.Generic.List[object]]::new()
    $issues = [Collections.Generic.List[string]]::new()
    $capture = $null
    $reader = {
        param($role)
        try {
            $record = Read-NikkeRecord $role ([Threading.CancellationToken]::None)
            $results.Add([pscustomobject]@{ index = $role.Index; record = $record })
            $prior = $expected[$role.Index - 1]
            foreach ($field in 'name','stars','skills','collection','gear') {
                $before = ConvertTo-Json -InputObject $prior.$field -Depth 9 -Compress
                $after = ConvertTo-Json -InputObject $record.$field -Depth 9 -Compress
                if ($before -cne $after) {
                    $issue = "第 $($role.Index) 名 $field 不一致。样张 $before，实机 $after"
                    $issues.Add($issue)
                    [Console]::WriteLine($issue)
                }
            }
        }
        catch {
            $issue = "第 $($role.Index) 名读取失败。$($_.Exception.Message)"
            $issues.Add($issue)
            [Console]::WriteLine($issue)
            $role.Detail.Frame.Image.Save((Join-Path $target ('实机失败-{0:000}-Detail.png' -f $role.Index)))
            if ($role.Collection) {
                $role.Collection.Frame.Image.Save((Join-Path $target ('实机失败-{0:000}-Collection.png' -f $role.Index)))
                $role.Collection.AlternateFrame.Image.Save((Join-Path $target ('实机失败-{0:000}-Collection2.png' -f $role.Index)))
            }
            foreach ($part in $role.Gear.Keys) {
                if ($role.Gear[$part]) {
                    $role.Gear[$part].Frame.Image.Save((Join-Path $target ('实机失败-{0:000}-{1}.png' -f $role.Index,$part)))
                }
            }
        }
    }
}
if ($ListOnly) {
    $list = Open-NikkeRoster ([Threading.CancellationToken]::None) $progress $saveFrame
    try { & $saveFrame 0 'List' $list.Frame.Image $list }
    finally { $list.Frame.Dispose() }
}
elseif ($ResumeIndex -gt 1) {
    [NikkeCollector.Desktop]::UsePhysicalPixels()
    $token = [Threading.CancellationToken]::None
    $firstImage = [Drawing.Bitmap]::new((Join-Path $target '001-Detail.png'))
    try {
        $first = Get-NikkePage $firstImage 'Equipment'
        if (-not $first) { throw '无法识别首位角色的样张。' }
    }
    finally { $firstImage.Dispose() }
    $foreground = [NikkeCollector.Desktop]::ForegroundGame()
    $option = Wait-NikkePage $foreground 'Gear' $token -Quick
    if ($option) {
        try { $entry = Move-NikkePage $option @(1565,$option.CloseY) 'Equipment' $token }
        finally { $option.Frame.Dispose() }
    }
    else { $entry = Wait-NikkePage $foreground 'Equipment' $token -Stable }
    [Console]::WriteLine("从第 $ResumeIndex 名继续，当前姓名画面为 $(Read-NikkeText $entry.Frame.Image @(2318,301,172,64))")
    Invoke-NikkeRoleSequence -Detail $entry -Count $Count -Cancellation $token -OnRole $reader -OnFrame $capture -OnProgress $progress -StartIndex $ResumeIndex -FirstSignature $first.Signature
}
else {
    Invoke-NikkeNavigation -Count $Count -Cancellation ([Threading.CancellationToken]::None) -OnRole $reader -OnFrame $capture -OnProgress $progress
}
if ($Reference) {
    $verification = [ordered]@{ count = $results.Count; results = $results.ToArray(); issues = $issues.ToArray() }
    $file = Join-Path $target ('live-verification-{0:000}-to-{1:000}.json' -f $ResumeIndex,$Count)
    [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $verification -Depth 12) + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))
    [Console]::WriteLine("实机对照 $($results.Count) 名，发现 $($issues.Count) 项差异或读数失败。")
    if ($issues.Count) { exit 1 }
}
[Console]::WriteLine('导航样张采集完成。')
