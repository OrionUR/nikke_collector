$script:NikkeReleaseSources = [ordered]@{
    Gitee = [pscustomobject]@{
        Name = 'Gitee'; Repository = 'orionids/nikke_collector'
        Api = 'https://gitee.com/api/v5/repos/orionids/nikke_collector'
        Web = 'https://gitee.com/orionids/nikke_collector'
    }
    GitHub = [pscustomobject]@{
        Name = 'GitHub'; Repository = 'OrionUR/nikke_collector'
        Api = 'https://api.github.com/repos/OrionUR/nikke_collector'
        Web = 'https://github.com/OrionUR/nikke_collector'
    }
}
$script:NikkeReleasePrefix = 'collector-v'
$script:NikkeInstallEntries = @('NikkeCollector.exe', 'NikkeCollector.ps1', 'Collect-Nikke.ps1', 'CHANGELOG.md', 'src')

function Read-NikkeReleaseApi {
    param($Source,[string]$Path,[string]$Description,[Threading.CancellationToken]$Cancellation)
    $Cancellation.ThrowIfCancellationRequested()
    $uri = "$($Source.Api)/$Path"
    try {
        Invoke-RestMethod -UseBasicParsing -UserAgent 'NikkeCollector' -Headers @{ Accept = 'application/json' } `
            -TimeoutSec 15 -Uri $uri -ErrorAction Stop
    }
    catch { throw "读取$($Description)失败（$uri）。$($_.Exception.GetBaseException().Message)" }
}

function ConvertTo-NikkeCollectorRelease {
    param($Source,$Release)
    $version = $null
    if ($Release.tag_name -cnotmatch '^collector-v(?<version>\d+\.\d+\.\d+)$' -or
        -not [version]::TryParse($Matches.version,[ref]$version)) { return }
    $name = "NikkeCollector-v$version-win-x64.zip"
    $archiveUrl = "$($Source.Web)/releases/download/$($Release.tag_name)/$name"
    $checksumUrl = "$archiveUrl.sha256"
    $archive = @($Release.assets | Where-Object { $_.name -ceq $name -and $_.browser_download_url -ceq $archiveUrl })
    $checksum = @($Release.assets | Where-Object { $_.name -ceq "$name.sha256" -and $_.browser_download_url -ceq $checksumUrl })
    if ($archive.Count -eq 1 -and $checksum.Count -eq 1) {
        return [pscustomobject]@{
            Source = $Source.Name
            Version = $version
            ArchiveName = $name
            ArchiveUrl = $archiveUrl
            ArchiveSize = [long]$archive[0].size
            ChecksumUrl = $checksumUrl
        }
    }
}

function Find-NikkeSourceRelease {
    param($Source,[version]$CurrentVersion,[Threading.CancellationToken]$Cancellation)
    $best = $null
    $incomplete = $false
    for ($page = 1; ; $page++) {
        $releases = Read-NikkeReleaseApi $Source "releases?per_page=100&page=$page" '发布列表' $Cancellation
        foreach ($release in $releases) {
            if ($release.prerelease -or $release.draft) { continue }
            $version = $null
            if ($release.tag_name -cnotmatch '^collector-v(?<version>\d+\.\d+\.\d+)$' -or
                -not [version]::TryParse($Matches.version,[ref]$version) -or $version -le $CurrentVersion) { continue }
            $candidate = ConvertTo-NikkeCollectorRelease $Source $release
            if (-not $candidate) { $incomplete = $true; continue }
            if (-not $best -or $candidate.Version -gt $best.Version) {
                $best = $candidate
            }
        }
        if (@($releases).Count -lt 100) { break }
    }
    if (-not $best -and $incomplete) { throw '新版缺少可用的 Windows x64 更新包或 SHA-256 文件。' }
    return $best
}

function Invoke-NikkeReleaseSources {
    param([Threading.CancellationToken]$Cancellation,[scriptblock]$OnProgress,[scriptblock]$Operation)
    $issues = [Collections.Generic.List[string]]::new()
    foreach ($source in $script:NikkeReleaseSources.Values) {
        $Cancellation.ThrowIfCancellationRequested()
        if ($issues.Count -and $OnProgress) { [void](& $OnProgress 'Gitee 未能完成，正在尝试 GitHub。') }
        try { return (& $Operation $source) }
        catch {
            $Cancellation.ThrowIfCancellationRequested()
            $issues.Add("$($source.Name) $($_.Exception.GetBaseException().Message)")
        }
    }
    throw ($issues -join [Environment]::NewLine)
}

function Find-NikkeCollectorRelease {
    param([version]$CurrentVersion,[Threading.CancellationToken]$Cancellation,[scriptblock]$OnProgress)
    Invoke-NikkeReleaseSources $Cancellation $OnProgress {
        param($source)
        Find-NikkeSourceRelease $source $CurrentVersion $Cancellation
    }
}

function New-NikkeDownloadStatus {
    param([long]$Received, [long]$Total)
    $ratio = if ($Total -gt 0) { [Math]::Min(1.0, $Received / $Total) } else { 0.0 }
    $filled = [int][Math]::Floor($ratio * 20)
    [pscustomobject]@{
        IsDownload = $true
        Received = $Received
        Total = $Total
        Filled = '=' * $filled
        Remaining = '=' * (20 - $filled)
        Amount = if ($Total -gt 0) {
            ' {0}%（{1:F1} / {2:F1} MB）' -f [Math]::Floor($ratio * 100), ($Received / 1MB), ($Total / 1MB)
        } else { ' 已下载 {0:F1} MB' -f ($Received / 1MB) }
    }
}

function New-NikkeUpdatePanel {
    param([string]$SourceDirectory, [version]$From, [version]$To)
    $path = Join-Path $SourceDirectory 'NikkeUpdateProgress.xaml'
    $context = [Windows.Markup.ParserContext]::new()
    $context.BaseUri = [Uri]::new([IO.Path]::GetFullPath($path))
    $stream = [IO.File]::OpenRead($path)
    try { $view = [Windows.Markup.XamlReader]::Load($stream, $context) }
    finally { $stream.Dispose() }
    $panel = @{ View = $view }
    foreach ($name in 'UpdateTitle','Versions','Phase','Amount','Percent','Transfer','Waiting','Failure','Reason','Retry','Quit') {
        $panel[$name] = $view.FindName($name)
    }
    $panel.Versions.Text = "v$From   →   v$To"
    return $panel
}

function Set-NikkeUpdateProgress {
    param($Panel, [string]$Phase, $Download, [int]$Completed = 0, [int]$Total = 0)
    $Panel.UpdateTitle.Text = '正在更新采集器'
    $Panel.Failure.Visibility = 'Collapsed'
    $Panel.Waiting.Visibility = 'Visible'
    $Panel.Transfer.Visibility = 'Visible'
    $Panel.Phase.Text = $Phase
    $Panel.Amount.Text = ''
    $Panel.Percent.Text = ''
    if ($Download) {
        $Panel.Amount.Text = if ($Download.Total -gt 0) {
            '{0:F1} MB / {1:F1} MB' -f ($Download.Received / 1MB), ($Download.Total / 1MB)
        } else { '{0:F1} MB' -f ($Download.Received / 1MB) }
        if ($Download.Total -gt 0) {
            $Total = 100
            $Completed = [Math]::Floor(100.0 * $Download.Received / $Download.Total)
        }
    }
    $Panel.Transfer.IsIndeterminate = $Total -le 0
    if ($Total -gt 0) {
        $percent = [Math]::Min(100.0, [Math]::Floor(100.0 * $Completed / $Total))
        $Panel.Transfer.Value = $percent
        $Panel.Percent.Text = "$percent%"
    }
}

function Set-NikkeUpdateFailure {
    param($Panel, [string]$Reason, [switch]$DisableRetry)
    $Panel.UpdateTitle.Text = '更新失败'
    $Panel.Phase.Text = '需要完成更新才能继续使用'
    $Panel.Amount.Text = $Panel.Percent.Text = ''
    $Panel.Transfer.IsIndeterminate = $false
    $Panel.Transfer.Visibility = $Panel.Waiting.Visibility = 'Collapsed'
    $Panel.Failure.Visibility = 'Visible'
    $Panel.Reason.Text = $Reason
    $Panel.Retry.Visibility = if ($DisableRetry) { 'Collapsed' } else { 'Visible' }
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
        catch { throw "下载校验文件失败（$($Release.ChecksumUrl)）。$($_.Exception.GetBaseException().Message)" }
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
            throw "下载更新包失败（$($Release.ArchiveUrl)）。$($_.Exception.GetBaseException().Message)"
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

function Expand-NikkeReleaseArchive {
    param($Release,[string]$Stage,[string]$Target,[Threading.CancellationToken]$Cancellation,[scriptblock]$OnProgress)
    $archivePath = Save-NikkeCollectorRelease $Release $Stage $Cancellation $OnProgress
    if ($OnProgress) { [void](& $OnProgress '校验通过，正在解压更新包') }
    $payload = Join-Path $Stage 'package'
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
    if (-not (Test-Path -LiteralPath (Join-Path $payload 'src\InstallCollectorUpdate.ps1') -PathType Leaf)) {
        throw '更新包缺少安装入口。'
    }
    if ($OnProgress) { [void](& $OnProgress '更新包检查完成，准备安装') }
    return [pscustomobject]@{ Stage = $Stage; Payload = $payload; Target = $Target }
}

# Snapshot only this installer's stage after the move. Unknown files (including
# user files inside an old src), links and inconsistent backups veto cleanup.
function Get-NikkeInstalledStage {
    param([string]$Stage, [string]$Target, [version]$Version, [string[]]$Moved)
    $root = [IO.Path]::GetFullPath($Stage)
    $program = [IO.Path]::GetFullPath($Target)
    if ($root -ieq $program -or [IO.Path]::GetDirectoryName($root) -ine [IO.Path]::GetDirectoryName($program) -or
        [IO.Path]::GetFileName($root) -cnotmatch '^\.nikke-update-[a-f0-9]{32}$' -or
        [Diagnostics.FileVersionInfo]::GetVersionInfo((Join-Path $program 'NikkeCollector.exe')).ProductVersion -cne "$Version") { return }

    $zip = "NikkeCollector-v$Version-win-x64.zip"
    $allowed = @('backup','package','installer','installer\src','installer\src\CollectorUpdates.ps1',
        'installer\src\InstallCollectorUpdate.ps1',$zip,"$zip.sha256")
    $pending = [Collections.Generic.Queue[string]]::new()
    $pending.Enqueue($root)
    $manifest = [ordered]@{}
    while ($pending.Count) {
        $path = $pending.Dequeue()
        $attributes = [IO.File]::GetAttributes($path)
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) { return }
        $directory = [bool]($attributes -band [IO.FileAttributes]::Directory)
        if ($path -cne $root) {
            $relative = $path.Substring($root.Length+1)
            if ($relative.StartsWith('backup\', [StringComparison]::Ordinal)) {
                $old = $relative.Substring(7)
                $entry = $old.Split('\')[0]
                if ($entry -cnotin $Moved -or $entry -cnotin $script:NikkeInstallEntries) { return }
                $current = Join-Path $program $old
                if ($directory -ne [IO.Directory]::Exists($current)) { return }
                if (-not $directory -and -not [IO.File]::Exists($current)) {
                    # New packages omit retired role dictionaries. Only remove exact original files.
                    if ($old -cnotmatch '^src\\data-code\\dictionary-v[1-9][0-9]*\.json$') { return }
                    $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash
                    $checksums = Join-Path $program 'src\retired-dictionaries.sha256'
                    if (-not [IO.File]::Exists($checksums) -or
                        [IO.File]::ReadAllLines($checksums) -cnotcontains "$hash  $([IO.Path]::GetFileName($old))") { return }
                    $manifest[$path] = $hash
                    continue
                }
            }
            elseif ($relative -cnotin $allowed -or
                $directory -ne ($relative -cin 'backup','package','installer','installer\src')) { return }
        }
        if ($directory) {
            $manifest[$path] = 'directory'
            foreach ($child in [IO.Directory]::EnumerateFileSystemEntries($path)) { $pending.Enqueue($child) }
        }
        else { $manifest[$path] = (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash }
    }
    foreach ($name in $allowed) {
        if (-not $manifest.Contains((Join-Path $root $name))) { return }
    }
    $line = [IO.File]::ReadAllText((Join-Path $root "$zip.sha256")).Trim()
    if ($line -notmatch '^([a-f0-9]{64})\s+\*?(.+)$' -or $Matches[2] -cne $zip -or
        $Matches[1] -ine $manifest[(Join-Path $root $zip)]) { return }
    return $manifest
}

function Remove-NikkeInstalledStage {
    param($Plan, [bool]$Started)
    if (-not $Started -or -not $Plan.Files) { return }
    $check = Get-NikkeInstalledStage $Plan.Stage $Plan.Target $Plan.Version $Plan.Moved
    if (-not $check -or $check.Count -ne $Plan.Files.Count) { return }
    foreach ($path in $check.Keys) {
        if ($check[$path] -cne $Plan.Files[$path]) { return }
    }
    # Children before parents. Never recurse or enumerate sibling stages.
    $paths = [string[]]@($check.Keys)
    [Array]::Reverse($paths)
    foreach ($path in $paths) {
        if ($check[$path] -ceq 'directory') { [IO.Directory]::Delete($path,$false) }
        else { [IO.File]::Delete($path) }
    }
}

function New-NikkeUpdateStage {
    param($Release,[string]$ProgramDirectory,[Threading.CancellationToken]$Cancellation,[scriptblock]$OnProgress)
    $target = if (Test-Path -LiteralPath (Join-Path $ProgramDirectory '.git')) {
        Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'NikkeCollector\Program'
    } else { $ProgramDirectory }
    $target = [IO.Path]::GetFullPath($target)
    $parent = Split-Path -Parent $target
    $tag = "$script:NikkeReleasePrefix$($Release.Version)"
    Invoke-NikkeReleaseSources $Cancellation $OnProgress {
        param($source)
        $candidate = $Release
        if ($source.Name -cne $Release.Source) {
            $mirror = Read-NikkeReleaseApi $source "releases/tags/$tag" '指定版本' $Cancellation
            $candidate = ConvertTo-NikkeCollectorRelease $source $mirror
            if ($mirror.draft -or $mirror.prerelease -or -not $candidate -or $candidate.Version -ne $Release.Version) {
                throw "没有可用的正式版 $tag。"
            }
        }
        $stage = Join-Path $parent ('.nikke-update-' + [Guid]::NewGuid().ToString('N'))
        try { Expand-NikkeReleaseArchive $candidate $stage $target $Cancellation $OnProgress }
        catch {
            $path = (Resolve-Path -LiteralPath $stage -ErrorAction SilentlyContinue).ProviderPath
            if ($path -and (Split-Path -Parent $path) -ieq $parent -and (Split-Path -Leaf $path) -match '^\.nikke-update-[a-f0-9]{32}$') {
                Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
            }
            throw
        }
    }
}
