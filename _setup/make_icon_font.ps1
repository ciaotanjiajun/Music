# 重新生成 MaterialIcons 图标字体子集（树摇）。
#
# 为什么要这个脚本：`flutter_assets` 里的 MaterialIcons-Regular.otf 是
# `--tree-shake-icons` 的产物，只含构建那一刻源码里用到的码位。我们平时只跑
# `do_aot.bat`（只出 app.so，不重建 flutter_assets），所以**新写一个 Icons.* 会渲染成
# 空字形**——不报错、不画方框，只是那块地方空着（2026-12-14 踩过两次，见红线 52/54）。
#
# 做法：扫 `src\lib` 里所有 `Icons.<name>`，用 Flutter SDK 的 `icons.dart` 取权威码位
# （`static const IconData foo = IconData(0xe491, ...)`），再调 Flutter 自带的
# font-subset.exe（IconTreeShaker 内部用的就是它）产出一个新子集；最后用
# `dart run tool\icon_font_audit.dart` 反向核验一遍，缺一个就报错退出。
#
# 用法（**必须 pwsh 7**，5.1 读不了无 BOM 的中文脚本）：
#   pwsh -File _setup\make_icon_font.ps1              # 只生成到 _setup\build\iconfont
#   pwsh -File _setup\make_icon_font.ps1 -Deploy      # 顺手覆盖三个部署点
#
# 部署点（字体只在 flutter_assets 里，和 app.so 的四处不同）：
#   src\build\windows\x64\runner\Release\data\flutter_assets\fonts\
#   程序\data\flutter_assets\fonts\
#   %LOCALAPPDATA%\Programs\音乐\data\flutter_assets\fonts\

param(
  [switch]$Deploy,
  [switch]$SkipAudit
)

$ErrorActionPreference = 'Stop'

$proj    = Split-Path -Parent $PSScriptRoot
$flutter = 'C:\Users\Admin\Downloads\flutter\3.50.2'
$subset  = Join-Path $flutter 'bin\cache\artifacts\engine\windows-x64\font-subset.exe'
$full    = Join-Path $flutter 'bin\cache\artifacts\material_fonts\materialicons-regular.otf'
$iconsDart = Join-Path $flutter 'packages\flutter\lib\src\material\icons.dart'

# 显式追加：
# 1) 当前还没用、但准备用的图标；
# 2) Flutter Material 组件内部隐式引用的图标（AppBar 默认返回键、PopupMenuButton
#    默认 more 图标、CloseButton/DrawerButton、DropdownButton、PopupMenuItem 勾选等）。
#    这些不会以 `Icons.xxx` 出现在业务源码里，只扫 src\lib 会把它们树摇掉，表现为
#    按钮还在、tooltip 还在，但图标位置是空的（2026-12-19 实测返回键 / 歌单操作菜单图标消失）。
$extra = @(
  'cloud_off_rounded', 'hourglass_top_rounded',
  'arrow_back', 'arrow_back_ios_new_rounded', 'arrow_back_ios', 'arrow_back_rounded',
  'arrow_forward', 'arrow_forward_ios', 'arrow_drop_down', 'arrow_drop_up',
  'more_vert', 'more_horiz', 'more_vert_rounded', 'more_horiz_rounded',
  'close', 'menu', 'done', 'check', 'cancel', 'clear', 'expand_more',
  'chevron_left', 'chevron_right', 'drag_handle', 'edit', 'favorite',
  'search', 'share', 'ios_share', 'add_circle', 'person', 'question_mark',
  'support', 'keyboard_outlined', 'skip_next', 'skip_previous', 'delete', 'refresh'
)

foreach ($p in @($subset, $full, $iconsDart)) {
  if (-not (Test-Path -LiteralPath $p)) { throw "缺少依赖：$p" }
}

# ---- 1. 图标名 → 码位（icons.dart 是权威口径）----
$map = @{}
$iconsText = [IO.File]::ReadAllText($iconsDart, [Text.Encoding]::UTF8)
foreach ($m in [regex]::Matches($iconsText, 'static\s+const\s+IconData\s+([A-Za-z0-9_]+)\s*=\s*IconData\(\s*0x([0-9a-fA-F]+)')) {
  $map[$m.Groups[1].Value] = [Convert]::ToInt32($m.Groups[2].Value, 16)
}
Write-Host "icons.dart：$($map.Count) 个图标"

# ---- 2. 源码里出现的图标名 ----
$names = New-Object System.Collections.Generic.SortedSet[string]
Get-ChildItem (Join-Path $proj 'src\lib') -Recurse -Filter *.dart | ForEach-Object {
  $text = [IO.File]::ReadAllText($_.FullName, [Text.Encoding]::UTF8)
  foreach ($m in [regex]::Matches($text, 'Icons\.([a-z0-9_]+)')) { [void]$names.Add($m.Groups[1].Value) }
}
foreach ($e in $extra) { [void]$names.Add($e) }
Write-Host "源码用到的图标名：$($names.Count) 个（含追加 $($extra.Count) 个）"

# ---- 3. 映射码位 ----
$codes = New-Object System.Collections.Generic.SortedSet[int]
$unknown = New-Object System.Collections.Generic.List[string]
foreach ($n in $names) {
  if ($map.ContainsKey($n)) {
    [void]$codes.Add($map[$n])
  } else {
    $unknown.Add($n)
  }
}
if ($unknown.Count -gt 0) {
  Write-Host ("icons.dart 里查不到（这些名字进不了字体）：" + ($unknown -join ', ')) -ForegroundColor Yellow
}
Write-Host "码位数：$($codes.Count)"

# ---- 4. 调 font-subset ----
# IconTreeShaker 的 stdin 格式：**十进制**码位、空格分隔、结尾换行（见
# icon_tree_shaker.dart）。写成 0x 逗号串不会报错，只会产出一个 1 KB 的空字体。
$codePointsLine = ((($codes | ForEach-Object { $_.ToString() }) -join ' ') + "`n")

$outDir = Join-Path $PSScriptRoot 'build\iconfont'
New-Item -ItemType Directory -Path $outDir -Force | Out-Null
$outFont = Join-Path $outDir 'MaterialIcons-Regular.otf'
if (Test-Path -LiteralPath $outFont) { Remove-Item -LiteralPath $outFont -Force }

$psi = New-Object System.Diagnostics.ProcessStartInfo
$psi.FileName = $subset
$psi.Arguments = '"' + $outFont + '" "' + $full + '"'
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$proc = [System.Diagnostics.Process]::Start($psi)
$proc.StandardInput.Write($codePointsLine)
$proc.StandardInput.Close()
$stdout = $proc.StandardOutput.ReadToEnd()
$stderr = $proc.StandardError.ReadToEnd()
$proc.WaitForExit()
if ($proc.ExitCode -ne 0) { throw "font-subset 失败（exit=$($proc.ExitCode)）：$stderr $stdout" }
if (-not (Test-Path -LiteralPath $outFont)) { throw "font-subset 没产出文件：$outFont" }

$o = Get-Item -LiteralPath $outFont
Write-Host ("生成：{0}  {1:N0} B  md5={2}" -f $o.FullName, $o.Length, (Get-FileHash -LiteralPath $o.FullName -Algorithm MD5).Hash.Substring(0,8))
if ($o.Length -lt 2000) {
  throw "字体只有 $($o.Length) B，明显是空壳（stdin 码位格式错了？）"
}

# ---- 5. 反向核验：源码里用到的每个图标都必须在字体里 ----
if (-not $SkipAudit) {
  # 直接调 dart.exe：`bin\dart.bat` 内部要用 `where` 和 PowerShell.exe，而本机
  # 默认 PATH 里不一定有 System32（2026-12-14 实测：调 bat 会报 "WHERE 不是内部命令"，
  # 退出码 1，看着像审计不通过）。
  $dartExe = Join-Path $flutter 'bin\cache\dart-sdk\bin\dart.exe'
  if (-not (Test-Path -LiteralPath $dartExe)) { throw "找不到 dart.exe：$dartExe" }
  Push-Location (Join-Path $proj 'src')
  try {
    & $dartExe run tool\icon_font_audit.dart --font $outFont
    $auditRc = $LASTEXITCODE
  } finally {
    Pop-Location
  }
  if ($auditRc -ne 0) { throw "图标审计没通过（exit=$auditRc），别部署" }
}

# ---- 6. 部署 ----
if ($Deploy) {
  $dests = @(
    (Join-Path $proj 'src\build\windows\x64\runner\Release\data\flutter_assets\fonts'),
    (Join-Path $proj '程序\data\flutter_assets\fonts'),
    (Join-Path $env:LOCALAPPDATA 'Programs\音乐\data\flutter_assets\fonts')
  )
  $srcMd5 = (Get-FileHash -LiteralPath $outFont -Algorithm MD5).Hash
  foreach ($d in $dests) {
    if (-not (Test-Path -LiteralPath $d)) { Write-Host "跳过（不存在）：$d"; continue }
    $target = Join-Path $d 'MaterialIcons-Regular.otf'
    Copy-Item -LiteralPath $outFont -Destination $target -Force
    $h = (Get-FileHash -LiteralPath $target -Algorithm MD5).Hash
    if ($h -ne $srcMd5) { throw "部署后哈希不一致：$target" }
    Write-Host "已部署：$d"
  }
  # 部署完再审一遍「真正会被加载的那份」，防止部署点里躺着旧字体。
  if (-not $SkipAudit) {
    $deployed = Join-Path $proj '程序\data\flutter_assets\fonts\MaterialIcons-Regular.otf'
    if (Test-Path -LiteralPath $deployed) {
      Push-Location (Join-Path $proj 'src')
      try {
        & $dartExe run tool\icon_font_audit.dart --font $deployed
        $deployAuditRc = $LASTEXITCODE
      } finally {
        Pop-Location
      }
      if ($deployAuditRc -ne 0) { throw "部署点字体审计没通过（exit=$deployAuditRc）" }
    }
  }
}

Write-Host ''
Write-Host '提醒：换字体不需要重编 app.so；但改完源码里的 Icons.* 一定要重跑本脚本。'