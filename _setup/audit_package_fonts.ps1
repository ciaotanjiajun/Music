# 三端发布包图标字体审计闸门。
#
# 对真正会被用户加载的随包 MaterialIcons-Regular.otf 逐个执行
# `src\tool\icon_font_audit.dart --font <随包字体>`：
#   - Windows 程序目录 data\flutter_assets\fonts\MaterialIcons-Regular.otf
#   - Android APK assets/flutter_assets/fonts/MaterialIcons-Regular.otf
#   - Linux .deb /opt/music/data/flutter_assets/fonts/MaterialIcons-Regular.otf
#   - Linux 便携 tar.gz 内 flutter_assets/fonts/MaterialIcons-Regular.otf
# 任意一端缺码位就抛错，让 package_release / 构建直接失败。
#
# 用法：
#   pwsh -File _setup\audit_package_fonts.ps1 -Version 2026.12.24.5 `
#     -ProgramDir D:\Music\程序 -AndroidApk <apk> -LinuxDeb <deb> -LinuxPortable <tar.gz>
param(
  [Parameter(Mandatory = $true)][string]$Version,
  [Parameter(Mandatory = $true)][string]$ProgramDir,
  [Parameter(Mandatory = $true)][string]$AndroidApk,
  [Parameter(Mandatory = $true)][string]$LinuxDeb,
  [Parameter(Mandatory = $true)][string]$LinuxPortable
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$root = Split-Path -Parent $PSScriptRoot
$flutter = $env:FLUTTER_ROOT
if ([string]::IsNullOrWhiteSpace($flutter) -or -not (Test-Path -LiteralPath $flutter)) {
  $flutter = 'C:\Users\Admin\Downloads\flutter\3.50.2'
}
$dart = Join-Path $flutter 'bin\cache\dart-sdk\bin\dart.exe'
$auditTool = Join-Path $root 'src\tool\icon_font_audit.dart'
if (-not (Test-Path -LiteralPath $dart)) { throw "找不到 dart.exe：$dart" }
if (-not (Test-Path -LiteralPath $auditTool)) { throw "找不到审计工具：$auditTool" }

$tmpRoot = Join-Path ([IO.Path]::GetTempPath()) ("music-font-audit-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Force -Path $tmpRoot | Out-Null

function Invoke-FontAudit {
  param([string]$FontPath, [string]$Label)
  if (-not (Test-Path -LiteralPath $FontPath)) {
    throw "$Label 随包字体不存在：$FontPath"
  }
  $fontSize = (Get-Item -LiteralPath $FontPath).Length
  $env:FLUTTER_ROOT = $flutter
  Push-Location (Join-Path $root 'src')
  try {
    & $dart run tool\icon_font_audit.dart --font $FontPath
    $rc = $LASTEXITCODE
  } finally {
    Pop-Location
  }
  if ($rc -ne 0) {
    throw "$Label 图标字体审计失败（exit=$rc）：$FontPath"
  }
  $md5 = (Get-FileHash -LiteralPath $FontPath -Algorithm MD5).Hash.Substring(0, 8)
  Write-Host "AUDIT PASS  $Label  font=$fontSize B  md5=$md5"
}

function Extract-ZipFont {
  param([string]$ArchivePath, [string]$DestDir)
  if (-not (Test-Path -LiteralPath $ArchivePath)) { throw "缺少包：$ArchivePath" }
  $zip = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
  try {
    $entry = $zip.Entries | Where-Object {
      $_.FullName -replace '\\', '/' -match '(^|/)flutter_assets/fonts/MaterialIcons-Regular\.otf$'
    } | Select-Object -First 1
    if ($null -eq $entry) { throw "包内找不到 MaterialIcons-Regular.otf：$ArchivePath" }
    $outFile = Join-Path $DestDir 'MaterialIcons-Regular.otf'
    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $outFile, $true)
    return $outFile
  } finally {
    $zip.Dispose()
  }
}

function Extract-DebData {
  param([string]$DebPath, [string]$DestDir)
  if (-not (Test-Path -LiteralPath $DebPath)) { throw "缺少 deb：$DebPath" }
  $py = Join-Path $DestDir 'extract_deb_font.py'
  $code = @'
import sys, io, tarfile
deb, out_path = sys.argv[1], sys.argv[2]
data = open(deb, 'rb').read()
if not data.startswith(b'!<arch>\n'):
    raise SystemExit('不是有效的 ar / deb 包')
off = 8
member = None
mname = ''
while off + 60 <= len(data):
    hdr = data[off:off + 60]
    name = hdr[:16].decode('ascii', 'replace').strip().rstrip('/')
    size = int(hdr[48:58].decode('ascii').strip())
    body = data[off + 60:off + 60 + size]
    if name.startswith('data.tar'):
        member = body
        mname = name
        break
    off += 60 + size + (size % 2)
if member is None:
    raise SystemExit('deb 内找不到 data.tar.*')
if mname.endswith('.zst'):
    import zstandard
    with zstandard.ZstdDecompressor().stream_reader(io.BytesIO(member)) as r:
        raw = r.read()
    tf = tarfile.open(fileobj=io.BytesIO(raw), mode='r:')
else:
    tf = tarfile.open(fileobj=io.BytesIO(member), mode='r:*')
needle = '/opt/music/data/flutter_assets/fonts/MaterialIcons-Regular.otf'
found = None
for m in tf.getmembers():
    n = '/' + m.name.lstrip('./')
    if n == needle and m.isfile():
        found = m
        break
if found is None:
    raise SystemExit('deb 解包后找不到 /opt/music/data/flutter_assets/fonts/MaterialIcons-Regular.otf')
f = tf.extractfile(found)
open(out_path, 'wb').write(f.read())
'@
  [IO.File]::WriteAllText($py, $code, [Text.UTF8Encoding]::new($false))
  $outFont = Join-Path $DestDir 'MaterialIcons-Regular.otf'
  & python $py $DebPath $outFont
  if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $outFont)) {
    throw "deb 解包提取字体失败（exit=$LASTEXITCODE）：$DebPath"
  }
  return $outFont
}

function Extract-TarGzFont {
  param([string]$ArchivePath, [string]$DestDir)
  if (-not (Test-Path -LiteralPath $ArchivePath)) { throw "缺少包：$ArchivePath" }
  $extractDir = Join-Path $DestDir 'portable_root'
  New-Item -ItemType Directory -Force -Path $extractDir | Out-Null
  & tar.exe -xzf $ArchivePath -C $extractDir
  if ($LASTEXITCODE -ne 0) { throw "解包 Linux 便携包失败（exit=$LASTEXITCODE）：$ArchivePath" }
  $found = Get-ChildItem -LiteralPath $extractDir -Recurse -File -Filter 'MaterialIcons-Regular.otf' |
    Select-Object -First 1
  if ($null -eq $found) { throw "Linux 便携包内找不到 MaterialIcons-Regular.otf：$ArchivePath" }
  return $found.FullName
}

try {
  Write-Host "三端随包图标字体审计  version=$Version"
  $winFont = Join-Path $ProgramDir 'data\flutter_assets\fonts\MaterialIcons-Regular.otf'
  Invoke-FontAudit -FontPath $winFont -Label 'Windows 程序目录'

  $apkDir = Join-Path $tmpRoot 'apk'
  New-Item -ItemType Directory -Force -Path $apkDir | Out-Null
  $apkFont = Extract-ZipFont -ArchivePath $AndroidApk -DestDir $apkDir
  Invoke-FontAudit -FontPath $apkFont -Label 'Android APK'

  $debDir = Join-Path $tmpRoot 'deb'
  New-Item -ItemType Directory -Force -Path $debDir | Out-Null
  $debFont = Extract-DebData -DebPath $LinuxDeb -DestDir $debDir
  Invoke-FontAudit -FontPath $debFont -Label 'Linux deb'

  $portableDir = Join-Path $tmpRoot 'portable'
  New-Item -ItemType Directory -Force -Path $portableDir | Out-Null
  $portableFont = Extract-TarGzFont -ArchivePath $LinuxPortable -DestDir $portableDir
  Invoke-FontAudit -FontPath $portableFont -Label 'Linux 便携包'

  Write-Host 'AUDIT GATE OK  三端随包图标字体全部覆盖源码图标'
} finally {
  Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
}