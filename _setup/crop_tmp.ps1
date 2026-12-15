Add-Type -AssemblyName System.Drawing
$src=[System.Drawing.Image]::FromFile('C:\Users\Admin\Downloads\music\_shots\s17_recent.png')
$rect=New-Object System.Drawing.Rectangle(1380,245,220,50)
$crop=New-Object System.Drawing.Bitmap 660,150
$g=[System.Drawing.Graphics]::FromImage($crop)
$g.InterpolationMode=[System.Drawing.Drawing2D.InterpolationMode]::NearestNeighbor
$g.DrawImage($src,(New-Object System.Drawing.Rectangle(0,0,660,150)),$rect,[System.Drawing.GraphicsUnit]::Pixel)
$g.Dispose()
$crop.Save('C:\Users\Admin\Downloads\music\_shots\s17_sort_zoom.png',[System.Drawing.Imaging.ImageFormat]::Png)
$crop.Dispose();$src.Dispose()
