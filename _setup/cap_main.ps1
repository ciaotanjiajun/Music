param([string]$Class = 'FLUTTER_RUNNER_WIN32_WINDOW', [string]$Out, [int]$Pid32 = 0)
$code = @'
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Drawing;
using System.Drawing.Imaging;
public class WinCap {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; }
  public static IntPtr Find(string cls, uint pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h,l) => {
      var sb = new StringBuilder(256); GetClassName(h, sb, 256);
      if (sb.ToString() != cls) return true;
      uint p; GetWindowThreadProcessId(h, out p);
      if (pid != 0 && p != pid) return true;
      found = h; return false; }, IntPtr.Zero);
    return found;
  }
  public static string Info(IntPtr h) {
    var sb = new StringBuilder(256); GetClassName(h, sb, 256);
    var tb = new StringBuilder(256); GetWindowTextW(h, tb, 256);
    uint p; GetWindowThreadProcessId(h, out p);
    RECT r; GetWindowRect(h, out r);
    return sb + " pid=" + p + " title=" + tb + " rect=" + r.L + "," + r.T + " " + (r.R-r.L) + "x" + (r.B-r.T) + " vis=" + IsWindowVisible(h);
  }
  public static string Shot(IntPtr h, string path) {
    RECT r; GetWindowRect(h, out r); int w = r.R-r.L, hh = r.B-r.T;
    if (w <= 0 || hh <= 0) return "bad rect " + w + "x" + hh;
    using (var bmp = new Bitmap(w, hh)) {
      using (var g = Graphics.FromImage(bmp)) { IntPtr hdc = g.GetHdc(); PrintWindow(h, hdc, 2); g.ReleaseHdc(hdc); }
      bmp.Save(path, ImageFormat.Png);
    }
    return "ok " + w + "x" + hh;
  }
}
'@
Add-Type -TypeDefinition $code -ReferencedAssemblies System.Drawing
if ($Pid32 -eq 0) { $Pid32 = [int](@(Get-Process music)[0].Id) }
$h = [WinCap]::Find($Class, [uint32]$Pid32)
if ($h -eq [IntPtr]::Zero) { Write-Output "NOT_FOUND $Class pid=$Pid32"; exit }
[void][WinCap]::ShowWindow($h, 9)                      # SW_RESTORE
[void][WinCap]::SetWindowPos($h, [IntPtr]-2, 10, 10, 1280, 760, 0x0040)  # HWND_NOTOPMOST, SWP_SHOWWINDOW
Start-Sleep -Milliseconds 700
Write-Output ([WinCap]::Info($h))
if ($Out -ne '') { Write-Output ('SHOT ' + [WinCap]::Shot($h, $Out)) }
