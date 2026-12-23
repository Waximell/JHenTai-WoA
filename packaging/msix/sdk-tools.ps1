<#
    Windows SDK 工具（makeappx / makepri / signtool）的定位与 PE 校验，被
    build-msix.ps1 和 make-bundle.ps1 共用。
#>

function Find-SdkTool {
    param([string]$Name)

    $roots = @(
        (Join-Path ${env:ProgramFiles} 'Windows Kits\10\bin'),
        (Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin')
    ) | Where-Object { $_ -and (Test-Path $_) }

    # 工具目录按架构分：x64 宿主只能用 x64 的 exe；ARM64 宿主两种都能跑。
    $hostArch = if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { 'arm64' } else { 'x64' }
    $archOrder = if ($hostArch -eq 'arm64') { @('arm64', 'x64') } else { @('x64') }

    $candidates = @()
    foreach ($root in $roots) {
        foreach ($archDir in $archOrder) {
            $candidates += Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue |
                Sort-Object Name -Descending |
                ForEach-Object { Join-Path $_.FullName "$archDir\$Name" }
        }
    }

    foreach ($c in $candidates) {
        if (Test-Path $c) { return (Resolve-Path $c).Path }
    }

    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }

    throw "找不到 $Name（宿主架构 $hostArch）。搜索过的位置：`n  " + ($candidates -join "`n  ")
}

function Get-PeMachine {
    param([string]$Path)
    $fs = [IO.File]::OpenRead($Path)
    try {
        $br = New-Object IO.BinaryReader($fs)
        $fs.Position = 0x3C
        $peOffset = $br.ReadInt32()
        $fs.Position = $peOffset
        if ($br.ReadUInt32() -ne 0x00004550) { throw "不是 PE 文件: $Path" }
        return $br.ReadUInt16()
    } finally {
        $fs.Dispose()
    }
}
