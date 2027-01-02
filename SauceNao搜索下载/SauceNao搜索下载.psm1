if ($PSEdition -eq 'Core' -and !$IsWindows) { throw '本模块需要 Windows 图像解码器。' }

Add-Type -AssemblyName System.Net.Http -ErrorAction Stop
if ($PSEdition -eq 'Desktop') { Add-Type -AssemblyName System.Web -ErrorAction Stop }

. "$PSScriptRoot/内部/图片.ps1"
. "$PSScriptRoot/内部/请求.ps1"
. "$PSScriptRoot/内部/图站.ps1"
. "$PSScriptRoot/内部/归档.ps1"

function Get-规范目录路径 {
    param([string]$路径)

    if ($路径.Length -le [IO.Path]::GetPathRoot($路径).Length) { return $路径 }
    $路径.TrimEnd('\', '/')
}

function Move-状态文件 {
    param([string]$临时路径, [string]$路径)

    if ($PSEdition -eq 'Core') {
        [IO.File]::Move($临时路径, $路径, $true)
    }
    elseif ([IO.File]::Exists($路径)) {
        [IO.File]::Replace($临时路径, $路径, [NullString]::Value)
    }
    else { [IO.File]::Move($临时路径, $路径) }
}

class SauceNAO额度耗尽异常 : System.Exception {
    SauceNAO额度耗尽异常([string]$消息) : base($消息) {}
}

function Wait-SauceNAO搜索配额 {
    param([int]$每窗口最多次数 = 4, [scriptblock]$等待提示)

    $状态路径 = [IO.Path]::Combine($env:LOCALAPPDATA, 'SauceNao搜索下载', '搜索限流.json')
    $互斥体 = [Threading.Mutex]::new($false, 'Local\SauceNao搜索下载-SauceNAO限流')
    $已获得互斥体 = $false
    try {
        try { $已获得互斥体 = $互斥体.WaitOne() }
        catch [Threading.AbandonedMutexException] { $已获得互斥体 = $true }
        if (!$已获得互斥体) { throw '无法获取 SauceNAO 限流锁。' }

        $窗口毫秒 = 31000L
        while ($true) {
            $现在 = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
            $时间戳组 = [Collections.Generic.List[long]]::new()
            if ([IO.File]::Exists($状态路径)) {
                try {
                    $状态 = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($状态路径)) -ErrorAction Stop
                    foreach ($时间戳 in @($状态.时间戳)) {
                        try {
                            $数值 = [long]$时间戳
                            if ($数值 -gt $现在 - $窗口毫秒 -and $数值 -le $现在) { $时间戳组.Add($数值) }
                        }
                        catch { Write-Verbose "忽略无效的 SauceNAO 限流时间戳：$时间戳" }
                    }
                }
                catch { Write-Verbose "SauceNAO 限流状态无法读取，将重新建立：$($_.Exception.Message)" }
            }
            if ($时间戳组.Count -lt $每窗口最多次数) {
                $时间戳组.Add($现在)
                $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($状态路径))
                $临时路径 = "$状态路径.$([guid]::NewGuid().ToString('N')).tmp"
                try {
                    $内容 = ConvertTo-Json -InputObject ([pscustomobject]@{版本 = 1; 时间戳 = @($时间戳组)}) -Depth 4 -Compress
                    [IO.File]::WriteAllText($临时路径, $内容)
                    Move-状态文件 $临时路径 $状态路径
                }
                finally { [IO.File]::Delete($临时路径) }
                return
            }
            $等待毫秒 = $窗口毫秒 - ($现在 - $时间戳组[0])
            $等待秒 = [Math]::Ceiling($等待毫秒 / 1000.0)
            $提示 = "SauceNAO 限流等待 $等待秒 秒"
            Write-Progress -Activity 'SauceNao 搜索下载' -Status $提示
            if ($等待提示) { & $等待提示 $提示 }
            Write-Verbose "$提示 后继续。"
            Start-Sleep -Milliseconds ([Math]::Max(1, [int]$等待毫秒))
        }
    }
    finally {
        if ($已获得互斥体) { $互斥体.ReleaseMutex() }
        $互斥体.Dispose()
    }
}

function Get-用户设置 {
    $设置路径 = [IO.Path]::Combine($env:LOCALAPPDATA, 'SauceNao搜索下载', '设置.json')
    if (![IO.File]::Exists($设置路径)) { return [pscustomobject]@{ 路径 = $设置路径; 值 = [pscustomobject]@{} } }
    try {
        $值 = ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($设置路径)) -ErrorAction Stop
        [pscustomobject]@{ 路径 = $设置路径; 值 = $值 }
    }
    catch {
        Write-Warning "参数记忆文件无法读取，本次将使用显式值和默认值：$($_.Exception.Message)"
        [pscustomobject]@{ 路径 = $设置路径; 值 = [pscustomobject]@{} }
    }
}

function Save-用户设置 {
    param([string]$路径, $值)

    $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($路径))
    $临时路径 = "$路径.$([guid]::NewGuid().ToString('N')).tmp"
    try {
        [IO.File]::WriteAllText($临时路径, (ConvertTo-Json -InputObject $值 -Depth 8 -Compress))
        Move-状态文件 $临时路径 $路径
    }
    finally { [IO.File]::Delete($临时路径) }
}

function Get-图站候选缓存 {
    param($缓存, $候选, [string]$策略)

    $编号 = "$($候选.图站)/$($候选.编号)"
    if ($null -ne $候选.页码) { $编号 += "/p$($候选.页码)" }
    foreach ($记录 in @($缓存.图站记录)) {
        if ($记录.编号 -eq $编号 -and $记录.策略 -eq $策略) { return $记录 }
    }
}

function Remove-非白名单图站缓存 {
    param($缓存, [string]$缓存路径)

    if (!$缓存.PSObject.Properties['图站记录']) { return $false }
    $原记录数 = @($缓存.图站记录).Count
    $缓存.图站记录 = @($缓存.图站记录 | Where-Object { $_.状态 -in '已下载', '无更大图', 'HTTP404' })
    if (@($缓存.图站记录).Count -eq $原记录数) { return $false }
    Save-搜索缓存 $缓存路径 $缓存
    $true
}

function Save-图站候选缓存 {
    param($缓存, [string]$缓存路径, $候选, [string]$策略, [string]$状态, [string]$说明, $归档记录, [int[]]$已完成页, [int]$页数)

    if ($状态 -notin '已下载', '无更大图', 'HTTP404') { return }
    $编号 = "$($候选.图站)/$($候选.编号)"
    if ($null -ne $候选.页码) { $编号 += "/p$($候选.页码)" }
    $旧记录 = Get-图站候选缓存 $缓存 $候选 $策略
    $记录组 = @($缓存.图站记录 | Where-Object { $_.编号 -ne $编号 -or $_.策略 -ne $策略 })
    $归档组 = @($旧记录.归档组 | Where-Object { $_ })
    foreach ($归档项 in @($归档记录)) {
        if (!$归档项) { continue }
        $归档组 = @($归档组 | Where-Object { $_.文件名 -ne $归档项.文件名 }) + @($归档项)
    }
    $完成组 = @($已完成页 | Where-Object { $null -ne $_ })
    $新记录 = [pscustomobject]@{
        编号 = $编号
        策略 = $策略
        状态 = $状态
        说明 = $说明
        页数 = if ($页数 -gt 0) { $页数 } else { $旧记录.页数 }
        已完成页 = @($完成组)
        归档组 = @($归档组)
        归档 = if ($归档组.Count) { $归档组[0] } else { $null }
        时间 = [DateTimeOffset]::UtcNow.ToString('o')
    }
    $缓存.图站记录 = $记录组 + @($新记录)
    Save-搜索缓存 $缓存路径 $缓存
}

function Test-瞬态网络错误 {
    param([Exception]$异常)

    $当前异常 = $异常
    while ($当前异常) {
        if ($当前异常 -is [Net.Sockets.SocketException] -or $当前异常 -is [TimeoutException]) { return $true }
        if ($当前异常 -is [Net.Http.HttpRequestException]) {
            $状态码 = Get-HTTP错误状态 $当前异常
            if ($null -eq $状态码) { return $true }
        }
        $当前异常 = $当前异常.InnerException
    }
    $false
}

function Get-HTTP错误状态 {
    param([Exception]$异常)

    $当前异常 = $异常
    while ($当前异常) {
        if ($null -ne $当前异常.Data['HTTP状态码']) { return [int]$当前异常.Data['HTTP状态码'] }
        if ($当前异常 -is [Net.Http.HttpRequestException] -and $null -ne [object]$当前异常.StatusCode) {
            return [int]$当前异常.StatusCode
        }
        $当前异常 = $当前异常.InnerException
    }
}

function Invoke-单图找回 {
    param([IO.FileInfo]$图片, [string]$相对路径, $批次)

    $批次.客户端 | Add-Member -NotePropertyName 日志上下文 -NotePropertyValue @{
        路径 = [IO.Path]::Combine($批次.目标目录, '.SauceNAO', '错误日志.jsonl')
        源文件 = $图片.FullName
        重试次数 = 0L
        密钥 = $批次.密钥
    } -Force
    $结果 = [pscustomobject]@{
        源文件 = $图片.FullName
        结果序号 = $null
        状态 = '失败'
        本地宽度 = $null
        本地高度 = $null
        使用缓存 = $false
        图站 = $null
        相似度 = $null
        作品地址 = $null
        原图宽度 = $null
        原图高度 = $null
        输出文件 = $null
        说明 = ''
    }
    try {
        $目录 = [IO.Path]::Combine($批次.目标目录, [IO.Path]::GetDirectoryName($相对路径))
        $摘要 = (Get-FileHash -LiteralPath $图片.FullName -Algorithm SHA256).Hash
        $缓存路径 = [IO.Path]::Combine($批次.缓存目录, "$摘要.json")
        $缓存 = $null
        if (!$批次.刷新搜索 -or $批次.已刷新.Contains($摘要)) { $缓存 = Get-搜索缓存 $缓存路径 }
        $本地信息 = Get-图片信息 $图片.FullName -生成样本:(!$缓存)
        $缓存方向 = if ($null -eq $缓存.样本方向) { 1 } else { $缓存.样本方向 }
        if ($缓存 -and $缓存方向 -ne $本地信息.EXIF方向) {
            $缓存 = $null
            $本地信息 = Get-图片信息 $图片.FullName -生成样本
        }
        if ($缓存) { $null = Remove-非白名单图站缓存 $缓存 $缓存路径 }
        $结果.使用缓存 = $null -ne $缓存
        $结果.本地宽度 = $本地信息.宽度
        $结果.本地高度 = $本地信息.高度

        if (!$缓存) {
            if (!$批次.密钥 -or !$批次.密钥.Length) {
                $结果.状态 = '搜索停止'
                $结果.说明 = '请通过 -密钥 或 SAUCENAO_API_KEY 环境变量提供 SauceNAO API Key。'
                return $结果
            }
            $null = [IO.Directory]::CreateDirectory($批次.缓存目录)
            $重试间隔秒 = 1L
            while ($true) {
                Wait-SauceNAO搜索配额 $批次.每31秒最多搜索次数 $批次.更新状态
                $批次.客户端.日志上下文.重试次数 = $重试间隔秒 - 1
                try {
                    $响应 = Invoke-SauceNAO搜索 $批次.客户端 $批次.密钥 $本地信息.样本
                    break
                }
                catch [SauceNAO额度耗尽异常] {
                    $结果.状态 = '搜索停止'
                    $结果.说明 = $_.Exception.Message
                    return $结果
                }
                catch [Net.Http.HttpRequestException] {
                    $状态码 = Get-HTTP错误状态 $_.Exception
                    if ($null -eq $状态码 -or $状态码 -in $script:搜索停止状态码) {
                        $结果.状态 = '搜索停止'
                        $结果.说明 = $_.Exception.Message
                        return $结果
                    }
                    if ($状态码 -eq 429 -and $_.Exception.Data['SauceNAO每日限额'] -eq $true) {
                        $结果.状态 = '搜索停止'
                        $结果.说明 = "SauceNAO 每日搜索额度已耗尽。$($_.Exception.Message)"
                        return $结果
                    }
                    $提示 = "SauceNAO 返回 HTTP $状态码，等待 $重试间隔秒 秒后重试"
                    Write-Progress -Activity 'SauceNao 搜索下载' -Status $提示
                    if ($批次.更新状态) { & $批次.更新状态 $提示 }
                    Write-Verbose "$提示。$($_.Exception.Message)"
                    Start-Sleep -Seconds $重试间隔秒
                    $重试间隔秒++
                }
                catch [InvalidOperationException] {
                    $结果.状态 = '失败'
                    $结果.说明 = $_.Exception.Message
                    return $结果
                }
            }
            $缓存 = [pscustomobject]@{ results = $响应.results; 归档 = @(); 样本方向 = $本地信息.EXIF方向 }
            $缓存 | Add-Member -NotePropertyName 图站记录 -NotePropertyValue @() -Force
            Save-搜索缓存 $缓存路径 $缓存
            if ($批次.刷新搜索) { $null = $批次.已刷新.Add($摘要) }
        }

        if ($null -eq $缓存.PSObject.Properties['图站记录']) {
            $缓存 | Add-Member -NotePropertyName 图站记录 -NotePropertyValue @() -Force
        }
        $有候选 = $false
        for ($序号 = 1; $序号 -le $缓存.results.Count; $序号++) {
            $候选列表 = @(Get-搜图候选 $缓存.results[$序号 - 1] $批次.最小相似度)
            if (!$候选列表.Count) { continue }
            $有候选 = $true
            $单条 = $结果.PSObject.Copy()
            $单条.结果序号 = $序号
            $单条.相似度 = $候选列表[0].相似度
            Invoke-单条匹配 $单条 $候选列表 $缓存 $缓存路径 $相对路径 $目录 $本地信息 $批次
        }
        if ($有候选) { return }
        $结果.状态 = '未匹配'
        $结果.说明 = '没有达到相似度要求且受支持的图站。'
    }
    catch { $结果.说明 = $_.Exception.Message }
    $结果
}

function Invoke-单条匹配 {
    param($结果, $候选列表, $缓存, $缓存路径, $相对路径, $目录, $本地信息, $批次)

    try {
        $策略 = "$($批次.最小相似度)|$($批次.最小宽度)|$($批次.最小高度)|$($结果.结果序号)|$相对路径"
        $旧策略 = $策略
        if ($批次.最小宽度 -ne $批次.最小高度) { $策略 = "EXIF|$策略" }
        $有未完成多页作品 = $false
        foreach ($候选 in $候选列表) {
            $候选缓存 = Get-图站候选缓存 $缓存 $候选 $策略
            if (!$候选缓存 -and $策略 -ne $旧策略 -and $候选.图站 -eq 'Pixiv' -and
                (Get-图站候选缓存 $缓存 $候选 $旧策略).页数 -gt 1) { $有未完成多页作品 = $true; break }
            if ($候选.图站 -eq 'Pixiv' -and $候选缓存.页数 -gt 1 -and
                @($候选缓存.已完成页).Count -lt $候选缓存.页数) { $有未完成多页作品 = $true; break }
        }
        $记录组 = @(Get-已有原图 $缓存 $相对路径 $目录 $批次.最小相似度 $本地信息 $批次.最小宽度 $批次.最小高度 $结果.结果序号)
        $原归档数 = @($缓存.归档 | Where-Object { $_.源文件 -eq $相对路径 -and $_.结果序号 -eq $结果.结果序号 }).Count
        if ($记录组.Count -and $记录组.Count -eq $原归档数 -and !$有未完成多页作品) { $结果.状态 = '已存在' }
        else {
            $记录组 = @()
            $失败说明 = [Collections.Generic.List[string]]::new()
            $有未解决候选 = $false
            foreach ($候选 in $候选列表) {
                $候选 | Add-Member -NotePropertyName 结果序号 -NotePropertyValue $结果.结果序号
                $候选缓存 = Get-图站候选缓存 $缓存 $候选 $策略
                $候选说明 = ''
                $已完成页 = [int[]]@()
                $旧归档组 = @()
                if ($候选缓存) {
                    $旧归档组 = @(Get-已有原图 $候选缓存 $相对路径 $目录 $批次.最小相似度 $本地信息 $批次.最小宽度 $批次.最小高度 $结果.结果序号)
                    $缺失页 = @($候选缓存.归档组 | Where-Object { $_ -and $_.文件名 -notin $旧归档组.文件名 } | ForEach-Object { [int]$_.页码 })
                    $候选缓存.归档组 = $旧归档组
                    $已完成页 = [int[]]@($候选缓存.已完成页 | Where-Object { $null -ne $_ -and $_ -notin $缺失页 })
                    if ($旧归档组.Count) { $记录组 = $旧归档组 }
                    $已有完整结果 = $候选缓存.页数 -gt 0 -and $已完成页.Count -ge $候选缓存.页数
                    if ($已有完整结果 -and $记录组.Count) { break }
                    if ($已有完整结果 -and $候选缓存.状态 -eq '无更大图') { continue }
                    if ($候选缓存.状态 -eq 'HTTP404' -and ($已有完整结果 -or !$候选缓存.页数)) {
                        $失败说明.Add($候选缓存.说明)
                        continue
                    }
                }
                $有未解决候选 = $true
                Write-Verbose "尝试 $($候选.图站) 作品 $($候选.编号)，相似度 $($候选.相似度)%。"
                $网络重试秒 = 1L
                $写页缓存 = {
                    param($归档项, $完成组, $总页数, $说明组)
                    $说明 = $说明组 -join '；'
                    $状态 = if ($归档项) { '已下载' } elseif ($说明 -match 'HTTP404\|') { 'HTTP404' } elseif (!$说明组.Count) { '无更大图' } else { '访问失败' }
                    Save-图站候选缓存 $缓存 $缓存路径 $候选 $策略 $状态 $说明 $归档项 ([int[]]$完成组) $总页数
                }
                while ($true) {
                    try {
                        $批次.客户端.日志上下文.重试次数 = $网络重试秒 - 1
                        $下载结果 = Save-候选原图 $批次.客户端 $候选 $本地信息 $相对路径 $目录 $批次.最小宽度 $批次.最小高度 $已完成页 $写页缓存
                        $记录组 = $旧归档组 + @($下载结果.归档组)
                        $候选说明 = [string]$下载结果.说明
                        if ($候选说明) {
                            $失败说明.Add($候选说明)
                            Write-Verbose $候选说明
                        }
                        $候选缓存 = Get-图站候选缓存 $缓存 $候选 $策略
                        if ($候选缓存.归档组) { $记录组 = @($候选缓存.归档组 | Where-Object { $_ }) }
                        $完成数 = @($候选缓存.已完成页).Count
                        if ($下载结果.页数 -gt 0 -and $完成数 -ge $下载结果.页数) {
                            $状态 = if ($记录组.Count) { '已下载' } else { '无更大图' }
                            Save-图站候选缓存 $缓存 $缓存路径 $候选 $策略 $状态 $候选说明 $记录组 $候选缓存.已完成页 $下载结果.页数
                        }
                        break
                    }
                    catch {
                        if (Test-瞬态网络错误 $_.Exception) {
                            $原因 = $_.Exception.GetBaseException().Message -replace '\s+', ' '
                            $提示 = "$($候选.图站) $($候选.编号) 等待 $网络重试秒 秒后重试：$原因"
                            if ($批次.更新状态) { & $批次.更新状态 $提示 }
                            else { Write-Progress -Activity 'SauceNao 搜索下载' -Status $提示 }
                            Write-Verbose $提示
                            Start-Sleep -Seconds $网络重试秒
                            $网络重试秒++
                            continue
                        }
                        $说明 = "$($候选.图站) $($候选.编号)：$($_.Exception.Message)"
                        $候选说明 = $说明
                        $失败说明.Add($说明)
                        $状态码 = Get-HTTP错误状态 $_.Exception
                        if ($状态码 -eq 404 -or $_.Exception.Message -like 'HTTP404|*') {
                            $404说明 = $说明 -replace '^.*?HTTP404\|', ''
                            try { Save-图站候选缓存 $缓存 $缓存路径 $候选 $策略 'HTTP404' $404说明 $null $已完成页 0 }
                            catch { Write-Verbose "写入HTTP404缓存失败：$($_.Exception.Message)" }
                        }
                        Write-Verbose $失败说明[-1]
                        break
                    }
                }
                if ($记录组.Count) { break }
            }
            $结果.说明 = if ($记录组.Count) { $候选说明 } else { $失败说明 -join '；' }
            if (!$记录组.Count) {
                if (!$失败说明.Count -and !$有未解决候选) {
                    $结果.状态 = '无更大图'
                    $结果.说明 = '当前策略下的图站结果已缓存，均未找到合格版本。'
                }
                elseif (!$失败说明.Count) {
                    $结果.状态 = '无更大图'
                    $结果.说明 = '候选均未满足最低宽高或版本增大条件。'
                }
                else {
                    $结果.状态 = '失败'
                }
                return $结果
            }
            $结果.状态 = '已下载'
            $缓存.归档 = @($缓存.归档 | Where-Object { $_.源文件 -ne $相对路径 -or $_.结果序号 -ne $结果.结果序号 }) + $记录组
            try { Save-搜索缓存 $缓存路径 $缓存 }
            catch { Write-Warning "已保存原图，但未能更新缓存：$($_.Exception.Message)" }
        }
        $首条记录 = $记录组[0]
        $结果.图站 = $首条记录.图站
        $结果.相似度 = $首条记录.相似度
        $结果.作品地址 = $首条记录.作品地址
        $结果.原图宽度 = $首条记录.宽度
        $结果.原图高度 = $首条记录.高度
        $结果.输出文件 = @($记录组 | ForEach-Object { [IO.Path]::Combine($目录, $_.文件名) }) -join '；'
    }
    catch { $结果.说明 = $_.Exception.Message }
    $结果
}

function ConvertTo-单行结果 {
    param($结果)

    $字段 = [Collections.Generic.List[string]]::new()
    $字段.Add("$($结果.状态) | $($结果.源文件)")
    if ($结果.结果序号) { $字段.Add("结果=$($结果.结果序号)") }
    if ($null -ne $结果.本地宽度 -and $null -ne $结果.本地高度) {
        $字段.Add("本地=$($结果.本地宽度)x$($结果.本地高度)")
    }
    if ($结果.图站) { $字段.Add("图站=$($结果.图站)") }
    if ($null -ne $结果.相似度) { $字段.Add("相似度=$($结果.相似度)%") }
    if ($null -ne $结果.原图宽度 -and $null -ne $结果.原图高度) {
        $字段.Add("原图=$($结果.原图宽度)x$($结果.原图高度)")
    }
    if ($结果.输出文件) { $字段.Add("输出=$($结果.输出文件)") }
    if ($结果.说明) { $字段.Add("说明=$(($结果.说明 -replace '[\r\n\t]+', ' ').Trim())") }
    $字段 -join ' | '
}

function Save-SauceNAO原图 {
    <#
    .SYNOPSIS
    使用 SauceNAO 批量搜索本地图片并下载符合条件的版本，自动记忆参数。

    .DESCRIPTION
    每条相似度达标且有受支持图站的搜索结果独立处理。只在同一条结果内去重和换站，首个图站保存合格图片后就处理下一条结果。不会跨结果比较大小或合并下载。

    接受目录、图片文件或两者混合的路径数组。默认递归扫描指定目录，依完整路径顺序逐张处理图片，每张处理完成后立即开始下一张。默认以最低 85% 的相似度筛选 SauceNAO 结果，按相似度从高到低尝试 Pixiv、Danbooru、Gelbooru、yande.re、Konachan 和 Safebooru 的公开原图接口。

    实际宽度和高度均须达到指定下限。在此基础上，总像素数大于本地图，或者总像素数相同但实际文件字节数更多，才视为合格。每个候选作品会检查其可用页面；Pixiv 索引名含 pN 时只检查命中页，未提供命中页码时逐页检查并下载所有合格页面，页面进度按页缓存以支持续跑。候选缓存会保留已下载结果；失败记录只保留确认无更大图和明确返回 HTTP 404 的结果，HTTP 429、HTTP 521及其他未知错误不缓存，后续运行会重新尝试。源文件始终只读。输出保留源目录层级，不覆盖不同内容的同名文件。重复运行可复用搜索缓存，已有下载也必须符合当前条件。

    .PARAMETER 源路径
    一个或多个已有的本地目录或图片文件路径，支持位置参数 0，按字面匹配而不展开通配符。目录输入保留其下的子目录结构，直接指定的文件输出到目标目录根层。重复文件只处理一次，归档位置由首次匹配它的源路径决定。显式指定的源路径不能与目标目录相同，也不能位于目标目录内。显式指定的值会被记住，后续省略时自动使用。

    .PARAMETER 目标目录
    保存更大图片及搜索缓存的目录，支持位置参数 1。需要写入时自动创建。允许位于源目录下，扫描时会排除该目标子目录。显式指定的值会被记住，后续省略时自动使用。

    .PARAMETER 密钥
    SauceNAO API Key，接受普通字符串。显式指定时立即转换为 SecureString，并通过当前 Windows 用户的 DPAPI 加密记忆；省略时优先读取 SAUCENAO_API_KEY 环境变量，其次使用已记忆的密钥。不将明文密钥写入设置或缓存。直接将字面量写在命令行中可能留在命令历史里。

    .PARAMETER 每31秒最多搜索次数
    每个 31 秒共享窗口允许发起的新 SauceNAO 搜索次数，必须是正整数，首次默认 4。显式指定的值会被记住；达到次数后自动等待窗口释放。

    .PARAMETER 最小相似度
    接受的 SauceNAO 最低相似度百分比，范围为 0 至 100，首次默认 85。显式指定的值会被记住。降低阈值可能增加误匹配。

    .PARAMETER 最小宽度
    要保存的图片的最低宽度，单位为像素。接受非负整数，首次默认 0 表示不限制宽度。显式指定的值会被记住，恰好达到下限也符合宽度条件。

    .PARAMETER 最小高度
    要保存的图片的最低高度，单位为像素。接受非负整数，首次默认 0 表示不限制高度。显式指定的值会被记住，恰好达到下限也符合高度条件。

    .PARAMETER 不递归
    只扫描指定目录当前层级的图片，不扫描子目录。不影响直接指定的文件。显式传入时会记住开关状态；使用 -不递归:$false 可恢复递归。

    .PARAMETER 刷新搜索
    不复用此前保存的搜索结果，重新调用 SauceNAO，会再次消耗额度。同一批次中内容相同的图片仍复用本批成功查询的结果。

    .EXAMPLE
    Save-SauceNAO原图 -源路径 'D:\待找回' -目标目录 'D:\原图结果' -最小宽度 1920 -最小高度 1080

    已设置 SAUCENAO_API_KEY 环境变量时，处理全部图片，只保留宽度至少为 1920 且高度至少为 1080 像素的更大版本。

    .EXAMPLE
    $密钥 = Read-Host 'SauceNAO API Key'
    Save-SauceNAO原图 'D:\待找回' 'D:\原图结果' -密钥 $密钥 -Verbose

    读取普通字符串密钥并批量处理，显示候选尝试和拒绝详情。Read-Host 输入会显示在屏幕上。

    .EXAMPLE
    Save-SauceNAO原图 -源路径 @('D:\图片\封面.jpg', 'E:\收藏\插画.png') -目标目录 'D:\原图结果' -密钥 $密钥

    只处理列出的两张图片，将符合条件的版本保存到目标目录根层；密钥变量需提前赋值。

    .EXAMPLE
    $结果 = Save-SauceNAO原图 'D:\待找回' 'D:\原图结果' -最小相似度 90
    $结果 | Where-Object { $_ -match '^失败 \|' }

    已设置 SAUCENAO_API_KEY 环境变量时，批量下载并筛出失败行。

    .EXAMPLE
    Save-SauceNAO原图 'D:\待找回' 'D:\原图结果' -密钥 $密钥 -刷新搜索 -不递归

    重新搜索当前层级的所有图片；密钥变量需提前赋值。

    .EXAMPLE
    Save-SauceNAO原图 'D:\待找回' 'D:\原图结果' -WhatIf

    预览本次批量操作，不上传图片、不下载文件、不写缓存。

    .INPUTS
    None
    不接受管道输入。

    .OUTPUTS
    System.String
    每条可处理的搜索结果独立输出一行，包含状态、源文件、原始结果序号（从 1 开始）、尺寸、相似度和可用的图站、输出路径或说明。没有可用候选或搜索本身失败时，按源文件输出一行。

    .NOTES
    请求失败时自动向目标目录的 .SauceNAO\错误日志.jsonl 追加记录，无需 -Verbose。每次失败单独记录，重试成功也不删除。首次请求的重试次数为 0。日志不参与缓存判断，不保存请求表单、图片或明文 API Key。

    需要 Windows 和 PowerShell 7.4 或更高版本，不依赖 Python。WebP、AVIF、HEIC 和 HEIF 的读取能力取决于系统图像解码器，多帧图片按第一帧处理。

    除 -刷新搜索 和 PowerShell 通用参数外，显式指定的参数会自动记忆，后续省略时使用上次值。-不递归 也会记住显式开关状态，可用 -不递归:$false 记住关闭。

    每 31 秒最多发起的搜索次数由 -每31秒最多搜索次数 决定，首次默认 4。缓存命中不占用额度。SauceNAO 搜索的 HTTP 错误中，仅 401、402、403 和明确表示每日额度耗尽的 429 停止批次。其他 HTTP 错误无限重试，首次等待 1 秒，此后每次增加 1 秒，不设上限。每次重试都经过限流器。进度行显示等待时间，-Verbose 显示请求诊断信息。

    SauceNAO 图片级错误会显示在当前图片行并继续处理下一张。API 消息表示短时或每日额度耗尽时，会显示“搜索停止”和具体原因，然后停止批次。

    参数设置保存在当前 Windows 用户的 LocalAppData\SauceNao搜索下载\设置.json。API Key 使用当前用户 DPAPI 加密后保存；更改 Windows 用户后需重新输入密钥。-WhatIf 不保存新设置。

    实际搜索会将最长边不超过 1024 像素的首帧 JPEG 样本上传给 SauceNAO，上传名为 image.jpg。Pixiv 报错中的作品 URL 为 https://www.pixiv.net/artworks/<作品ID>；模块读取页面列表使用 https://www.pixiv.net/ajax/illust/<作品ID>/pages。仅处理允许上传和下载的图片。

    总像素数指实际宽度乘以实际高度；文件字节数只用于总像素数相同的情况。更大不代表画质更清晰，也不保证是全部图站中最大的版本。每次搜索请求 16 条结果，单张下载上限为 128 MiB，不绕过登录、付费或人机验证。

    搜索样本按可读取的 EXIF 方向旋转或镜像，原图筛选使用显示宽高。旧缓存的样本方向与当前不一致时自动重新搜索。

    缓存位于目标目录的 .SauceNAO\搜索缓存。普通重跑会复用包括未命中在内的成功搜索响应；需要更新索引结果时使用 -刷新搜索。SauceNAO 密钥或额度受限时停止批次，恢复后可重新执行。

    .LINK
    https://saucenao.com/user.php?page=search-api
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Position = 0)][ValidateNotNullOrEmpty()][string[]]$源路径,
        [Parameter(Position = 1)][ValidateNotNullOrEmpty()][string]$目标目录,
        [string]$密钥,
        [ValidateRange(1, 20)][int]$每31秒最多搜索次数,
        [ValidateRange(0, 100)][double]$最小相似度,
        [ValidateRange(0, 2147483647)][int]$最小宽度,
        [ValidateRange(0, 2147483647)][int]$最小高度,
        [switch]$不递归 = $false,
        [switch]$刷新搜索
    )

    $ErrorActionPreference = 'Stop'
    $参数记忆 = Get-用户设置
    $设置 = $参数记忆.值
    $绑定参数 = $PSBoundParameters
    foreach ($名称 in @('源路径', '目标目录', '每31秒最多搜索次数', '最小相似度', '最小宽度', '最小高度')) {
        if ($绑定参数.ContainsKey($名称)) { $设置 | Add-Member -NotePropertyName $名称 -NotePropertyValue $绑定参数[$名称] -Force }
    }
    if ($绑定参数.ContainsKey('不递归')) { $设置 | Add-Member -NotePropertyName 不递归 -NotePropertyValue ([bool]$不递归) -Force }
    $安全密钥 = $null
    if ($绑定参数.ContainsKey('密钥')) {
        $安全密钥 = ConvertTo-SecureString $密钥 -AsPlainText -Force
        $设置 | Add-Member -NotePropertyName 加密密钥 -NotePropertyValue ($安全密钥 | ConvertFrom-SecureString) -Force
    }
    if ($设置.PSObject.Properties['密钥']) { $设置.PSObject.Properties.Remove('密钥') }
    if (!$参数记忆.值.源路径 -and !$绑定参数.ContainsKey('源路径')) { throw '首次运行必须提供 -源路径。' }
    if (!$参数记忆.值.目标目录 -and !$绑定参数.ContainsKey('目标目录')) { throw '首次运行必须提供 -目标目录。' }
    if (!$绑定参数.ContainsKey('源路径')) { $源路径 = [string[]]$设置.源路径 }
    if (!$绑定参数.ContainsKey('目标目录')) { $目标目录 = [string]$设置.目标目录 }
    if (!$绑定参数.ContainsKey('每31秒最多搜索次数')) {
        $每31秒最多搜索次数 = if ($null -ne $设置.每31秒最多搜索次数) { [int]$设置.每31秒最多搜索次数 } else { 4 }
    }
    if (!$绑定参数.ContainsKey('最小相似度')) { $最小相似度 = if ($null -ne $设置.最小相似度) { [double]$设置.最小相似度 } else { 85.0 } }
    if (!$绑定参数.ContainsKey('最小宽度')) { $最小宽度 = if ($null -ne $设置.最小宽度) { [int]$设置.最小宽度 } else { 0 } }
    if (!$绑定参数.ContainsKey('最小高度')) { $最小高度 = if ($null -ne $设置.最小高度) { [int]$设置.最小高度 } else { 0 } }
    if (!$绑定参数.ContainsKey('密钥') -and ![string]::IsNullOrWhiteSpace($env:SAUCENAO_API_KEY)) {
        $安全密钥 = ConvertTo-SecureString $env:SAUCENAO_API_KEY.Trim() -AsPlainText -Force
        $设置 | Add-Member -NotePropertyName 加密密钥 -NotePropertyValue ($安全密钥 | ConvertFrom-SecureString) -Force
    }
    elseif (!$绑定参数.ContainsKey('密钥') -and $设置.加密密钥) {
        try { $安全密钥 = ConvertTo-SecureString $设置.加密密钥 -ErrorAction Stop }
        catch { Write-Warning '保存的密钥不能由当前 Windows 用户解密，请重新使用 -密钥 指定。' }
    }
    if (!$绑定参数.ContainsKey('不递归')) { $不递归 = [bool]$设置.不递归 }
    $设置 | Add-Member -NotePropertyName 不递归 -NotePropertyValue ([bool]$不递归) -Force
    $目标目录 = Get-规范目录路径 ($PSCmdlet.GetUnresolvedProviderPathFromPSPath($目标目录))
    if ([IO.File]::Exists($目标目录)) { throw "目标目录是一个文件：$目标目录" }
    $目标前缀 = $目标目录.TrimEnd('\', '/') + [IO.Path]::DirectorySeparatorChar
    $格式 = $script:图片扩展名
    $输入图片 = [Collections.Generic.Dictionary[string, object]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($路径 in $源路径) {
        $来源 = Get-Item -LiteralPath $路径 -Force
        if ($来源 -isnot [IO.FileSystemInfo]) { throw "源路径必须是文件系统路径：$路径" }
        $完整路径 = Get-规范目录路径 $来源.FullName
        if ($完整路径 -eq $目标目录 -or $完整路径.StartsWith($目标前缀, [StringComparison]::OrdinalIgnoreCase)) {
            throw "源路径不能与目标目录相同或位于目标目录内：$路径"
        }
        if ($来源 -is [IO.DirectoryInfo]) {
            $候选文件 = Get-ChildItem -LiteralPath $完整路径 -File -Recurse:(!$不递归) -Force -Attributes !ReparsePoint |
                Where-Object { $_.Extension -in $格式 -and !$_.FullName.StartsWith($目标前缀, [StringComparison]::OrdinalIgnoreCase) }
        }
        else {
            if ($来源.Extension -notin $格式 -or ($来源.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                throw "源路径不是受支持的普通图片文件：$路径"
            }
            $候选文件 = $来源
        }
        foreach ($文件 in $候选文件) {
            if ($输入图片.ContainsKey($文件.FullName)) { continue }
            $相对路径 = if ($来源 -is [IO.DirectoryInfo]) { $文件.FullName.Substring($完整路径.Length).TrimStart('\', '/') } else { $文件.Name }
            $输入图片.Add($文件.FullName, [pscustomobject]@{ 图片 = $文件; 相对路径 = $相对路径 })
        }
    }
    $图片列表 = @($输入图片.Keys | Sort-Object)
    $数量 = $图片列表.Count
    $设置 | Add-Member -NotePropertyName 源路径 -NotePropertyValue ([string[]]$源路径) -Force
    $设置 | Add-Member -NotePropertyName 目标目录 -NotePropertyValue $目标目录 -Force
    $设置 | Add-Member -NotePropertyName 每31秒最多搜索次数 -NotePropertyValue $每31秒最多搜索次数 -Force
    $设置 | Add-Member -NotePropertyName 最小相似度 -NotePropertyValue $最小相似度 -Force
    $设置 | Add-Member -NotePropertyName 最小宽度 -NotePropertyValue $最小宽度 -Force
    $设置 | Add-Member -NotePropertyName 最小高度 -NotePropertyValue $最小高度 -Force
    if (!$数量) { Write-Verbose '未发现支持的图片。'; return }
    if (!$PSCmdlet.ShouldProcess($目标目录, "使用 SauceNAO 搜索 $数量 张图片的缩略样本并保存符合条件的版本")) { return }
    Save-用户设置 $参数记忆.路径 $设置
    $批次 = @{
        目标目录 = $目标目录
        缓存目录 = [IO.Path]::Combine($目标目录, '.SauceNAO', '搜索缓存')
        密钥 = $安全密钥
        每31秒最多搜索次数 = $每31秒最多搜索次数
        最小相似度 = $最小相似度
        最小宽度 = $最小宽度
        最小高度 = $最小高度
        不递归 = [bool]$不递归
        刷新搜索 = $刷新搜索
        已刷新 = [Collections.Generic.HashSet[string]]::new()
        更新状态 = { param($状态) Write-Progress -Activity 'SauceNao 搜索下载' -Status "[$($script:当前序号)/$($script:总数量)] $状态" }
        客户端 = New-图像客户端
    }
    $script:当前序号 = 0
    $script:总数量 = $数量
    try {
        for ($索引 = 0; $索引 -lt $数量; $索引++) {
            $script:当前序号 = $索引 + 1
            $输入项 = $输入图片[$图片列表[$索引]]
            $图片 = $输入项.图片
            Write-Progress -Activity 'SauceNao 搜索下载' -Status "[$($索引 + 1)/$数量] $($图片.Name)" -PercentComplete (100 * $索引 / $数量)
            Invoke-单图找回 $图片 $输入项.相对路径 $批次 | ForEach-Object {
                $结果 = $_
                ConvertTo-单行结果 $结果
            }
            if ($结果.状态 -eq '搜索停止') { break }
        }
    }
    finally {
        if ($批次.客户端) { $批次.客户端.Dispose() }
        Write-Progress -Activity 'SauceNao 搜索下载' -Completed
    }
}

Export-ModuleMember -Function Save-SauceNAO原图, Remove-小尺寸图片, Remove-重复文件, Remove-指定方向图片