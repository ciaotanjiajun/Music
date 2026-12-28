# 自动化验收 Windows 图标：不是只测源码图标，而是直接读取 exe 的 RT_GROUP_ICON / RT_ICON 资源，
# 校验资源数量、尺寸、品牌主色 #EADDFF / #625B71 与音符几何；并可选校验桌面/开始菜单快捷方式
# 的 IconLocation 指向当前 exe。供 package_release / publish_release 与安装验收复用。
# 用法：
#   pwsh -File _setup\audit_windows_icons.ps1 -Exe 'D:\Music\程序\music.exe'
#   pwsh -File _setup\audit_windows_icons.ps1 -Exe "$env:LOCALAPPDATA\Programs\音乐\music.exe" -RequireShortcuts
param(
  [string[]]$Exe = @(),
  [string[]]$Shortcut = @(),
  [switch]$RequireShortcuts,
  [switch]$AllowNamedGroup
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

if (-not ('PeIconResources' -as [type])) {
  Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public class PeIconResource {
    public int GroupId;
    public string GroupName;
    public int Width;
    public int Height;
    public byte[] Data;
}

public static class PeIconResources {
    private const uint LOAD_LIBRARY_AS_DATAFILE = 0x00000002;
    private const int RT_ICON = 3;
    private const int RT_GROUP_ICON = 14;

    private delegate bool EnumResNameProc(IntPtr hModule, IntPtr lpszType, IntPtr lpszName, IntPtr lParam);

    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr LoadLibraryExW(string lpFileName, IntPtr hFile, uint dwFlags);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool FreeLibrary(IntPtr hModule);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool EnumResourceNamesW(IntPtr hModule, IntPtr lpszType, EnumResNameProc lpEnumFunc, IntPtr lParam);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern IntPtr FindResourceW(IntPtr hModule, IntPtr lpName, IntPtr lpType);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr LoadResource(IntPtr hModule, IntPtr hResInfo);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr LockResource(IntPtr hResData);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint SizeofResource(IntPtr hModule, IntPtr hResInfo);

    private static int ResourceNameToInt(IntPtr name) {
        long v = name.ToInt64();
        if (v <= 0xFFFF) return (int)v;
        string s = Marshal.PtrToStringUni(name);
        int n;
        return int.TryParse(s, out n) ? n : -1;
    }

    private static byte[] ReadResource(IntPtr hModule, IntPtr name, int type) {
        IntPtr hRes = FindResourceW(hModule, name, new IntPtr(type));
        if (hRes == IntPtr.Zero) return null;
        uint size = SizeofResource(hModule, hRes);
        if (size == 0) return null;
        IntPtr hData = LoadResource(hModule, hRes);
        if (hData == IntPtr.Zero) return null;
        IntPtr p = LockResource(hData);
        if (p == IntPtr.Zero) return null;
        byte[] buf = new byte[size];
        Marshal.Copy(p, buf, 0, (int)size);
        return buf;
    }

    public static List<PeIconResource> Read(string exePath, out string error) {
        error = "";
        var result = new List<PeIconResource>();
        IntPtr h = LoadLibraryExW(exePath, IntPtr.Zero, LOAD_LIBRARY_AS_DATAFILE);
        if (h == IntPtr.Zero) {
            error = "LoadLibraryEx failed: " + Marshal.GetLastWin32Error();
            return result;
        }
        try {
            bool sawGroup = false;
            string readError = "";
            EnumResourceNamesW(h, new IntPtr(RT_GROUP_ICON), delegate(IntPtr hm, IntPtr t, IntPtr name, IntPtr lp) {
                sawGroup = true;
                byte[] group = ReadResource(h, name, RT_GROUP_ICON);
                if (group == null || group.Length < 6) {
                    readError = "RT_GROUP_ICON 无法读取";
                    return true;
                }
                int gid = ResourceNameToInt(name);
                string gname = gid >= 0 ? gid.ToString() : Marshal.PtrToStringUni(name);
                int count = BitConverter.ToUInt16(group, 4);
                for (int i = 0; i < count; i++) {
                    int off = 6 + i * 14;
                    if (off + 14 > group.Length) break;
                    int w = group[off];
                    int hgt = group[off + 1];
                    if (w == 0) w = 256;
                    if (hgt == 0) hgt = 256;
                    int id = BitConverter.ToUInt16(group, off + 12);
                    byte[] data = ReadResource(h, new IntPtr(id), RT_ICON);
                    if (data != null) {
                        result.Add(new PeIconResource { GroupId = gid, GroupName = gname, Width = w, Height = hgt, Data = data });
                    }
                }
                return true;
            }, IntPtr.Zero);
            if (!sawGroup) {
                error = "exe 没有 RT_GROUP_ICON 图标资源";
                return result;
            }
            if (readError != "") { error = readError; return result; }
            if (result.Count == 0) error = "RT_GROUP_ICON 存在但没有可读取的 RT_ICON 条目";
        } finally {
            FreeLibrary(h);
        }
        return result;
    }
}
'@
}

$BG = [System.Drawing.Color]::FromArgb(255, 234, 221, 255)
$FG = [System.Drawing.Color]::FromArgb(255, 98, 91, 113)
$OLD = [System.Drawing.Color]::FromArgb(255, 123, 93, 229)

function Assert-ExeIcon([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) { throw "图标审计失败：exe 不存在 $path" }
  $err = ''
  $entries = [PeIconResources]::Read($path, [ref]$err)
  if ($err) { throw "图标审计失败 $path：$err" }
  $groupKeys = @($entries | ForEach-Object { if ($_.GroupId -ge 0) { "$($_.GroupId)" } else { $_.GroupName } } | Sort-Object -Unique)
  if ($groupKeys.Count -ne 1) { throw "图标审计失败 $path：RT_GROUP_ICON 数量异常 $($groupKeys -join ',')" }
  if (-not $AllowNamedGroup) {
    if (-not (@($entries | Where-Object { $_.GroupId -eq 101 }).Count -gt 0)) {
      throw "图标审计失败 $path：RT_GROUP_ICON id=$($groupKeys -join ',')，未包含品牌资源 ID 101"
    }
  }
  $sizes = @($entries | ForEach-Object { if ($_.Width -eq $_.Height) { $_.Width } } | Sort-Object -Unique)
  $need = @(16, 24, 32, 48, 64, 128, 256)
  $missing = @($need | Where-Object { $sizes -notcontains $_ })
  if ($missing.Count -gt 0) { throw "图标审计失败 $path：ICO 尺寸缺失 $($missing -join '/')，实际 $($sizes -join '/')" }
  $best = $entries | Where-Object { $_.Width -eq 256 } | Select-Object -First 1
  if (-not $best) { throw "图标审计失败 $path：没有 256×256 品牌图标条目" }
  $data = $best.Data
  if ($data.Length -lt 8 -or $data[0] -ne 0x89 -or $data[1] -ne 0x50 -or $data[2] -ne 0x4E -or $data[3] -ne 0x47) {
    throw "图标审计失败 $path：256×256 RT_ICON 不是 PNG 压缩品牌图标"
  }
  $ms = New-Object System.IO.MemoryStream(,$data)
  $bmp = [System.Drawing.Bitmap]::FromStream($ms)
  try {
    if ($bmp.Width -ne 256 -or $bmp.Height -ne 256) { throw "图标审计失败 $path：图标尺寸 $($bmp.Width)x$($bmp.Height)" }
    $bgCount = 0; $fgCount = 0; $oldCount = 0; $opaque = 0
    $weightSum = 0.0; $weightedX = 0.0
    $colors = @{}
    $minX = 256; $minY = 256; $maxX = -1; $maxY = -1
    for ($y = 0; $y -lt 256; $y++) {
      for ($x = 0; $x -lt 256; $x++) {
        $c = $bmp.GetPixel($x, $y)
        if ($c.A -lt 200) { continue }
        $opaque++
        # 着色面积权重：红通道覆盖率 × alpha，抗锯齿边缘按面积计入重心。
        $cov = [math]::Max(0.0, [math]::Min(1.0, ($BG.R - $c.R) / [double]($BG.R - $FG.R))) * ($c.A / 255.0)
        if ($cov -gt 0) { $weightSum += $cov; $weightedX += $cov * $x }
        if ($c.R -eq $BG.R -and $c.G -eq $BG.G -and $c.B -eq $BG.B) { $bgCount++ }
        if ($c.R -eq $FG.R -and $c.G -eq $FG.G -and $c.B -eq $FG.B) { $fgCount++ }
        if ([math]::Abs($c.R - $OLD.R) -le 12 -and [math]::Abs($c.G - $OLD.G) -le 12 -and [math]::Abs($c.B - $OLD.B) -le 12) { $oldCount++ }
        $key = "$($c.R),$($c.G),$($c.B)"
        $colors[$key] = 1 + ($colors[$key] ?? 0)
        if ($c.R -lt 180 -and $c.G -lt 180 -and $c.B -lt 200 -and ($c.R + $c.G + $c.B) -lt 520) {
          if ($x -lt $minX) { $minX = $x }; if ($y -lt $minY) { $minY = $y }
          if ($x -gt $maxX) { $maxX = $x }; if ($y -gt $maxY) { $maxY = $y }
        }
      }
    }
    if ($opaque -eq 0) { throw "图标审计失败 $path：图标全透明" }
    $bgRatio = $bgCount / $opaque
    $fgRatio = $fgCount / $opaque
    $top = $colors.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1
    if ($top.Key -ne '234,221,255') { throw "图标审计失败 $path：主色不是 #EADDFF（实际 $($top.Key)）" }
    if ($bgRatio -lt 0.60 -or $fgRatio -lt 0.06) { throw "图标审计失败 $path：品牌配色面积异常 bg=$([math]::Round($bgRatio,3)) note=$([math]::Round($fgRatio,3))" }
    if ($oldCount -gt 0) { throw "图标审计失败 $path：仍含旧深紫 #7B5DE5" }
    if ($maxX -lt 0) { throw "图标审计失败 $path：缺少深藕荷音符" }
    $w = $maxX - $minX + 1; $h = $maxY - $minY + 1
    $aspect = $w / $h
    $longest = [math]::Max($w, $h)
    $longestRatio = $longest / 256.0
    if ($weightSum -le 0) { throw "图标审计失败 $path：无法计算着色面积重心" }
    $cx = ($minX + $maxX) / 2.0
    $cy = ($minY + $maxY) / 2.0
    $cxOff = [math]::Abs($cx - 128.0) / 256.0
    $cyOff = [math]::Abs($cy - 128.0) / 256.0
    $centroidX = $weightedX / $weightSum
    $centroidOff = [math]::Abs($centroidX / 256.0 - 0.5)
    # 光学校正后 bbox 故意右偏（左留白大于右留白），校验着色重心回中而不是 bbox 回中。
    if ($longestRatio -lt 0.48 -or $longestRatio -gt 0.52 -or
        $aspect -lt 0.86 -or $aspect -gt 0.97 -or
        $centroidOff -gt 0.005 -or
        $cxOff -lt 0.02 -or $cxOff -gt 0.06 -or $cyOff -gt 0.005) {
      throw "图标审计失败 $path：音符几何异常 bbox=${w}x${h} aspect=$([math]::Round($aspect,3)) longest=$([math]::Round($longestRatio,4)) center=($cx,$cy) bboxOffsetX=$([math]::Round($cxOff,4)) centroidX=$([math]::Round($centroidX / 256.0,4)) centroidOff=$([math]::Round($centroidOff,4))"
    }
    Write-Host ("ICON AUDIT PASS {0} group={1} sizes={2} colors=#EADDFF/{3:P1} #625B71/{4:P1} note={5}x{6} longest={7:P1}" -f $path, ($groupKeys -join ','), ($sizes -join '/'), $bgRatio, $fgRatio, $w, $h, $longestRatio)
  } finally {
    $bmp.Dispose(); $ms.Dispose()
  }
}

if ($Exe.Count -eq 0) {
  $root = Split-Path -Parent $PSScriptRoot
  $Exe = @(
    (Join-Path $root 'src\build\windows\x64\runner\Release\music.exe'),
    (Join-Path $root '程序\music.exe')
  )
}
foreach ($e in $Exe) { Assert-ExeIcon $e }

if ($RequireShortcuts) {
  if ($Shortcut.Count -eq 0) {
    $desktop = [Environment]::GetFolderPath('Desktop')
    $Shortcut = @(
      (Join-Path $desktop '音乐.lnk'),
      (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\音乐\音乐.lnk')
    )
  }
  $installedExe = @($Exe | Where-Object { $_ -like '*Programs\音乐\music.exe' } | Select-Object -First 1)
  if (-not $installedExe) { $installedExe = $Exe[0] }
  $wantExe = [IO.Path]::GetFullPath($installedExe)
  $sh = New-Object -ComObject WScript.Shell
  foreach ($lnk in $Shortcut) {
    if (-not (Test-Path -LiteralPath $lnk)) { throw "快捷方式审计失败：不存在 $lnk" }
    $sc = $sh.CreateShortcut($lnk)
    $target = [IO.Path]::GetFullPath($sc.TargetPath)
    if ($target -ne $wantExe) { throw "快捷方式审计失败 $lnk：TargetPath=$target，期望 $wantExe" }
    $iconLoc = [string]$sc.IconLocation
    $parts = $iconLoc.Split(',')
    $iconFile = $parts[0].Trim()
    $iconIndex = if ($parts.Length -gt 1) { $parts[1].Trim() } else { '' }
    if (-not $iconFile) { throw "快捷方式审计失败 $lnk：IconLocation 为空（$iconLoc），必须显式指向当前 exe" }
    if ([IO.Path]::GetFullPath($iconFile) -ine $wantExe) { throw "快捷方式审计失败 $lnk：IconLocation=$iconLoc 未指向当前 exe" }
    if ($iconIndex -ne '0') { throw "快捷方式审计失败 $lnk：IconIndex=$iconIndex，期望 0" }
    Write-Host "SHORTCUT AUDIT PASS $lnk -> $iconLoc"
  }
}
Write-Host 'WINDOWS ICON AUDIT OK'