# 给 music.exe 写入图标与版本资源
# 背景：本机没有 VS / Windows SDK，`flutter build windows` 与 CMake 均不可用，
#      exe 无法重新链接；因此图标与版本信息在 exe 产物上直接改写资源段。
# 工具：rcedit v2.0.0（C:\Users\Admin\Downloads\rcedit\2.0.0\rcedit-x64.exe）
# 用法：pwsh -File _setup\apply_exe_meta.ps1 [-Target <exe路径>] [-Backup]
#   不带 -Target 时，一次性处理 4 个部署点。

param(
  [string[]]$Target = @(),
  [switch]$Backup
)

$ErrorActionPreference = 'Stop'

# 必须用 pwsh 7：`--set-version-string "音乐"` 这个中文参数经 PowerShell 5.1 传给
# rcedit 会被按 ANSI 编码，rcedit 直接失败（2026-12-14 实测，报错还被同一编码搅成乱码，
# 看着像「找不到文件」）。用 5.1 跑会在第一个 exe 上停住，别怀疑文件锁。
if ($PSVersionTable.PSVersion.Major -lt 7) {
  throw '请用 pwsh 7（PowerShell 7）运行本脚本：5.1 会把中文版本字符串编坏，rcedit 必然失败。'
}

$proj   = Split-Path -Parent $PSScriptRoot                 # …\music
$rcedit = 'C:\Users\Admin\Downloads\rcedit\2.0.0\rcedit-x64.exe'
$ico    = Join-Path $PSScriptRoot 'app_icon.ico'

# 版本口径与 lib\src\app_version.dart、pubspec.yaml、setup.iss 保持一致
$fileVer = '2026.12.19.11'
$prodVer = '2026.12.19.11'

if (-not (Test-Path -LiteralPath $rcedit)) { throw "缺少 rcedit：$rcedit" }
if (-not (Test-Path -LiteralPath $ico))    { throw "缺少图标：$ico" }

# 旧版 Flutter Windows runner（music.exe）的窗口标题字面量在构建时按 CP1252
# 解码了 UTF-8 字节，变成了 "éŸ³ä¹"（UTF-16LE）。本机没有 MSVC 无法重编 runner，
# 所以在此直接修补 PE 里的该宽字符串：12 字节乱码 + NUL(2B) → "音乐"(4B)+NUL+补零。
# 只在命中完整 14 字节模式时改写，幂等；源码 main.cpp 已改用 \u97F3\u4E50 转义。
function Repair-RunnerTitle([string]$exePath) {
  $bytes = [IO.File]::ReadAllBytes($exePath)
  $latin1 = [Text.Encoding]::Latin1
  $bad = [byte[]](0xE9,0x00,0x78,0x01,0xB3,0x00,0xE4,0x00,0xB9,0x00,0x90,0x00,0x00,0x00)
  $good = [byte[]](0xF3,0x97,0x50,0x4E,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00,0x00)
  $text = $latin1.GetString($bytes)
  $idx = $text.IndexOf($latin1.GetString($bad), [StringComparison]::Ordinal)
  if ($idx -lt 0) { return }
  [Array]::Copy($good, 0, $bytes, $idx, $good.Length)
  [IO.File]::WriteAllBytes($exePath, $bytes)
  Write-Host ("FIX  窗口标题乱码字面量 offset=0x{0:X}  {1}" -f $idx, $exePath)
}

if ($Target.Count -eq 0) {
  $Target = @(
    (Join-Path $proj 'src\build\windows\x64\runner\Release\music.exe'),
    (Join-Path $proj '程序\music.exe'),
    (Join-Path $env:LOCALAPPDATA 'Programs\音乐\music.exe')
  )
}

foreach ($exe in $Target) {
  if (-not (Test-Path -LiteralPath $exe)) { Write-Host "跳过（不存在）：$exe"; continue }

  if ($Backup) {
    $bak = "$exe.bak"
    if (-not (Test-Path -LiteralPath $bak)) { Copy-Item -LiteralPath $exe -Destination $bak -Force }
  }

  & $rcedit $exe `
    --set-icon $ico `
    --set-file-version $fileVer `
    --set-product-version $prodVer `
    --set-version-string "ProductName" "音乐" `
    --set-version-string "FileDescription" "音乐" `
    --set-version-string "CompanyName" "Rinagi" `
    --set-version-string "LegalCopyright" "Copyright (C) 2026 Rinagi" `
    --set-version-string "OriginalFilename" "music.exe"

  if ($LASTEXITCODE -ne 0) { throw "rcedit 失败：$exe" }
  Repair-RunnerTitle $exe
  $vi = (Get-Item -LiteralPath $exe).VersionInfo
  Write-Host ("OK  {0}  {1}  {2}" -f $vi.FileVersion, $vi.ProductName, $exe)
}

Write-Host "`n完成。若改了版本号，记得同步：lib\src\app_version.dart / pubspec.yaml / _setup\setup.iss"
