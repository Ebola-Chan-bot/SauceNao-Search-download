Add-Type -AssemblyName PresentationCore

function Get-文件来源地址 {
    param([string]$路径)

    $来源 = @{}
    foreach ($行 in (Get-Content -LiteralPath $路径 -Stream Zone.Identifier -ErrorAction SilentlyContinue)) {
        if ($行 -notmatch '^(HostUrl|ReferrerUrl)=(.+)$') { continue }
        $地址 = $null
        if ([uri]::TryCreate($Matches[2].TrimEnd([char]0), [UriKind]::Absolute, [ref]$地址) -and $地址.Scheme -in 'http', 'https') {
            $来源[$Matches[1]] = Get-诊断地址 $地址
        }
    }
    $来源.HostUrl ?? $来源.ReferrerUrl
}

function Get-图片信息 {
    param([string]$路径, [switch]$生成样本, [uri]$请求地址)

    $文件流 = [IO.File]::OpenRead($路径)
    try {
        $探测长度 = [Math]::Min(256, $文件流.Length)
        if ($探测长度 -gt 0) {
            $探测字节 = [byte[]]::new($探测长度)
            $null = $文件流.Read($探测字节, 0, $探测字节.Length)
            $探测文本 = [Text.Encoding]::UTF8.GetString($探测字节).TrimStart([char]0xFEFF, [char]0x00, [char]0x09, [char]0x0A, [char]0x0D, ' ')
            if ($探测文本 -match '(?is)^<(?:!doctype\s+html|html\b)' -or $探测文本 -match '(?is)<title>\s*429\s+Too\s+Many\s+Requests') {
                $标题 = [regex]::Match($探测文本, '(?is)<title>\s*(?<title>.*?)\s*</title>').Groups['title'].Value.Trim()
                if (!$标题) { $标题 = 'HTML 错误页面' }
                $定位 = if ($请求地址) { "请求 URL=$(Get-诊断地址 $请求地址)" }
                else { "来源 URL=$((Get-文件来源地址 $路径) ?? '文件未记录')" }
                throw "文件内容是 HTML 页面（$标题），不是图片，请重新获取原图。 $定位"
            }
            $文件流.Position = 0
        }
        $解码器 = [Windows.Media.Imaging.BitmapDecoder]::Create(
            $文件流, [Windows.Media.Imaging.BitmapCreateOptions]::IgnoreColorProfile,
            [Windows.Media.Imaging.BitmapCacheOption]::OnDemand
        )
        $首帧 = $解码器.Frames[0]
        $扩展名 = $解码器.CodecInfo.FileExtensions.Split(',')[0].Trim().ToLowerInvariant()
        if ($扩展名 -eq '.jpeg') { $扩展名 = '.jpg' }
        if ($扩展名 -notin '.jpg', '.png', '.gif', '.bmp', '.tif', '.tiff', '.webp', '.avif', '.heic', '.heif') {
            throw "不支持的图片格式：$扩展名"
        }
        $宽度 = $首帧.PixelWidth
        $高度 = $首帧.PixelHeight
        $样本 = $null
        if ($生成样本) {
            $比例 = [Math]::Min(1.0, 1024.0 / [Math]::Max($宽度, $高度))
            $变换 = [Windows.Media.ScaleTransform]::new($比例, $比例)
            $缩略图 = [Windows.Media.Imaging.TransformedBitmap]::new($首帧, $变换)
            $编码器 = [Windows.Media.Imaging.JpegBitmapEncoder]::new()
            $编码器.QualityLevel = 90
            $编码器.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($缩略图))
            $缓冲 = [IO.MemoryStream]::new()
            try {
                $编码器.Save($缓冲)
                $样本 = $缓冲.ToArray()
            }
            finally { $缓冲.Dispose() }
        }
        else {
            $首帧.CopyPixels([Windows.Int32Rect]::new(0, $高度 - 1, $宽度, 1), [byte[]]::new($宽度 * 16), $宽度 * 16, 0)
        }
        [pscustomobject]@{
            宽度 = $宽度
            高度 = $高度
            像素数 = [long]$宽度 * $高度
            文件大小 = $文件流.Length
            扩展名 = $扩展名
            样本 = $样本
        }
    }
    finally {
        $文件流.Dispose()
    }
}