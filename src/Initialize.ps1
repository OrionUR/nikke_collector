param([switch]$RequireAdministrator)

if ($PSVersionTable.PSEdition -ne 'Desktop') {
    throw '请使用 Windows PowerShell 5.1（powershell.exe）。'
}
if ($RequireAdministrator) {
    if (-not ('NikkeCollector.StartupPermissions' -as [type])) {
        Add-Type -Path (Join-Path $PSScriptRoot 'StartupPermissions.cs')
    }
    [NikkeCollector.StartupPermissions]::RequireAdministrator()
}
if (-not ('NikkeCollector.Desktop' -as [type])) {
    Add-Type -AssemblyName System.Drawing
    $sources = @('Desktop.cs', 'Raster.cs', 'Glyphs.cs', 'LevelVision.cs', 'CatalogEntry.cs', 'ResourceVision.cs', 'DataCode.cs', 'CapturePause.cs') | ForEach-Object { Join-Path $PSScriptRoot $_ }
    Add-Type -Path $sources -ReferencedAssemblies 'System.dll', 'System.Drawing.dll', 'System.Windows.Forms.dll'
}
. (Join-Path $PSScriptRoot 'Ocr.ps1')
. (Join-Path $PSScriptRoot 'DigitRecognition.ps1')
. (Join-Path $PSScriptRoot 'CollectionBadge.ps1')
. (Join-Path $PSScriptRoot 'Catalog.ps1')
Initialize-NikkeOcr
