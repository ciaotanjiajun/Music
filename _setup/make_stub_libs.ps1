# 重建 MSVC 合成导入库（msvc_stub_libs）
# 背景：本机没有 Visual Studio / Windows SDK，Rust MSVC 目标的链接阶段缺少 kernel32.lib 等全部导入库。
# 办法：借用 crates 缓存里 windows_x86_64_msvc 自带的巨型合并导入库 windows.0.52.0.lib（MSVC COFF 格式，
#       含全部 Win32 导出），复制并改名成链接器按名查找的各个 .lib。
# 用法：pwsh -File _setup\make_stub_libs.ps1

$ErrorActionPreference = 'Stop'

$proj = Split-Path -Parent $PSScriptRoot
$dst  = Join-Path $proj 'src\rust\vendor\msvc_stub_libs'
if (-not (Test-Path -LiteralPath $dst)) { New-Item -ItemType Directory -Path $dst -Force | Out-Null }

# 需要以 base 库副本形式提供的导入库名（链接器按 /DEFAULTLIB 与 extern 解析时查找）
$names = @(
  'advapi32','avrt','bcrypt','cfgmgr32','combase','crypt32','dbghelp','dwmapi','gdi32','hid','imm32',
  'iphlpapi','kernel32','netapi32','ntdll','ole32','oleaut32','powrprof','propsys','psapi','runtimeobject',
  'secur32','setupapi','shell32','shlwapi','synchronization','user32','userenv','uxtheme','version',
  'windowsapp','winhttp','winmm','ws2_32','wtsapi32'
)

# 1) 找一个可用的 base（优先 crates 缓存原件，其次已改名副本）
$candidates = @()
$cargoHome = if ($env:CARGO_HOME) { $env:CARGO_HOME } else { Join-Path $env:USERPROFILE '.cargo' }
$candidates += (Get-ChildItem -Path (Join-Path $cargoHome 'registry\src') -Recurse -Filter 'windows.0.52.0.lib' -ErrorAction SilentlyContinue | Sort-Object Length -Descending | Select-Object -First 1).FullName
$candidates += (Join-Path $dst 'kernel32.lib')

$base = $candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
if (-not $base) { throw "找不到 base 导入库：既没有 crates 缓存里的 windows.0.52.0.lib，也没有 $dst\kernel32.lib" }
if ((Get-Item -LiteralPath $base).Length -lt 1MB) { throw "base 导入库体积异常：$base" }

Write-Host "base = $base ($([math]::Round((Get-Item -LiteralPath $base).Length/1MB,2)) MB)"

# 2) 逐个复制改名（已存在且大小一致则跳过）
foreach ($n in $names) {
  $target = Join-Path $dst "$n.lib"
  if ((Test-Path -LiteralPath $target) -and ((Get-Item -LiteralPath $target).Length -eq (Get-Item -LiteralPath $base).Length)) {
    Write-Host "skip  $n.lib"
    continue
  }
  Copy-Item -LiteralPath $base -Destination $target -Force
  Write-Host "make  $n.lib"
}

# 3) 合成库（msvcrt.lib / vcruntime140.lib / libcmt.lib / legacy_stdio_definitions.lib）不在此重建：
#    它们由 crt_shim 里的汇编桩 .obj 与 .def 生成的导入库并入，源码包内已保留成品小文件。
Write-Host "`n完成。注意：msvcrt.lib 等合成库需由 crt_shim 产物重新合并，见交接文档。"
