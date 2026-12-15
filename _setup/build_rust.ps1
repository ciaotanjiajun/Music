# Rust 核心构建（S2.1 固化）
#
# 为什么要有这个脚本：交接文档 §4.7 的模板里 `-L native=` 还写着改名前的
# `Downloads\cloud_player\...`，照抄必失败；而且四个环境变量（PATH/RUSTC/
# RUSTFLAGS 里的 linker、linker-flavor、stub 库目录）缺任何一项都会报
# 「linker link.exe not found」或复用坏构建脚本导致的 0xc0000409。
#
# 用法：
#   powershell.exe -File _setup\build_rust.ps1            # 增量构建
#   powershell.exe -File _setup\build_rust.ps1 -Clean     # 先 cargo clean（改过 CRT 桩/依赖后必做）
#   powershell.exe -File _setup\build_rust.ps1 -Deploy    # 构建后覆盖 程序\ 与装机目录
#
# 构建完建议跑一遍 ABI 自检（哈希不可复现，只有符号与行为可证）：
#   cd src && dart run tool\check_dll_exports.dart

param(
  [switch]$Clean,
  [switch]$Deploy
)

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$crate = Join-Path $root 'src\rust'
$rust = 'C:\Users\Admin\Downloads\dev_tools\rust'
$lld = Join-Path $rust 'lib\rustlib\x86_64-pc-windows-msvc\bin\gcc-ld\lld-link.exe'
$stubLibs = Join-Path $crate 'vendor\msvc_stub_libs'

foreach ($p in @($crate, $lld, $stubLibs)) {
  if (-not (Test-Path $p)) { throw "缺少：$p" }
}

$env:Path = (Join-Path $rust 'bin') + ';C:\Windows\System32;C:\Windows;' + $env:Path
$env:RUSTC = Join-Path $rust 'bin\rustc.exe'
$env:RUSTFLAGS = "-C linker=$lld -C linker-flavor=msvc -L native=$stubLibs"

Push-Location $crate
try {
  if ($Clean) {
    Write-Host 'cargo clean ...'
    & cargo clean
    if ($LASTEXITCODE -ne 0) { throw "cargo clean 失败（$LASTEXITCODE）" }
  }
  $sw = [Diagnostics.Stopwatch]::StartNew()
  & cargo build --release
  if ($LASTEXITCODE -ne 0) { throw "cargo build 失败（$LASTEXITCODE）" }
  $sw.Stop()

  $dll = Join-Path $crate 'target\release\music_core.dll'
  if (-not (Test-Path $dll)) { throw "没有产物：$dll" }
  $item = Get-Item $dll
  $md5 = (Get-FileHash $dll -Algorithm MD5).Hash.Substring(0, 8)
  $sha = (Get-FileHash $dll -Algorithm SHA256).Hash.Substring(0, 8)
  Write-Host "built  $($item.Length) B  md5=$md5 sha256=$sha  $([int]$sw.Elapsed.TotalSeconds)s"
  Write-Host 'note: DLL 的哈希每次构建都可能不同（PE 时间戳/PDB 路径），别拿哈希判回归，跑 ABI 自检'

  if ($Deploy) {
    $targets = @(
      (Join-Path $root '程序\music_core.dll'),
      (Join-Path $env:LOCALAPPDATA 'Programs\音乐\music_core.dll')
    )
    foreach ($t in $targets) {
      if (-not (Test-Path (Split-Path -Parent $t))) {
        Write-Host "skip   $t（目录不存在）"
        continue
      }
      Copy-Item $dll $t -Force
      Write-Host "deploy $t  $((Get-FileHash $t -Algorithm MD5).Hash.Substring(0, 8))"
    }
  }
}
finally {
  Pop-Location
}