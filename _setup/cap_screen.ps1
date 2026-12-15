param([string]$Name='shot')
Add-Type -AssemblyName System.Drawing
Add-Type @"
using System;using System.Text;using System.Runtime.InteropServices;
public class SC{
 public delegate bool Proc(IntPtr h,IntPtr l);
 [DllImport("user32.dll")] public static extern bool EnumWindows(Proc p,IntPtr l);
 [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h,out uint pid);
 [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern int GetClassName(IntPtr h,StringBuilder s,int m);
 [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h,out R r);
 [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
 [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h,int c);
 public struct R{public int L,T,R2,B;}
}
"@
$pid0=(Get-Process music | Select-Object -First 1).Id
$script:h=[IntPtr]::Zero; $script:a=0
[void][SC]::EnumWindows([SC+Proc]{ param($w,$l)
  $p=0; [void][SC]::GetWindowThreadProcessId($w,[ref]$p)
  if($p -eq $pid0){
    $sb=New-Object Text.StringBuilder 256; [void][SC]::GetClassName($w,$sb,256)
    if($sb.ToString() -eq 'FLUTTER_RUNNER_WIN32_WINDOW'){
      $r=New-Object SC+R; [void][SC]::GetWindowRect($w,[ref]$r)
      $ar=($r.R2-$r.L)*($r.B-$r.T); if($ar -gt $script:a){$script:a=$ar;$script:h=$w}
    }
  }
  return $true },[IntPtr]::Zero)
$h=$script:h
[void][SC]::ShowWindow($h,9); [void][SC]::SetForegroundWindow($h); Start-Sleep -Milliseconds 900
$r=New-Object SC+R; [void][SC]::GetWindowRect($h,[ref]$r)
$w=[int](($r.R2-$r.L)*1.25); $hh=[int](($r.B-$r.T)*1.25)
$bmp=New-Object Drawing.Bitmap $w,$hh
$g=[Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen([int]($r.L*1.25),[int]($r.T*1.25),0,0,(New-Object Drawing.Size $w,$hh))
$g.Dispose()
$p=Join-Path 'C:\Users\Admin\Downloads\music\_shots' $Name
$bmp.Save($p,[Drawing.Imaging.ImageFormat]::Png); $bmp.Dispose()
"saved $p ${w}x${hh}"
