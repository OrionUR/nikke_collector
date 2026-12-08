[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$DiagnosticArchive,
    [string]$RepackedArchive
)

$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\Initialize.ps1')
. (Join-Path $project 'src\CaptureDiagnostics.ps1')
. (Join-Path $project 'src\Navigation.ps1')
. (Join-Path $project 'src\Recognition.ps1')
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Use-NikkeLevelTestFrame {
    param($Entry,[scriptblock]$Check)
    if (-not $Entry -or $Entry.Length -gt 20MB -or $Entry.Name -notmatch '-(?<width>\d+)x(?<height>\d+)\.(?:jpg|png)$') {
        throw '诊断包样张缺失、过大，或缺少窗口尺寸。'
    }
    $client = [Drawing.Rectangle]::new(0,0,[int]$Matches.width,[int]$Matches.height)
    $stream = $Entry.Open()
    $buffer = [IO.MemoryStream]::new()
    try {
        $stream.CopyTo($buffer)
        $buffer.Position = 0
        $image = [Drawing.Bitmap]::new($buffer)
        try { & $Check ([pscustomobject]@{ Image = $image; Client = $client }) }
        finally { $image.Dispose() }
    }
    finally { $stream.Dispose(); $buffer.Dispose() }
}

function Test-NikkeLevelReading {
    param($Role, [string]$Part, [string]$Expected)
    $actual = if ($Part) { Read-NikkeGearLevel $Role $Part }
        else { @(Read-NikkeSkills $Role.Skills.Frame.Image $Role.Skills.OffsetY) -join '/' }
    if ($actual -cne $Expected) { throw "$($Role.Name) 预期 $Expected，识别为 $actual。" }
    if (-not $RepackedArchive) { return }

    Start-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics $Role.Name
    $expectedStage = if ($Part) { "$($Part)装备等级" } else { '技能等级' }
    $script:GlyphProfiles = $withoutSamples
    try {
        try {
            [void](Read-NikkeRecord $Role ([Threading.CancellationToken]::None))
            throw "$($Role.Name) 未触发用于重放诊断的旧字形错误。"
        }
        catch [FormatException] {
            if (-not $_.Exception.Message.StartsWith($expectedStage)) { throw }
            Complete-NikkeDiagnosticScope $script:NikkeCaptureDiagnostics $_.Exception.Message
        }
    }
    finally { $script:GlyphProfiles = $currentProfiles }
}

$archive = [IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $DiagnosticArchive).Path)
$run = $null
try {
    if ($RepackedArchive) {
        $currentProfiles = $script:GlyphProfiles
        $withoutSamples = Get-Content -LiteralPath (Join-Path $project 'src\digit-profiles.json') -Encoding UTF8 -Raw | ConvertFrom-Json
        $withoutSamples.gearLevel.PSObject.Properties.Remove('2')
        $withoutSamples.gearLevel.PSObject.Properties.Remove('4')
        $withoutSamples.skills.PSObject.Properties.Remove('6')
        $run = New-NikkeDiagnosticRun ([version]'0.3.7') 42 $false
        $script:NikkeCaptureDiagnostics = @{ Directory = Join-Path $run.Directory 'characters'; Sequence = 0 }
    }
    $gear = @($archive.Entries | Where-Object Name -match '^\d+-Read-(头部|身躯|臂部|腿部)装备等级-.*\.png$')
    if ($gear.Count -ne 20) { throw '预期有 20 张装备等级失败原图。' }
    $messages = @(& {
        foreach ($entry in $gear) {
            $entry.Name -match '^(?<index>\d+)-Read-(?<part>头部|身躯|臂部|腿部)装备等级-' | Out-Null
            $index = $Matches.index
            $part = $Matches.part
            Use-NikkeLevelTestFrame $entry {
                param($frame)
                $detail = Get-NikkePage $frame.Image 'Equipment'
                if (-not $detail -or -not (Test-NikkeOverload $frame.Image $part $detail.OffsetY)) {
                    throw "样张 $index 无法确认装备页或对应的改造装备。"
                }
                $detail | Add-Member -NotePropertyName Frame -NotePropertyValue $frame
                $role = [pscustomobject]@{ Name = "样张 $index"; Detail = $detail; Gear = @{} }
                $role.Gear[$part] = [pscustomobject]@{ RowsY = @() }
                $expected = if ($index -in '00007','00011') { '02' } else { '04' }
                Test-NikkeLevelReading $role $part $expected
            }
        }

        $skillImage = $archive.Entries | Where-Object Name -like '00003-Read-技能等级-*.png' | Select-Object -First 1
        Use-NikkeLevelTestFrame $skillImage {
            param($frame)
            $skills = Get-NikkePage $frame.Image 'Skills'
            if (-not $skills) { throw '雪子样张未通过技能页校验。' }
            $skills | Add-Member -NotePropertyName Frame -NotePropertyValue $frame
            $role = [pscustomobject]@{ Name = '雪子'; Detail = $skills; Gear = @{}; Skills = $skills }
            Test-NikkeLevelReading $role '' '7/6/6'
        }
    } 6>&1)

    if ($RepackedArchive) {
        $notes = @($messages | Where-Object { 'NikkeDiagnostic' -in $_.Tags })
        if ($notes.Count -ne 21 -or @($notes | Where-Object MessageData -match '无损局部图').Count -ne 21) {
            throw '重放的 21 处字段失败没有全部生成带坐标的局部图。'
        }
        Save-NikkeDiagnosticArchive $run $RepackedArchive @($notes | ForEach-Object MessageData)
        $output = Get-Item -LiteralPath $RepackedArchive
        $repacked = [IO.Compression.ZipFile]::OpenRead($output.FullName)
        try {
            $crops = @($repacked.Entries | Where-Object Name -like '*-Crop-*.png')
            $previews = @($repacked.Entries | Where-Object Name -like '*-Preview-*.jpg')
            if ($repacked.Entries.Count -ne 44 -or $crops.Count -ne 21 -or $previews.Count -ne 21) {
                throw '重放诊断包的截图数或格式不符。'
            }
        }
        finally { $repacked.Dispose() }
        "从原图重放的诊断包 $($output.Length) 字节。"
    }
    '20 张装备等级失败原图全部读对，雪子技能等级为 7/6/6。'
}
finally {
    $archive.Dispose()
    if ($run) { Remove-NikkeDiagnosticRun $run }
}
