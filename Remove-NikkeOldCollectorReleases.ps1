[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][ValidatePattern('^collector-v[0-9]+\.[0-9]+\.[0-9]+$')][string]$PublishedTag,
    [ValidatePattern('^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')][string]$Repository = 'OrionUR/nikke_collector'
)

$ErrorActionPreference = 'Stop'
if (-not $env:GH_TOKEN) { throw '清理旧发布需要发布流程的 GH_TOKEN。' }

$uri = "https://api.github.com/repos/$Repository/releases"
$headers = @{
    Authorization = "Bearer $env:GH_TOKEN"
    Accept = 'application/vnd.github+json'
    'X-GitHub-Api-Version' = '2022-11-28'
}
try {
    $published = @(for ($page = 1; ; $page++) {
        $batch = Invoke-RestMethod -UseBasicParsing -Uri "$($uri)?per_page=100&page=$page" -Headers $headers -TimeoutSec 20
        foreach ($release in $batch) {
            if ($release.draft -or $release.prerelease -or
                $release.tag_name -cnotmatch '^collector-v(?<version>[0-9]+\.[0-9]+\.[0-9]+)$') { continue }
            [pscustomobject]@{ Version = [version]$Matches.version; Release = $release }
        }
        if (@($batch).Count -lt 100) { break }
    })
    $current = $published.Where({ $_.Release.tag_name -ceq $PublishedTag }, 'First')
    if (-not $current.Count) { throw "发布页尚未提供 $PublishedTag。" }
    $latest = $published | Sort-Object Version -Descending | Select-Object -First 1
    foreach ($entry in @($current[0], $latest)) {
        $zip = "NikkeCollector-v$($entry.Version)-win-x64.zip"
        foreach ($name in $zip, "$zip.sha256") {
            $uploaded = @($entry.Release.assets | Where-Object { $_.name -ceq $name -and $_.state -ceq 'uploaded' -and $_.size -gt 0 })
            if ($uploaded.Count -ne 1) { throw "$($entry.Release.tag_name) 缺少可用的 $name，暂停清理。" }
        }
    }

    Write-Output "保留 $($latest.Release.tag_name)"
    foreach ($entry in $published.Where({ $_.Version -lt $latest.Version })) {
        $tag = $entry.Release.tag_name
        if ($PSCmdlet.ShouldProcess("$Repository $tag", '删除旧版采集器 Release')) {
            Invoke-RestMethod -UseBasicParsing -Method Delete -Uri "$uri/$($entry.Release.id)" -Headers $headers -TimeoutSec 20 | Out-Null
            Write-Output "已删除 $tag"
        }
    }
}
finally { $headers.Clear() }
