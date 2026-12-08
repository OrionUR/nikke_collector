[CmdletBinding()]
param([Parameter(Mandatory)][string]$ArchivePath)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'src\CollectorUpdates.ps1')
Add-Type -AssemblyName System.Net.Http

function Read-GiteeRelease {
    param([string]$Uri,[hashtable]$Headers = @{ Accept = 'application/json' })

    $response = Invoke-WebRequest -UseBasicParsing -Headers $Headers -TimeoutSec 20 -Uri $Uri
    $json = [Text.Encoding]::UTF8.GetString($response.RawContentStream.ToArray())
    if ($json.Trim() -ceq 'null') { return }
    ConvertFrom-Json -InputObject $json
}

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
$remote = "https://gitee.com/$script:NikkeReleaseRepository.git"
$remoteTags = @(git -C $PSScriptRoot -c http.sslBackend=openssl ls-remote --tags $remote $tagRef "$tagRef^{}")
if ($LASTEXITCODE -ne 0 -or
    (($commit + [char]9 + $tagRef) -cnotin $remoteTags -and ($commit + [char]9 + "$tagRef^{}") -cnotin $remoteTags)) {
    throw "请先将指向 $commit 的 $tag 推送到 Gitee。"
}

$token = $env:GITEE_TOKEN
if (-not $token) {
    $previousPrompt = $env:GIT_TERMINAL_PROMPT
    try {
        $env:GIT_TERMINAL_PROMPT = '0'
        $account = $script:NikkeReleaseRepository.Split('/')[0]
        $context = @('protocol=https','host=gitee.com',"username=$account",'','') -join [Environment]::NewLine
        $passwordLine = & {
            $ErrorActionPreference = 'Continue'
            $context | git -c credential.interactive=false credential fill 2>$null |
                Where-Object { $_ -clike 'password=*' } | Select-Object -First 1
        }
        if ($passwordLine) { $token = $passwordLine.Substring('password='.Length) }
    }
    finally {
        $passwordLine = $null
        $env:GIT_TERMINAL_PROMPT = $previousPrompt
    }
}
if (-not $token) { throw '未找到 Gitee 私人令牌。请配置 Windows Git 凭据或 GITEE_TOKEN。' }

$headers = @{ Authorization = "Bearer $token"; Accept = 'application/json' }
$lookup = "$script:NikkeReleaseBase/releases/tags/$tag"
$release = $null
try {
    $release = Read-GiteeRelease $lookup $headers
}
catch {
    if ([int]$_.Exception.Response.StatusCode -ne 404) { throw }
}
if ($null -eq $release) {
    $notes = '下载 Windows x64 ZIP，解压后以管理员身份运行 NikkeCollector.exe。v0.3.1 及更早版本请手动安装一次，以切换到 Gitee 更新源。'
    $releaseFields = @{
        tag_name = $tag; target_commitish = 'main'; name = $title; body = $notes; prerelease = $true
    }
    $body = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $releaseFields -Compress))
    $release = Invoke-RestMethod -UseBasicParsing -Method Post -Headers $headers -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 20 -Uri "$script:NikkeReleaseBase/releases"
}
if ($release.tag_name -cne $tag -or [long]$release.id -le 0) { throw "Gitee 未返回预期的发行版 $tag。" }

$releaseApi = "$script:NikkeReleaseBase/releases/$($release.id)"
$client = [Net.Http.HttpClient]::new()
$client.DefaultRequestHeaders.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer',$token)
$client.Timeout = [TimeSpan]::FromMinutes(10)
try {
    foreach ($file in $archive,$checksum) {
        $attached = @($release.assets | Where-Object name -CEQ $file.Name)
        if ($attached.Count -gt 1) { throw "Gitee Release 包含重名附件 $($file.Name)。" }
        if ($attached.Count -eq 1) { continue }
        if (-not $release.prerelease) { throw "正式 Release 缺少 $($file.Name)，请检查该发行版。" }

        $form = [Net.Http.MultipartFormDataContent]::new()
        try {
            $content = [Net.Http.StreamContent]::new([IO.File]::OpenRead($file.FullName))
            $form.Add($content, 'file', $file.Name)
            $response = $client.PostAsync("$releaseApi/attach_files", $form).GetAwaiter().GetResult()
            try {
                if (-not $response.IsSuccessStatusCode) {
                    throw "上传 $($file.Name) 失败。Gitee 返回 HTTP $([int]$response.StatusCode)。"
                }
            }
            finally { $response.Dispose() }
        }
        finally { $form.Dispose() }
    }

    $release = Read-GiteeRelease $lookup $headers
    $candidate = ConvertTo-NikkeCollectorRelease $release
    if (-not $candidate) { throw 'Gitee 尚未返回两个有效的发行版附件。' }
    $verifyDirectory = Join-Path $archive.DirectoryName ("verify-$([Guid]::NewGuid().ToString('N'))")
    try {
        $download = Save-NikkeCollectorRelease $candidate $verifyDirectory ([Threading.CancellationToken]::None)
        if ((Get-FileHash -LiteralPath $download -Algorithm SHA256).Hash -ine $hash) {
            throw 'Gitee 附件与本地程序包不同，请检查当前 Release。'
        }
    }
    finally {
        foreach ($name in $archive.Name,"$($archive.Name).sha256","$($archive.Name).part") {
            $path = Join-Path $verifyDirectory $name
            if ([IO.File]::Exists($path)) { [IO.File]::Delete($path) }
        }
        if ([IO.Directory]::Exists($verifyDirectory)) { [IO.Directory]::Delete($verifyDirectory,$false) }
    }

    if ($release.prerelease) {
        $fields = @{
            tag_name = $tag; target_commitish = $release.target_commitish
            name = $title; body = $release.body; prerelease = $false
        }
        $body = [Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $fields -Compress))
        $null = Invoke-RestMethod -UseBasicParsing -Method Patch -Headers $headers -ContentType 'application/json; charset=utf-8' -Body $body -TimeoutSec 20 -Uri $releaseApi
    }
}
finally {
    $client.Dispose()
    $headers.Clear()
    $token = $null
}

$publicRelease = Read-GiteeRelease $lookup
if ($publicRelease.prerelease -or $publicRelease.name -cne $title -or $publicRelease.body -cne $release.body -or
    -not (ConvertTo-NikkeCollectorRelease $publicRelease)) {
    throw '公开 Release 验证失败。'
}
"https://gitee.com/$script:NikkeReleaseRepository/releases/tag/$tag"
