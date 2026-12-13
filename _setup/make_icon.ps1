# 生成应用图标（app_icon.ico）
# 视觉口径：MD3 tonal 品牌块 —— 纯色 primaryContainer 底 + onPrimaryContainer 音符，
#          Shape Token extraLarge 圆角（96dp 基准 28dp），无渐变。
# 色值取自登录页 BrandMark 的实际渲染（seed #7B5EA7）：底 #ECDCFF，音符 #4F378B。
# 用法：pwsh -File _setup\make_icon.ps1

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$BG = [System.Drawing.Color]::FromArgb(255, 0xEC, 0xDC, 0xFF)
$FG = [System.Drawing.Color]::FromArgb(255, 0x4F, 0x37, 0x8B)

function New-BrandImage([int]$px) {
  $bmp = New-Object System.Drawing.Bitmap($px, $px)
  $g   = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode     = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $g.TextRenderingHint = [System.Drawing.Text.TextRenderingHint]::AntiAliasGridFit
  $g.Clear([System.Drawing.Color]::Transparent)

  # 1024 基准：留白 64，圆角 = 边长 * 28/96
  $k      = $px / 1024.0
  $inset  = [int](64 * $k)
  $side   = $px - $inset * 2
  $radius = [int]($side * 28 / 96)
  $d      = $radius * 2

  $path = New-Object System.Drawing.Drawing2D.GraphicsPath
  $path.AddArc($inset, $inset, $d, $d, 180, 90)
  $path.AddArc($inset + $side - $d, $inset, $d, $d, 270, 90)
  $path.AddArc($inset + $side - $d, $inset + $side - $d, $d, $d, 0, 90)
  $path.AddArc($inset, $inset + $side - $d, $d, $d, 90, 90)
  $path.CloseFigure()
  $g.FillPath((New-Object System.Drawing.SolidBrush($BG)), $path)

  $font = New-Object System.Drawing.Font('Segoe UI Symbol', [float](640 * $k),
            [System.Drawing.FontStyle]::Regular, [System.Drawing.GraphicsUnit]::Pixel)
  $fmt = New-Object System.Drawing.StringFormat
  $fmt.Alignment     = [System.Drawing.StringAlignment]::Center
  $fmt.LineAlignment = [System.Drawing.StringAlignment]::Center
  # dy=-40：♪ 字形视觉重心偏低，整体上提
  $rect = New-Object System.Drawing.RectangleF(0, [float](-40 * $k), $px, $px)
  $g.DrawString('♪', $font, (New-Object System.Drawing.SolidBrush($FG)), $rect, $fmt)
  $g.Dispose()
  return $bmp
}

$sizes = @(16, 24, 32, 48, 64, 128, 256)
$pngs  = @()
foreach ($s in $sizes) {
  $big   = New-BrandImage 1024
  $small = New-Object System.Drawing.Bitmap($big, $s, $s)
  $ms    = New-Object System.IO.MemoryStream
  $small.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
  $pngs += , ($ms.ToArray())
  $small.Dispose(); $big.Dispose(); $ms.Dispose()
}

# 手写 ICO：Vista+ 支持 PNG 压缩条目
$msIco = New-Object System.IO.MemoryStream
$bw    = New-Object System.IO.BinaryWriter($msIco)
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

$out = Join-Path $PSScriptRoot 'app_icon.ico'
[System.IO.File]::WriteAllBytes($out, $msIco.ToArray())
$bw.Dispose(); $msIco.Dispose()
Write-Host "已生成：$out（$($sizes -join '/') px）"
Write-Host "下一步：pwsh -File _setup\apply_exe_meta.ps1   # 写入 exe 资源"
