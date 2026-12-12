$script:OcrEngine = $null

function Initialize-NikkeOcr {
    if ($null -ne $script:OcrEngine) {
        return
    }
    Add-Type -AssemblyName System.Runtime.WindowsRuntime
    $script:AsTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
        $_.Name -eq 'AsTask' -and $_.IsGenericMethodDefinition -and
        $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
    } | Select-Object -First 1
    $ocrType = [Windows.Media.Ocr.OcrEngine, Windows.Foundation, ContentType=WindowsRuntime]
    $script:OcrResultType = [Windows.Media.Ocr.OcrResult, Windows.Foundation, ContentType=WindowsRuntime]
    $languageType = [Windows.Globalization.Language, Windows.Foundation, ContentType=WindowsRuntime]
    $language = $ocrType::AvailableRecognizerLanguages | Where-Object LanguageTag -like 'zh-Hans*' | Select-Object -First 1
    if ($null -eq $language) {
        throw '缺少 Windows 简体中文 OCR 语言包。可在 Windows 语言设置中安装简体中文的光学字符识别功能。'
    }
    $script:OcrEngine = $ocrType::TryCreateFromLanguage($language)
    if ($null -eq $script:OcrEngine) {
        throw "无法启动 Windows OCR（$($language.LanguageTag)）。"
    }
}

function Read-NikkeOcr {
    param(
        [System.Drawing.Bitmap]$Image,
        [int[]]$Area,
        [int]$Scale = 2,
        [NikkeCollector.Ink]$Ink = [NikkeCollector.Ink]::Original
    )
    $rectangle = [System.Drawing.Rectangle]::new($Area[0], $Area[1], $Area[2], $Area[3])
    $pixels = [NikkeCollector.Raster]::OcrPixels($Image, $rectangle, $Scale, $Ink)
    $buffer = [System.Runtime.InteropServices.WindowsRuntime.WindowsRuntimeBufferExtensions]::AsBuffer($pixels)
    $bitmapType = [Windows.Graphics.Imaging.SoftwareBitmap, Windows.Foundation, ContentType=WindowsRuntime]
    $format = [Windows.Graphics.Imaging.BitmapPixelFormat, Windows.Foundation, ContentType=WindowsRuntime]::Bgra8
    $alpha = [Windows.Graphics.Imaging.BitmapAlphaMode, Windows.Foundation, ContentType=WindowsRuntime]::Ignore
    $bitmap = $bitmapType::CreateCopyFromBuffer($buffer, $format, ($Area[2] * $Scale), ($Area[3] * $Scale), $alpha)
    try {
        $operation = $script:OcrEngine.RecognizeAsync($bitmap)
        $task = $script:AsTask.MakeGenericMethod($script:OcrResultType).Invoke($null, @($operation))
        $result = $task.GetAwaiter().GetResult()
        if ($null -ne $script:NikkeDiagnosticReads) {
            $script:NikkeDiagnosticReads.Add([ordered]@{ method = 'ocr'; area = $Area; scale = $Scale; ink = [string]$Ink; text = $result.Text })
        }
        return $result
    }
    finally {
        $bitmap.Dispose()
    }
}

function Read-NikkeText {
    param(
        [System.Drawing.Bitmap]$Image,
        [int[]]$Area,
        [int]$Scale = 2,
        [NikkeCollector.Ink]$Ink = [NikkeCollector.Ink]::Original
    )
    $result = Read-NikkeOcr $Image $Area $Scale $Ink
    return ($result.Text.Normalize([Text.NormalizationForm]::FormKC) -replace '\s+', '')
}
