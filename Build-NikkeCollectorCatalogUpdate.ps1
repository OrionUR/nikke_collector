[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$CatalogDirectory,
    [Parameter(Mandatory)][ValidatePattern('^[a-f0-9]{40}$')][string]$CatalogRevision,
    [Parameter(Mandatory)][string]$OutputDirectory
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'src\Catalog.ps1')
$snapshot = New-NikkeCatalogBundle $CatalogDirectory $CatalogRevision
$folder = Join-Path $PSScriptRoot 'src\data-code'
$manifestPath = Join-Path $folder 'manifest.json'
$manifest = Get-Content -LiteralPath $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$versionNumber = [int]$manifest.latestDictionaryVersion
$oldPath = Join-Path $folder "dictionary-v$versionNumber.json"
$oldDictionary = Get-Content -LiteralPath $oldPath -Raw -Encoding UTF8 |
    ConvertFrom-Json
if ($versionNumber -lt 1 -or $oldDictionary.dictionaryVersion -ne $versionNumber) { throw '角色字典与清单版本不一致。' }
$ids = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$mapping = [ordered]@{}
foreach ($entry in $oldDictionary.characters.PSObject.Properties) {
    if (-not $ids.Add([string]$entry.Value)) { throw "角色字典包含重复 UUID。$($entry.Value)" }
    $mapping[[string]$entry.Name] = $entry.Value
}
$newIds = @($snapshot.characters.id | Where-Object { -not $ids.Contains($_) })
$utf8 = [Text.UTF8Encoding]::new($false)
if ($newIds.Count) {
    $nextCode = [int]($mapping.Keys | ForEach-Object { [int]$_ } | Measure-Object -Maximum).Maximum
    foreach ($id in $newIds) {
        $nextCode++
        if (-not $ids.Add($id)) { throw "多次分配角色编号。$id" }
        if ($nextCode -gt 65535) { throw '角色编号超出协议范围。' }
        $mapping[[string]$nextCode] = $id
    }
    $nextDictionary = $versionNumber + 1
    if ($nextDictionary -gt 65535) { throw '字典版本超出协议范围。' }
    $sources = [ordered]@{ catalogCommit = $CatalogRevision }
    if ($oldDictionary.sources.additionalRecords) {
        $sources.additionalRecords = $oldDictionary.sources.additionalRecords
    }
    $dictionary = [ordered]@{
        dictionaryVersion = $nextDictionary
        sources = $sources
        characters = $mapping
        affixTypes = $oldDictionary.affixTypes
    }
    [IO.File]::WriteAllText((Join-Path $folder "dictionary-v$nextDictionary.json"),
        ((ConvertTo-Json -InputObject $dictionary -Depth 8) + [Environment]::NewLine), $utf8)
    # The installer needs only the original file hash to safely clean up a retired dictionary.
    $checksums = Join-Path $PSScriptRoot 'src\retired-dictionaries.sha256'
    $checksum = (Get-FileHash -LiteralPath $oldPath -Algorithm SHA256).Hash + '  ' + [IO.Path]::GetFileName($oldPath)
    $lines = [IO.File]::ReadAllLines($checksums)
    if ($lines -cnotcontains $checksum) { [IO.File]::WriteAllLines($checksums, ($lines + $checksum), $utf8) }
    $manifest.latestDictionaryVersion = $nextDictionary
    [IO.File]::WriteAllText($manifestPath, ((ConvertTo-Json -InputObject $manifest) + [Environment]::NewLine), $utf8)
    Remove-Item -LiteralPath $oldPath
}

$programPath = Join-Path $PSScriptRoot 'src\Program.cs'
$program = [IO.File]::ReadAllText($programPath)
if ($program -cnotmatch 'AssemblyInformationalVersion\("(?<version>\d+\.\d+\.\d+)"\)') { throw '无法读取采集器版本。' }
$old = [version]$Matches.version
$version = "$($old.Major).$($old.Minor).$($old.Build + 1)"
$tag = "collector-v$version"
$program = $program.Replace("AssemblyVersion(`"$old.0`")", "AssemblyVersion(`"$version.0`")")
$program = $program.Replace("AssemblyInformationalVersion(`"$old`")", "AssemblyInformationalVersion(`"$version`")")
[IO.File]::WriteAllText($programPath,$program,$utf8)
$date = [TimeZoneInfo]::ConvertTimeBySystemTimeZoneId([DateTime]::UtcNow, 'China Standard Time').ToString('yyyy-MM-dd')
$changelogPath = Join-Path $PSScriptRoot 'CHANGELOG.md'
$changelog = [IO.File]::ReadAllText($changelogPath)
$firstBreak = $changelog.IndexOf("`n")
$summary = @(
    "## v$version — $date"
    ''
    '- 更新程序内置人物资料及头像。'
    "- 打包校验通过，资料提交为 $CatalogRevision，共 $($snapshot.characters.Count) 名角色。"
    ''
) -join "`n"
[IO.File]::WriteAllText($changelogPath, ($changelog.Substring(0,$firstBreak + 1) + "`n" +
    $summary + "`n" + $changelog.Substring($firstBreak + 1).TrimStart("`r","`n")), $utf8)
$null = & (Join-Path $PSScriptRoot 'Build-NikkeCollectorRelease.ps1') -Tag $tag -OutputDirectory $OutputDirectory -CatalogDirectory $CatalogDirectory -CatalogRevision $CatalogRevision
[pscustomobject]@{ Tag = $tag; Version = $version }
