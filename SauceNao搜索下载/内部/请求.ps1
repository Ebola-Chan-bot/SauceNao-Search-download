using namespace System.Net.Http

$script:搜索停止状态码 = 401, 402, 403

function New-图像客户端 {
    $处理器 = [HttpClientHandler]::new()
    $处理器.AllowAutoRedirect = $false
    if ($PSEdition -eq 'Desktop') {
        $处理器.AutomaticDecompression = [Net.DecompressionMethods]::GZip -bor [Net.DecompressionMethods]::Deflate
    }
    else { $处理器.AutomaticDecompression = [Net.DecompressionMethods]::All }
    $客户端 = [HttpClient]::new($处理器)
    $客户端.Timeout = [Threading.Timeout]::InfiniteTimeSpan
    $客户端.MaxResponseContentBufferSize = 8MB
    $客户端.DefaultRequestHeaders.UserAgent.ParseAdd('SauceNAO-Search-Download/1.0 (PowerShell)')
    $客户端
}

function Get-诊断地址 {
    param([uri]$地址)

    $公开地址 = [UriBuilder]::new($地址)
    $公开地址.UserName = ''
    $公开地址.Password = ''
    $公开地址.Fragment = ''
    $参数 = [Web.HttpUtility]::ParseQueryString($地址.Query)
    foreach ($名称 in $参数.AllKeys) {
        if ($名称 -notin 'page', 's', 'id', 'tags', 'limit', 'illust_id') { $参数.Remove($名称) }
    }
    $公开地址.Query = $参数.ToString()
    $公开地址.Uri.AbsoluteUri
}

function Get-错误正文 {
    param($响应, $取消)

    if ($响应.Content.Headers.ContentType.MediaType -match '^(image/|video/|application/octet-stream)') { return }
    if ($响应.Content.Headers.ContentLength -gt 8MB) { return }
    $流 = $响应.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
    $缓冲 = [IO.MemoryStream]::new()
    try {
        $字节 = [byte[]]::new(16384)
        while (($长度 = $流.ReadAsync($字节, 0, $字节.Length, $取消.Token).GetAwaiter().GetResult()) -gt 0) {
            if ($缓冲.Length + $长度 -gt 8MB) { return }
            $缓冲.Write($字节, 0, $长度)
        }
        $编码 = [Text.Encoding]::UTF8
        $字符集 = $响应.Content.Headers.ContentType.CharSet
        if ($字符集) { $编码 = [Text.Encoding]::GetEncoding($字符集.Trim('"')) }
        $编码.GetString($缓冲.GetBuffer(), 0, [int]$缓冲.Length).TrimStart([char]0xFEFF)
    }
    finally { $缓冲.Dispose() }
}

function Write-请求错误日志 {
    param($上下文, $请求, $响应, $正文, [Exception]$异常)

    if (!$上下文) { return }
    try {
        $响应头 = [ordered]@{}
        $状态码 = $null
        $正文说明 = $null
        if ($响应) {
            $状态码 = [int]$响应.StatusCode
            foreach ($头 in $响应.Headers, $响应.Content.Headers) {
                foreach ($项 in $头) {
                    if ($项.Key -in 'CF-Ray','Server','Date','Retry-After','Content-Type','Content-Length','Content-Encoding','CF-Cache-Status','cf-mitigated','X-Request-Id') {
                        $响应头[$项.Key] = $项.Value -join ', '
                    }
                }
            }
            if ($null -eq $正文) { $正文说明 = '二进制内容、正文不可读或超过 8 MiB' }
        }
        $记录 = [ordered]@{
            时间 = [DateTimeOffset]::Now.ToString('o')
            源文件 = $上下文.源文件
            方法 = $请求.Method.Method
            URL = Get-诊断地址 $请求.RequestUri
            重试次数 = $上下文.重试次数
            HTTP状态码 = $状态码
            响应头 = $响应头
            错误 = $异常.Message
            响应正文 = $正文
            正文说明 = $正文说明
        }
        if ($上下文.密钥 -and $上下文.密钥.Length) {
            $密钥文本 = [Net.NetworkCredential]::new('', $上下文.密钥).Password.Trim()
            if ($密钥文本) {
                foreach ($字段组 in $记录, $响应头) {
                    foreach ($字段 in @($字段组.Keys)) {
                        if ($字段组[$字段] -is [string]) {
                            $字段组[$字段] = $字段组[$字段].Replace($密钥文本, '[已隐藏]')
                        }
                    }
                }
            }
        }
        $行 = ConvertTo-Json -InputObject $记录 -Depth 5 -Compress
        $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($上下文.路径))
        [IO.File]::AppendAllText($上下文.路径, $行 + [Environment]::NewLine)
    }
    catch { Write-Warning '请求错误日志写入失败，原请求仍按既有策略处理。' -WarningAction Continue }
}

function Invoke-图像请求 {
    param($客户端, [uri]$地址, [uri]$来源, [HttpContent]$表单, [string]$保存路径, [switch]$原文, [scriptblock]$校验响应)

    $方法 = if ($表单) { [HttpMethod]::Post } else { [HttpMethod]::Get }
    $请求 = [HttpRequestMessage]::new($方法, $地址)
    $取消 = [Threading.CancellationTokenSource]::new()
    $响应 = $null
    $正文 = $null
    try {
        $请求.Headers.Referrer = $来源
        $请求.Content = $表单
        $模式 = [HttpCompletionOption]::ResponseContentRead
        $取消.CancelAfter(90000)
        if ($保存路径) {
            $模式 = [HttpCompletionOption]::ResponseHeadersRead
            $取消.CancelAfter(300000)
        }
        $响应 = $客户端.SendAsync($请求, $模式, $取消.Token).GetAwaiter().GetResult()
        $验证标记 = $null
        $需要验证 = $响应.Headers.TryGetValues('cf-mitigated', [ref]$验证标记) -and $验证标记 -contains 'challenge'
        $媒体类型 = [string]$响应.Content.Headers.ContentType.MediaType
        if (!$响应.IsSuccessStatusCode -or $需要验证 -or ($保存路径 -and $媒体类型 -notlike 'image/*')) {
            try { $正文 = Get-错误正文 $响应 $取消 }
            catch { $正文 = $null }
        }
        if (!$响应.IsSuccessStatusCode -or $需要验证) {
            $状态码 = [int]$响应.StatusCode
            $说明 = "请求 $($地址.Host) 失败（HTTP $状态码）。"
            if (!$需要验证 -and $状态码 -eq 403 -and !$保存路径 -and $响应.Content.Headers.ContentType.MediaType -eq 'text/html' -and
                $响应.Headers.Server -match 'cloudflare') {
                $需要验证 = $正文 -match '<title>\s*Just a moment\.{3}\s*</title>'
            }
            if ($需要验证) { $说明 += 'Cloudflare 要求浏览器验证。' }
            $说明 += " URL=$(Get-诊断地址 $地址)"
            if (($表单 -and $状态码 -notin $script:搜索停止状态码) -or $状态码 -in 429, 500, 502, 520, 521) {
                $头值 = {
                    param([string]$名称)
                    $值组 = $null
                    if ($响应.Headers.TryGetValues($名称, [ref]$值组)) { return ($值组 -join ',') }
                    if ($响应.Content.Headers.TryGetValues($名称, [ref]$值组)) { return ($值组 -join ',') }
                }
                $retryAfter = & $头值 'Retry-After'
                $cfRay = & $头值 'CF-Ray'
                $server = & $头值 'Server'
                $contentType = [string]$响应.Content.Headers.ContentType.MediaType
                $正文摘要 = [string]$正文
                if ($表单 -and $客户端.日志上下文.密钥) {
                    $密钥文本 = [Net.NetworkCredential]::new('', $客户端.日志上下文.密钥).Password.Trim()
                    if ($密钥文本) { $正文摘要 = $正文摘要.Replace($密钥文本, '[已隐藏]') }
                }
                $正文摘要 = ($正文摘要 -replace '\s+', ' ').Trim()
                if ($正文摘要.Length -gt 1200) { $正文摘要 = $正文摘要.Substring(0, 1200) + '…' }
                $说明 += "; Content-Type=$contentType; Server=$server; CF-Ray=$cfRay; Retry-After=$retryAfter; Body=$正文摘要"
            }
            $每日限额 = $false
            if ($表单 -and ($状态码 -in $script:搜索停止状态码 -or $状态码 -eq 429)) {
                if ($状态码 -eq 429 -and $地址.Host -eq 'saucenao.com') {
                    try {
                        $数据 = ConvertFrom-Json -InputObject $正文 -ErrorAction Stop
                        $说明文本 = [string]$数据.header.message
                        $每日限额 = $说明文本 -match '(?i)daily|24\s*hour|long.?limit'
                        if ($密钥文本) { $说明文本 = $说明文本.Replace($密钥文本, '[已隐藏]') }
                        if (![string]::IsNullOrWhiteSpace($说明文本)) { $说明 += " SauceNAO: $($说明文本.Trim())" }
                    }
                    catch { Write-Verbose '无法解析 SauceNAO 429 响应正文。' }
                }
                if (!$需要验证) { $说明 += ' 请检查 SauceNAO 密钥或额度。' }
            }
            $异常 = if ($PSEdition -eq 'Desktop') {
                [HttpRequestException]::new($说明)
            }
            else { [HttpRequestException]::new($说明, $null, $响应.StatusCode) }
            $异常.Data['HTTP状态码'] = $状态码
            $异常.Data['SauceNAO每日限额'] = $每日限额
            throw $异常
        }
        if (!$保存路径) {
            $正文 = $响应.Content.ReadAsStringAsync().GetAwaiter().GetResult()
            if ($媒体类型 -eq 'text/html' -and $响应.Headers.Server -match 'cloudflare' -and
                $正文 -match '<title>\s*Just a moment\.{3}\s*</title>') {
                throw "Cloudflare 要求浏览器验证。 URL=$(Get-诊断地址 $地址)"
            }
            if ($原文) { return $正文 }
            try { $数据 = ConvertFrom-Json -InputObject $正文 -ErrorAction Stop }
            catch { throw "$($地址.Host) 未返回有效的 JSON。 URL=$(Get-诊断地址 $地址)" }
            if ($校验响应) { & $校验响应 $数据 }
            return $数据
        }

        $长度 = $响应.Content.Headers.ContentLength
        if (!$媒体类型.StartsWith('image/', [StringComparison]::OrdinalIgnoreCase)) {
            throw "原图地址返回的不是图片内容（Content-Type: $媒体类型）。 URL=$(Get-诊断地址 $地址)"
        }
        if ($长度 -gt 128MB) { throw '原图超过 128 MiB。' }
        $输入流 = $响应.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
        $输出流 = [IO.File]::Open($保存路径, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
        try {
            $缓冲 = [byte[]]::new(65536)
            while (($字节数 = $输入流.ReadAsync($缓冲, 0, $缓冲.Length, $取消.Token).GetAwaiter().GetResult()) -gt 0) {
                if ($输出流.Length + $字节数 -gt 128MB) { throw '原图超过 128 MiB。' }
                $输出流.Write($缓冲, 0, $字节数)
            }
            if ($null -ne $长度 -and $输出流.Length -ne $长度) { throw '原图传输不完整。' }
        }
        finally { $输出流.Dispose() }
    }
    catch {
        Write-请求错误日志 $客户端.日志上下文 $请求 $响应 $正文 $_.Exception
        if ($_.Exception.GetBaseException() -is [OperationCanceledException]) { throw [TimeoutException]::new("请求 $($地址.Host) 超时。") }
        throw
    }
    finally {
        if ($响应) { $响应.Dispose() }
        $请求.Dispose()
        $取消.Dispose()
    }
}

function Invoke-SauceNAO搜索 {
    param($客户端, [securestring]$密钥, [byte[]]$样本)

    $表单 = [MultipartFormDataContent]::new()
    try {
        $表单.Add([StringContent]::new([Net.NetworkCredential]::new('', $密钥).Password.Trim()), 'api_key')
        $表单.Add([StringContent]::new('2'), 'output_type')
        $表单.Add([StringContent]::new('999'), 'db')
        $表单.Add([StringContent]::new('16'), 'numres')
        $文件 = [ByteArrayContent]::new($样本)
        $文件.Headers.ContentType = [Headers.MediaTypeHeaderValue]::new('image/jpeg')
        $表单.Add($文件, 'file', 'image.jpg')
        $响应 = Invoke-图像请求 $客户端 'https://saucenao.com/search.php' -表单 $表单 -校验响应 ${function:Assert-SauceNAO响应}
        [pscustomobject]@{ results = $响应.results }
    }
    finally { $表单.Dispose() }
}

function Assert-SauceNAO响应 {
        param($响应)
        if ($null -eq $响应.header.status) { throw 'SauceNAO 响应缺少状态。' }
        if ([int]$响应.header.status -ne 0) {
            $消息 = [string]$响应.header.message
            $说明 = "SauceNAO 搜索失败（API 状态 $($响应.header.status)）"
            if (![string]::IsNullOrWhiteSpace($消息)) { $说明 += "：$($消息.Trim())" }
            $短时剩余 = $响应.header.short_remaining -as [int]
            $每日剩余 = $响应.header.long_remaining -as [int]
            $额度耗尽 = $null -ne $短时剩余 -and $短时剩余 -lt 0 -or
                $null -ne $每日剩余 -and $每日剩余 -lt 0 -or
                $消息 -match '(?i)(short.?limit|30\s*second|daily|24\s*hour|long.?limit|quota.*(?:exhaust|limit)|(?:exhaust|limit).*quota)'
            if ($额度耗尽) { throw [SauceNAO额度耗尽异常]::new($说明) }
            if ([int]$响应.header.status -eq 3 -and $响应.results -is [array] -and
                [string]::IsNullOrWhiteSpace($消息)) {
                Write-Verbose "SauceNAO 返回 API 状态 3，继续筛选 $($响应.results.Count) 条结果。"
                return
            }
            throw [InvalidOperationException]::new($说明)
        }
        if ($响应.results -isnot [array]) { throw 'SauceNAO 响应缺少结果列表。' }
}