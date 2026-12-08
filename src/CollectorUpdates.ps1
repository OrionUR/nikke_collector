$script:NikkeReleaseRepository = 'orionids/nikke_collector'
$script:NikkeReleaseBase = "https://gitee.com/api/v5/repos/$script:NikkeReleaseRepository"
$script:NikkeReleaseDownloads = "https://gitee.com/$script:NikkeReleaseRepository/releases/download"
$script:NikkeReleasePrefix = 'collector-v'
$script:NikkeInstallEntries = @('NikkeCollector.exe', 'NikkeCollector.ps1', 'Collect-Nikke.ps1', 'CHANGELOG.md', 'src')

function Read-NikkeReleaseApi {
    param([string]$Path,[string]$Description,[Threading.CancellationToken]$Cancellation)
    $Cancellation.ThrowIfCancellationRequested()
    $uri = "$script:NikkeReleaseBase/$Path"
    try {
        Invoke-RestMethod -UseBasicParsing -Headers @{ Accept = 'application/json' } -TimeoutSec 15 -Uri $uri -ErrorAction Stop
    }
    catch { throw "读取 Gitee $($Description)失败（$uri）。$($_.Exception.GetBaseException().Message)" }
}

function ConvertTo-NikkeCollectorRelease {
    param($Release)
    if ($Release.tag_name -cnotmatch '^collector-v(?<version>\d+\.\d+\.\d+)$') { return }
    $version = [version]$Matches.version
    $name = "NikkeCollector-v$version-win-x64.zip"
    $archiveUrl = "$script:NikkeReleaseDownloads/$($Release.tag_name)/$name"
    $checksumUrl = "$archiveUrl.sha256"
    $archive = @($Release.assets | Where-Object { $_.name -ceq $name -and $_.browser_download_url -ceq $archiveUrl })
    $checksum = @($Release.assets | Where-Object { $_.name -ceq "$name.sha256" -and $_.browser_download_url -ceq $checksumUrl })
    if ($archive.Count -eq 1 -and $checksum.Count -eq 1) {
        return [pscustomobject]@{
            Version = $version
            ArchiveName = $name
            ArchiveUrl = $archiveUrl
            ArchiveSize = [long]$archive[0].size
            ChecksumUrl = $checksumUrl
        }
    }
}

function Find-NikkeCollectorRelease {
    param([version]$CurrentVersion, [Threading.CancellationToken]$Cancellation)
    $best = $null
    for ($page = 1; ; $page++) {
        $releases = Read-NikkeReleaseApi "releases?per_page=100&page=$page" '发布列表' $Cancellation
        foreach ($release in $releases) {
            if ($release.prerelease) { continue }
            $candidate = ConvertTo-NikkeCollectorRelease $release
            if ($candidate -and $candidate.Version -gt $CurrentVersion -and
                (-not $best -or $candidate.Version -gt $best.Version)) {
                $best = $candidate
            }
        }
        if (@($releases).Count -lt 100) { break }
    }
    return $best
}

function Get-NikkeUpdateChanges {
    param([string]$Changelog, [version]$Current, [version]$Target)
    $sections = foreach ($match in [regex]::Matches($Changelog,
            '(?ms)^##[ \t]+v(?<version>\d+\.\d+\.\d+)(?:[ \t][^\r\n]*)?\r?\n(?<body>.*?)(?=^##[ \t]|\z)')) {
        $version = [version]$match.Groups['version'].Value
        if ($version -gt $Current -and $version -le $Target) {
            [pscustomobject]@{ Version = $version; Body = $match.Groups['body'].Value }
        }
    }
    if ($Target -notin $sections.Version) { throw "更新记录缺少 v$Target。" }
    foreach ($entry in ($sections | Sort-Object Version)) {
        $changes = [regex]::Match($entry.Body, '(?ms)^###[ \t]+变更[ \t]*\r?\n(?<changes>.*?)(?=^###[ \t]|\z)')
        $body = if ($changes.Success) { $changes.Groups['changes'].Value } else { $entry.Body -split '(?m)^###[ \t]', 2 | Select-Object -First 1 }
        foreach ($line in $body -split '\r?\n') {
            if ($line.Trim()) { $line.Replace([string][char]96, '') -replace '^(\s*)[-*][ \t]+', '$1• ' }
        }
    }
}

function Read-NikkeReleaseChanges {
    param([version]$Current, $Release, [Threading.CancellationToken]$Cancellation)
    $tag = "$script:NikkeReleasePrefix$($Release.Version)"
    $file = Read-NikkeReleaseApi "contents/CHANGELOG.md?ref=$tag" '更新记录' $Cancellation
    if ($file.encoding -cne 'base64' -or -not $file.content) { throw '无法读取发布版本的更新记录。' }
    $changelog = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($file.content))
    Get-NikkeUpdateChanges $changelog $Current $Release.Version
}

function New-NikkeDownloadStatus {
    param([long]$Received, [long]$Total)
    $ratio = if ($Total -gt 0) { [Math]::Min(1.0, $Received / $Total) } else { 0.0 }
    $filled = [int][Math]::Floor($ratio * 20)
    [pscustomobject]@{
        IsDownload = $true
        Filled = '=' * $filled
        Remaining = '=' * (20 - $filled)
        Amount = if ($Total -gt 0) {
            ' {0}%（{1:F1} / {2:F1} MB）' -f [Math]::Floor($ratio * 100), ($Received / 1MB), ($Total / 1MB)
        } else { ' 已下载 {0:F1} MB' -f ($Received / 1MB) }
    }
}

function Receive-NikkeReleaseArchive {
    param([string]$Uri, [string]$Path, [long]$ExpectedSize,
        [Threading.CancellationToken]$Cancellation, [scriptblock]$OnProgress)
    Add-Type -AssemblyName System.Net.Http
    $client = [Net.Http.HttpClient]::new()
    $timeout = [Threading.CancellationTokenSource]::CreateLinkedTokenSource([Threading.CancellationToken[]]@($Cancellation))
    $response = $stream = $file = $null
    try {
        $client.DefaultRequestHeaders.UserAgent.ParseAdd('NikkeCollector')
        $timeout.CancelAfter(90000)
        $response = $client.GetAsync($Uri, [Net.Http.HttpCompletionOption]::ResponseHeadersRead, $timeout.Token).GetAwaiter().GetResult()
        [void]$response.EnsureSuccessStatusCode()
        $stream = $response.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        $file = [IO.File]::Open($Path, [IO.FileMode]::Create, [IO.FileAccess]::Write)
        $total = if ($ExpectedSize -gt 0) { $ExpectedSize } else { [long]$response.Content.Headers.ContentLength }
        $received = 0L
        $buffer = [byte[]]::new(128KB)
        $clock = [Diagnostics.Stopwatch]::StartNew()
        if ($OnProgress) { [void](& $OnProgress (New-NikkeDownloadStatus $received $total)) }
        while ($true) {
            $timeout.CancelAfter(90000)
            $read = $stream.ReadAsync($buffer, 0, $buffer.Length, $timeout.Token)
            $read.Wait($timeout.Token)
            $count = $read.GetAwaiter().GetResult()
            if (-not $count) { break }
            $file.Write($buffer, 0, $count)
            $received += $count
            if ($OnProgress -and $clock.ElapsedMilliseconds -ge 250 -and ($total -le 0 -or $received -lt $total)) {
                [void](& $OnProgress (New-NikkeDownloadStatus $received $total))
                $clock.Restart()
            }
        }
        $Cancellation.ThrowIfCancellationRequested()
        if ($total -gt 0 -and $total -ne $received) { throw '更新包的下载大小与发布信息不一致。' }
        if ($OnProgress) { [void](& $OnProgress (New-NikkeDownloadStatus $received $received)) }
    }
    finally {
        if ($file) { $file.Dispose() }
        if ($stream) { $stream.Dispose() }
        if ($response) { $response.Dispose() }
        $client.Dispose()
        $timeout.Dispose()
    }
}

function Save-NikkeCollectorRelease {
    param($Release, [string]$Directory, [Threading.CancellationToken]$Cancellation, [scriptblock]$OnProgress)
    [void][IO.Directory]::CreateDirectory($Directory)
    $archive = Join-Path $Directory $Release.ArchiveName
    $partial = "$archive.part"
    $digest = "$archive.sha256"
    try {
        $Cancellation.ThrowIfCancellationRequested()
        try {
            Invoke-WebRequest -UseBasicParsing -TimeoutSec 20 -OutFile $digest -Uri $Release.ChecksumUrl -ErrorAction Stop
        }
        catch { throw "下载 Gitee 校验文件失败（$($Release.ChecksumUrl)）。$($_.Exception.GetBaseException().Message)" }
        $line = [IO.File]::ReadAllText($digest).Trim()
        if ($line -notmatch '^(?<hash>[a-f0-9]{64})\s+\*?(?<file>[^\r\n]+)$' -or
            $Matches.file -cne $Release.ArchiveName) { throw '更新包的 SHA-256 文件格式无效。' }
        $expected = $Matches.hash
        $Cancellation.ThrowIfCancellationRequested()
        try {
            Receive-NikkeReleaseArchive $Release.ArchiveUrl $partial $Release.ArchiveSize $Cancellation $OnProgress
        }
        catch {
            $Cancellation.ThrowIfCancellationRequested()
            throw "下载 Gitee 更新包失败（$($Release.ArchiveUrl)）。$($_.Exception.GetBaseException().Message)"
        }
        $Cancellation.ThrowIfCancellationRequested()
        if ($OnProgress) { [void](& $OnProgress '下载完成，正在校验 SHA-256') }
        if ((Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash -ine $expected) {
            throw '更新包 SHA-256 校验失败。'
        }
        [IO.File]::Move($partial, $archive)
        return $archive
    }
    finally {
        if ([IO.File]::Exists($partial)) { [IO.File]::Delete($partial) }
    }
}

function New-NikkeUpdateStage {
    param($Release, [string]$ProgramDirectory, [Threading.CancellationToken]$Cancellation, [scriptblock]$OnProgress)
    $target = if (Test-Path -LiteralPath (Join-Path $ProgramDirectory '.git')) {
        Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'NikkeCollector\Program'
    } else { $ProgramDirectory }
    $target = [IO.Path]::GetFullPath($target)
    $stage = Join-Path (Split-Path -Parent $target) ('.nikke-update-' + [Guid]::NewGuid().ToString('N'))
    $archivePath = Save-NikkeCollectorRelease $Release $stage $Cancellation $OnProgress
    if ($OnProgress) { [void](& $OnProgress '校验通过，正在解压更新包') }
    $payload = Join-Path $stage 'package'
    [void][IO.Directory]::CreateDirectory($payload)
    $prefix = $payload.TrimEnd('\') + '\'
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [IO.Compression.ZipFile]::OpenRead($archivePath)
    try {
        foreach ($entry in $archive.Entries) {
            $Cancellation.ThrowIfCancellationRequested()
            $name = $entry.FullName.Replace('\','/')
            $parts = @($name.TrimEnd('/') -split '/')
            if ($parts[0] -cnotin $script:NikkeInstallEntries -or ($parts.Count -gt 1 -and $parts[0] -cne 'src') -or
                @($parts | Where-Object { $_ -match '[:\x00-\x1f]|(^[.]{1,2}$)|[. ]$' -or -not $_ }).Count) {
                throw '更新包包含无效的路径。'
            }
            $path = [IO.Path]::GetFullPath((Join-Path $payload $name))
            if (-not $path.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) { throw '更新包路径超出了暂存目录。' }
            if ($name.EndsWith('/')) { [void][IO.Directory]::CreateDirectory($path); continue }
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
            [IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $path)
        }
    }
    finally { $archive.Dispose() }
    foreach ($entry in $script:NikkeInstallEntries) {
        if (-not (Test-Path -LiteralPath (Join-Path $payload $entry))) { throw "更新包缺少 $entry。" }
    }
    $file = Get-Item -LiteralPath (Join-Path $payload 'NikkeCollector.exe')
    if ($file.VersionInfo.ProductVersion -cne $Release.Version.ToString()) { throw '更新包的程序版本与发布标签不一致。' }
    if (-not (Test-Path -LiteralPath (Join-Path $payload 'src\roster-bundle.json') -PathType Leaf)) {
        throw '更新包缺少随程序发布的人物资料库。'
    }
    if ($OnProgress) { [void](& $OnProgress '更新包检查完成，准备安装') }
    return [pscustomobject]@{ Stage = $stage; Payload = $payload; Target = $target }
}
