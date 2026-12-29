# Only the title and three rate labels from the requested observation are replayed.
function Get-OutpostDiagnosticFrame([string]$Path, [int]$FrameId) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($Path)
    try {
        $entries = @{}
        foreach ($entry in $zip.Entries) { $entries[$entry.FullName.Replace('\','/')] = $entry }
        $reader = [IO.StreamReader]::new($entries['resources/observations.jsonl'].Open())
        try {
            $row = $null
            while ($null -ne ($line = $reader.ReadLine())) {
                $observation = $line | ConvertFrom-Json
                if ($observation.frameId -eq $FrameId -and $observation.field -ceq '防御等级与产出复核') {
                    $row = $observation
                    break
                }
            }
        } finally { $reader.Dispose() }
        if ($row.images.Count -ne 4) { throw "缺少第 $FrameId 帧原始等级或产出截图。" }
        $image = [Drawing.Bitmap]::new(2560,1440)
        $graphics = [Drawing.Graphics]::FromImage($image)
        try {
            foreach ($ref in $row.images) {
                $stream = $entries[$ref.file].Open()
                try {
                    $crop = [Drawing.Bitmap]::new($stream)
                    try {
                        if ($crop.Width -ne $ref.area[2] -or $crop.Height -ne $ref.area[3]) { throw '诊断截图尺寸不符。' }
                        $area = [Drawing.Rectangle]::new($ref.area[0],$ref.area[1],$crop.Width,$crop.Height)
                        $graphics.DrawImage($crop,$area,0,0,$crop.Width,$crop.Height,[Drawing.GraphicsUnit]::Pixel)
                    } finally { $crop.Dispose() }
                } finally { $stream.Dispose() }
            }
        } catch { $image.Dispose(); throw }
        finally { $graphics.Dispose() }
        return $image
    } finally { $zip.Dispose() }
}
