# nikke_collector

胜利女神国服数据采集器。

## 安装与升级

下载 Windows x64 ZIP，解压后双击 `NikkeCollector.exe`，按 Windows 提示授予管理员权限。[Gitee 发布页](https://gitee.com/orionids/nikke_collector/releases/latest) · [GitHub 发布页](https://github.com/OrionUR/nikke_collector/releases/latest)

v0.5.5 起，启动或点击「检查更新」时发现可用的新版，采集器会自动下载、安装并重启。升级期间请等待进度弹窗关闭。更新失败时可重试或退出。仅在检查失败、尚未确认有新版时，可以继续使用当前版本。

v0.3.2 至 v0.5.4 请在采集器内点击更新按钮完成本次升级。v0.3.1 及更早版本请手动安装。v0.3.8 起优先使用 Gitee 检查和下载更新，失败时尝试 GitHub。

## Windows 打包与发布

v0.5.10 起，采集器只随包提供最新角色字典。v0.5.10 的所有角色码使用字典 v3，robot 侧应同步加载该版本。独立资源码继续使用资源字典 v1。详见 [v0.5.10 数据码对接说明](reports/NIKKE-v0.5.10-数据码对接.md)。

在仓库根目录使用 Windows PowerShell 5.1。当前检出应与本地发布标签一致，人物资料取自 Gitee 的 `catalog-data` 分支。Git 推送使用本机 Git 凭据。发布 API 读取 Windows Git 凭据管理器，或使用 Gitee 的 `GITEE_TOKEN` 和 GitHub 的 `GH_TOKEN` 或 `GITHUB_TOKEN`。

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

发布脚本推送同一提交和标签到 Gitee 与 GitHub。每个平台都先上传同一份 ZIP 和 SHA-256 文件，再匿名下载校验并转为正式版。随后按版本号保留最新 3 个正式 Release，清理更早版本的 Release 及其附件。某个平台中断时，可用原来的 ZIP 重新运行发布脚本。
