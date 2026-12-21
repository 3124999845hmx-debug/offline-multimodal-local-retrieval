$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$bitmapType = [Windows.Graphics.Imaging.SoftwareBitmap,Windows.Graphics.Imaging,ContentType=WindowsRuntime]
$decoderType = [Windows.Graphics.Imaging.BitmapDecoder,Windows.Graphics.Imaging,ContentType=WindowsRuntime]
$ocrType = [Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime]
$resultType = [Windows.Media.Ocr.OcrResult,Windows.Foundation,ContentType=WindowsRuntime]
$methods = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.GetParameters().Length -eq 1
}
$generic = $methods | Where-Object { $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' }
function Wait-Operation($operation, $type) {
    $task = $generic.MakeGenericMethod($type).Invoke($null, @($operation))
    $task.GetAwaiter().GetResult()
}
$language = $ocrType::AvailableRecognizerLanguages | Sort-Object {
    if ($_.LanguageTag -like 'zh*') { 0 } elseif ($_.LanguageTag -like 'en*') { 1 } else { 2 }
} | Select-Object -First 1
if (!$language) { throw 'No installed Windows OCR language' }
$engine = $ocrType::TryCreateFromLanguage($language)
function Read-ImageText($stream) {
    $stream.Seek(0)
    $decoder = Wait-Operation ($decoderType::CreateAsync($stream)) $decoderType
    if ($decoder.PixelWidth -gt $ocrType::MaxImageDimension -or $decoder.PixelHeight -gt $ocrType::MaxImageDimension) {
        throw 'Image exceeds Windows OCR dimension limit'
    }
    $bitmap = Wait-Operation ($decoder.GetSoftwareBitmapAsync()) $bitmapType
    try {
        $recognized = Wait-Operation ($engine.RecognizeAsync($bitmap)) $resultType
        ($recognized.Lines | ForEach-Object { $_.Text }) -join [char]10
    } finally { $bitmap.Dispose() }
}
$inputBytes = New-Object System.IO.MemoryStream
[Console]::OpenStandardInput().CopyTo($inputBytes)
$inputBytes.Position = 0
$stream = [System.IO.WindowsRuntimeStreamExtensions]::AsRandomAccessStream($inputBytes)
try {
    [Console]::WriteLine((ConvertTo-Json -Compress -InputObject (Read-ImageText $stream)))
} finally { $stream.Dispose(); $inputBytes.Dispose() }
