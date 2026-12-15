param([string]$Prefix = 'Music', [string]$Out = '')
$code = @'
using System;
using System.Text;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Drawing;
using System.Drawing.Imaging;
public class Cap {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc p, IntPtr l);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h, StringBuilder s, int m);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L,T,R,B; }
  public static List<string> Find(string prefix) {
    var list = new List<string>();
    EnumWindows((h,l) => { var sb = new StringBuilder(256); GetClassName(h, sb, 256); var c = sb.ToString();
      if (c.StartsWith(prefix)) { RECT r; GetWindowRect(h, out r); list.Add(c + "|" + h.ToInt64() + "|" + (r.R-r.L) + "x" + (r.B-r.T) + "|vis=" + IsWindowVisible(h)); }
      return true; }, IntPtr.Zero);
    return list;
  }
  public static string Shot(IntPtr h, string path) {
    RECT r; GetWindowRect(h, out r); int w = r.R-r.L, hh = r.B-r.T;
    if (w <= 0 || hh <= 0) return "bad rect";
    using (var bmp = new Bitmap(w, hh)) {
      using (var g = Graphics.FromImage(bmp)) { IntPtr hdc = g.GetHdc(); PrintWindow(h, hdc, 2); g.ReleaseHdc(hdc); }
      bmp.Save(path, ImageFormat.Png);
    }
    return "ok " + w + "x" + hh;
  }
}
'@
Add-Type -TypeDefinition $code -ReferencedAssemblies System.Drawing
$list = [Cap]::Find($Prefix)
$list | ForEach-Object { Write-Output $_ }
if ($Out -ne '') {
  $h = [IntPtr]::Zero
  foreach ($s in $list) { if ($s.StartsWith('MusicFloatLyric')) { $h = [IntPtr][int64](($s -split '\|')[1]) } }
  if ($h -eq [IntPtr]::Zero) { Write-Output 'NO_FLOAT_WINDOW' } else { Write-Output ('SHOT ' + [Cap]::Shot($h, $Out)) }
}
