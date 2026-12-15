# 悬浮歌词窗截图（DPI 感知 + 屏幕直取）
#
# 两个坑：
# 1) DPI-unaware 进程 GetWindowRect 拿到的是虚拟化矩形（125% 缩放下 704×120），
#    窗口真实是 880×150；按虚拟尺寸出图会把底部译文行裁掉（曾误判成 UI 截断）；
# 2) 分层窗（UpdateLayeredWindow）用 PrintWindow 抓出来是黑底/失败，
#    所以改为「先把窗口顶到最前，再 CopyFromScreen 直接取屏」。
#
# 用法：cap_float.ps1 -Pid32 <music.exe 的 pid> -Name s3_float_final.png
param([string]$Name = '', [long]$Hwnd = 0, [int]$Pid32 = 0)
Add-Type -AssemblyName System.Drawing
Add-Type -ReferencedAssemblies System.Drawing @"
using System;
using System.Text;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
public class CapF {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr c);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr a, int x, int y, int cx, int cy, uint f);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; }
  public static void Dpi() { try { SetProcessDpiAwarenessContext((IntPtr)(-4)); } catch { SetProcessDPIAware(); } }
  public static IntPtr Find(long hwnd, int pid) {
    IntPtr found = IntPtr.Zero;
    EnumWindows((h,l) => {
      var sb = new StringBuilder(256); GetClassName(h, sb, 256);
      if (sb.ToString() != "MusicFloatLyric") return true;
      if (hwnd != 0) { if (h.ToInt64() == hwnd) { found = h; return false; } return true; }
      if (pid != 0) { uint p; GetWindowThreadProcessId(h, out p); if (p != (uint)pid) return true; }
      found = h; return false;
    }, IntPtr.Zero);
    return found;
  }
  public static string Shot(IntPtr h, string path) {
    SetWindowPos(h, (IntPtr)(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0010);  // TOPMOST, 不动位置不抢焦点
    System.Threading.Thread.Sleep(250);
    RECT r; GetWindowRect(h, out r);
    int w = r.R - r.L, hh = r.B - r.T;
    string log = "rect " + r.L + "," + r.T + " " + w + "x" + hh + " | ";
    if (w <= 0 || hh <= 0) return log + "BAD RECT";
    Bitmap bmp = new Bitmap(w, hh);
    Graphics g = Graphics.FromImage(bmp);
    g.CopyFromScreen(r.L, r.T, 0, 0, new Size(w, hh));
    g.Dispose();
    try { bmp.Save(path, ImageFormat.Png); log += "SAVE OK"; }
    catch (Exception e) { log += "SAVE FAIL " + e.GetType().Name + ": " + e.Message + " path=[" + path + "]"; }
    bmp.Dispose();
    return log;
  }
}
"@
[CapF]::Dpi()
$h = [CapF]::Find($Hwnd, $Pid32)
if ($h -eq [IntPtr]::Zero) { Write-Output 'NO WINDOW'; exit 2 }
if ($Name -ne '') {
  $path = 'C:\Users\Admin\Downloads\music\_shots\' + $Name
  Write-Output ("hwnd=$h " + [CapF]::Shot($h, $path))
} else { Write-Output ("hwnd=" + $h) }

