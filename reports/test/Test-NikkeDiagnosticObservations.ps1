[CmdletBinding()]
param([Parameter(Mandatory)][string]$InventoryDiagnostic)

$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\CaptureDiagnostics.ps1')
. (Join-Path $project 'src\CaptureSession.ps1')
. (Join-Path $project 'src\Navigation.ps1')
. (Join-Path $project 'src\Recognition.ps1')
. (Join-Path $project 'src\AccountResources.ps1')
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Read-ArchiveText {
    param($Archive,[string]$Name)
    $entries = @($Archive.Entries | Where-Object { $_.FullName.Replace('\','/') -ceq $Name })
    if ($entries.Count -ne 1) { throw "诊断包缺少唯一条目 $Name。" }
    $reader = [IO.StreamReader]::new($entries[0].Open())
    try { return $reader.ReadToEnd() }
    finally { $reader.Dispose() }
}

function Use-ArchiveBitmap {
    param($Archive,[string]$Name,[scriptblock]$Check)
    $entry = $Archive.Entries | Where-Object { $_.FullName.Replace('\','/') -ceq $Name } | Select-Object -First 1
    if (-not $entry) { throw "诊断包缺少截图 $Name。" }
    $stream = $entry.Open()
    $buffer = [IO.MemoryStream]::new()
    try {
        $stream.CopyTo($buffer)
        $buffer.Position = 0
        $bitmap = [Drawing.Bitmap]::new($buffer)
        try { & $Check $bitmap }
        finally { $bitmap.Dispose() }
    }
    finally { $buffer.Dispose(); $stream.Dispose() }
}

function New-TestPage {
    param([Drawing.Bitmap]$Image,[string]$Expected,[int]$ClientWidth=2560)
    $page = Get-NikkePage $Image $Expected
    if (-not $page) { throw "样张未通过 $Expected 页面校验。" }
    $client = [Drawing.Rectangle]::new(0,0,$ClientWidth,($ClientWidth * 9 / 16))
    $page | Add-Member Frame ([pscustomobject]@{ Image=$Image; Client=$client; Viewport=$client })
    return $page
}

$captureRoot = Join-Path $PSScriptRoot ('frames\diagnostic-observations-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($captureRoot)
$dictionary = Read-NikkeDataDictionary (Read-NikkeCatalogData (Join-Path $project 'src\roster-cn.json'))
$resourceDictionary = Read-NikkeResourceDictionary
$details = [Drawing.Bitmap]::new((Join-Path $PSScriptRoot 'frames\v011-full-1440\065-Detail.png'))
$skills = [Drawing.Bitmap]::new((Join-Path $PSScriptRoot 'frames\v011-full-1440\065-Skills.png'))
$outpost = [Drawing.Bitmap]::new((Join-Path $PSScriptRoot 'frames\v019-resources\live-outpost.png'))
$source = Get-Item -LiteralPath $InventoryDiagnostic
$archive = [IO.Compression.ZipFile]::OpenRead($source.FullName)
$token = [Threading.CancellationToken]::None

try {
    $role = [pscustomobject]@{
        Name = $null; Detail = New-TestPage $details 'Equipment'; Skills = New-TestPage $skills 'Skills'
        Gear = [ordered]@{ '头部'=$null; '身躯'=$null; '臂部'=$null; '腿部'=$null }; Collection = $null
    }
    $outpostPage = New-TestPage $outpost 'Outpost'
    $screenshots = @($archive.Entries | Where-Object Name -like '*-Waiting-Inventory-*.png')
    if ($screenshots.Count -ne 1) { throw '原诊断包必须有一张物品栏等待截图。' }
    Use-ArchiveBitmap $archive $screenshots[0].FullName.Replace('\','/') {
        param($inventoryImage)
        $inventory = New-TestPage $inventoryImage 'Inventory' 1920
        $description = $inventory.InventoryEvidence.description
        if ($inventory.Tab -cne 'Consumables' -or @($description | Where-Object { $_ -like '*消耗*' }).Count -or
            -not (Get-NikkePage $inventoryImage 'Consumables')) {
            throw '原图应由补充证据通过消耗页校验。'
        }
        $why = ''
        $areas = $null
        if ((Get-NikkePage $inventoryImage 'Materials' -FailureDetail ([ref]$why) -FailureRegions ([ref]$areas)) -or
            $areas.Count -ne 2 -or $why -cnotmatch 'Materials.*Consumables.*物品栏') {
            throw '同一张消耗页误进材料页，或未返回可复核的拒绝理由和两块局部图。'
        }

        # 用同一张消耗页回放等待材料页超时，保留真实页面校验、诊断和异常处理。
        function Get-NikkeCaptureFrame {
            $frame = [pscustomobject]@{ Image=$inventoryImage.Clone(); Client=$inventory.Frame.Client; Viewport=$inventory.Frame.Viewport }
            $frame | Add-Member ScriptMethod Dispose { $this.Image.Dispose() }
            return $frame
        }
        function Assert-NikkeRunning { param($Cancellation) $Cancellation.ThrowIfCancellationRequested() }
        $cases = @(
            @{ Name='characters'; Names=@('潘托姆'); Resources=$false; Ending='success'; Prefix='NK2.' }
            @{ Name='resources'; Names=@(); Resources=$true; Ending='success'; Prefix='NKR1.' }
            @{ Name='combined'; Names=@('潘托姆'); Resources=$true; Ending='success'; Prefix='NKB2.' }
            @{ Name='partial'; Names=@('潘托姆'); Resources=$true; Ending='failure'; Prefix='NK2.' }
            @{ Name='stopped'; Names=@(); Resources=$true; Ending='stop'; Prefix='' }
        )
        foreach ($case in $cases) {
            $run = New-NikkeDiagnosticRun ([version]'0.5.2') $case.Names.Count $case.Resources -Names $case.Names
            try {
                $session = Invoke-NikkeCaptureSession -Names $case.Names -Resources:$case.Resources -DiagnosticDirectory $run.Directory -Collector {
                    param([string[]]$Names,[switch]$AccountResources,[Threading.CancellationToken]$Cancellation,[string]$DiagnosticDirectory)
                    $script:NikkeCaptureDiagnostics = @{ Directory = $DiagnosticDirectory; Sequence = 0 }
                    if (-not $AccountResources) {
                        Start-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics '妮姬「潘托姆」'
                        $record = Read-NikkeRecord $role $Cancellation
                        if ($record.name -cne '潘托姆' -or ($record.skills -join '/') -cne '1/1/1') { throw '历史潘托姆样张读数发生变化。' }
                        Write-NikkeDiagnosticObservation $script:NikkeCaptureDiagnostics '妮姬结果' 'collected' $null $record
                        return [pscustomobject]@{ requested = $Names; characters = @($record); skipped = @() }
                    }
                    Start-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics '读取前哨基地与物品栏'
                    $rates = Read-NikkeResourcePageData $outpostPage $Cancellation {
                        param($page)
                        Read-NikkeOutpostRates $page.Frame.Image $page.Frame
                    }
                    if ($case.Ending -ceq 'stop') { throw [OperationCanceledException]::new('模拟中途停止') }
                    if ($case.Ending -ceq 'failure') {
                        foreach ($attempt in 1,2) {
                            try { $null = Wait-NikkePage ([IntPtr]::Zero) Materials $Cancellation -TimeoutSeconds 0 }
                            catch {
                                Complete-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics $_.Exception.GetBaseException().Message
                                if ($attempt -eq 2) { throw }
                            }
                        }
                    }
                    [pscustomobject]@{
                        outpost = $rates; synchronizerLevel = 582
                        materials = [pscustomobject]@{ credit = 1; battleData = 2; coreDust = 3 }; consumables = @()
                    }
                } 6>$null
                $roleEncoding = if ($session.Characters) {
                    New-NikkeCharacterCode (Join-Path $captureRoot "$($case.Name)-history.xml") $session.Characters.characters $dictionary
                }
                $resourceCode = if ($session.Resources) { New-NikkeResourceCode $session.Resources $resourceDictionary }
                $code = [NikkeCollector.DataCode]::EncodeCapture($roleEncoding.Code,$resourceCode)
                if (-not $code.StartsWith($case.Prefix,[StringComparison]::Ordinal)) {
                    throw "编码不符 $($case.Name)。$(($session.Issues + $roleEncoding.Issues) -join ' ')"
                }
                Set-NikkeDiagnosticOutcome $run $session $case.Ending $code
                $target = Join-Path $captureRoot "$($case.Name).zip"
                Save-NikkeDiagnosticArchive $run $target @('执行采集回归')
                $resultZip = [IO.Compression.ZipFile]::OpenRead($target)
                try {
                    $result = Read-ArchiveText $resultZip 'result.json' | ConvertFrom-Json
                    if ($result.outcome.code -cne $code -or $result.outcome.status -cne $case.Ending -or
                        $result.resourceCapture -ne $case.Resources -or ($result.selected -join '/') -cne ($case.Names -join '/')) {
                        throw "诊断结果与本轮数据不符 $($case.Name)。"
                    }
                    if ($case.Names.Count) {
                        $observed = @((Read-ArchiveText $resultZip 'characters/observations.jsonl') -split '\r?\n' | Where-Object { $_ } | ForEach-Object { ConvertFrom-Json $_ })
                        $digits = @($observed | Where-Object field -CLike '技能 *')
                        if ($digits.Count -ne 3 -or ($digits.value -join '/') -cne '1/1/1' -or
                            ($result.outcome.capture.Characters.characters[0].skills -join '/') -cne '1/1/1') {
                            throw '诊断缺少潘托姆的三项技能读数。'
                        }
                        foreach ($digit in $digits) {
                            if ($digit.images.Count -ne 1 -or 'glyph' -cnotin $digit.read.method) { throw '技能缺少字形识别过程或截图。' }
                            Use-ArchiveBitmap $resultZip $digit.images[0].file {
                                param($small)
                                $area = $digit.images[0].area
                                if ($small.Width -ne $area[2] -or $small.Height -ne $area[3] -or
                                    $small.GetPixel(8,8).ToArgb() -ne $skills.GetPixel(($area[0] + 8),($area[1] + 8)).ToArgb()) {
                                    throw '技能裁图未保留原始像素与范围。'
                                }
                            }
                        }
                    }
                    if ($case.Resources) {
                        $observed = @((Read-ArchiveText $resultZip 'resources/observations.jsonl') -split '\r?\n' | Where-Object { $_ } | ForEach-Object { ConvertFrom-Json $_ })
                        $outpostRead = @($observed | Where-Object field -ceq '防御等级与产出复核')
                        if ($outpostRead.Count -ne 1 -or $outpostRead[0].read.reason -ne 'verified-level' -or
                            $outpostRead[0].read.reference.level -ne 589 -or
                            @($observed | Where-Object field -CLike '前哨基地/*').Count) { throw '已校验等级必须记录查表依据并跳过三项产出识别。' }
                        if ($case.Ending -ceq 'failure') {
                            $failures = @($observed | Where-Object field -CEQ 'Waiting-Materials')
                            if (-not $result.outcome.capture.ResourceReadFailed -or $result.outcome.capture.Issues[0] -notmatch '材料页.*超时' -or
                                $failures.Count -ne 2 -or $failures[0].images.Count -ne 2 -or $failures[1].images.Count -ne 2 -or
                                ($failures[0].images.file -join '/') -cne ($failures[1].images.file -join '/') -or
                                (Get-Item -LiteralPath $target).Length -gt $source.Length / 4 -or $result.outcome.capture.Resources) {
                                throw '超时截图未裁剪去重，或资源失败没有隔离。'
                            }
                        }
                        if ($case.Ending -ceq 'stop' -and (-not $result.outcome.capture.Stopped -or $code)) { throw '停止记录或编码不符。' }
                    }
                }
                finally { $resultZip.Dispose() }
                [pscustomobject]@{ Scenario = $case.Name; Bytes = (Get-Item -LiteralPath $target).Length; Archive = $target }
            }
            finally {
                $script:NikkeCaptureDiagnostics = $null
                Remove-NikkeDiagnosticRun $run
            }
        }
    }
}
finally { $archive.Dispose(); $details.Dispose(); $skills.Dispose(); $outpost.Dispose() }
