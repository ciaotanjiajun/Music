# 装机目录完整性校验：拿 程序\ 当基准，逐文件比对装机目录
#
# 为什么需要它：2026-12-14 首次静默安装后出现过一次「文件尺寸对、内容全是 0」的
# 异常——正好落在 data\flutter_assets\ 的 8 个文件上，症状是界面里所有 Material
# 图标变成方框、头像不显示，而 exe/dll/app.so 都是好的。重装一次即恢复，说明包本身
# 没问题、是写入侧的事（AV/文件系统缓存一类）。这种故障不看内容根本发现不了，
# 所以装完必须验一次。
#
# 用法：
#   powershell.exe -File _setup\verify_install.ps1            # 默认比对 %LOCALAPPDATA%\Programs\音乐
#   pwsh -File _setup\verify_install.ps1 -Target "D:\some\dir"
# 退出码 0 = 完全一致；1 = 有差异或异常。

param(
  [string]$Source = '',
  [string]$Target = ''
)

$ErrorActionPreference = 'Stop'

$proj = Split-Path -Parent $PSScriptRoot
if (-not $Source) { $Source = Join-Path $proj '程序' }
if (-not $Target) { $Target = Join-Path $env:LOCALAPPDATA 'Programs\音乐' }

foreach ($p in @($Source, $Target)) {
  if (-not (Test-Path -LiteralPath $p)) { Write-Host "FAIL  路径不存在：$p"; exit 1 }
}

function Get-Tree($root) {
  $map = @{}
  Get-ChildItem -LiteralPath $root -Recurse -File | ForEach-Object {
    $rel = $_.FullName.Substring($root.Length + 1)
    if ($rel -like 'unins*') { return }          # 卸载器每家都不一样，不比
    $map[$rel] = [pscustomobject]@{
      Size = $_.Length
      Hash = (Get-FileHash -LiteralPath $_.FullName -Algorithm MD5).Hash
    }
  }
  return $map
}

$src = Get-Tree $Source
$dst = Get-Tree $Target

$bad = 0
$checked = 0

foreach ($rel in ($src.Keys | Sort-Object)) {
  $checked++
  if (-not $dst.ContainsKey($rel)) { Write-Host "MISS  $rel"; $bad++; continue }
  $d = $dst[$rel]
  if ($d.Size -ne $src[$rel].Size) {
    Write-Host ("SIZE  {0}  期望 {1} 实际 {2}" -f $rel, $src[$rel].Size, $d.Size); $bad++; continue
  }
  if ($d.Hash -ne $src[$rel].Hash) { Write-Host "HASH  $rel"; $bad++; continue }

  # 全长零字节的“空壳文件”：尺寸对、哈希不对时上面已经拦了，这里再兜一层，
  # 用于哈希恰好撞上（或源本身也是零）的情形。
  $bytes = [IO.File]::ReadAllBytes((Join-Path $Target $rel))
  $allZero = $true
  foreach ($b in $bytes) { if ($b -ne 0) { $allZero = $false; break } }
  if ($allZero -and $bytes.Length -gt 0) { Write-Host "ZERO  $rel"; $bad++ }
}

foreach ($rel in ($dst.Keys | Sort-Object)) {
  if (-not $src.ContainsKey($rel)) { Write-Host "EXTRA $rel"; $bad++ }
}

# 历史 ProgId 兼容校验：旧版 UserChoice 指向 CloudPlayer.audio，缺它时系统会回退 WMP。
$exe = Join-Path $Target 'music.exe'
foreach ($prog in @('Music.audio', 'CloudPlayer.audio')) {
  $cmd = ''
  try { $cmd = [string]((Get-ItemProperty -LiteralPath "HKCU:\Software\Classes\$prog\shell\open\command" -ErrorAction Stop).'(default)') } catch { $cmd = '' }
  if ($cmd -and $cmd.ToLowerInvariant().Contains($exe.ToLowerInvariant())) {
    Write-Host ("PASS  ProgId {0} -> {1}" -f $prog, $exe)
  } else {
    Write-Host ("FAIL  ProgId {0} 未指向 {1}（当前：{2}）" -f $prog, $exe, $cmd)
    $bad++
  }
}

# OpenWithProgids 校验：安装包必须把两个 ProgId 真正写进每个扩展名（string 空值，不能是 none）。
foreach ($ext in @('.mp3','.flac','.wav','.m4a','.aac','.ogg','.opus','.wma')) {
  $k = "HKCU:\Software\Classes\$ext\OpenWithProgids"
  $props = @()
  if (Test-Path -LiteralPath $k) { $props = @((Get-Item -LiteralPath $k).Property) }
  foreach ($prog in @('Music.audio', 'CloudPlayer.audio')) {
    if ($props -notcontains $prog) {
      Write-Host ("FAIL  {0}\OpenWithProgids 缺少 {1}" -f $ext, $prog)
      $bad++
    }
  }
}

if ($bad -eq 0) {
  Write-Host ("PASS  装机目录与 程序\ 完全一致（{0} 个文件）" -f $checked)
  Write-Host ("      {0}" -f $Target)
  exit 0
} else {
  Write-Host ("FAIL  {0} 项异常（比对了 {1} 个文件）" -f $bad, $checked)
  Write-Host '      修法：卸载后重装，或直接 robocopy 程序 -> 装机目录 /MIR'
  exit 1
}