param([string]$Src, [string]$Dst, [int]$X, [int]$Y, [int]$W, [int]$H, [int]$Scale = 2)
Add-Type -AssemblyName System.Drawing
$img = [System.Drawing.Image]::FromFile($Src)
try {
  $bmp = New-Object System.Drawing.Bitmap ($W * $Scale), ($H * $Scale)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
  $dstRect = New-Object System.Drawing.Rectangle 0, 0, ($W * $Scale), ($H * $Scale)
  $srcRect = New-Object System.Drawing.Rectangle $X, $Y, $W, $H
  $g.DrawImage($img, $dstRect, $srcRect, [System.Drawing.GraphicsUnit]::Pixel)
  $g.Dispose()
  $bmp.Save($Dst, [System.Drawing.Imaging.ImageFormat]::Png)
  $bmp.Dispose()
  Write-Output 'ok'
} finally {
  $img.Dispose()
}
