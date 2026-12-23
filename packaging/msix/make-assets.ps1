<#
.SYNOPSIS
    从一张 1024x1024 的源图生成 MSIX 需要的全部图标（含 scale、targetsize、
    altform-unplated、altform-lightunplated 以及 StoreLogo）。

.DESCRIPTION
    源图本身是满幅的（没有额外透明留边），缩放时按 100% 画布大小绘制，不做
    额外缩小或内边距。产物要提交进仓库，CI 不再做缩放。
#>
[CmdletBinding()]
param(
    [string]$Source = (Join-Path $PSScriptRoot '..\..\assets\icon\JHenTai-square.png'),
    [string]$OutDir = (Join-Path $PSScriptRoot 'assets')
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$Source = (Resolve-Path $Source).Path
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Force -Path $OutDir | Out-Null }

$src = [System.Drawing.Image]::FromFile($Source)
Write-Host "源图: $Source ($($src.Width)x$($src.Height))"

function Save-Resized {
    param([System.Drawing.Image]$Image, [int]$Size, [string]$Path)
    $bmp = New-Object System.Drawing.Bitmap $Size, $Size
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
    $g.Clear([System.Drawing.Color]::Transparent)
    $g.DrawImage($Image, 0, 0, $Size, $Size)
    $g.Dispose()
    $bmp.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
}

# 基名文件（manifest 直接引用）
foreach ($base in @(
        @{ Name = 'Square44x44Logo'; Size = 44 },
        @{ Name = 'Square150x150Logo'; Size = 150 },
        @{ Name = 'Square71x71Logo'; Size = 71 }
    )) {
    Save-Resized -Image $src -Size $base.Size -Path (Join-Path $OutDir "$($base.Name).png")
}

# scale 组
foreach ($base in @(
        @{ Name = 'Square44x44Logo'; Size = 44 },
        @{ Name = 'Square150x150Logo'; Size = 150 }
    )) {
    foreach ($scale in @(100, 125, 150, 200, 400)) {
        $px = [int][Math]::Round($base.Size * $scale / 100.0)
        Save-Resized -Image $src -Size $px -Path (Join-Path $OutDir "$($base.Name).scale-$scale.png")
    }
}

# targetsize 组：任务栏 / 开始菜单
foreach ($ts in @(16, 24, 32, 48, 256)) {
    Save-Resized -Image $src -Size $ts -Path (Join-Path $OutDir "Square44x44Logo.targetsize-$ts.png")
    if ($ts -ne 256) {
        Save-Resized -Image $src -Size $ts -Path (Join-Path $OutDir "Square44x44Logo.targetsize-${ts}_altform-unplated.png")
        Save-Resized -Image $src -Size $ts -Path (Join-Path $OutDir "Square44x44Logo.targetsize-${ts}_altform-lightunplated.png")
    }
}

Save-Resized -Image $src -Size 50 -Path (Join-Path $OutDir 'StoreLogo.png')
$src.Dispose()

$files = Get-ChildItem $OutDir -Filter *.png | Sort-Object Name
Write-Host "生成 $($files.Count) 个文件 -> $OutDir"
$files | ForEach-Object { "  {0}  {1}B" -f $_.Name, $_.Length }
