Add-Type -AssemblyName PresentationCore

$script:图片扩展名 = '.jpg', '.jpeg', '.jfif', '.png', '.bmp', '.gif', '.webp', '.tiff', '.tif', '.avif', '.heic', '.heif'

function Test-支持回收站 {
    param([IO.DirectoryInfo]$来源)

    if ($来源.FullName.StartsWith('\\') -or [IO.DriveInfo]::new($来源.Root.FullName).DriveType -eq [IO.DriveType]::Network) { return $false }
    if (!('SauceNao.文件回收' -as [type])) {
        Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace SauceNao {
    public static class 文件回收 {
        [StructLayout(LayoutKind.Sequential)]
        private struct 信息 {
            public int 大小;
            public long 字节;
            public long 数量;
        }
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        private static extern int SHQueryRecycleBin(string 根目录, ref 信息 数据);
        public static bool 可查询(string 根目录) {
            var 数据 = new 信息 { 大小 = Marshal.SizeOf<信息>() };
            return SHQueryRecycleBin(根目录, ref 数据) == 0;
        }
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct 操作参数 {
            public IntPtr 窗口;
            public uint 操作;
            public string 来源;
            public string 目标;
            public ushort 标记;
            public bool 已取消;
            public IntPtr 映射;
            public IntPtr 标题;
        }
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        private static extern int SHFileOperation(ref 操作参数 参数);
        public static void 回收(string 路径) {
            const ushort 允许撤销 = 0x40, 永久删除警告 = 0x4000, 不重复确认 = 0x10, 静默 = 4;
            var 参数 = new 操作参数 {
                操作 = 3, 来源 = 路径 + "\0\0",
                标记 = 允许撤销 | 永久删除警告 | 不重复确认 | 静默
            };
            int 结果 = SHFileOperation(ref 参数);
            if (参数.已取消) throw new OperationCanceledException("已取消删除。");
            if (结果 != 0) throw new InvalidOperationException("Windows 回收失败，错误码：" + 结果 + "。");
        }
    }
}
'@
    }
    [SauceNao.文件回收]::可查询($来源.Root.FullName)
}

function Test-文件内容相同 {
    param([IO.Stream]$保留流, [IO.Stream]$候选流)

    if ($保留流.Length -ne $候选流.Length) { return $false }
    $长度 = [int][Math]::Min(65536L, $保留流.Length)
    $保留读取器 = [IO.BinaryReader]::new($保留流, [Text.Encoding]::UTF8, $true)
    $候选读取器 = [IO.BinaryReader]::new($候选流, [Text.Encoding]::UTF8, $true)
    try {
        while ($保留流.Position -lt $保留流.Length) {
            $读取量 = [int][Math]::Min([long]$长度, $保留流.Length - $保留流.Position)
            $保留块 = $保留读取器.ReadBytes($读取量)
            $候选块 = $候选读取器.ReadBytes($读取量)
            if ($保留块.Length -ne $读取量 -or ![Linq.Enumerable]::SequenceEqual($保留块, $候选块)) { return $false }
        }
    }
    finally { $保留读取器.Dispose(); $候选读取器.Dispose() }
    return $true
}

function Remove-重复文件 {
    <#
    .SYNOPSIS
    清理内容逐字节相同的文件，每组自动保留一份。

    .DESCRIPTION
    默认递归比较所有指定目录中的文件，包括空文件。每组优先保留最先包含该内容的输入目录中的一份。同一目录内保留首个成功读取的副本。跳过链接和回收站内文件。无法确认支持回收站时，按输入目录单独确认永久删除。

    .PARAMETER 目录
    按保留优先级排列的目录数组，省略时使用当前目录。重复或重叠的路径只处理一次。

    .PARAMETER 不递归
    只检查指定目录的直接子文件。

    .EXAMPLE
    Remove-重复文件 -目录 'D:\图库','E:\待整理' -WhatIf

    预览跨目录去重结果。两处都有的文件优先保留在 D:\图库。

    .EXAMPLE
    Remove-重复文件 'D:\待整理' -不递归 -Confirm:$false

    仅清理本层重复文件，跳过常规回收确认。
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Position = 0)][ValidateNotNullOrEmpty()][string[]]$目录 = @('.'),
        [switch]$不递归
    )

    $已扫描 = [Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $大小分组 = @{}
    foreach ($路径 in $目录) {
        $来源 = Get-Item -LiteralPath $路径 -Force -ErrorAction Stop
        if ($来源 -isnot [IO.DirectoryInfo] -or ($来源.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "请选择文件夹，不能指定文件或目录链接：$路径"
        }
        $来源状态 = [pscustomobject]@{
            目录 = $来源.FullName
            可回收 = Test-支持回收站 $来源
            已确认永久删除 = $false
        }
        Get-ChildItem -LiteralPath $来源.FullName -File -Recurse:(!$不递归) -Force -Attributes !ReparsePoint |
            Where-Object { $_.FullName -notmatch '\\\$Recycle\.Bin\\' -and $已扫描.Add($_.FullName) } |
            ForEach-Object {
                if (!$大小分组.ContainsKey($_.Length)) {
                    $大小分组[$_.Length] = [Collections.Generic.List[object]]::new()
                }
                $大小分组[$_.Length].Add([pscustomobject]@{ 文件 = $_; 来源 = $来源状态 })
            }
    }

    foreach ($分组 in $大小分组.Values) {
        if ($分组.Count -lt 2) { continue }
        $保留表 = @{}
        foreach ($项目 in $分组) {
            $文件 = $项目.文件
            try {
                $摘要 = (Get-FileHash -LiteralPath $文件.FullName -Algorithm SHA256 -ErrorAction Stop).Hash
                if (!$保留表.ContainsKey($摘要)) {
                    $保留表[$摘要] = $文件
                    continue
                }
                $保留 = $保留表[$摘要]
                $可回收 = $项目.来源.可回收
                $操作 = if ($可回收) { '移入回收站' } else { '永久删除' }
                $描述 = "$($文件.FullName) | 保留=$($保留.FullName)"
                if (!$可回收 -and !$WhatIfPreference) {
                    if (!$项目.来源.已确认永久删除) {
                        $警告 = "无法确认此路径支持回收站。将永久删除 $($项目.来源.目录) 中的重复文件（递归：$(!$不递归)），每组保留一份，无法从回收站还原。"
                        Write-Warning $警告
                        $全部确认 = $全部拒绝 = $false
                        if (!$PSCmdlet.ShouldContinue($警告, '确认永久删除', $true, [ref]$全部确认, [ref]$全部拒绝)) { return }
                        $项目.来源.已确认永久删除 = $true
                    }
                }
                elseif (!$PSCmdlet.ShouldProcess($描述, $操作)) { continue }

                $保留流 = [IO.File]::OpenRead($保留.FullName)
                try {
                    $候选流 = [IO.File]::OpenRead($文件.FullName)
                    try {
                        foreach ($条目 in $保留, $文件) {
                            $修改时间 = $条目.LastWriteTimeUtc
                            $条目.Refresh()
                            if (!$条目.Exists -or $条目.LastWriteTimeUtc -ne $修改时间 -or ($条目.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                                throw '文件已发生变化，未执行清理。'
                            }
                        }
                        if (!(Test-文件内容相同 $保留流 $候选流)) { throw '文件内容不同，未执行清理。' }
                    }
                    finally { $候选流.Dispose() }
                    if ($可回收) {
                        [SauceNao.文件回收]::回收($文件.FullName)
                        "已提交回收 | $描述"
                    }
                    else {
                        [IO.File]::Delete($文件.FullName)
                        "已永久删除 | $描述"
                    }
                }
                finally { $保留流.Dispose() }
            }
            catch { "跳过 | $($文件.FullName) | 说明=$($_.Exception.GetBaseException().Message -replace '[\r\n]+', ' ')" }
        }
    }
}

function Remove-小尺寸图片 {
    <#
    .SYNOPSIS
    按 EXIF 方向校正后的显示尺寸清理宽度或高度低于指定下限的图片，优先移入 Windows 回收站。

    .DESCRIPTION
    默认递归，按首帧实际尺寸判断。图片扩展名的 HTML 页面不受尺寸限制，单独询问，可对伪图片全部确认或全部拒绝。-Confirm:$false 不跳过此确认。网络路径或无法查询回收站的路径会单独警告，确认后才永久删除。跳过重解析点及其他无法解码的文件，不使用搜图设置。

    .PARAMETER 目录
    要检查的目录，按字面路径读取。省略时使用当前目录。支持磁盘根目录、移动磁盘和网络共享。

    .PARAMETER 最小宽度
    宽度严格小于此像素数时回收。省略时沿用上次清理的宽度，首次默认 0。显式传 0 取消宽度限制。宽高至少一项须大于 0。

    .PARAMETER 最小高度
    高度严格小于此像素数时回收。省略时沿用上次清理的高度，首次默认 0。显式传 0 取消高度限制。宽高至少一项须大于 0。

    .PARAMETER 不递归
    只检查当前目录。

    .EXAMPLE
    Remove-小尺寸图片 -最小宽度 1920 -最小高度 1080 -WhatIf

    预览宽度不足 1920 或高度不足 1080 像素的图片，不移动文件。

    .EXAMPLE
    Remove-小尺寸图片 -最小宽度 1920 -最小高度 1080 -Confirm:$false

    核对预览后，用 -Confirm:$false 跳过常规回收确认。永久删除仍需单独确认。

    .EXAMPLE
    Remove-小尺寸图片 'D:\待整理' -最小宽度 0 -最小高度 720 -不递归

    只回收当前目录中高度不足 720 像素的图片。

    .EXAMPLE
    Remove-小尺寸图片 'D:\待整理' -WhatIf

    使用已记忆的清理宽高预览。-WhatIf 不更新记忆。

    .OUTPUTS
    System.String
    每张已回收、永久删除或处理失败的图片输出一行。
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Position = 0)][ValidateNotNullOrEmpty()][string]$目录 = '.',
        [ValidateRange(0, 2147483647)][int]$最小宽度 = 0,
        [ValidateRange(0, 2147483647)][int]$最小高度 = 0,
        [switch]$不递归
    )

    $参数记忆 = Get-用户设置
    if (!$PSBoundParameters.ContainsKey('最小宽度')) { $最小宽度 = [int]$参数记忆.值.清理最小宽度 }
    if (!$PSBoundParameters.ContainsKey('最小高度')) { $最小高度 = [int]$参数记忆.值.清理最小高度 }
    if (!$最小宽度 -and !$最小高度) { throw '请指定大于 0 的最小宽度或最小高度。' }
    Invoke-图片清理 -调用命令 $PSCmdlet -目录 $目录 -最小宽度 $最小宽度 -最小高度 $最小高度 -不递归:$不递归 -参数记忆 $参数记忆
}

function Remove-指定方向图片 {
    <#
    .SYNOPSIS
    按首帧经 EXIF 方向校正的显示宽高清理横图、竖图或方图，优先移入 Windows 回收站。

    .DESCRIPTION
    默认递归，只清理选中的方向。跳过链接、伪图片和无法解码的文件。无法确认支持回收站时，永久删除仍需单独确认。

    .PARAMETER 目录
    要检查的目录，省略时使用当前目录。

    .PARAMETER 方向
    要删除的方向，可多选。横图宽大于高，竖图宽小于高，方图宽高相等。

    .PARAMETER 不递归
    只检查指定目录这一层。

    .EXAMPLE
    Remove-指定方向图片 'D:\待整理' -方向 横图 -WhatIf

    预览待清理的横图。

    .EXAMPLE
    Remove-指定方向图片 -方向 竖图,方图 -不递归 -Confirm:$false

    自动确认回收当前目录中的竖图和方图。
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Position = 0)][ValidateNotNullOrEmpty()][string]$目录 = '.',
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][ValidateSet('横图', '竖图', '方图')][string[]]$方向,
        [switch]$不递归
    )

    Invoke-图片清理 -调用命令 $PSCmdlet -目录 $目录 -方向 $方向 -不递归:$不递归
}

function Invoke-图片清理 {
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [System.Management.Automation.PSCmdlet]$调用命令,
        [string]$目录, [switch]$不递归,
        [int]$最小宽度, [int]$最小高度, [string[]]$方向, $参数记忆
    )

    $来源 = Get-Item -LiteralPath $目录 -Force -ErrorAction Stop
    if ($来源 -isnot [IO.DirectoryInfo] -or ($来源.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw '请选择文件夹，不能指定文件或目录链接。'
    }
    $可回收 = Test-支持回收站 $来源
    $操作 = if ($可回收) { '移入回收站' } else { '永久删除' }
    if (!$可回收 -and !$WhatIfPreference) {
        $条件 = if ($方向) { "方向：$($方向 -join '、')" } else { "最小宽度 $最小宽度，最小高度 $最小高度" }
        $警告 = "无法确认此路径支持回收站。将永久删除 $($来源.FullName) 中符合条件的图片（$条件，递归：$(!$不递归)），无法从回收站还原。"
        Write-Warning $警告
        $全部确认 = $全部拒绝 = $false
        if (!$调用命令.ShouldContinue($警告, '确认永久删除', $true, [ref]$全部确认, [ref]$全部拒绝)) { return }
    }

    if ($参数记忆 -and !$WhatIfPreference -and
        ($参数记忆.值.清理最小宽度 -ne $最小宽度 -or $参数记忆.值.清理最小高度 -ne $最小高度)) {
        $参数记忆.值 | Add-Member -NotePropertyName 清理最小宽度 -NotePropertyValue $最小宽度 -Force
        $参数记忆.值 | Add-Member -NotePropertyName 清理最小高度 -NotePropertyValue $最小高度 -Force
        Save-用户设置 $参数记忆.路径 $参数记忆.值
    }

    $确认所有伪图片 = $拒绝所有伪图片 = $false
    Get-ChildItem -LiteralPath $来源.FullName -File -Recurse:(!$不递归) -Force -Attributes !ReparsePoint |
        Where-Object { $_.Extension -in $script:图片扩展名 -and $_.FullName -notmatch '\\\$Recycle\.Bin\\' } | ForEach-Object {
            $文件 = $_
            try {
                $修改时间 = $文件.LastWriteTimeUtc
                $原大小 = $文件.Length
                $伪图片 = $false
                try {
                    $信息 = Get-图片信息 $文件.FullName -ErrorAction Stop
                    if ($方向) {
                        $图片方向 = if ($信息.宽度 -gt $信息.高度) { '横图' } elseif ($信息.宽度 -lt $信息.高度) { '竖图' } else { '方图' }
                        if ($图片方向 -notin $方向) { return }
                    }
                    elseif ($信息.宽度 -ge $最小宽度 -and $信息.高度 -ge $最小高度) { return }
                    $描述 = "$($文件.FullName) | $($信息.宽度)x$($信息.高度)"
                    if ($方向) { $描述 += " | $图片方向" }
                }
                catch [IO.InvalidDataException] {
                    if ($方向 -or !$_.Exception.Data['伪图片']) { throw }
                    $伪图片 = $true
                    $描述 = "$($文件.FullName) | $($_.Exception.Message -replace '[\r\n]+', ' ')"
                }

                if ($伪图片 -and !$WhatIfPreference) {
                    if (!$调用命令.ShouldContinue("$描述`n是否将此文件$操作？", '确认清理伪图片', $true, [ref]$确认所有伪图片, [ref]$拒绝所有伪图片)) { return }
                }
                elseif (($可回收 -or $WhatIfPreference) -and !$调用命令.ShouldProcess($描述, $操作)) { return }

                $文件.Refresh()
                if (!$文件.Exists -or $文件.LastWriteTimeUtc -ne $修改时间 -or $文件.Length -ne $原大小 -or ($文件.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
                    throw '文件已发生变化，未执行清理。'
                }
                if ($可回收) {
                    [SauceNao.文件回收]::回收($文件.FullName)
                    "已提交回收 | $描述"
                }
                else {
                    [IO.File]::Delete($文件.FullName)
                    "已永久删除 | $描述"
                }
            }
            catch { "跳过 | $($文件.FullName) | 说明=$($_.Exception.GetBaseException().Message -replace '[\r\n]+', ' ')" }
        }
}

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
    if ($来源.HostUrl) { $来源.HostUrl } else { $来源.ReferrerUrl }
}

function Get-首帧方向 {
    param([Windows.Media.Imaging.BitmapFrame]$首帧)

    try { $元数据 = $首帧.Metadata } catch [NotSupportedException] { return 1 }
    if ($元数据) {
        foreach ($查询 in '/app1/ifd/{ushort=274}', '/ifd/{ushort=274}', '/eXIf/ifd/{ushort=274}', '/EXIF/ifd/{ushort=274}') {
            try { $方向 = $元数据.GetQuery($查询) } catch { continue }
            if ($方向 -in 1..8) { return [int]$方向 }
        }
    }
    return 1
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
                else {
                    $来源地址 = Get-文件来源地址 $路径
                    if (!$来源地址) { $来源地址 = '文件未记录' }
                    "来源 URL=$来源地址"
                }
                $异常 = [IO.InvalidDataException]::new("文件内容是 HTML 页面（$标题），不是图片，请重新获取原图。 $定位")
                $异常.Data['伪图片'] = $true
                throw $异常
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
        $方向 = Get-首帧方向 $首帧
        $宽度 = $首帧.PixelWidth
        $高度 = $首帧.PixelHeight
        if ($方向 -ge 5) { $宽度, $高度 = $高度, $宽度 }
        $样本 = $null
        if ($生成样本) {
            $比例 = [Math]::Min(1.0, 1024.0 / [Math]::Max($宽度, $高度))
            $矩阵 = switch ($方向) {
                2 { [Windows.Media.Matrix]::new(-1, 0, 0, 1, 0, 0) }
                3 { [Windows.Media.Matrix]::new(-1, 0, 0, -1, 0, 0) }
                4 { [Windows.Media.Matrix]::new(1, 0, 0, -1, 0, 0) }
                5 { [Windows.Media.Matrix]::new(0, 1, 1, 0, 0, 0) }
                6 { [Windows.Media.Matrix]::new(0, 1, -1, 0, 0, 0) }
                7 { [Windows.Media.Matrix]::new(0, -1, -1, 0, 0, 0) }
                8 { [Windows.Media.Matrix]::new(0, -1, 1, 0, 0, 0) }
                default { [Windows.Media.Matrix]::Identity }
            }
            $矩阵.Scale($比例, $比例)
            $变换 = [Windows.Media.MatrixTransform]::new($矩阵)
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
            $行跨度 = $首帧.PixelWidth * 16
            $首帧.CopyPixels([Windows.Int32Rect]::new(0, $首帧.PixelHeight - 1, $首帧.PixelWidth, 1), [byte[]]::new($行跨度), $行跨度, 0)
        }
        [pscustomobject]@{
            宽度 = $宽度
            高度 = $高度
            像素数 = [long]$宽度 * $高度
            EXIF方向 = $方向
            文件大小 = $文件流.Length
            扩展名 = $扩展名
            样本 = $样本
        }
    }
    finally {
        $文件流.Dispose()
    }
}