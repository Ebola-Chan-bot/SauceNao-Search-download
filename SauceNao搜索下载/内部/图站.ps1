$图站域名 = @{
    Pixiv = 'pixiv.net'
    Danbooru = 'danbooru.donmai.us'
    Gelbooru = 'gelbooru.com'
    'yande.re' = 'yande.re'
    Konachan = 'konachan.com'
    Safebooru = 'safebooru.org'
}

function Get-作品标识 {
    param([string]$链接)

    $地址 = $null
    if (![uri]::TryCreate($链接, [UriKind]::Absolute, [ref]$地址) -or $地址.Scheme -notin 'http', 'https') { return }
    $主机 = $地址.IdnHost -replace '^www\.', ''
    $路径 = $地址.AbsolutePath
    $参数 = [Web.HttpUtility]::ParseQueryString($地址.Query)
    switch ($主机) {
        'pixiv.net' {
            $图站 = 'Pixiv'
            if ($路径 -match '^/(?:[a-z-]+/)?artworks/(\d+)/?$') { $编号 = $Matches[1] }
            else { $编号 = $参数['illust_id'] }
        }
        'danbooru.donmai.us' {
            if ($路径 -notmatch '^/(?:posts|post/show)/(\d+)/?$') { return }
            $图站 = 'Danbooru'
            $编号 = $Matches[1]
        }
        { $_ -in 'gelbooru.com', 'safebooru.org' } {
            if ($参数['page'] -ne 'post' -or $参数['s'] -ne 'view') { return }
            $图站 = if ($主机 -eq 'gelbooru.com') { 'Gelbooru' } else { 'Safebooru' }
            $编号 = $参数['id']
        }
        { $_ -in 'yande.re', 'konachan.com', 'konachan.net' } {
            if ($路径 -notmatch '^/post/show/(\d+)(?:/|$)') { return }
            $图站 = if ($主机 -eq 'yande.re') { 'yande.re' } else { 'Konachan' }
            $编号 = $Matches[1]
        }
        default { return }
    }
    if ($编号 -match '^[1-9][0-9]*$') { [pscustomobject]@{ 图站 = $图站; 编号 = $编号 } }
}

function Get-搜图候选 {
    param($结果列表, [double]$最小相似度)

    $已选 = @{}
    foreach ($条目 in $结果列表) {
        $相似度 = $条目.header.similarity -as [double]
        if ($null -eq $相似度 -or $相似度 -lt $最小相似度 -or $相似度 -gt 100) { continue }
        $作品列表 = @(
            foreach ($链接 in $条目.data.ext_urls) { Get-作品标识 $链接 }
            foreach ($图站 in $图站域名.Keys) {
                $字段 = ($图站 -replace '\.', '') + '_id'
                $编号 = $条目.data.$字段
                if ("$编号" -match '^[1-9][0-9]*$') { [pscustomobject]@{ 图站 = $图站; 编号 = "$编号" } }
            }
        )
        foreach ($作品 in $作品列表) {
            $页码 = $null
            if ($作品.图站 -eq 'Pixiv' -and $条目.header.index_name -match "(?<![0-9])$($作品.编号)_p([0-9]+)(?=_|\b)") {
                $页码 = [int]$Matches[1]
            }
            $标识 = "$($作品.图站)/$($作品.编号)/$页码"
            if ($已选.ContainsKey($标识) -and $已选[$标识].相似度 -ge $相似度) { continue }
            $已选[$标识] = [pscustomobject]@{
                图站 = $作品.图站
                编号 = $作品.编号
                页码 = $页码
                相似度 = $相似度
            }
        }
    }
    $已选.Values | Sort-Object @{ Expression = '相似度'; Descending = $true }, 图站, 编号, 页码
}

function Get-页面原图地址 {
    param([string]$网页, [uri]$作品地址, [string]$图站)

    $网页 = [Net.WebUtility]::HtmlDecode($网页)
    $正则 = if ($图站 -eq 'Gelbooru') {
        '<a\b(?=[^>]*\bhref\s*=\s*["''](?<url>[^"'']+)["''])[^>]*>\s*Original\s+image\s*</a>'
    }
    else {
        '<a\b(?=[^>]*\bhref\s*=\s*["''](?<url>[^"'']+)["''])(?=[^>]*\bclass\s*=\s*["''][^"'']*original-file-unchanged[^"'']*["''])[^>]*>'
    }
    foreach ($匹配 in [regex]::Matches($网页, $正则, [Text.RegularExpressions.RegexOptions]::IgnoreCase)) {
        $地址 = $null
        if (![uri]::TryCreate($作品地址, $匹配.Groups['url'].Value, [ref]$地址)) { continue }
        if ($地址.Scheme -in 'http', 'https' -and $地址.IsDefaultPort -and !$地址.UserInfo -and
            $地址.AbsolutePath -match '\.(?:jpe?g|png|gif|bmp|webp|avif|tiff?)$') { return $地址.AbsoluteUri }
    }
}

function Get-图站原图 {
    param($客户端, $候选)

    $编号 = $候选.编号
    $域名 = $图站域名[$候选.图站]
    $媒体域名 = $域名
    switch ($候选.图站) {
        'Pixiv' {
            $作品地址 = "https://www.pixiv.net/artworks/$编号"
            try { $响应 = Invoke-图像请求 $客户端 "https://www.pixiv.net/ajax/illust/$编号/pages" -来源 $作品地址 }
            catch {
                if ((Get-HTTP错误状态 $_.Exception) -eq 404) {
                    throw "HTTP404|$($_.Exception.Message) 作品：$作品地址"
                }
                throw
            }
            if ($响应.error -or !$响应.body) { throw '没有可公开读取的作品页。' }
            $指定页 = $null -ne $候选.页码
            if ($指定页 -and ($候选.页码 -lt 0 -or $候选.页码 -ge $响应.body.Count)) {
                throw "Pixiv 命中页 p$($候选.页码) 超出作品页数（$($响应.body.Count)）：$作品地址"
            }
            $页面索引 = if ($指定页) { [int]$候选.页码 } else { 0..($响应.body.Count - 1) }
            $原图组 = @(
                foreach ($页面 in $页面索引) {
                    $图片 = $响应.body[$页面]
                    $图片地址 = $null
                    if (![string]::IsNullOrWhiteSpace([string]$图片.urls.original)) {
                        $null = [uri]::TryCreate([string]$图片.urls.original, [UriKind]::Absolute, [ref]$图片地址)
                    }
                    if ($图片地址 -and ($图片地址.Scheme -ne 'https' -or !$图片地址.IsDefaultPort -or $图片地址.UserInfo -or
                        !$图片地址.IdnHost.EndsWith('.pximg.net') -or $图片地址.AbsolutePath -match '\.(?:mp4|webm|zip|swf)$')) {
                        $图片地址 = $null
                    }
                    [pscustomobject]@{
                        作品地址 = $作品地址
                        原图地址 = $图片地址
                        宽度 = [int]$图片.width
                        高度 = [int]$图片.height
                        页码 = $页面
                        页数 = $页面索引.Count
                    }
                }
            )
            if (!$原图组.Count) { throw '作品没有可下载的原图页面。' }
            return $原图组
        }
        'Danbooru' {
            $作品地址 = "https://$域名/posts/$编号"
            $图片 = Invoke-图像请求 $客户端 "$作品地址.json"
            $原图 = $图片.file_url
            $媒体域名 = 'donmai.us'
        }
        { $_ -in 'Gelbooru', 'Safebooru' } {
            $作品地址 = "https://$域名/index.php?page=post&s=view&id=$编号"
            $页面请求 = [uri]$作品地址
            $网页 = Invoke-图像请求 $客户端 $页面请求 -原文
            $原图 = Get-页面原图地址 $网页 $页面请求 'Gelbooru'
            if (!$原图) { throw "作品页面中没有找到原图链接。 URL=$(Get-诊断地址 $页面请求)" }
            $媒体域名 = 'gelbooru.com'
        }
        { $_ -in 'yande.re', 'Konachan' } {
            $作品地址 = "https://$域名/post/show/$编号"
            try {
                $JsonHost = if ($候选.图站 -eq 'Konachan') { 'konachan.net' } else { $域名 }
                $响应 = Invoke-图像请求 $客户端 "https://$JsonHost/post.json?tags=id%3A$编号&limit=1"
                $图片 = $响应 | Where-Object id -EQ $编号 | Select-Object -First 1
                $原图 = $图片.file_url
                if ($候选.图站 -eq 'Konachan') { $媒体域名 = $JsonHost }
            }
            catch {
                Write-Verbose "图站 JSON 接口不可用，改读作品页面：$($_.Exception.Message)"
            }
            if (!$原图) {
                if ($候选.图站 -eq 'Konachan') {
                    $页面请求 = [uri]"https://konachan.net/post/show/$编号"
                }
                else { $页面请求 = [uri]$作品地址 }
                $网页 = Invoke-图像请求 $客户端 $页面请求 -原文
                $原图 = Get-页面原图地址 $网页 $页面请求 'Konachan'
                if (!$原图) { throw "作品页面中没有找到原图链接。 URL=$(Get-诊断地址 $页面请求)" }
                $媒体域名 = $页面请求.IdnHost
            }
        }
    }
    if (!$原图) { throw '接口没有提供可下载的原图。' }
    $地址 = [uri]::new([uri]$作品地址, [string]$原图)
    if ($地址.Scheme -notin 'http', 'https' -or !$地址.IsDefaultPort -or $地址.UserInfo -or
        ($地址.IdnHost -ne $媒体域名 -and !$地址.IdnHost.EndsWith(".$媒体域名"))) {
        throw '原图链接不属于该图站。'
    }
    if ($地址.AbsolutePath -match '\.(?:mp4|webm|zip|swf)$') { throw '作品不是静态图片。' }
    [pscustomobject]@{
        作品地址 = $作品地址
        原图地址 = [uri]($地址.AbsoluteUri -replace '^http:', 'https:')
        宽度 = if ($null -ne $图片.image_width) { [int]$图片.image_width } else { [int]$图片.width }
        高度 = if ($null -ne $图片.image_height) { [int]$图片.image_height } else { [int]$图片.height }
        页码 = $null
        页数 = 1
    }
}