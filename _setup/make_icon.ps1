# 由 Flutter 导出的 1024 图标母版生成各端图标：
#   - Windows app_icon.ico（16/24/32/48/64/128/256）
#   - Android legacy mipmap（方 / 圆，API 24–25 与不支持自适应图标的场景）
#   - Android 自适应前景不在此生成：它是 res\drawable\ic_launcher_foreground.xml
#     矢量图，颜色引用 @color/ic_launcher_foreground，由 Android 12+ 系统莫奈取色。
# 母版来源：由 Flutter BrandMark 离屏导出的 1024 圆角方形 PNG（放入 build/icon_master）。
# 用法：pwsh -File _setup\make_icon.ps1

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$masterDir = Join-Path $PSScriptRoot 'build\icon_master'
$squarePath = Join-Path $masterDir 'icon_square_1024.png'
if (-not (Test-Path -LiteralPath $squarePath)) { throw "缺少图标母版：$squarePath" }

$squareMaster = [System.Drawing.Bitmap]::FromFile($squarePath)

# 桌面端 Windows .ico 使用 Monet 莫奈紫母版（浅薰衣草底 + 深藕荷音符），
# 与 Android 12+ 日间 system_accent1_100 / system_neutral2_700 系统取色一致；
# Android legacy mipmap 继续使用品牌紫母版。
$monetPath = Join-Path $masterDir 'icon_monet_1024.png'
if (-not (Test-Path -LiteralPath $monetPath)) { throw "缺少桌面 Monet 图标母版：$monetPath" }
$monetMaster = [System.Drawing.Bitmap]::FromFile($monetPath)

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
  $small = Resize-Bitmap $monetMaster $s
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

# Android legacy PNG（API 24–25）；自适应图标（API 26+）走矢量前景 + 动态颜色资源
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
  Write-Host '已生成：Android legacy mipmap 图标（方/圆）；自适应前景保留矢量 XML 不覆盖'
}

$squareMaster.Dispose()
$monetMaster.Dispose()
$roundMaster.Dispose()
Write-Host '下一步：pwsh -File _setup\apply_exe_meta.ps1   # 写入 exe 资源'