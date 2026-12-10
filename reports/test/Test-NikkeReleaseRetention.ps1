$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
$publisher = Join-Path $project 'Publish-NikkeCollectorRelease.ps1'

function New-TestRelease {
    param([long]$Id,[string]$Tag,[switch]$Preview,[switch]$Draft)
    [pscustomobject]@{ id = $Id; tag_name = $Tag; prerelease = [bool]$Preview; draft = [bool]$Draft }
}

$testState = @{
    Releases = @{
        'gitee.com' = @(
            New-TestRelease 101 'collector-v0.4.9'
            New-TestRelease 102 'collector-v0.4.10'
            New-TestRelease 103 'collector-v0.4.7'
            New-TestRelease 104 'collector-v0.4.8'
            New-TestRelease 105 'collector-v0.4.6'
            New-TestRelease 106 'collector-v0.6.0' -Draft
            New-TestRelease 107 'collector-v0.5.0' -Preview
            New-TestRelease 108 'docs-v2.0.0'
        )
        'api.github.com' = @(
            New-TestRelease 201 'collector-v0.4.9'
            New-TestRelease 202 'collector-v0.4.10'
            New-TestRelease 203 'collector-v0.4.8'
            for ($index = 0; $index -lt 97; $index++) { New-TestRelease (300 + $index) "draft-$index" -Draft }
            New-TestRelease 204 'collector-v0.4.7'
        )
    }
    Paths = @{
        'gitee.com' = '/api/v5/repos/orionids/nikke_collector/releases'
        'api.github.com' = '/repos/OrionUR/nikke_collector/releases'
    }
    Deletes = [Collections.Generic.List[string]]::new()
}

function Invoke-WebRequest {
    param([switch]$UseBasicParsing,[string]$UserAgent,[hashtable]$Headers,[int]$TimeoutSec,[uri]$Uri)
    if ($Uri.AbsolutePath -cne $testState.Paths[$Uri.Host] -or $Uri.Query -cnotmatch '^\?per_page=100&page=(\d+)$' -or
        $Headers.Authorization -cne 'Bearer test-release-token') { throw "未预期的发布列表请求 $Uri。" }
    $start = ([int]$Matches[1] - 1) * 100
    $page = @($testState.Releases[$Uri.Host] | Select-Object -Skip $start -First 100)
    $bytes = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $page -Compress))
    [pscustomobject]@{ RawContentStream = [IO.MemoryStream]::new($bytes) }
}

function Invoke-RestMethod {
    param([switch]$UseBasicParsing,[string]$UserAgent,[string]$Method,[hashtable]$Headers,[int]$TimeoutSec,[uri]$Uri)
    $path = [regex]::Escape($testState.Paths[$Uri.Host])
    if ($Method -cne 'Delete' -or $Uri.AbsolutePath -cnotmatch "^$path/(\d+)$" -or
        $Headers.Authorization -cne 'Bearer test-release-token') { throw "未预期的删除请求 $Uri。" }
    $id = [long]$Matches[1]
    $existing = $testState.Releases[$Uri.Host]
    $entry = @($existing | Where-Object Id -eq $id)
    if ($entry.Count -ne 1) { throw "未知的 Release 编号 $id。" }
    $testState.Releases[$Uri.Host] = @($existing | Where-Object Id -ne $id)
    $testState.Deletes.Add("$($Uri.Host)/$id")
}

$previousGitee = $env:GITEE_TOKEN
$previousGitHub = $env:GH_TOKEN
try {
    $env:GITEE_TOKEN = $env:GH_TOKEN = 'test-release-token'
    $null = & $publisher -PruneOldReleases
    $expected = 'gitee.com/105,gitee.com/103,api.github.com/204'
    if (($testState.Deletes -join ',') -cne $expected) { throw '清理范围或版本排序不正确。' }

    $null = & $publisher -PruneOldReleases
    if (($testState.Deletes -join ',') -cne $expected) { throw '再次清理时删除了应保留的 Release。' }
}
finally {
    $env:GITEE_TOKEN = $previousGitee
    $env:GH_TOKEN = $previousGitHub
}

'保留三个正式版本回归通过，覆盖版本号排序、分页、草稿和预发行版、其他标签及重复执行。'
