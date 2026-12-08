# nikke_collector

胜利女神国服数据采集器。

## 安装与升级

从 [Gitee Release](https://gitee.com/orionids/nikke_collector/releases/latest) 下载 Windows x64 ZIP，解压后以管理员身份运行 `NikkeCollector.exe`。v0.3.1 及更早版本请手动安装一次 v0.3.2 或更新版本，之后可在采集器内检查更新。

## Windows 打包与发布

在仓库根目录使用 Windows PowerShell 5.1。发布标签和 `catalog-data` 分支应已推送到 Gitee，当前检出应与发布标签一致。发布脚本从 Windows Git 凭据管理器或 `GITEE_TOKEN` 环境变量读取有权限的 Gitee 私人令牌。

```powershell
$tag = git describe --tags --exact-match --match 'collector-v*'
git fetch origin catalog-data
$revision = git rev-parse origin/catalog-data
$work = Join-Path $PWD.Path "reports\temp\catalog-$([Guid]::NewGuid().ToString('N'))"
$output = Join-Path $PWD.Path 'reports\test\frames\release'
New-Item -ItemType Directory -Path $work | Out-Null
git archive --format=zip "--output=$work\catalog.zip" $revision catalog
Expand-Archive -LiteralPath "$work\catalog.zip" -DestinationPath $work
.\Build-NikkeCollectorRelease.ps1 -Tag $tag -CatalogDirectory "$work\catalog" -CatalogRevision $revision -OutputDirectory $output
.\Publish-NikkeCollectorRelease.ps1 -ArchivePath "$output\NikkeCollector-$($tag.Substring('collector-'.Length))-win-x64.zip"
```

发布脚本先上传 ZIP 和 SHA-256 文件，并匿名下载核对后再发布为正式版本。上传中断时，可用原来的 ZIP 重新运行发布脚本。
