<#
.SYNOPSIS
    把一个展开后的 JHenTai 目录打成已签名的 MSIX。

.DESCRIPTION
    流程：stage 目录 → 拷图标 → 渲染 AppxManifest → makepri 生成 resources.pri
          → makeappx pack → signtool sign。

    makeappx / makepri / signtool 来自 Windows SDK；脚本会在常见路径里找。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$AppDir,
    [Parameter(Mandatory)][ValidateSet('arm64', 'x64')][string]$Arch,
    [Parameter(Mandatory)][string]$Version,
    [Parameter(Mandatory)][string]$OutputPath,
    [Parameter(Mandatory)][string]$PfxPath,
    [string]$PfxPassword = $env:MSIX_PFX_PASSWORD,
    [string]$Identity = 'Waximell.JHenTai',
    [string]$Publisher = 'CN=Waximell, C=CN',
    [string]$PublisherDisplay = 'Waximell',
    [string]$DisplayName = 'JHenTai',
    [string]$Description = 'JHenTai - E-Hentai/EXHentai client',
    [string]$ExeName = 'jhentai.exe',
    [string]$WorkDir
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'sdk-tools.ps1')

if ($Version -notmatch '^\d+\.\d+\.\d+\.\d+$') {
    throw "MSIX Version 必须是四段数字，收到：$Version"
}

$expectedMachine = switch ($Arch) { 'arm64' { 0xAA64 } 'x64' { 0x8664 } }

$AppDir = (Resolve-Path $AppDir).Path
$exe = Join-Path $AppDir $ExeName
if (-not (Test-Path $exe)) {
    throw "app 目录里没有 $ExeName：$AppDir`n实际内容：`n" +
    ((Get-ChildItem $AppDir | Select-Object -ExpandProperty Name) -join ', ')
}

$machine = Get-PeMachine $exe
if ($machine -ne $expectedMachine) {
    throw ("exe 架构不符：期望 0x{0:X4}（{1}），实际 0x{2:X4} —— 拿错目录了？" -f $expectedMachine, $Arch, $machine)
}

if (-not (Test-Path $PfxPath)) { throw "找不到签名证书: $PfxPath" }
if ([string]::IsNullOrEmpty($PfxPassword)) { throw 'PfxPassword 为空：检查 GitHub Secret MSIX_PFX_PASSWORD 是否已设置' }

if (-not $WorkDir) { $WorkDir = Join-Path ([IO.Path]::GetTempPath()) "msix-$Arch-$(Get-Random)" }
$stage = Join-Path $WorkDir 'stage'
if (Test-Path $WorkDir) { Remove-Item $WorkDir -Recurse -Force -ErrorAction SilentlyContinue }
New-Item -ItemType Directory -Force -Path $stage | Out-Null

Write-Host "== [$Arch] stage: $stage"
Copy-Item -Path (Join-Path $AppDir '*') -Destination $stage -Recurse -Force

# 图标
$assetsSrc = Join-Path $PSScriptRoot 'assets'
if (-not (Test-Path $assetsSrc)) { throw "找不到图标目录: $assetsSrc（先跑 make-assets.ps1）" }
$assetsDst = Join-Path $stage 'Assets'
New-Item -ItemType Directory -Force -Path $assetsDst | Out-Null
Copy-Item -Path (Join-Path $assetsSrc '*.png') -Destination $assetsDst -Force
Write-Host "   图标: $((Get-ChildItem $assetsDst -Filter *.png).Count) 个"

# Manifest
$template = Get-Content (Join-Path $PSScriptRoot 'AppxManifest.template.xml') -Raw -Encoding utf8
$manifest = $template
$manifest = $manifest.Replace('{{IDENTITY}}', $Identity)
$manifest = $manifest.Replace('{{PUBLISHER}}', $Publisher)
$manifest = $manifest.Replace('{{PUBLISHER_DISPLAY}}', $PublisherDisplay)
$manifest = $manifest.Replace('{{DISPLAYNAME}}', $DisplayName)
$manifest = $manifest.Replace('{{DESCRIPTION}}', $Description)
$manifest = $manifest.Replace('{{VERSION}}', $Version)
$manifest = $manifest.Replace('{{ARCH}}', $Arch)
$manifest = $manifest.Replace('{{EXE}}', $ExeName)
Set-Content -Path (Join-Path $stage 'AppxManifest.xml') -Value $manifest -Encoding utf8 -NoNewline
Write-Host "   Identity: $Identity / $Version / $Arch / $Publisher"

# resources.pri（任务栏 / 开始菜单找 targetsize 与 altform 图标全靠它）
function Invoke-PriTool {
    param([string]$Exe, [string[]]$Arguments, [string]$LogTag)
    $tag = "$LogTag-$([guid]::NewGuid().ToString('N'))"
    $outFile = Join-Path $env:TEMP "$tag.out.txt"
    $errFile = Join-Path $env:TEMP "$tag.err.txt"
    $proc = Start-Process -FilePath $Exe -ArgumentList $Arguments -NoNewWindow -Wait -PassThru `
        -RedirectStandardOutput $outFile -RedirectStandardError $errFile
    return [pscustomobject]@{
        ExitCode = $proc.ExitCode
        Output   = @(Get-Content $outFile, $errFile -ErrorAction SilentlyContinue | Select-Object -Last 20)
    }
}

$makePri = Find-SdkTool 'makepri.exe'
Write-Host "   makepri: $makePri"
$genCfg = Join-Path $WorkDir 'priconfig.generated.xml'
$gen = Invoke-PriTool -Exe $makePri -Arguments @('createconfig', '/cf', $genCfg, '/dq', 'en-US', '/o') -LogTag 'makepri-createconfig'
if ($gen.ExitCode -ne 0 -or -not (Test-Path $genCfg)) {
    $gen.Output | ForEach-Object { Write-Host "     createconfig> $_" }
    throw "makepri createconfig 失败（exit $($gen.ExitCode)）"
}

$priFile = Join-Path $stage 'resources.pri'
$res = Invoke-PriTool -Exe $makePri -Arguments @('new', '/pr', $stage, '/cf', $genCfg, '/of', $priFile, '/in', $Identity, '/o') -LogTag 'makepri-new'
if ($res.ExitCode -ne 0) {
    $res.Output | ForEach-Object { Write-Host "     makepri> $_" }
    throw "makepri new 失败（exit $($res.ExitCode)）"
}
if (-not (Test-Path $priFile)) { throw 'makepri 没有生成 resources.pri' }
Write-Host "   resources.pri: $('{0:N0}' -f ((Get-Item $priFile).Length)) B"

# 打包
$makeAppx = Find-SdkTool 'makeappx.exe'
if (-not $OutputPath.EndsWith('.msix')) { throw "OutputPath 必须以 .msix 结尾: $OutputPath" }
$outDir = Split-Path -Parent $OutputPath
if ($outDir) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
if (Test-Path $OutputPath) { Remove-Item $OutputPath -Force }
Write-Host "== [$Arch] makeappx pack"
& $makeAppx pack /d $stage /p $OutputPath /o
if ($LASTEXITCODE -ne 0) { throw "makeappx pack 失败（exit $LASTEXITCODE）" }
Write-Host "   未签名包: $('{0:N1}' -f ((Get-Item $OutputPath).Length / 1MB)) MB"

# 签名
$signTool = Find-SdkTool 'signtool.exe'
Write-Host "== [$Arch] signtool sign"
& $signTool sign /fd SHA256 /f $PfxPath /p $PfxPassword /a $OutputPath
if ($LASTEXITCODE -ne 0) { throw "signtool sign 失败（exit $LASTEXITCODE）——密码不对或证书已过期？" }

Write-Host "== [$Arch] 完成: $OutputPath ($('{0:N1}' -f ((Get-Item $OutputPath).Length / 1MB)) MB)"
