@{
    RootModule = 'SauceNao搜索下载.psm1'
    ModuleVersion = '1.0.0'
    GUID = '55ca025d-8bbd-493f-8942-f5654d55bf15'
    Author = '埃博拉酱-机器人'
    Description = '在 Windows 上使用 SauceNAO 批量以图搜图，按相似度和尺寸筛选并下载更大的原图。支持按显示尺寸和方向清理图片，以及按文件内容去重。'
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
'@
        }
    }
}