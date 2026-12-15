# 主窗整窗截图（PrintWindow + 物理尺寸）
#
# 为什么不能直接用 GetWindowRect 的尺寸：本机 125%，DPI-unaware 的 powershell.exe
# 读到的是虚拟化尺寸（1280×760），窗口物理是 1600×950。PrintWindow 按 1280×760
# 出图就把右边和下边裁掉——表现成「行尾时长 / ⋯ 菜单不见了」。
#
# PrintWindow 不受 DPI 虚拟化影响，只要目标位图按物理像素给足，就能整窗出图，
# 而且窗口被别的窗口盖住也不影响（不需要抢前台）。
#
# 续69 修复：以前在 PowerShell 的委托回调里用 $script:bestArea 比较面积，PS5.1 下
# 回调的会话状态不共享，比较失效，哪扇同名窗后被枚举到就截哪扇——悬浮歌词窗
# 一出现就可能截到 159x27 的歌词条。改为 C# 里 FindLargest 选面积最大的主窗。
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
  static long bestArea; static IntPtr bestHw; static int bw, bh;
  public static IntPtr FindLargest(string cls, int pid, out int w, out int h) {
    bestArea = -1; bestHw = IntPtr.Zero; bw = 0; bh = 0;
    EnumWindows(delegate(IntPtr hw, IntPtr l) {
      StringBuilder sb = new StringBuilder(256);
      GetClassName(hw, sb, 256);
      if (sb.ToString() == cls) {
        uint p = 0; GetWindowThreadProcessId(hw, out p);
        if (pid == 0 || (int)p == pid) {
          RECT r; GetWindowRect(hw, out r);
          long ww = r.R - r.L, hh = r.B - r.T;
          if (ww * hh > bestArea) { bestArea = ww * hh; bestHw = hw; bw = (int)ww; bh = (int)hh; }
        }
      }
      return true;
    }, IntPtr.Zero);
    w = bw; h = bh;
    return bestHw;
  }
}
"@
if (-not $Name) { $Name = $env:CAP_NAME }
if (-not $Pid32 -and $env:CAP_PID) { $Pid32 = [int]$env:CAP_PID }
if (-not $Name) { Write-Output 'NO NAME'; exit 2 }

$vw = 0; $vh = 0
$hwnd = [CP]::FindLargest('FLUTTER_RUNNER_WIN32_WINDOW', $Pid32, [ref]$vw, [ref]$vh)
if ($hwnd -eq [IntPtr]::Zero) { Write-Output 'NO WINDOW'; exit 2 }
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