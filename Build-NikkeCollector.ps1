$ErrorActionPreference = 'Stop'
if ($PSVersionTable.PSEdition -ne 'Desktop') { throw '请使用 Windows PowerShell 5.1（powershell.exe）构建。' }
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$automation = [System.Management.Automation.PowerShell].Assembly.Location
$executable = Join-Path $PSScriptRoot 'NikkeCollector.exe'
$sources = @('Program.cs', 'StartupPermissions.cs') | ForEach-Object { Join-Path $PSScriptRoot "src\$_" }
& $compiler /nologo /target:winexe /platform:x64 /codepage:65001 "/reference:$automation" /reference:System.Windows.Forms.dll "/out:$executable" $sources
if ($LASTEXITCODE -ne 0) { throw "采集器构建失败（csc.exe 返回 $LASTEXITCODE）。" }
Get-Item -LiteralPath $executable
