# 由 Flutter 导出的 1024 图标母版生成各端图标：
#   - Windows app_icon.ico（16/24/32/48/64/128/256）
#   - Android legacy mipmap（方 / 圆）
#   - Android 自适应前景 PNG（各密度）
# 母版来源：由 Flutter BrandMark 离屏导出的 1024 透明底 / 圆角方形 PNG（放入 build/icon_master）。
# 用法：pwsh -File _setup\make_icon.ps1

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$masterDir = Join-Path $PSScriptRoot 'build\icon_master'
$squarePath = Join-Path $masterDir 'icon_square_1024.png'
$fgPath = Join-Path $masterDir 'icon_fg_1024.png'
if (-not (Test-Path -LiteralPath $squarePath)) { throw "缺少图标母版：$squarePath" }
if (-not (Test-Path -LiteralPath $fgPath)) { throw "缺少前景母版：$fgPath" }

$squareMaster = [System.Drawing.Bitmap]::FromFile($squarePath)
$fgMaster = [System.Drawing.Bitmap]::FromFile($fgPath)

# 圆形母版：把圆角方形母版裁成圆形
$roundMaster = New-Object System.Drawing.Bitmap(1024, 1024, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
$rc = [System.Drawing.Graphics]::FromImage($roundMaster)
$rc.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$rc.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
$rc.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
$rc.Clear([System.Drawing.Color]::Transparent)
$circlePath = New-Object System.Drawing.Drawing2D.GraphicsPath
$circlePath.AddEllipse(0, 0, 1024, 1024)
$rc.SetClip($circlePath)
$rc.DrawImage($squareMaster, 0, 0, 1024, 1024)
$rc.Dispose()

function Resize-Bitmap([System.Drawing.Bitmap]$src, [int]$px) {
  $dst = New-Object System.Drawing.Bitmap($px, $px, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($dst)
  $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
  $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
  $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
  $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
  $g.Clear([System.Drawing.Color]::Transparent)
  $g.DrawImage($src, 0, 0, $px, $px)
  $g.Dispose()
  return $dst
}

# Windows .ico（PNG 压缩条目，Vista+）
$sizes = @(16, 24, 32, 48, 64, 128, 256)
$pngs = @()
foreach ($s in $sizes) {
  $small = Resize-Bitmap $squareMaster $s
  $ms = New-Object System.IO.MemoryStream
  $small.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
  $pngs += , ($ms.ToArray())
  $small.Dispose(); $ms.Dispose()
}
$msIco = New-Object System.IO.MemoryStream
$bw = New-Object System.IO.BinaryWriter($msIco)
$bw.Write([UInt16]0); $bw.Write([UInt16]1); $bw.Write([UInt16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
  $s = $sizes[$i]; $len = $pngs[$i].Length
  $dim = if ($s -ge 256) { 0 } else { $s }
  $bw.Write([Byte]$dim); $bw.Write([Byte]$dim)
  $bw.Write([Byte]0); $bw.Write([Byte]0)
  $bw.Write([UInt16]1); $bw.Write([UInt16]32)
  $bw.Write([UInt32]$len); $bw.Write([UInt32]$offset)
  $offset += $len
}
foreach ($p in $pngs) { $bw.Write($p) }
$bw.Flush()

$ico = Join-Path $PSScriptRoot 'app_icon.ico'
[System.IO.File]::WriteAllBytes($ico, $msIco.ToArray())
$bw.Dispose(); $msIco.Dispose()
Write-Host "已生成：$ico（$($sizes -join '/') px）"

$srcIco = Join-Path (Split-Path -Parent $PSScriptRoot) 'src\windows\runner\resources\app_icon.ico'
if (Test-Path -LiteralPath (Split-Path -Parent $srcIco)) {
  Copy-Item -LiteralPath $ico -Destination $srcIco -Force
  Write-Host "已同步：$srcIco"
}

# Android legacy PNG（API 24–25）+ 自适应前景 PNG（API 26+）
$resRoot = Join-Path (Split-Path -Parent $PSScriptRoot) 'src\android\app\src\main\res'
if (Test-Path -LiteralPath $resRoot) {
  $mipmaps = @{
    'mipmap-mdpi'    = 48
    'mipmap-hdpi'    = 72
    'mipmap-xhdpi'   = 96
    'mipmap-xxhdpi'  = 144
    'mipmap-xxxhdpi' = 192
  }
  foreach ($entry in $mipmaps.GetEnumerator()) {
    $dir = Join-Path $resRoot $entry.Key
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $small = Resize-Bitmap $squareMaster ([int]$entry.Value)
    $small.Save((Join-Path $dir 'ic_launcher.png'), [System.Drawing.Imaging.ImageFormat]::Png)
    $small.Dispose()
    $round = Resize-Bitmap $roundMaster ([int]$entry.Value)
    $round.Save((Join-Path $dir 'ic_launcher_round.png'), [System.Drawing.Imaging.ImageFormat]::Png)
    $round.Dispose()
  }
  $fgSizes = @{
    'drawable-mdpi'    = 108
    'drawable-hdpi'    = 162
    'drawable-xhdpi'   = 216
    'drawable-xxhdpi'  = 324
    'drawable-xxxhdpi' = 432
  }
  foreach ($entry in $fgSizes.GetEnumerator()) {
    $dir = Join-Path $resRoot $entry.Key
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $fg = Resize-Bitmap $fgMaster ([int]$entry.Value)
    $fg.Save((Join-Path $dir 'ic_launcher_foreground.png'), [System.Drawing.Imaging.ImageFormat]::Png)
    $fg.Dispose()
  }
  $legacyFgXml = Join-Path $resRoot 'drawable\ic_launcher_foreground.xml'
  if (Test-Path -LiteralPath $legacyFgXml) {
    Remove-Item -LiteralPath $legacyFgXml -Force
  }
  Write-Host '已生成：Android legacy mipmap 图标（方/圆）与自适应前景 PNG'
}

$squareMaster.Dispose()
$roundMaster.Dispose()
$fgMaster.Dispose()
Write-Host '下一步：pwsh -File _setup\apply_exe_meta.ps1   # 写入 exe 资源'