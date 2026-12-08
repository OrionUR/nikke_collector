[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$OutputDirectory,
    [Parameter(Mandatory)][ValidatePattern('^collector-v\d+\.\d+\.\d+$')][string]$Tag,
    [string]$CatalogDirectory,
    [ValidatePattern('^[a-f0-9]{40}$')][string]$CatalogRevision
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'src\Catalog.ps1')
if (-not ('NikkeCollector.CatalogEntry' -as [type])) {
    Add-Type -Path (Join-Path $PSScriptRoot 'src\CatalogEntry.cs')
}
$catalog = if ($CatalogDirectory) { New-NikkeCatalogBundle $CatalogDirectory $CatalogRevision }
    elseif ($CatalogRevision) { throw '缺少人物资料的来源目录。' }
    else { Read-NikkeCatalogData (Join-Path $PSScriptRoot 'src\roster-cn.json') }
$null = @(ConvertTo-NikkeCatalogRows $catalog)
$dictionaryPath = Join-Path $PSScriptRoot 'src\data-code'
$registry = Get-Content -LiteralPath (Join-Path $dictionaryPath 'manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$dictionary = Get-Content -LiteralPath (Join-Path $dictionaryPath "dictionary-v$($registry.latestDictionaryVersion).json") -Raw -Encoding UTF8 | ConvertFrom-Json
$mappedIds = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($entry in $dictionary.characters.PSObject.Properties) { [void]$mappedIds.Add([string]$entry.Value) }
foreach ($entry in $catalog.characters) {
    if (-not $mappedIds.Contains([string]$entry.id)) { throw "人物 $($entry.official_name) 尚未分配数据码编号。" }
}
$expected = $Tag.Substring('collector-v'.Length)
$executable = & (Join-Path $PSScriptRoot 'Build-NikkeCollector.ps1')
if ($executable.VersionInfo.ProductVersion -cne $expected) {
    throw "发布标签 $Tag 与程序版本 $($executable.VersionInfo.ProductVersion) 不一致。"
}
$destination = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
[void][IO.Directory]::CreateDirectory($destination)
$stage = Join-Path $destination ('package-' + [Guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($stage)
$files = @($executable.FullName) + @('NikkeCollector.ps1', 'Collect-Nikke.ps1', 'src', 'CHANGELOG.md' |
    ForEach-Object { Join-Path $PSScriptRoot $_ })
foreach ($file in $files) { Copy-Item -LiteralPath $file -Destination $stage -Recurse }
$bundle = Join-Path $stage 'src\roster-bundle.json'
[IO.File]::WriteAllText($bundle, ((ConvertTo-Json -InputObject $catalog -Depth 7 -Compress) + [Environment]::NewLine), [Text.UTF8Encoding]::new($false))
$archive = Join-Path $destination "NikkeCollector-v$expected-win-x64.zip"
Compress-Archive -LiteralPath @(Get-ChildItem -LiteralPath $stage | Select-Object -ExpandProperty FullName) -DestinationPath $archive -CompressionLevel Optimal -Force
$hash = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash.ToLowerInvariant()
[IO.File]::WriteAllText("$archive.sha256", "$hash  $([IO.Path]::GetFileName($archive))`n", [Text.UTF8Encoding]::new($false))
Get-Item -LiteralPath $archive, "$archive.sha256"
