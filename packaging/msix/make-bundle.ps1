<#
.SYNOPSIS
    把同 identity 的多架构 MSIX 组成 .msixbundle 并签名。

.DESCRIPTION
    makeappx bundle 要求目录里的所有 .msix 满足：
      - Identity/Name、Publisher、Version 完全相同；
      - ProcessorArchitecture 互不相同（arm64 + x64）；
      - 都已经签名（bundle 本身再签一次）。
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PackageDir,
    [Parameter(Mandatory)][string]$OutputPath,
    [Parameter(Mandatory)][string]$PfxPath,
    [string]$PfxPassword = $env:MSIX_PFX_PASSWORD
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'sdk-tools.ps1')

if ([string]::IsNullOrEmpty($PfxPassword)) { throw 'PfxPassword 为空：检查 GitHub Secret MSIX_PFX_PASSWORD 是否已设置' }

$PackageDir = (Resolve-Path $PackageDir).Path
$pkgs = @(Get-ChildItem $PackageDir -Filter *.msix)
if ($pkgs.Count -ne 2) { throw "需要正好两个 .msix 才能组 bundle，当前 $($pkgs.Count) 个：$PackageDir" }
Write-Host 'bundle 输入：'
$pkgs | ForEach-Object { "  {0}  {1:N1} MB" -f $_.Name, ($_.Length / 1MB) }

$outDir = Split-Path -Parent $OutputPath
if ($outDir) { New-Item -ItemType Directory -Force -Path $outDir | Out-Null }
if (Test-Path $OutputPath) { Remove-Item $OutputPath -Force }

$work = Join-Path ([IO.Path]::GetTempPath()) "msix-bundle-$(Get-Random)"
$staging = Join-Path $work 'pkgs'
New-Item -ItemType Directory -Force -Path $staging | Out-Null
try {
    $pkgs | ForEach-Object { Copy-Item $_.FullName -Destination $staging -Force }

$makeAppx = Find-SdkTool 'makeappx.exe'
Write-Host '== makeappx bundle'
& $makeAppx bundle /d $staging /p $OutputPath /o
if ($LASTEXITCODE -ne 0) { throw "makeappx bundle 失败（exit $LASTEXITCODE）——通常是两个包的 Name/Publisher/Version 不一致" }

$signTool = Find-SdkTool 'signtool.exe'
Write-Host '== signtool sign'
& $signTool sign /fd SHA256 /f $PfxPath /p $PfxPassword /a $OutputPath
if ($LASTEXITCODE -ne 0) { throw "signtool sign 失败（exit $LASTEXITCODE）" }
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host "== 完成: $OutputPath ($('{0:N1}' -f ((Get-Item $OutputPath).Length / 1MB)) MB)"
