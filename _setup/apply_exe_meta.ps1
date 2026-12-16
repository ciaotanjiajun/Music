# 给 music.exe 写入图标与版本资源
# 背景：本机没有 VS / Windows SDK，`flutter build windows` 与 CMake 均不可用，
#      exe 无法重新链接；因此图标与版本信息在 exe 产物上直接改写资源段。
# 工具：rcedit v2.0.0（C:\Users\Admin\Downloads\dev_tools\rcedit\rcedit-x64.exe）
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
$rcedit = 'C:\Users\Admin\Downloads\dev_tools\rcedit\rcedit-x64.exe'
$ico    = Join-Path $PSScriptRoot 'app_icon.ico'

# 版本口径与 lib\src\app_version.dart、pubspec.yaml、setup.iss 保持一致
$fileVer = '2026.12.16.14'
$prodVer = '2026.12.16.14'

if (-not (Test-Path -LiteralPath $rcedit)) { throw "缺少 rcedit：$rcedit" }
if (-not (Test-Path -LiteralPath $ico))    { throw "缺少图标：$ico" }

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
    --set-version-string "CompanyName" "Music" `
    --set-version-string "LegalCopyright" "Copyright (C) 2026 Music" `
    --set-version-string "OriginalFilename" "music.exe"

  if ($LASTEXITCODE -ne 0) { throw "rcedit 失败：$exe" }
  $vi = (Get-Item -LiteralPath $exe).VersionInfo
  Write-Host ("OK  {0}  {1}  {2}" -f $vi.FileVersion, $vi.ProductName, $exe)
}

Write-Host "`n完成。若改了版本号，记得同步：lib\src\app_version.dart / pubspec.yaml / _setup\setup.iss"
