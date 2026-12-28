# 统一主程序发布打包：Windows 便携 zip + 收集 Android APK / Linux deb / Linux 便携 tar.gz + SHA256SUMS.txt
# 输出目录默认 D:\music\发布\release；五个包缺任意一个直接失败。
param(
  [string]$Version = '',
  [string]$ProgramDir = '',
  [string]$AndroidApkSource = '',
  [string]$LinuxDebSource = '',
  [string]$LinuxPortableSource = '',
  [string]$OutputDir = ''
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$root = Split-Path -Parent $PSScriptRoot
if (-not $ProgramDir) { $ProgramDir = Join-Path $root '程序' }
if (-not $OutputDir) { $OutputDir = Join-Path $root '发布\release' }
if (-not $Version) {
  $av = Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $root 'src\lib\src\app_version.dart')
  $pick = {
    param([string]$Pattern, [string]$Label)
    $m = [regex]::Match($av, $Pattern)
    if (-not $m.Success) { throw "无法从 src/lib/src/app_version.dart 读取 $Label" }
    return $m.Groups[1].Value
  }
  $channel = & $pick "channel\s*=\s*'([^']+)'" 'channel'
  $date = & $pick "date\s*=\s*'([^']+)'" 'date'
  $pre = [int](& $pick "pre\s*=\s*(\d+)" 'pre')
  $Version = if ($channel -eq 'debug') { "$date.$pre" } else { $date }
}
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

$expected = @(
  "Music-Setup-$Version-x64.exe",
  "Music-Portable-$Version-x64.zip",
  "Music-Android-$Version-arm64.apk",
  "Music-Linux-$Version-amd64.deb",
  "Music-Linux-Portable-$Version-amd64.tar.gz"
)

# 2.2) Windows 发布 exe 图标资源闸门：直接读 PE 的 RT_GROUP_ICON/RT_ICON，
#      确认不是默认图标、尺寸/品牌配色/音符几何与唯一母版一致；安装器自身图标也一并校验。
$winIconAudit = Join-Path $PSScriptRoot 'audit_windows_icons.ps1'
$winAuditExes = @((Join-Path $ProgramDir 'music.exe'))
$builtWinExe = Join-Path $root 'src\build\windows\x64\runner\Release\music.exe'
if (Test-Path -LiteralPath $builtWinExe) { $winAuditExes += $builtWinExe }
& $winIconAudit -Exe $winAuditExes
$setupForAudit = Join-Path $OutputDir "Music-Setup-$Version-x64.exe"
if (Test-Path -LiteralPath $setupForAudit) {
  & $winIconAudit -Exe $setupForAudit -AllowNamedGroup
} else {
  throw "缺少 Windows 安装包：$setupForAudit（请先运行 ISCC 编译 setup.iss）"
}

# 1) Windows 便携 zip：只写文件条目，内部路径使用 '/'，解压即用；保留可执行目录结构。
if (-not (Test-Path -LiteralPath (Join-Path $ProgramDir 'music.exe'))) {
  throw "Windows 程序目录缺少 music.exe：$ProgramDir"
}
$portableName = "Music-Portable-$Version-x64.zip"
$portablePath = Join-Path $OutputDir $portableName
if (Test-Path -LiteralPath $portablePath) { Remove-Item -LiteralPath $portablePath -Force }
$programFull = (Resolve-Path -LiteralPath $ProgramDir).Path.TrimEnd('\')
$zip = [System.IO.Compression.ZipFile]::Open($portablePath, [System.IO.Compression.ZipArchiveMode]::Create)
try {
  foreach ($f in Get-ChildItem -LiteralPath $programFull -Recurse -File | Sort-Object FullName) {
    $rel = $f.FullName.Substring($programFull.Length + 1).Replace('\', '/')
    [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
      $zip, $f.FullName, $rel, [System.IO.Compression.CompressionLevel]::Optimal)
  }
} finally {
  $zip.Dispose()
}
Write-Host "PORTABLE $portableName bytes=$((Get-Item -LiteralPath $portablePath).Length)"

# 2) 收集 Android APK / Linux deb / Linux 便携包到输出目录（同名规范）。
if (-not $AndroidApkSource) {
  $AndroidApkSource = Join-Path $root 'src\build\app\outputs\flutter-apk\app-release.apk'
}
if (-not $LinuxDebSource) {
  $LinuxDebSource = Join-Path $root "发布\linux\Music-Linux-$Version-amd64.deb"
}
if (-not $LinuxPortableSource) {
  $LinuxPortableSource = Join-Path $root "发布\linux\Music-Linux-Portable-$Version-amd64.tar.gz"
}
$copyMap = @(
  @{ Source = $AndroidApkSource; Name = "Music-Android-$Version-arm64.apk" },
  @{ Source = $LinuxDebSource;   Name = "Music-Linux-$Version-amd64.deb" },
  @{ Source = $LinuxPortableSource; Name = "Music-Linux-Portable-$Version-amd64.tar.gz" }
)
foreach ($item in $copyMap) {
  $dst = Join-Path $OutputDir $item.Name
  if (Test-Path -LiteralPath $item.Source) {
    $srcFull = (Resolve-Path -LiteralPath $item.Source).Path
    $dstFull = [IO.Path]::GetFullPath($dst)
    if ($srcFull -ne $dstFull) { Copy-Item -LiteralPath $srcFull -Destination $dstFull -Force }
    Write-Host "COLLECTED $($item.Name) bytes=$((Get-Item -LiteralPath $dst).Length)"
  } elseif (-not (Test-Path -LiteralPath $dst)) {
    throw "缺少发布资产：$($item.Name)（来源 $($item.Source) 不存在，输出目录也没有）"
  }
}

# 2.5) 三端图标字体审计闸门：扫描 Windows/Android APK/Linux deb/Linux 便携包里
#      真正随包的 MaterialIcons-Regular.otf；任一端缺码位直接失败，不允许产出发布清单。
$auditScript = Join-Path $PSScriptRoot 'audit_package_fonts.ps1'
$apkForAudit = Join-Path $OutputDir "Music-Android-$Version-arm64.apk"
$debForAudit = Join-Path $OutputDir "Music-Linux-$Version-amd64.deb"
$portableLinuxForAudit = Join-Path $OutputDir "Music-Linux-Portable-$Version-amd64.tar.gz"
& $auditScript -Version $Version -ProgramDir $ProgramDir `
  -AndroidApk $apkForAudit -LinuxDeb $debForAudit -LinuxPortable $portableLinuxForAudit
if ($LASTEXITCODE -ne 0) { throw "三端图标字体审计失败（exit=$LASTEXITCODE）" }

# 3) 清单齐全校验 + 生成 SHA256SUMS.txt（覆盖三平台安装包与两个便携包）。
$missing = @($expected | Where-Object { -not (Test-Path -LiteralPath (Join-Path $OutputDir $_)) })
if ($missing.Count -gt 0) { throw "发布清单不齐，禁止发布：缺少 $($missing -join '、')" }
$lines = New-Object System.Collections.Generic.List[string]
foreach ($name in $expected) {
  $full = Join-Path $OutputDir $name
  $hash = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash.ToLowerInvariant()
  $lines.Add("$hash  $name")
}
$sumPath = Join-Path $OutputDir 'SHA256SUMS.txt'
[IO.File]::WriteAllText($sumPath, (($lines -join "`n") + "`n"), [Text.UTF8Encoding]::new($false))
Write-Host "MANIFEST OK 5 packages + SHA256SUMS.txt"
foreach ($line in $lines) { Write-Host "  $line" }