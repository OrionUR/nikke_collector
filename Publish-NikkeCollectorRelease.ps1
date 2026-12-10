[CmdletBinding(DefaultParameterSetName='Publish')]
param(
    [Parameter(Mandatory,ParameterSetName='Publish')][string]$ArchivePath,
    [Parameter(Mandatory,ParameterSetName='Retention')][switch]$PruneOldReleases
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'src\CollectorUpdates.ps1')
Add-Type -AssemblyName System.Net.Http

function Get-NikkePublishToken {
    param($Source)
    if ($Source.Name -ceq 'Gitee') { $token = $env:GITEE_TOKEN }
    else { $token = if ($env:GH_TOKEN) { $env:GH_TOKEN } else { $env:GITHUB_TOKEN } }
    if ($token) { return $token }

    $previousPrompt = $env:GIT_TERMINAL_PROMPT
    try {
        $env:GIT_TERMINAL_PROMPT = '0'
        $hostName = ([Uri]$Source.Web).Host
        $account = $Source.Repository.Split('/')[0]
        $context = @('protocol=https',"host=$hostName","username=$account","path=$($Source.Repository).git",'','') -join [Environment]::NewLine
        $line = & {
            $ErrorActionPreference = 'Continue'
            $context | git -c credential.interactive=false credential fill 2>$null |
                Where-Object { $_ -clike 'password=*' } | Select-Object -First 1
        }
        if ($line) { return $line.Substring('password='.Length) }
    }
    finally { $env:GIT_TERMINAL_PROMPT = $previousPrompt }
    throw "缺少 $($Source.Name) 的发布凭据。"
}

function Sync-NikkeReleaseRefs {
    param($Source,[string]$Commit,[string]$TagRef)
    $remote = "$($Source.Web).git"
    git -C $PSScriptRoot -c http.sslBackend=openssl push --atomic $remote "${Commit}:refs/heads/main" "${TagRef}:$TagRef" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw '提交和版本标签推送失败。' }
    $refs = @(git -C $PSScriptRoot -c http.sslBackend=openssl ls-remote $remote refs/heads/main $TagRef "$TagRef^{}")
    $head = $Commit + [char]9 + 'refs/heads/main'
    $tag = $Commit + [char]9 + $TagRef
    if ($LASTEXITCODE -ne 0 -or $head -cnotin $refs -or ($tag -cnotin $refs -and "$tag^{}" -cnotin $refs)) {
        throw '远端 main 和版本标签尚未指向本地发布提交。'
    }
}

function Read-NikkePublishedRelease {
    param([string]$Uri,[hashtable]$Headers)
    $response = Invoke-WebRequest -UseBasicParsing -UserAgent 'NikkeCollector' -Headers $Headers -TimeoutSec 20 -Uri $Uri
    $json = [Text.Encoding]::UTF8.GetString($response.RawContentStream.ToArray())
    if ($json.Trim() -cne 'null') { ConvertFrom-Json -InputObject $json }
}

function New-NikkeReleaseHeaders {
    param($Source)
    $headers = @{ Accept = 'application/json'; 'Cache-Control' = 'no-cache' }
    if ($Source.Name -ceq 'GitHub') {
        $headers.Accept = 'application/vnd.github+json'
        $headers['X-GitHub-Api-Version'] = '2026-03-10'
    }
    return $headers
}

function Read-NikkeFormalReleases {
    param($Source,[hashtable]$Headers)
    $tagPattern = '^' + [regex]::Escape($script:NikkeReleasePrefix) + '(?<version>\d+\.\d+\.\d+)$'
    $formal = @(for ($page = 1; ; $page++) {
        $batch = Read-NikkePublishedRelease "$($Source.Api)/releases?per_page=100&page=$page" $Headers
        foreach ($release in $batch) {
            if ($release.draft -or $release.prerelease -or $release.tag_name -cnotmatch $tagPattern) { continue }
            $version = $null
            if (-not [version]::TryParse($Matches.version,[ref]$version)) { throw "正式版 $($release.tag_name) 的版本号无效。" }
            [pscustomobject]@{ Id = [long]$release.id; Tag = $release.tag_name; Version = $version }
        }
        if (@($batch).Count -lt 100) { break }
    })
    $distinctIds = @($formal | Where-Object Id -gt 0 | Select-Object -ExpandProperty Id -Unique)
    $distinctVersions = @($formal | Select-Object -ExpandProperty Version -Unique)
    if ($distinctIds.Count -ne $formal.Count -or $distinctVersions.Count -ne $formal.Count) {
        throw '正式发布列表包含重复版本或无效的 Release 编号。'
    }
    $formal | Sort-Object Version -Descending
}

function Remove-NikkeOldReleases {
    param($Source,[string]$PublishedTag)
    $headers = New-NikkeReleaseHeaders $Source
    $headers.Authorization = "Bearer $(Get-NikkePublishToken $Source)"
    $formal = @(Read-NikkeFormalReleases $Source $headers)
    if ($PublishedTag -and $PublishedTag -cnotin $formal.Tag) {
        throw "正式发布列表尚未包含 $PublishedTag，无法执行旧版清理。"
    }

    $keep = @($formal | Select-Object -First 3)
    $old = @($formal | Select-Object -Skip 3 | Sort-Object Version)
    if ($old.Count) {
        foreach ($release in $old) {
            $uri = "$($Source.Api)/releases/$($release.Id)"
            try {
                $null = Invoke-RestMethod -UseBasicParsing -UserAgent 'NikkeCollector' -Method Delete -Headers $headers -TimeoutSec 20 -Uri $uri
            }
            catch { throw "删除 $($release.Tag) 失败。$($_.Exception.GetBaseException().Message)" }
            "$($Source.Name) 已移除 $($release.Tag) 的 Release。"
        }
        $remaining = @(Read-NikkeFormalReleases $Source $headers)
        $keptIds = @($keep | Where-Object { $_.Id -cin $remaining.Id })
        if ($remaining.Count -ne $keep.Count -or $keptIds.Count -ne $keep.Count) {
            throw '清理后的正式版列表与计划保留的版本不一致。'
        }
    }
    "$($Source.Name) 正式版保留 $($keep.Tag -join '、')，此次清理 $($old.Count) 个。"
}

function Send-NikkeReleaseAsset {
    param($Source,[long]$ReleaseId,$File,[Net.Http.HttpClient]$Client)
    $content = [Net.Http.StreamContent]::new([IO.File]::OpenRead($File.FullName))
    $form = $null
    try {
        if ($Source.Name -ceq 'Gitee') {
            $form = [Net.Http.MultipartFormDataContent]::new()
            $form.Add($content, 'file', $File.Name)
            $upload = $form
            $uri = "$($Source.Api)/releases/$ReleaseId/attach_files"
        }
        else {
            $content.Headers.ContentType = [Net.Http.Headers.MediaTypeHeaderValue]::new('application/octet-stream')
            $upload = $content
            $assetName = [Uri]::EscapeDataString($File.Name)
            $uri = "https://uploads.github.com/repos/$($Source.Repository)/releases/$ReleaseId/assets?name=$assetName"
        }
        $response = $Client.PostAsync($uri, $upload).GetAwaiter().GetResult()
        try {
            if (-not $response.IsSuccessStatusCode) {
                throw "上传 $($File.Name) 失败，HTTP $([int]$response.StatusCode)。"
            }
        }
        finally { $response.Dispose() }
    }
    finally {
        if ($form) { $form.Dispose() }
        $content.Dispose()
    }
}

function Publish-NikkeReleaseToSource {
    param($Source,$Archive,$Checksum,[string]$Hash,[string]$Tag,[string]$Title)
    $token = Get-NikkePublishToken $Source
    $publicHeaders = New-NikkeReleaseHeaders $Source
    $headers = $publicHeaders.Clone()
    $headers.Authorization = "Bearer $token"
    $lookup = "$($Source.Api)/releases/tags/$Tag"
    $release = $null
    try { $release = Read-NikkePublishedRelease $lookup $headers }
    catch { if ([int]$_.Exception.Response.StatusCode -ne 404) { throw } }

    if (-not $release) {
        $fields = @{
            tag_name = $Tag; target_commitish = 'main'; name = $Title; prerelease = $true
            body = '下载 Windows x64 ZIP，解压后以管理员身份运行 NikkeCollector.exe。'
        }
        $body = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $fields -Compress))
        $release = Invoke-RestMethod -UseBasicParsing -UserAgent 'NikkeCollector' -Method Post -Headers $headers `
            -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 20 -Uri "$($Source.Api)/releases"
    }
    if ($release.tag_name -cne $Tag -or [long]$release.id -le 0 -or $release.draft) {
        throw "发行版 $Tag 的标签、编号或公开状态不符。"
    }

    $client = [Net.Http.HttpClient]::new()
    $client.DefaultRequestHeaders.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer',$token)
    $client.DefaultRequestHeaders.UserAgent.ParseAdd('NikkeCollector')
    if ($Source.Name -ceq 'GitHub') {
        $client.DefaultRequestHeaders.Add('X-GitHub-Api-Version',$publicHeaders['X-GitHub-Api-Version'])
    }
    $client.Timeout = [TimeSpan]::FromMinutes(10)
    try {
        foreach ($file in $Archive,$Checksum) {
            $attached = @($release.assets | Where-Object name -CEQ $file.Name)
            if ($attached.Count -gt 1) { throw "发行版包含重名附件 $($file.Name)。" }
            if ($attached.Count -eq 1) { continue }
            if (-not $release.prerelease) { throw "正式发行版缺少 $($file.Name)。" }
            Send-NikkeReleaseAsset $Source $release.id $file $client
        }
    }
    finally { $client.Dispose() }

    $release = Read-NikkePublishedRelease $lookup $publicHeaders
    $candidate = ConvertTo-NikkeCollectorRelease $Source $release
    if (-not $candidate -or $release.tag_name -cne $Tag -or $release.draft) {
        throw '公开发行版尚未返回两个有效附件。'
    }
    $verifyDirectory = Join-Path $Archive.DirectoryName ("verify-$([Guid]::NewGuid().ToString('N'))")
    try {
        $download = Save-NikkeCollectorRelease $candidate $verifyDirectory ([Threading.CancellationToken]::None)
        if ((Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash -ine $Hash) {
            throw '公开附件的 SHA-256 与本地程序包不同。'
        }
    }
    finally {
        foreach ($name in $Archive.Name,$Checksum.Name,"$($Archive.Name).part") {
            $path = Join-Path $verifyDirectory $name
            if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
        }
        if ([IO.Directory]::Exists($verifyDirectory)) { [IO.Directory]::Delete($verifyDirectory,$false) }
    }
    if ($release.prerelease) {
        $fields = @{
            tag_name = $Tag; target_commitish = $release.target_commitish
            name = $Title; body = $release.body; prerelease = $false
        }
        $body = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $fields -Compress))
        $null = Invoke-RestMethod -UseBasicParsing -UserAgent 'NikkeCollector' -Method Patch -Headers $headers `
            -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 20 -Uri "$($Source.Api)/releases/$($release.id)"
    }
    $publicLookup = $lookup
    for ($attempt = 1; $attempt -le 4; $attempt++) {
        $publicRelease = Read-NikkePublishedRelease $publicLookup $publicHeaders
        if ($publicRelease.tag_name -ceq $Tag -and -not $publicRelease.prerelease -and -not $publicRelease.draft -and
            $publicRelease.name -ceq $Title -and $publicRelease.body -ceq $release.body -and
            (ConvertTo-NikkeCollectorRelease $Source $publicRelease)) {
            return "$($Source.Web)/releases/tag/$Tag"
        }
        if ($attempt -lt 4) {
            Start-Sleep -Seconds 2
            $publicLookup = "$($lookup)?verify=$([Guid]::NewGuid().ToString('N'))"
        }
    }
    throw '正式发行版的公开附件验证失败。'
}

$failures = [Collections.Generic.List[string]]::new()
$tag = $null
$ready = $script:NikkeReleaseSources.Values
if (-not $PruneOldReleases) {
    $archive = Get-Item -LiteralPath $ArchivePath
    if ($archive.PSIsContainer -or $archive.Name -cnotmatch '^NikkeCollector-v(?<version>\d+\.\d+\.\d+)-win-x64\.zip$') {
        throw '请选择 Build-NikkeCollectorRelease.ps1 生成的 Windows x64 ZIP。'
    }
    $version = [version]$Matches.version
    $tag = "$script:NikkeReleasePrefix$version"
    $title = "NIKKE 采集器 v$version"
    $checksum = Get-Item -LiteralPath "$($archive.FullName).sha256"
    $hash = (Get-FileHash -LiteralPath $archive.FullName -Algorithm SHA256).Hash
    $checksumText = [IO.File]::ReadAllText($checksum.FullName).Trim()
    if ($checksumText -cnotmatch '^(?<hash>[a-f0-9A-F]{64})\s+\*?(?<file>[^\r\n]+)$' -or
        $Matches.file -cne $archive.Name -or $Matches.hash -ine $hash) {
        throw '程序包与本地 SHA-256 文件不匹配。'
    }

    $tagRef = "refs/tags/$tag"
    $commit = git -C $PSScriptRoot rev-parse --verify ($tagRef + '^{commit}')
    if ($LASTEXITCODE -ne 0) { throw "找不到本地发布标签 $tag。" }
    $head = git -C $PSScriptRoot rev-parse --verify HEAD
    if ($LASTEXITCODE -ne 0 -or $head -cne $commit) { throw "当前检出需与 $tag 指向同一个提交。" }

    $ready = [Collections.Generic.List[object]]::new()
    foreach ($source in $script:NikkeReleaseSources.Values) {
        try {
            Sync-NikkeReleaseRefs $source $commit $tagRef
            $ready.Add($source)
        }
        catch { $failures.Add("$($source.Name) $($_.Exception.GetBaseException().Message)") }
    }
}
foreach ($source in $ready) {
    try {
        if ($tag) { Publish-NikkeReleaseToSource $source $archive $checksum $hash $tag $title }
        Remove-NikkeOldReleases $source -PublishedTag $tag
    }
    catch { $failures.Add("$($source.Name) $($_.Exception.GetBaseException().Message)") }
}
if ($failures.Count) { throw ($failures -join [Environment]::NewLine) }
