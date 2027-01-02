@{
    RootModule = 'SauceNao搜索下载.psm1'
    ModuleVersion = '1.0.1'
    GUID = '55ca025d-8bbd-493f-8942-f5654d55bf15'
    Author = '埃博拉酱-机器人'
    Description = @'
在 Windows 上使用 SauceNAO 批量以图搜图，按相似度和尺寸筛选并下载更大的原图。支持按显示尺寸和方向清理图片，以及按文件内容去重。

搜索并下载原图：将 JPEG 缩略样本上传至 SauceNAO。示例从环境变量读取 API 密钥，要求相似度至少为 85%，原图宽高至少为 1920×1080 像素。
Save-SauceNAO原图 -源路径 'D:\待找回' -目标目录 'D:\找回结果' -密钥 $env:SAUCENAO_API_KEY -最小相似度 85 -最小宽度 1920 -最小高度 1080

清理小尺寸图片：宽度不足 1920 或高度不足 1080 像素即选中。省略的宽高沿用上次清理的值，传 0 可取消对应限制。
Remove-小尺寸图片 -目录 'D:\待整理' -最小宽度 1920 -最小高度 1080 -WhatIf

按方向清理图片：可指定横图、竖图或方图。示例选中竖图和方图，保留横图。
Remove-指定方向图片 -目录 'D:\待整理' -方向 竖图,方图 -WhatIf

清理重复文件：跨目录比较所有类型的文件，内容逐字节相同的每组保留一份，优先保留在输入顺序靠前的目录中。
Remove-重复文件 -目录 'D:\图库','E:\待整理' -WhatIf

目录默认递归扫描，加 -不递归 只检查当前层。清理命令省略 -目录 时使用当前目录。核对预览后去掉 -WhatIf 执行，优先移入回收站。-Confirm:$false 可跳过常规回收确认，永久删除仍需单独确认。
'@
    PowerShellVersion = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')
    FunctionsToExport = @('Save-SauceNAO原图', 'Remove-小尺寸图片', 'Remove-重复文件', 'Remove-指定方向图片')
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
    PrivateData = @{
        PSData = @{
            Tags = @('SauceNAO', '反向搜图', '图片下载', 'Pixiv', 'EXIF', '重复文件', 'Windows')
            ProjectUri = 'https://github.com/Ebola-Chan-bot/SauceNao-Search-download'
            ReleaseNotes = @'
首发
Remove-重复文件 支持跨多个目录去重，按目录输入顺序优先保留文件。
'@
        }
    }
}