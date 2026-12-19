#requires -Version 7
<#
.SYNOPSIS
  写入版本号：正式版 / debug 版双通道，一次同步六处版本源。

.DESCRIPTION
  版本口径（见 src\lib\src\app_version.dart）：
    - 正式版（-Channel release）：版本号只有日期，如 2026.12.19
    - debug 版（-Channel debug）：日期后加 `.N`，表示当天第 N 版，如 2026.12.19.2

  Android versionCode 规则：YYYYMMDD * 100 + (debug ? N : 0)
    （当天第 N 版支持两位序号，避免 `.10` 的 code 与次日正式版相撞）
    pub_semver 只允许 x.y.z 三段，所以 pubspec 的 version: 写 `<日期>+<code>`；
    debug 版的 versionName（2026.12.19.2）由构建时 `--build-name` 覆盖。

  写入的六处：
    1. src\pubspec.yaml                version: <日期>+<code>
    2. src\lib\src\app_version.dart    channel / date / pre
    3. _setup\setup.iss                AppVersion / AppFull / AppVer4
    4. _setup\apply_exe_meta.ps1       $fileVer / $prodVer
    5. _setup\do_aot.bat               DartDefines 里 FLUTTER_BUILD_NAME / NUMBER 的 base64
    6. .github\workflows\build-windows.yml  rcedit 版本与 zip 名

.EXAMPLE
  pwsh -File _setup\set_version.ps1
  pwsh -File _setup\set_version.ps1 -Channel debug -Pre 2
  pwsh -File _setup\set_version.ps1 -Channel release -Date 2026.12.19
#>
param(
  [ValidateSet('release', 'debug')]
  [string]$Channel = 'release',
  [string]$Date = '',
  [ValidateRange(1, 99)]
  [int]$Pre = 1
)

$ErrorActionPreference = 'Stop'

$proj = Split-Path -Parent $PSScriptRoot   # D:\music

if ([string]::IsNullOrWhiteSpace($Date)) {
  $Date = (Get-Date).ToString('yyyy.MM.dd')
}
if ($Date -notmatch '^\d{4}\.\d{2}\.\d{2}$') {
  throw "日期格式应为 YYYY.MM.DD：$Date"
}

$isDebug = $Channel -eq 'debug'
$buildNo = if ($isDebug) { $Pre } else { 0 }
$versionName = if ($isDebug) { "$Date.$Pre" } else { $Date }
$code = [long]($Date -replace '\.', '') * 100 + $buildNo
$ver4 = if ($isDebug) { $versionName } else { "$Date.0" }

function Read-Src([string]$path) {
  $bytes = [IO.File]::ReadAllBytes($path)
  $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
  $text = [Text.UTF8Encoding]::new($hasBom).GetString($bytes)
  if ($hasBom) { $text = $text.Substring(1) }
  return @{ Text = $text; Bom = $hasBom }
}

function Write-Src([string]$path, [string]$text, [bool]$bom) {
  [IO.File]::WriteAllText($path, $text, [Text.UTF8Encoding]::new($bom))
}

function Set-Text {
  param(
    [string]$Path,
    [string]$Pattern,
    [string]$Replacement,
    [string]$Label,
    [int]$Expect = 1
  )
  $src = Read-Src $Path
  $rx = [regex]$Pattern
  $n = $rx.Matches($src.Text).Count
  if ($n -ne $Expect) {
    throw "${Label}：$Path 匹配到 $n 处（期望 $Expect），模式：$Pattern"
  }
  $new = $rx.Replace($src.Text, $Replacement.Replace('$', '$$'))
  if ($new -ceq $src.Text) {
    Write-Host "未变  $Label（已是目标值）"
    return
  }
  Write-Src $Path $new $src.Bom
  Write-Host "OK    $Label"
}

# 1) pubspec.yaml
Set-Text -Path (Join-Path $proj 'src\pubspec.yaml') `
  -Pattern '(?m)^version:.*$' `
  -Replacement "version: $Date+$code" `
  -Label 'pubspec.yaml version'

# 2) app_version.dart
$av = Join-Path $proj 'src\lib\src\app_version.dart'
Set-Text -Path $av -Pattern "static const String channel = '[a-z]+';" `
  -Replacement "static const String channel = '$Channel';" -Label 'app_version.dart channel'
Set-Text -Path $av -Pattern "static const String date = '[\d.]+';" `
  -Replacement "static const String date = '$Date';" -Label 'app_version.dart date'
Set-Text -Path $av -Pattern "static const int pre = \d+;" `
  -Replacement "static const int pre = $buildNo;" -Label 'app_version.dart pre'

# 3) setup.iss
$iss = Join-Path $proj '_setup\setup.iss'
Set-Text -Path $iss -Pattern '(?m)^#define AppVersion "[^"]*"' `
  -Replacement "#define AppVersion `"$Date`"" -Label 'setup.iss AppVersion'
Set-Text -Path $iss -Pattern '(?m)^#define AppFull "[^"]*"' `
  -Replacement "#define AppFull `"$versionName`"" -Label 'setup.iss AppFull'
Set-Text -Path $iss -Pattern '(?m)^#define AppVer4 "[^"]*"' `
  -Replacement "#define AppVer4 `"$ver4`"" -Label 'setup.iss AppVer4'

# 4) apply_exe_meta.ps1
$meta = Join-Path $proj '_setup\apply_exe_meta.ps1'
Set-Text -Path $meta -Pattern "(?m)^\`$fileVer = '[^']*'" `
  -Replacement "`$fileVer = '$versionName'" -Label 'apply_exe_meta.ps1 $fileVer'
Set-Text -Path $meta -Pattern "(?m)^\`$prodVer = '[^']*'" `
  -Replacement "`$prodVer = '$versionName'" -Label 'apply_exe_meta.ps1 $prodVer'

# 5) do_aot.bat：解出 DartDefines 里每条 base64，改完再编回去
$bat = Join-Path $proj '_setup\do_aot.bat'
$src = Read-Src $bat
$m = [regex]::Match($src.Text, '--DartDefines=([^"]+)')
if (-not $m.Success) { throw 'do_aot.bat 里找不到 --DartDefines="..."' }
$tokens = $m.Groups[1].Value -split ','
$newTokens = foreach ($t in $tokens) {
  $txt = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($t))
  if ($txt.StartsWith('FLUTTER_BUILD_NAME=')) {
    $txt = "FLUTTER_BUILD_NAME=$versionName"
  } elseif ($txt.StartsWith('FLUTTER_BUILD_NUMBER=')) {
    $txt = "FLUTTER_BUILD_NUMBER=$code"
  }
  [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($txt))
}
$joined = $newTokens -join ','
$newBat = $src.Text.Remove($m.Groups[1].Index, $m.Groups[1].Length).Insert($m.Groups[1].Index, $joined)
if ($newBat -cne $src.Text) {
  Write-Src $bat $newBat $src.Bom
  Write-Host 'OK    do_aot.bat DartDefines'
} else {
  Write-Host '未变  do_aot.bat DartDefines（已是目标值）'
}

# 6) build-windows.yml：日期形态的版本串全部替换
$wf = Join-Path $proj '.github\workflows\build-windows.yml'
$src = Read-Src $wf
$rxWf = [regex]'\b\d{4}\.\d{1,2}\.\d{1,2}(?:\.\d+)?\b'
$hits = $rxWf.Matches($src.Text).Count
if ($hits -lt 1) { throw "build-windows.yml 里没找到版本串" }
$newWf = $rxWf.Replace($src.Text, $versionName)
if ($newWf -cne $src.Text) {
  Write-Src $wf $newWf $src.Bom
  Write-Host "OK    build-windows.yml（$hits 处）"
} else {
  Write-Host '未变  build-windows.yml（已是目标值）'
}

$chanText = if ($isDebug) { 'debug 版' } else { '正式版' }
Write-Host ''
Write-Host "版本写入完成：$chanText  $versionName  （Android versionCode=$code）"