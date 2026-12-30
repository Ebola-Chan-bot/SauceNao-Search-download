@{
    RootModule = 'SauceNao搜索下载.psm1'
    ModuleVersion = '1.0.0'
    GUID = '55ca025d-8bbd-493f-8942-f5654d55bf15'
    Description = '用 SauceNAO 批量搜索图片，下载宽高达标且总像素数更多（或同像素但文件更大）的版本。'
    PowerShellVersion = '7.4'
    CompatiblePSEditions = @('Core')
    FunctionsToExport = @('Save-SauceNAO原图', 'Remove-小尺寸图片', 'Remove-重复文件', 'Remove-指定方向图片')
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()
}