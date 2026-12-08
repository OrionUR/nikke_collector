$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\CollectorUpdates.ps1')
$cancel = [Threading.CancellationToken]::None
$expectedBase = 'https://gitee.com/api/v5/repos/orionids/nikke_collector'

function New-GiteeReleaseSample {
    param([string]$Version,[switch]$Preview,[switch]$MissingChecksum)
    $tag = "collector-v$Version"
    $name = "NikkeCollector-v$Version-win-x64.zip"
    $url = "https://gitee.com/orionids/nikke_collector/releases/download/$tag/$name"
    $assets = @([pscustomobject]@{ name = $name; browser_download_url = $url })
    if (-not $MissingChecksum) {
        $assets += [pscustomobject]@{ name = "$name.sha256"; browser_download_url = "$url.sha256" }
    }
    [pscustomobject]@{ tag_name = $tag; prerelease = [bool]$Preview; assets = $assets }
}

$previous = New-GiteeReleaseSample '0.3.1'
$current = New-GiteeReleaseSample '0.3.2'
$incomplete = New-GiteeReleaseSample '0.3.3' -MissingChecksum
$preview = New-GiteeReleaseSample '0.3.4' -Preview
$wrongHost = New-GiteeReleaseSample '0.3.5'
$wrongHost.assets[0].browser_download_url = 'https://example.test/collector.zip'
$script:pages = @{
    1 = @($previous) * 100
    2 = @($incomplete, $current, $wrongHost, $preview)
}
$notes = "# 更新记录`n`n## v0.3.2 — 2026-12-08`n`n### 变更`n`n- 更新迁移到 Gitee。`n"
$encodedNotes = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($notes))
$script:requests = [Collections.Generic.List[string]]::new()
function Invoke-RestMethod {
    param([switch]$UseBasicParsing,[hashtable]$Headers,[int]$TimeoutSec,[string]$Uri)
    $script:requests.Add($Uri)
    if ($script:failRequest) { throw '操作超时。' }
    if ($Uri -match '^https://gitee\.com/api/v5/repos/orionids/nikke_collector/releases\?per_page=100&page=(\d+)$') {
        return ,$script:pages[[int]$Matches[1]]
    }
    if ($Uri -ceq "$expectedBase/contents/CHANGELOG.md?ref=collector-v0.3.2") {
        return [pscustomobject]@{ encoding = 'base64'; content = $encodedNotes }
    }
    throw "测试遇到意外请求 $Uri"
}

$release = Find-NikkeCollectorRelease ([version]'0.3.1') $cancel
if ($release.Version -ne [version]'0.3.2' -or $release.ArchiveSize -ne 0 -or
    $release.ArchiveUrl -cne $current.assets[0].browser_download_url -or
    $release.ChecksumUrl -cne $current.assets[1].browser_download_url -or $script:requests.Count -ne 2) {
    throw 'Gitee 分页、正式版选择或附件格式校验失败。'
}
if ((Read-NikkeReleaseChanges ([version]'0.3.1') $release $cancel) -cne '• 更新迁移到 Gitee。') {
    throw '无法通过 Gitee 标签读取更新记录。'
}
if (Find-NikkeCollectorRelease ([version]'0.3.2') $cancel) { throw '已安装最新版仍提示更新。' }
$script:pages[1] = @()
if (Find-NikkeCollectorRelease ([version]'0.3.1') $cancel) { throw '空发布列表产生了更新结果。' }

$script:failRequest = $true
try {
    $null = Find-NikkeCollectorRelease ([version]'0.3.1') $cancel
    throw '模拟超时未返回错误。'
}
catch {
    $message = $_.Exception.GetBaseException().Message
    if (-not $message.Contains('发布列表') -or -not $message.Contains("$expectedBase/releases") -or
        -not $message.Contains('操作超时')) { throw }
}
'Gitee 更新回归通过。已验证分页、匿名附件格式、更新记录、无新版以及超时定位。'
