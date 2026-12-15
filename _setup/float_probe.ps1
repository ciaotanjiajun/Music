# 悬浮歌词窗取证/压测脚本（PowerShell 5.1 或 7 均可）
# 用法：
#   powershell -File float_probe.ps1 -Action list
#   powershell -File float_probe.ps1 -Action scan
#   powershell -File float_probe.ps1 -Action drag -X 346 -Y 90 -DX 160 -DY 60
#   powershell -File float_probe.ps1 -Action stress -Times 20
param(
  [string]$Action = 'list',
  [int]$X = 0,
  [int]$Y = 0,
  [int]$DX = 100,
  [int]$DY = 40,
  [int]$Times = 10
)

$code = @'
using System;using System.Text;using System.Collections.Generic;using System.Runtime.InteropServices;
public class M{
 [StructLayout(LayoutKind.Sequential)] public struct POINT{public int X,Y;}
 [StructLayout(LayoutKind.Sequential)] public struct RECT{public int L,T,R,B;}
 [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr p);
 public delegate bool EnumProc(IntPtr h, IntPtr p);
 [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern int GetClassNameW(IntPtr h, StringBuilder s, int n);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
 [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
 [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
 [DllImport("user32.dll")] public static extern int GetSystemMetrics(int i);
 [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
 [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
 [StructLayout(LayoutKind.Sequential)] public struct MOUSEINPUT{public int dx,dy;public uint mouseData,dwFlags,time;public IntPtr extra;}
 [StructLayout(LayoutKind.Sequential)] public struct INPUT{public uint type;public MOUSEINPUT mi;}
 [DllImport("user32.dll",SetLastError=true)] public static extern uint SendInput(uint n, INPUT[] inp, int size);

 public static string Dump(uint pid){
   var sbAll=new StringBuilder();
   EnumWindows((h,p)=>{ uint q; GetWindowThreadProcessId(h,out q);
     if(q==pid){ var sb=new StringBuilder(256); GetClassNameW(h,sb,256);
       var tb=new StringBuilder(256); GetWindowTextW(h,tb,256);
       RECT r; GetWindowRect(h,out r);
       sbAll.AppendLine(h+"|"+sb+"|"+tb+"|"+r.L+","+r.T+" "+(r.R-r.L)+"x"+(r.B-r.T)+"|"+IsWindowVisible(h)); }
     return true; }, IntPtr.Zero);
   return sbAll.ToString();}

 public static IntPtr Find(uint pid, string cls){
   IntPtr found=IntPtr.Zero;
   EnumWindows((h,p)=>{ uint q; GetWindowThreadProcessId(h,out q);
     if(q==pid){ var sb=new StringBuilder(256); GetClassNameW(h,sb,256);
       if(sb.ToString()==cls){ found=h; return false; } }
     return true; }, IntPtr.Zero);
   return found;}

 public static string[] Scan(IntPtr target){
   RECT r; GetWindowRect(target,out r);
   var hits=new List<string>();
   for(int x=r.L;x<r.R;x+=2) for(int y=r.T;y<r.B;y+=2){
     var p=new POINT{X=x,Y=y};
     if(WindowFromPoint(p)==target){ hits.Add(x+","+y); if(hits.Count>=400) return hits.ToArray(); }
   }
   return hits.ToArray();}

 static INPUT Abs(int x,int y){ var i=new INPUT(); i.type=1; i.mi.dx=x; i.mi.dy=y; i.mi.dwFlags=0x8001|0x0002; return i; }
 static INPUT Flag(uint f){ var i=new INPUT(); i.type=1; i.mi.dwFlags=f; return i; }

 public static bool Drag(int x0,int y0,int dx,int dy,int steps){
   int sw=GetSystemMetrics(0), sh=GetSystemMetrics(1);
   Func<int,int> nx=v=>(int)Math.Round(v*65535.0/(sw-1));
   Func<int,int> ny=v=>(int)Math.Round(v*65535.0/(sh-1));
   SetCursorPos(x0,y0);
   System.Threading.Thread.Sleep(220);
   SendInput(1,new[]{Flag(0x0002)},Marshal.SizeOf(typeof(INPUT)));
   System.Threading.Thread.Sleep(60);
   for(int i=1;i<=steps;i++){
     SendInput(1,new[]{Abs(nx(x0+dx*i/steps),ny(y0+dy*i/steps))},Marshal.SizeOf(typeof(INPUT)));
     System.Threading.Thread.Sleep(45);
   }
   SendInput(1,new[]{Flag(0x0004)},Marshal.SizeOf(typeof(INPUT)));
   return true;}

 public static string Anchor(IntPtr target, int minY){
   var hits=Scan(target);
   var keep=new List<string>();
   foreach(var h in hits){ var q=h.Split(','); if(int.Parse(q[1])>=minY) keep.Add(h); }
   if(keep.Count==0) return null;
   var p=keep[keep.Count/2].Split(',');
   return p[0]+","+p[1];}

 public static bool Over(IntPtr target,int x,int y){
   var p=new POINT{X=x,Y=y}; return WindowFromPoint(p)==target;}

 // 直接向窗口过程投递鼠标消息（绕过 DWM 的逐像素命中测试），
 // 用来确定性地压测拖动路径。
 [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr h,uint m,IntPtr w,IntPtr l);
 public static int DriveDrag(IntPtr h,int x0,int y0,int dx,int dy,int steps){
   RECT r; GetWindowRect(h,out r);
   int cx=x0-r.L, cy=y0-r.T;
   Func<int,int,IntPtr> lp=(a,b)=> (IntPtr)((b<<16)|(a&0xFFFF));
   SetCursorPos(x0,y0);
   System.Threading.Thread.Sleep(150);
   PostMessageW(h,0x0201,(IntPtr)1,lp(cx,cy));      // WM_LBUTTONDOWN
   System.Threading.Thread.Sleep(40);
   for(int i=1;i<=steps;i++){
     int px=x0+dx*i/steps, py=y0+dy*i/steps;
     SetCursorPos(px,py);
     PostMessageW(h,0x0200,(IntPtr)1,lp(px-r.L,py-r.T)); // WM_MOUSEMOVE
     System.Threading.Thread.Sleep(30);
   }
   PostMessageW(h,0x0202,IntPtr.Zero,lp(x0+dx-r.L,y0+dy-r.T)); // WM_LBUTTONUP
   return 0;}
}
'@
Add-Type -TypeDefinition $code

$proc = @(Get-Process music -ErrorAction SilentlyContinue)
if ($proc.Count -eq 0) { 'NO PROCESS'; exit 1 }
$pidM = [uint32]$proc[0].Id
$h = [M]::Find($pidM, 'MusicFloatLyric')

switch ($Action) {
  'list' { [M]::Dump($pidM) }
  'scan' {
    if ($h -eq [IntPtr]::Zero) { 'NO FLOAT WINDOW'; exit 2 }
    $hits = [M]::Scan($h)
    "hits=$($hits.Count)"
    if ($hits.Count -gt 0) {
      $xs = $hits | ForEach-Object { [int]($_ -split ',')[0] }
      $ys = $hits | ForEach-Object { [int]($_ -split ',')[1] }
      "box x=$($xs | Measure-Object -Minimum | Select-Object -ExpandProperty Minimum)..$($xs | Measure-Object -Maximum | Select-Object -ExpandProperty Maximum) y=$($ys | Measure-Object -Minimum | Select-Object -ExpandProperty Minimum)..$($ys | Measure-Object -Maximum | Select-Object -ExpandProperty Maximum)"
    }
  }
  'drag' {
    if ($h -eq [IntPtr]::Zero) { 'NO FLOAT WINDOW'; exit 2 }
    if ($X -eq 0 -and $Y -eq 0) {
      $r0 = New-Object M+RECT; [void][M]::GetWindowRect($h, [ref]$r0)
      $a = [M]::Anchor($h, ($r0.T + 36))
      if (-not $a) { 'NO OPAQUE PIXEL'; exit 4 }
      $X = [int]($a -split ',')[0]; $Y = [int]($a -split ',')[1]
    }
    "anchor=$X,$Y over=$([M]::Over($h,$X,$Y))"
    $before = New-Object M+RECT; [void][M]::GetWindowRect($h, [ref]$before)
    [void][M]::Drag($X, $Y, $DX, $DY, 6)
    Start-Sleep -Milliseconds 600
    $after = @(Get-Process music -ErrorAction SilentlyContinue)
    if ($after.Count -eq 0) { 'RESULT crash (process gone)' ; exit 3 }
    $r2 = New-Object M+RECT
    $ok = [M]::GetWindowRect($h, [ref]$r2)
    "RESULT alive pid=$($after[0].Id) hwndvalid=$ok rect=$($r2.L),$($r2.T) $($r2.R-$r2.L)x$($r2.B-$r2.T) (before $($before.L),$($before.T))"
  }
  'postdrag' {
    if ($h -eq [IntPtr]::Zero) { 'NO FLOAT WINDOW'; exit 2 }
    if ($X -eq 0 -and $Y -eq 0) {
      $r0 = New-Object M+RECT; [void][M]::GetWindowRect($h, [ref]$r0)
      $X = $r0.L + 60; $Y = $r0.T + 70
    }
    $before = New-Object M+RECT; [void][M]::GetWindowRect($h, [ref]$before)
    [void][M]::DriveDrag($h, $X, $Y, $DX, $DY, 8)
    Start-Sleep -Milliseconds 500
    $after = @(Get-Process music -ErrorAction SilentlyContinue)
    if ($after.Count -eq 0) { 'RESULT crash (process gone)' ; exit 3 }
    $r2 = New-Object M+RECT
    $ok = [M]::GetWindowRect($h, [ref]$r2)
    "RESULT alive pid=$($after[0].Id) hwndvalid=$ok rect=$($r2.L),$($r2.T) (before $($before.L),$($before.T))"
  }
  'stress' {
    if ($h -eq [IntPtr]::Zero) { 'NO FLOAT WINDOW'; exit 2 }
    $hits = [M]::Scan($h)
    if ($hits.Count -eq 0) { 'NO OPAQUE PIXEL'; exit 4 }
    $pt = ($hits[[int]($hits.Count / 2)] -split ',')
    "anchor=$($pt[0]),$($pt[1])"
    for ($i = 0; $i -lt $Times; $i++) {
      $dx = 60; if ($i % 2 -eq 1) { $dx = -60 }
      [void][M]::Drag([int]$pt[0], [int]$pt[1], $dx, 20, 4)
      Start-Sleep -Milliseconds 250
      $alive = @(Get-Process music -ErrorAction SilentlyContinue)
      if ($alive.Count -eq 0) { "CRASH at iteration $i"; exit 3 }
      $h2 = [M]::Find($pidM, 'MusicFloatLyric')
      if ($h2 -eq [IntPtr]::Zero) { "WINDOW GONE at iteration $i (process alive)"; exit 5 }
      $hits = [M]::Scan($h)
      $pt = ($hits[[int]($hits.Count / 2)] -split ',')
    }
    "STRESS OK x$Times"
  }
}
