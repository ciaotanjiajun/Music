# 主窗整窗截图（PrintWindow + 物理尺寸）
#
# 为什么不能直接用 GetWindowRect 的尺寸：本机 125%，DPI-unaware 的 powershell.exe
# 读到的是虚拟化尺寸（1280×760），窗口物理是 1600×950。PrintWindow 按 1280×760
# 出图就把右边和下边裁掉——表现成「行尾时长 / ⋯ 菜单不见了」。
#
# PrintWindow 不受 DPI 虚拟化影响，只要目标位图按物理像素给足，就能整窗出图，
# 而且窗口被别的窗口盖住也不影响（不需要抢前台）。
param([string]$Name = '', [int]$Pid32 = 0, [double]$Scale = 1.25)
Add-Type -AssemblyName System.Drawing
Add-Type @"
using System;
using System.Text;
using System.Drawing;
using System.Runtime.InteropServices;
public class CP {
  public delegate bool EP(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EP p, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; }
}
"@
if (-not $Name) { $Name = $env:CAP_NAME }
if (-not $Pid32 -and $env:CAP_PID) { $Pid32 = [int]$env:CAP_PID }
if (-not $Name) { Write-Output 'NO NAME'; exit 2 }

$script:found = [IntPtr]::Zero
$script:bestArea = 0
[void][CP]::EnumWindows([CP+EP]{
  param($h, $l)
  $sb = New-Object System.Text.StringBuilder 256
  [void][CP]::GetClassName($h, $sb, 256)
  if ($sb.ToString() -eq 'FLUTTER_RUNNER_WIN32_WINDOW') {
    $p = 0; [void][CP]::GetWindowThreadProcessId($h, [ref]$p)
    if ($Pid32 -eq 0 -or $p -eq $Pid32) {
      # 悬浮歌词窗也是这个类名，且往往先被枚举到；按面积取最大的那个（主窗）。
      $rr = New-Object CP+RECT
      [void][CP]::GetWindowRect($h, [ref]$rr)
      $area = ($rr.R - $rr.L) * ($rr.B - $rr.T)
      if ($area -gt $script:bestArea) { $script:bestArea = $area; $script:found = $h }
    }
  }
  return $true
}, [IntPtr]::Zero)
$hwnd = $script:found
if ($hwnd -eq [IntPtr]::Zero) { Write-Output 'NO WINDOW'; exit 2 }

$r = New-Object CP+RECT
[void][CP]::GetWindowRect($hwnd, [ref]$r)
$vw = $r.R - $r.L; $vh = $r.B - $r.T
$pw = [int][Math]::Round($vw * $Scale)
$ph = [int][Math]::Round($vh * $Scale)
"virtual ${vw}x${vh} -> render ${pw}x${ph}"

$bmp = New-Object System.Drawing.Bitmap $pw, $ph
$g = [System.Drawing.Graphics]::FromImage($bmp)
$hdc = $g.GetHdc()
$ok = [CP]::PrintWindow($hwnd, $hdc, 2)   # PW_RENDERFULLCONTENT
$g.ReleaseHdc($hdc)
$g.Dispose()
$path = Join-Path 'C:\Users\Admin\Downloads\music\_shots' $Name
$bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
Write-Output "printwindow=$ok saved $path"

