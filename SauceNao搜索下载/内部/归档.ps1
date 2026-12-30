function Get-搜索缓存 {
    param([string]$路径)

    if (![IO.File]::Exists($路径)) { return }
    try {
        $缓存 = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($路径)) -ErrorAction Stop
        if ($缓存.results -is [array] -and $缓存.归档 -is [array]) { return $缓存 }
    }
    catch { Write-Verbose $_.Exception.Message }
    Write-Warning "缓存不可读，将重新搜索：$路径"
}

function Save-搜索缓存 {
    param([string]$路径, $缓存)

    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($路径))
    $临时路径 = "$路径.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($临时路径, (ConvertTo-Json -InputObject $缓存 -Depth 24 -Compress))
        [IO.File]::Move($临时路径, $路径, $true)
    }
    finally { [IO.File]::Delete($临时路径) }
}

function Test-下载条件 {
    param($原图信息, $本地信息, [int]$最小宽度 = 0, [int]$最小高度 = 0)

    $原图信息.宽度 -ge $最小宽度 -and $原图信息.高度 -ge $最小高度 -and (
        $原图信息.像素数 -gt $本地信息.像素数 -or (
            $原图信息.像素数 -eq $本地信息.像素数 -and $原图信息.文件大小 -gt $本地信息.文件大小
        )
    )
}

function Get-已有原图 {
    param($缓存, [string]$相对路径, [string]$目录, [double]$最小相似度, $本地信息, [int]$最小宽度, [int]$最小高度, [int]$结果序号)

    foreach ($记录 in ($缓存.归档组 ?? $缓存.归档)) {
        if ($记录.结果序号 -ne $结果序号) { continue }
        if ($记录.源文件 -ne $相对路径 -or $记录.相似度 -lt $最小相似度) { continue }
        if (!$记录.文件名 -or [IO.Path]::GetFileName($记录.文件名) -ne $记录.文件名) { continue }
        $路径 = [IO.Path]::Combine($目录, $记录.文件名)
        if ([IO.File]::Exists($路径) -and (Get-FileHash -LiteralPath $路径).Hash -eq $记录.摘要) {
            try { $实测 = Get-图片信息 $路径 }
            catch { Write-Verbose "无法读取已有原图：$($_.Exception.Message)"; continue }
            if (Test-下载条件 $实测 $本地信息 $最小宽度 $最小高度) {
                $记录.宽度 = $实测.宽度
                $记录.高度 = $实测.高度
                $记录
            }
        }
    }
}

function Save-候选原图 {
    param($客户端, $候选, $本地信息, [string]$相对路径, [string]$目录, [int]$最小宽度 = 0, [int]$最小高度 = 0, [int[]]$已完成页, [scriptblock]$写页缓存)

    $原图组 = @(Get-图站原图 $客户端 $候选)
    $归档记录组 = [Collections.Generic.List[object]]::new()
    $失败说明 = [Collections.Generic.List[string]]::new()
    $完成组 = [Collections.Generic.HashSet[int]]::new()
    foreach ($页码 in @($已完成页)) { $null = $完成组.Add([int]$页码) }
    $总页数 = 0
    $null = [IO.Directory]::CreateDirectory($目录)
    foreach ($原图 in $原图组) {
        $页码 = if ($null -eq $原图.页码) { 0 } else { [int]$原图.页码 }
        if ($原图.页数 -gt $总页数) { $总页数 = [int]$原图.页数 }
        if ($完成组.Contains($页码)) { continue }
        $归档项 = $null
        $临时路径 = [IO.Path]::Combine($目录, "$([guid]::NewGuid().ToString('N')).tmp")
        $标记完成 = $false
        try {
            if (!$原图.原图地址) {
                $失败说明.Add("第 $($页码 + 1) 页没有可下载地址。")
            }
            elseif ($原图.宽度 -gt 0 -and $原图.高度 -gt 0 -and (
                [long]$原图.宽度 * $原图.高度 -lt $本地信息.像素数 -or
                (($原图.宽度 -lt $最小宽度 -or $原图.高度 -lt $最小高度) -and
                 ($原图.高度 -lt $最小宽度 -or $原图.宽度 -lt $最小高度)))) {
                Write-Verbose "图站标注尺寸未达到下载条件：$($原图.宽度)×$($原图.高度)。"
                $标记完成 = $true
            }
            else {
                Invoke-图像请求 $客户端 $原图.原图地址 -来源 $原图.作品地址 -保存路径 $临时路径
                $实测 = Get-图片信息 $临时路径 -请求地址 $原图.原图地址
                if (!(Test-下载条件 $实测 $本地信息 $最小宽度 $最小高度)) {
                    Write-Verbose "原图未达到尺寸或增大条件：$($实测.宽度)×$($实测.高度)，$($实测.文件大小) 字节。"
                    $标记完成 = $true
                }
                else {
                    $摘要 = (Get-FileHash -LiteralPath $临时路径).Hash
                    $原名 = [IO.Path]::GetFileNameWithoutExtension($相对路径)
                    if ($原名.Length -gt 180) { $原名 = $原名.Substring(0, 180) }
                    $页后缀 = if ($null -ne $原图.页码) { "_p$页码" } else { '' }
                    $基本名 = "${原名}_结果$($候选.结果序号)_$($候选.图站)${页后缀}_$($实测.宽度)x$($实测.高度)"
                    $序号 = 0
                    do {
                        $后缀 = if ($序号) { "_$序号" } else { '' }
                        $文件名 = "$基本名$后缀$($实测.扩展名)"
                        $路径 = [IO.Path]::Combine($目录, $文件名)
                        if (![IO.File]::Exists($路径)) {
                            [IO.File]::Move($临时路径, $路径)
                            break
                        }
                        $序号++
                    } while ((Get-FileHash -LiteralPath $路径).Hash -ne $摘要)
                    $归档项 = [pscustomobject]@{
                        源文件 = $相对路径
                        结果序号 = $候选.结果序号
                        文件名 = $文件名
                        摘要 = $摘要
                        图站 = $候选.图站
                        相似度 = $候选.相似度
                        作品地址 = $原图.作品地址
                        宽度 = $实测.宽度
                        高度 = $实测.高度
                        文件大小 = $实测.文件大小
                        页码 = $原图.页码
                    }
                    $归档记录组.Add($归档项)
                    $标记完成 = $true
                }
            }
        }
        catch {
            $页说明 = if ($null -ne $原图.页码) { "第 $($原图.页码 + 1) 页" } else { '原图' }
            $异常消息 = $_.Exception.Message
            $状态码 = Get-HTTP错误状态 $_.Exception
            if ($异常消息 -like 'HTTP404|*' -or $状态码 -eq 404) {
                $干净消息 = $异常消息 -replace '^HTTP404\|',''
                $失败说明.Add("HTTP404|${页说明}：$干净消息")
                $标记完成 = $true
            }
            elseif ($_.Exception -is [Net.Http.HttpRequestException] -and $null -ne [object]$_.Exception.StatusCode -and
                $_.Exception.StatusCode -ne [Net.HttpStatusCode]::NotFound) {
                $失败说明.Add("${页说明}：$异常消息")
            }
            elseif (Test-瞬态网络错误 $_.Exception) {
                $失败说明.Add("${页说明}：$异常消息")
            }
            else {
                $失败说明.Add("${页说明}：$异常消息")
            }
        }
        finally { [IO.File]::Delete($临时路径) }
        if ($标记完成) {
            $null = $完成组.Add($页码)
            if ($写页缓存) { & $写页缓存 $归档项 $完成组 $总页数 $失败说明 }
        }
    }
    [pscustomobject]@{
        归档组 = @($归档记录组)
        说明 = $失败说明 -join '；'
        已完成页 = @($完成组)
        页数 = $总页数
        成功 = $归档记录组.Count -gt 0
    }
}