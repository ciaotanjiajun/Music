# 可移植子集编译检查（S2.1）
#
# 目的：Rust 核心里 Win32 部分（smtc/shell/float_lyric/win_a11y）全部由
# `#[cfg(windows)]` 圈起来，非 Windows 平台只编 weapi 加密这条纯 Rust 通路。
# 本机没有 Linux/macOS 工具链，所以用「把 Windows 模块整段摘掉再编」来证明：
# 剩下的部分不依赖任何 Windows 东西，换平台能直接 `cargo build --release`。
#
# 判定四件事：
#   1. 摘掉 Windows 模块后 cargo build --release 成功；
#   2. 依赖树里不再有 `windows` crate；
#   3. 产物 DLL 里有 weapi_encrypt；
#   4. 产物 DLL 里没有 smtc_init（证明确实摘干净了）。
#
# 用法：powershell.exe -File _setup\check_rust_portable.ps1
# 退出码 0 = 通过；非 0 = 失败（会打印原因）。

$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$src  = Join-Path $root 'src\rust'
$out  = Join-Path $env:TEMP 'music_portable_check'
$rustBin = 'C:\Users\Admin\Downloads\dev_tools\rust\bin'
$lld = 'C:\Users\Admin\Downloads\dev_tools\rust\lib\rustlib\x86_64-pc-windows-msvc\bin\gcc-ld\lld-link.exe'
$stubLibs = Join-Path $src 'vendor\msvc_stub_libs'

function Fail($msg) {
  Write-Host "FAIL  $msg"
  exit 1
}

if (-not (Test-Path $src)) { Fail "找不到 Rust 工程：$src" }

# ---- 1. 准备干净副本
if (Test-Path $out) { Remove-Item $out -Recurse -Force }
New-Item -ItemType Directory -Path (Join-Path $out 'src') -Force | Out-Null
Copy-Item (Join-Path $src 'Cargo.lock') $out -Force

# ---- 2. Cargo.toml 去掉 Windows 依赖段
# 显式按 UTF-8 读：Windows PowerShell 5.1 的 Get-Content -Raw 默认按 ANSI 解，
# 中文 description 会被解成乱码再写回，cargo 可能直接报 TOML 解析错。
$toml = [IO.File]::ReadAllText((Join-Path $src 'Cargo.toml'), [Text.Encoding]::UTF8)
$mark = "[target.'cfg(windows)'.dependencies.windows]"
$idx = $toml.IndexOf($mark)
if ($idx -lt 0) { Fail "Cargo.toml 里找不到 Windows 依赖段（结构变了？）" }
$toml = $toml.Substring(0, $idx).TrimEnd() + "`n"
[IO.File]::WriteAllText((Join-Path $out 'Cargo.toml'), $toml, (New-Object Text.UTF8Encoding($false)))

# ---- 3. lib.rs 摘掉四个 Windows 模块声明
$lib = [IO.File]::ReadAllText((Join-Path $src 'src\lib.rs'), [Text.Encoding]::UTF8)
$removed = 0
foreach ($m in 'float_lyric', 'shell', 'smtc', 'win_a11y') {
  $pat = "(?m)^#\[cfg\(windows\)\]\r?\nmod $m;\r?\n"
  if ($lib -notmatch $pat) { Fail "lib.rs 里 $m 不是以 #[cfg(windows)] mod $m; 的形式声明的（结构变了？）" }
  $lib = [Regex]::Replace($lib, $pat, '')
  $removed++
}
[IO.File]::WriteAllText((Join-Path $out 'src\lib.rs'), $lib, (New-Object Text.UTF8Encoding($false)))
Write-Host "portable: 摘掉 $removed 个 Windows 模块，开始编译…"

# ---- 4. 编译（沿用 §4.7 的链接口径；不拷 vendor，直接指过去）
$env:Path = "$rustBin;C:\Windows\System32;C:\Windows;$env:Path"
$env:RUSTC = Join-Path $rustBin 'rustc.exe'
$env:RUSTFLAGS = "-C linker=$lld -C linker-flavor=msvc -L native=$stubLibs"
Push-Location $out
try {
  # PowerShell 5.1 在 ErrorActionPreference=Stop 下，把原生命令的 stderr（cargo 的
  # "Compiling …"）当成错误记录直接抛；这里临时放开，退出码自己判。
  $prevEap = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $log = Join-Path $env:TEMP 'music_portable_check.log'
  & cargo build --release *> $log
  $code = $LASTEXITCODE
  $ErrorActionPreference = $prevEap
  if ($code -ne 0) {
    Get-Content $log -Tail 25 | ForEach-Object { Write-Host $_ }
    Fail "可移植子集编译失败（退出码 $code，完整日志 $log）"
  }

  # ---- 5. 依赖树里不该再有 windows crate
  $ErrorActionPreference = 'Continue'
  $tree = & cargo tree --edges normal 2>&1
  $ErrorActionPreference = $prevEap
  if ($tree | Select-String -Pattern '^\s*windows v0\.58' -Quiet) { Fail "依赖树里仍有 windows 0.58" }

  # ---- 6. 产物符号
  $dll = Join-Path $out 'target\release\music_core.dll'
  if (-not (Test-Path $dll)) { Fail "没有产物：$dll" }
  $bytes = [IO.File]::ReadAllBytes($dll)
  $text = [Text.Encoding]::ASCII.GetString($bytes)
  $hasWeapi = $text.Contains('weapi_encrypt')
  $hasSmtc = $text.Contains('smtc_init')
  if (-not $hasWeapi) { Fail "产物里找不到 weapi_encrypt" }
  if ($hasSmtc) { Fail "产物里仍然有 smtc_init，Windows 模块没摘干净" }

  $h = (Get-FileHash $dll -Algorithm MD5).Hash.Substring(0, 8)
  $size = (Get-Item $dll).Length
  Write-Host "PASS  portable build ok  dll=$h size=$size  exports: weapi_encrypt yes / smtc_init no"
  Write-Host '      （这个哈希每次构建都会变，只用于本次记录，别拿它跟上次比）'
  Write-Host 'PASS  dependency tree has no windows crate'
  Remove-Item $log -Force -ErrorAction SilentlyContinue
}
finally {
  Pop-Location
  Remove-Item $out -Recurse -Force -ErrorAction SilentlyContinue
}