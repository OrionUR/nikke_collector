param()

$ErrorActionPreference = 'Stop'
$project = Split-Path (Split-Path $PSScriptRoot)
Add-Type -AssemblyName System.Drawing
Add-Type -Path (Join-Path $project 'src\Desktop.cs') -ReferencedAssemblies System.dll,System.Drawing.dll,System.Windows.Forms.dll
. (Join-Path $project 'src\CaptureControls.ps1')

$static = [Reflection.BindingFlags]'NonPublic,Static'
$supports = [NikkeCollector.Desktop].GetMethod('SupportsClientSize',$static)
$normalize = [NikkeCollector.Desktop].GetMethod('NormalizeFrame',$static)
$map = [NikkeCollector.WindowFrame].GetMethod('ReferencePoint',[Reflection.BindingFlags]'NonPublic,Instance')
$window = [IntPtr]1
$origin = [Drawing.Point]::new(-1790,113)

foreach ($size in @(@(2560,1440),@(1920,1080),@(2414,1358),@(2560,1600),@(1920,1200),@(3840,2400))) {
    if (-not $supports.Invoke($null,@([Drawing.Size]::new($size[0],$size[1])))) {
        throw "未接受横屏尺寸 $($size -join '×')。"
    }
}
foreach ($size in @(@(2560,1080),@(1080,1920),@(0,0))) {
    if ($supports.Invoke($null,@([Drawing.Size]::new($size[0],$size[1])))) {
        throw "接受了无效或未经适配的尺寸 $($size -join '×')。"
    }
}

$cases = @(
    @{ Name = '16:9'; Width = 2560; Height = 1440; Top = 0; Bottom = 0; Inset = 0; ContentHeight = 1440 },
    @{ Name = '2560×1600 上下黑边和右上角浮窗'; Width = 2560; Height = 1600; Top = 80; Bottom = 80; Inset = 80; ContentHeight = 1440 },
    @{ Name = '详情页边缘较暗'; Width = 2560; Height = 1600; Top = 175; Bottom = 175; Inset = 80; ContentHeight = 1440 },
    @{ Name = '2560×1600 整窗填充'; Width = 2560; Height = 1600; Top = 0; Bottom = 0; Inset = 0; ContentHeight = 1600 },
    @{ Name = '仅顶部有黑色内容'; Width = 2560; Height = 1600; Top = 80; Bottom = 0; Inset = 0; ContentHeight = 1600 },
    @{ Name = '黑色内容与居中黑边的位置不同'; Width = 2560; Height = 1600; Top = 60; Bottom = 100; Inset = 0; ContentHeight = 1600 },
    @{ Name = '深色画面上沿仍有游戏控件'; Width = 2560; Height = 1600; Top = 80; Bottom = 80; Label = $true; Inset = 0; ContentHeight = 1600 },
    @{ Name = '黑色加载帧'; Width = 2560; Height = 1600; Top = 800; Bottom = 800; Inset = 0; ContentHeight = 1600 },
    @{ Name = '1920×1200 上下黑边'; Width = 1920; Height = 1200; Top = 60; Bottom = 60; Inset = 60; ContentHeight = 1080 }
)
$padded = $null
$filled = $null
foreach ($case in $cases) {
    $client = [Drawing.Rectangle]::new($origin,[Drawing.Size]::new($case.Width,$case.Height))
    $raw = [Drawing.Bitmap]::new($case.Width,$case.Height,[Drawing.Imaging.PixelFormat]::Format32bppRgb)
    $frame = $null
    try {
        $graphics = [Drawing.Graphics]::FromImage($raw)
        try {
            $graphics.Clear([Drawing.Color]::FromArgb(15,15,15))
            $graphics.FillRectangle([Drawing.Brushes]::SteelBlue,0,$case.Top,$case.Width,($case.Height - $case.Top - $case.Bottom))
            if ($case.Inset) {
                $graphics.FillRectangle([Drawing.Brushes]::Orange,($case.Width / 2 + 32),16,($case.Width / 2 - 48),65)
            }
            if ($case.Label) {
                $graphics.FillRectangle([Drawing.Brushes]::White,12,28,110,38)
            }
        }
        finally { $graphics.Dispose() }

        $frame = $normalize.Invoke($null,@($window,$client,$raw))
        $viewport = [Drawing.Rectangle]::new($origin.X,($origin.Y + $case.Inset),$case.Width,$case.ContentHeight)
        if ($frame.Client -ne $client -or $frame.Viewport -ne $viewport -or
            $frame.Image.Width -ne 2560 -or $frame.Image.Height -ne 1440) {
            throw "$($case.Name) 的窗口或识别范围不正确。"
        }
        if ($case.Top -ne 800 -and $frame.Image.GetPixel(1024,720).ToArgb() -ne [Drawing.Color]::SteelBlue.ToArgb()) {
            throw "$($case.Name) 的识别图像发生内容偏移。"
        }

        $point = $map.Invoke($frame,@(1024,720))
        if ($point.X -ne ($origin.X + [int]($case.Width * 0.4)) -or
            $point.Y -ne ($origin.Y + $case.Inset + [int]($case.ContentHeight / 2))) {
            throw "$($case.Name) 的点击坐标与截图范围不一致。"
        }
        if (-not $frame.Viewport.Contains($map.Invoke($frame,@(2559,1439)))) {
            throw "$($case.Name) 将采集坐标映射到了有效画面之外。"
        }
        if ($case.Width -eq 2560 -and $case.Inset -eq 80) { $padded = $frame }
        if ($case.Width -eq 2560 -and $case.Top -eq 0 -and $case.Height -eq 1600) { $filled = $frame }
    }
    finally {
        if ($frame) { $frame.Dispose() }
        if (-not $frame -or -not [object]::ReferenceEquals($frame.Image,$raw)) { $raw.Dispose() }
    }
}

if (-not (Test-NikkeFrameGeometry $padded $padded) -or (Test-NikkeFrameGeometry $padded $filled)) {
    throw '同一窗口在有效画面变化后仍通过了点击和暂停恢复的几何校验。'
}

'采集画面验证通过，覆盖 16:9、16:10 黑边和整窗填充、浮窗、异常比例及点击坐标校验。'
