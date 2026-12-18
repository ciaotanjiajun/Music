# 生成应用图标（Windows app_icon.ico + Android legacy mipmap PNG）
# 视觉口径（2026-12-18 续94）：黑胶唱片 —— 紫色渐变品牌块 + 白色唱片纹路 + 金色唱片芯。
# 与 Android 自适应图标 drawable/ic_launcher_foreground.xml（108dp 黑胶）保持同一套视觉；
# legacy PNG 与 Windows .ico 都从同一张 1024 母版生成，避免桌面/安卓再次漂移。
# 用法：pwsh -File _setup\make_icon.ps1

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

function New-VinylMaster([int]$size, [bool]$circle) {
  $bmp = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
  $g.Clear([System.Drawing.Color]::Transparent)

  $bgPath = New-Object System.Drawing.Drawing2D.GraphicsPath
  if ($circle) {
    $bgPath.AddEllipse(0, 0, $size, $size)
  } else {
    $r = [single](0.225 * $size); $d = $r * 2
    $bgPath.AddArc(0, 0, $d, $d, 180, 90)
    $bgPath.AddArc($size - $d, 0, $d, $d, 270, 90)
    $bgPath.AddArc($size - $d, $size - $d, $d, $d, 0, 90)
    $bgPath.AddArc(0, $size - $d, $d, $d, 90, 90)
    $bgPath.CloseFigure()
  }
  $g.SetClip($bgPath)
  $rect = New-Object System.Drawing.Rectangle(0, 0, $size, $size)
  $grad = New-Object System.Drawing.Drawing2D.LinearGradientBrush(
    $rect,
    [System.Drawing.Color]::FromArgb(255, 122, 92, 255),
    [System.Drawing.Color]::FromArgb(255, 58, 26, 134),
    45.0)
  $blend = New-Object System.Drawing.Drawing2D.ColorBlend
  $blend.Colors = @(
    [System.Drawing.Color]::FromArgb(255, 122, 92, 255),
    [System.Drawing.Color]::FromArgb(255, 91, 56, 214),
    [System.Drawing.Color]::FromArgb(255, 58, 26, 134))
  $blend.Positions = @([single]0.0, [single]0.55, [single]1.0)
  $grad.InterpolationColors = $blend
  $g.FillRectangle($grad, $rect)

  # 左上柔光
  $glowRect = New-Object System.Drawing.Rectangle([int](-0.117 * $size), [int](-0.156 * $size), [int](0.742 * $size), [int](0.742 * $size))
  $glowPath = New-Object System.Drawing.Drawing2D.GraphicsPath
  $glowPath.AddEllipse($glowRect)
  $glowBrush = New-Object System.Drawing.Drawing2D.PathGradientBrush($glowPath)
  $glowBrush.CenterColor = [System.Drawing.Color]::FromArgb(55, 255, 255, 255)
  $glowBrush.SurroundColors = @([System.Drawing.Color]::FromArgb(0, 255, 255, 255))
  $g.FillPath($glowBrush, $glowPath)
  $g.ResetClip()

  function Fill-Circle($cx, $cy, $rad, $color) {
    $b = New-Object System.Drawing.SolidBrush($color)
    $g.FillEllipse($b, [single]($cx - $rad), [single]($cy - $rad), [single]($rad * 2), [single]($rad * 2))
    $b.Dispose()
  }
  function Stroke-Circle($cx, $cy, $rad, $color, $width) {
    $p = New-Object System.Drawing.Pen($color, [single]$width)
    $g.DrawEllipse($p, [single]($cx - $rad), [single]($cy - $rad), [single]($rad * 2), [single]($rad * 2))
    $p.Dispose()
  }

  # 以 1024 基准等比缩放
  $k = $size / 1024.0
  $cx = 512.0 * $k; $cy = 512.0 * $k
  Fill-Circle $cx $cy (320 * $k) ([System.Drawing.Color]::FromArgb(34, 255, 255, 255))
  Fill-Circle $cx ($cy + 20 * $k) (276 * $k) ([System.Drawing.Color]::FromArgb(42, 11, 6, 32))
  Fill-Circle $cx $cy (276 * $k) ([System.Drawing.Color]::FromArgb(255, 250, 247, 255))
  Stroke-Circle $cx $cy (228 * $k) ([System.Drawing.Color]::FromArgb(36, 75, 42, 168)) (12 * $k)
  Stroke-Circle $cx $cy (190 * $k) ([System.Drawing.Color]::FromArgb(31, 75, 42, 168)) (11 * $k)
  Stroke-Circle $cx $cy (152 * $k) ([System.Drawing.Color]::FromArgb(26, 75, 42, 168)) (10 * $k)
  Fill-Circle $cx $cy (90 * $k) ([System.Drawing.Color]::FromArgb(255, 255, 200, 87))
  Stroke-Circle $cx $cy (60 * $k) ([System.Drawing.Color]::FromArgb(102, 255, 255, 255)) (10 * $k)
  Fill-Circle $cx $cy (26 * $k) ([System.Drawing.Color]::FromArgb(255, 58, 26, 134))
  $g.Dispose()
  return $bmp
}

function Resize-Bitmap([System.Drawing.Bitmap]$src, [int]$px) {
  $dst = New-Object System.Drawing.Bitmap($px, $px, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
  $g = [System.Drawing.Graphics]::FromImage($dst)
  $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
  $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
  $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
  $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
  $g.DrawImage($src, 0, 0, $px, $px)
  $g.Dispose()
  return $dst
}

$squareMaster = New-VinylMaster 1024 $false
$roundMaster = New-VinylMaster 1024 $true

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

# Android legacy PNG（API 24–25）；API 26+ 自适应图标使用 drawable/ic_launcher_*.xml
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
    if (-not (Test-Path -LiteralPath $dir)) {
      New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $small = Resize-Bitmap $squareMaster ([int]$entry.Value)
    $small.Save((Join-Path $dir 'ic_launcher.png'), [System.Drawing.Imaging.ImageFormat]::Png)
    $small.Dispose()
    $round = Resize-Bitmap $roundMaster ([int]$entry.Value)
    $round.Save((Join-Path $dir 'ic_launcher_round.png'), [System.Drawing.Imaging.ImageFormat]::Png)
    $round.Dispose()
  }
  Write-Host '已生成：Android mipmap-mdpi/hdpi/xhdpi/xxhdpi/xxxhdpi 黑胶 legacy 图标（方/圆）'
}

$squareMaster.Dispose()
$roundMaster.Dispose()
Write-Host '下一步：pwsh -File _setup\apply_exe_meta.ps1   # 写入 exe 资源'