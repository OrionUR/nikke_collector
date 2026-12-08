$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw '请使用 Windows PowerShell 5.1（powershell.exe）构建。' }
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$automation = [System.Management.Automation.PowerShell].Assembly.Location
$executable = Join-Path $PSScriptRoot 'NikkeCollector.exe'
$manifest = Join-Path $PSScriptRoot 'src\NikkeCollector.manifest'
$sources = @('Program.cs', 'StartupPermissions.cs', 'PackagedRuntime.cs') | ForEach-Object { Join-Path $PSScriptRoot "src\$_" }
$scripts = @('NikkeCollector.ps1','Collect-Nikke.ps1') + @(
    Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'src') -Filter '*.ps1' -File | Sort-Object Name |
        ForEach-Object { "src/$($_.Name)" }
)
$resources = @(foreach ($script in $scripts) {
    "/resource:$(Join-Path $PSScriptRoot $script),NikkeCollector.Script/$script"
})
& $compiler /nologo /target:winexe /platform:x64 /codepage:65001 "/reference:$automation" /reference:System.Windows.Forms.dll `
    "/win32manifest:$manifest" "/out:$executable" $sources $resources
if ($LASTEXITCODE -ne 0) { throw "采集器构建失败（csc.exe 返回 $LASTEXITCODE）。" }
Get-Item -LiteralPath $executable
