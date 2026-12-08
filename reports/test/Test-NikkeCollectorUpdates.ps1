[CmdletBinding()]
param([string]$ArchivePath)

$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
. (Join-Path $project 'src\CollectorUpdates.ps1')
$cancel = [Threading.CancellationToken]::None
$gitee = $script:NikkeReleaseSources.Gitee
$github = $script:NikkeReleaseSources.GitHub

function New-ReleaseSample {
    param([string]$Version,$Source = $gitee,[switch]$Preview,[switch]$Draft,[switch]$MissingChecksum)
    $tag = "collector-v$Version"
    $name = "NikkeCollector-v$Version-win-x64.zip"
    $url = "$($Source.Web)/releases/download/$tag/$name"
    $assets = @([pscustomobject]@{ name = $name; browser_download_url = $url })
    if (-not $MissingChecksum) {
        $assets += [pscustomobject]@{ name = "$name.sha256"; browser_download_url = "$url.sha256" }
    }
    [pscustomobject]@{ tag_name = $tag; prerelease = [bool]$Preview; draft = [bool]$Draft; assets = $assets }
}

$previous = New-ReleaseSample '0.3.1'
$current = New-ReleaseSample '0.3.2'
$incomplete = New-ReleaseSample '0.3.3' -MissingChecksum
$preview = New-ReleaseSample '0.3.4' -Preview
$wrongHost = New-ReleaseSample '0.3.5'
$wrongHost.assets[0].browser_download_url = 'https://example.test/collector.zip'
$mirror = New-ReleaseSample '0.3.2' $github
$draft = New-ReleaseSample '0.3.4' $github -Draft
$script:pages = @{
    'gitee.com' = @{ 1 = @($previous) * 100; 2 = @($incomplete,$current,$wrongHost,$preview) }
    'api.github.com' = @{ 1 = @($mirror,$draft) }
}
$notes = "# 更新记录`n`n## v0.3.2 — 2026-12-08`n`n### 变更`n`n- 更新迁移到 Gitee。`n"
$encodedNotes = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($notes))
$script:requests = [Collections.Generic.List[string]]::new()
$script:unavailable = @()
$script:exact = @{}
$script:cancelOnRequest = $null
function Invoke-RestMethod {
    [CmdletBinding()]
    param([switch]$UseBasicParsing,[hashtable]$Headers,[int]$TimeoutSec,[string]$UserAgent,[string]$Uri)
    $script:requests.Add($Uri)
    $server = ([Uri]$Uri).Host
    if ($script:cancelOnRequest) { $script:cancelOnRequest.Cancel() }
    if ($server -in $script:unavailable) { throw '操作超时。' }
    if ($Uri -match '/releases\?per_page=100&page=(\d+)$') {
        return ,$script:pages[$server][[int]$Matches[1]]
    }
    if ($Uri -match '/contents/CHANGELOG\.md\?ref=collector-v0\.3\.2$') {
        return [pscustomobject]@{ encoding = 'base64'; content = $encodedNotes }
    }
    if ($script:exact.ContainsKey($Uri)) { return $script:exact[$Uri] }
    throw "测试遇到意外请求 $Uri"
}

$release = Find-NikkeCollectorRelease ([version]'0.3.1') $cancel
if ($release.Version -ne [version]'0.3.2' -or $release.Source -cne 'Gitee' -or $release.ArchiveSize -ne 0 -or
    $release.ArchiveUrl -cne $current.assets[0].browser_download_url -or
    $release.ChecksumUrl -cne $current.assets[1].browser_download_url -or $script:requests.Count -ne 2 -or
    $script:requests[1] -cnotlike "$($gitee.Api)/*") {
    throw 'Gitee 优先、分页、正式版选择或附件格式校验失败。'
}
if ((Read-NikkeReleaseChanges ([version]'0.3.1') $release $cancel) -cne '• 更新迁移到 Gitee。') {
    throw '无法通过 Gitee 标签读取更新记录。'
}
$script:requests.Clear()
$script:pages['gitee.com'][2] = @($current)
if ((Find-NikkeCollectorRelease ([version]'0.3.2') $cancel) -or @($script:requests | Where-Object { $_ -like "$($github.Api)/*" }).Count) {
    throw 'Gitee 已是最新版时仍检查 GitHub。'
}

$script:requests.Clear()
$script:unavailable = @('gitee.com')
$mirrorRelease = Find-NikkeCollectorRelease ([version]'0.3.1') $cancel
if ($mirrorRelease.Source -cne 'GitHub' -or $mirrorRelease.Version -ne [version]'0.3.2' -or
    $script:requests[0] -cnotlike "$($gitee.Api)/*" -or $script:requests[1] -cnotlike "$($github.Api)/*") {
    throw 'Gitee 超时后未选择 GitHub 正式发布。'
}
if ((Read-NikkeReleaseChanges ([version]'0.3.1') $mirrorRelease $cancel) -cne '• 更新迁移到 Gitee。' -or
    $script:requests[2] -cnotlike "$($github.Api)/contents/*") { throw '备用版本的更新记录未从 GitHub 读取。' }

$script:unavailable = @()
$script:pages['gitee.com'][2] = @($incomplete)
if ((Find-NikkeCollectorRelease ([version]'0.3.1') $cancel).Source -cne 'GitHub') {
    throw 'Gitee 新版本缺少附件时没有尝试 GitHub。'
}
$script:pages['gitee.com'][1] = @()
if (Find-NikkeCollectorRelease ([version]'0.3.1') $cancel) { throw '空发布列表产生了更新结果。' }

$script:unavailable = @('gitee.com','api.github.com')
try {
    $null = Find-NikkeCollectorRelease ([version]'0.3.1') $cancel
    throw '两个来源失败时未抛出错误。'
}
catch {
    $message = $_.Exception.GetBaseException().Message
    if (-not $message.Contains("$($gitee.Api)/releases") -or -not $message.Contains("$($github.Api)/releases") -or
        -not $message.Contains('操作超时')) { throw }
}
$script:requests.Clear()
$script:cancelOnRequest = [Threading.CancellationTokenSource]::new()
try {
    $null = Find-NikkeCollectorRelease ([version]'0.3.1') $script:cancelOnRequest.Token
    throw '取消后未终止检查。'
}
catch {
    if ($_.Exception.GetBaseException() -isnot [OperationCanceledException] -or $script:requests.Count -ne 1) { throw }
}
finally { $script:cancelOnRequest.Dispose(); $script:cancelOnRequest = $null }
'已验证 Gitee 优先、GitHub 回退、更新记录、无新版、取消和双源报错。'

if ($ArchivePath) {
    $script:testArchive = (Get-Item -LiteralPath $ArchivePath).FullName
    if ((Split-Path -Leaf $script:testArchive) -cnotmatch '^NikkeCollector-v(?<version>\d+\.\d+\.\d+)-win-x64\.zip$') {
        throw '测试需要正式命名的采集器程序包。'
    }
    $version = $Matches.version
    $tag = "collector-v$version"
    $script:unavailable = @()
    $giteeMetadata = New-ReleaseSample $version $gitee
    $githubMetadata = New-ReleaseSample $version $github
    $script:exact["$($gitee.Api)/releases/tags/$tag"] = $giteeMetadata
    $script:exact["$($github.Api)/releases/tags/$tag"] = $githubMetadata
    $chosen = ConvertTo-NikkeCollectorRelease $gitee $giteeMetadata
    $script:checksumHosts = [Collections.Generic.List[string]]::new()
    $script:downloadHosts = [Collections.Generic.List[string]]::new()
    $script:broken = @('gitee.com')
    function Invoke-WebRequest {
        [CmdletBinding()]
        param([switch]$UseBasicParsing,[int]$TimeoutSec,[string]$OutFile,[string]$Uri)
        $script:checksumHosts.Add(([Uri]$Uri).Host)
        Copy-Item -LiteralPath "$script:testArchive.sha256" -Destination $OutFile
    }
    function Receive-NikkeReleaseArchive {
        param([string]$Uri,[string]$Path,[long]$ExpectedSize,[Threading.CancellationToken]$Cancellation,[scriptblock]$OnProgress)
        $server = ([Uri]$Uri).Host
        $script:downloadHosts.Add($server)
        if ($server -in $script:broken) { [IO.File]::WriteAllText($Path,'corrupted bytes') }
        else { Copy-Item -LiteralPath $script:testArchive -Destination $Path }
    }
    $root = Join-Path $PSScriptRoot ('frames\update-failover-' + [Guid]::NewGuid().ToString('N'))
    $installed = Join-Path $root 'installed'
    [void][IO.Directory]::CreateDirectory($installed)
    $script:requests.Clear()
    $staged = New-NikkeUpdateStage $chosen $installed $cancel
    if (($script:downloadHosts -join ',') -cne 'gitee.com,github.com' -or
        ($script:checksumHosts -join ',') -cne 'gitee.com,github.com' -or
        $script:requests.Count -ne 1 -or $script:requests[0] -cne "$($github.Api)/releases/tags/$tag" -or
        $staged.Target -ne $installed -or -not (Test-Path -LiteralPath (Join-Path $staged.Payload 'src\InstallCollectorUpdate.ps1')) -or
        @(Get-ChildItem -LiteralPath $root -Filter '.nikke-update-*' -Directory -Force).Count -ne 1) {
        throw 'Gitee 校验失败后，未从 GitHub 安全暂存同一版本，或遗留了失败目录。'
    }

    $script:requests.Clear()
    $script:downloadHosts.Clear()
    $script:broken = @()
    $githubChosen = ConvertTo-NikkeCollectorRelease $github $githubMetadata
    $null = New-NikkeUpdateStage $githubChosen $installed $cancel
    if (($script:downloadHosts -join ',') -cne 'gitee.com' -or $script:requests[0] -cne "$($gitee.Api)/releases/tags/$tag") {
        throw 'Gitee 恢复可用后暂存更新没有优先尝试 Gitee。'
    }

    $script:broken = @('gitee.com','github.com')
    try {
        $null = New-NikkeUpdateStage $chosen $installed $cancel
        throw '两个来源都校验失败时未抛出错误。'
    }
    catch {
        $message = $_.Exception.GetBaseException().Message
        if ($message -notmatch '(?s)Gitee .*SHA-256.*GitHub .*SHA-256' -or
            @(Get-ChildItem -LiteralPath $root -Filter '.nikke-update-*' -Directory -Force).Count -ne 2) { throw }
    }
    '已验证整包校验失败后按相同版本切换源、暂存成功和双失败清理。'
}
