function Resize-ResourceFixture {
    param([Drawing.Bitmap]$Image, [int]$Width, [int]$Height)
    $result = [Drawing.Bitmap]::new($Width, $Height, [Drawing.Imaging.PixelFormat]::Format32bppRgb)
    $graphics = [Drawing.Graphics]::FromImage($result)
    $attributes = [Drawing.Imaging.ImageAttributes]::new()
    try {
        $graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $attributes.SetWrapMode([Drawing.Drawing2D.WrapMode]::TileFlipXY)
        $graphics.DrawImage($Image, [Drawing.Rectangle]::new(0,0,$Width,$Height), 0,0,
            $Image.Width, $Image.Height, [Drawing.GraphicsUnit]::Pixel, $attributes)
        return $result
    }
    catch {
        $result.Dispose()
        throw
    }
    finally {
        $attributes.Dispose()
        $graphics.Dispose()
    }
}

function Get-FixtureView($Image,$Width) {
    if ($Width -eq 2560) { return $Image.Clone() }
    $small = Resize-ResourceFixture $Image $Width ([int]($Width*9/16))
    try { return Resize-ResourceFixture $small 2560 1440 }
    finally { $small.Dispose() }
}

function Resize-FixturePanel([Drawing.Bitmap]$Image, $Width, $View) {
    if ($Width -eq 2560) { return $Image.Clone() }
    $w=[int]($View.Width*$Width/2560)
    $h=[int]($View.Height*$Width/2560)
    $small=[Drawing.Bitmap]::new($w,$h)
    $canvas=[Drawing.Bitmap]::new(2560,1440)
    $a=[Drawing.Graphics]::FromImage($small)
    $b=[Drawing.Graphics]::FromImage($canvas)
    try {
        foreach($g in $a,$b) {
            $g.InterpolationMode=[Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.PixelOffsetMode=[Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        }
        $a.DrawImage($Image,[Drawing.Rectangle]::new(0,0,$w,$h),$View,[Drawing.GraphicsUnit]::Pixel)
        $b.DrawImage($small,$View,0,0,$w,$h,[Drawing.GraphicsUnit]::Pixel)
        return $canvas
    } finally {$a.Dispose();$b.Dispose();$small.Dispose()}
}
