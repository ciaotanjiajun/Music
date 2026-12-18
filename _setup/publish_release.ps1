# 发布脚本（续101）：GitHub 上稳定版与测试版分开存放——稳定版走 Releases，测试版只打 Tags。
#
# 用法（pwsh 7，必须在 pwsh 进程内用 & 调用，-File 方式传数组会摊成位置参数报错）：
# 正式版（发 Release + 上传资产 + 标记 Latest）：
#   & _setup\publish_release.ps1 -Tag v2026.12.18 -Title "音乐 2026.12.18" `
#       -NotesFile 发布\release\notes-2026.12.18.md `
#       -Assets @('发布\release\music-setup-2026.12.18.exe','发布\release\music-win64-2026.12.18.zip')
# 测试版（只打 Tag，不发 Release，不传 -Assets）：
#   & _setup\publish_release.ps1 -Tag v2026.12.18.1
#
# tag 约定（双通道；更新通道靠它分流，别乱改）：
#   主程序正式版  v<日期>    如 v2026.12.18   → GitHub Release（附构建资产，应用内更新只认这种）
#   主程序测试版  v<日期>.1  如 v2026.12.18.1 → 只打 Git Tag（不发 Release，只在 Tags 页）
#   插件正式版    <id>-v<日期>       如 netease-v2026.12.18
#   插件测试版    <id>-v<日期>.1     如 netease-v2026.12.18.1 → 只打 Git Tag
#   旧的四段序号 tag（v2026.12.18.9 / .10）已弃用，仅作为历史 tag 留档，程序会忽略。
#
# 为什么不是一条 Invoke-WebRequest 到底（续96 实测）：
# - 当前网络到 api.github.com / uploads.github.com 会随机「远程主机强迫关闭连接」，所有 API 调用都要能重试；
# - Invoke-WebRequest -InFile 对 15MB+ 资产会整包缓冲后超时；改用 curl.exe --http1.1 --limit-rate；
# - 每次失败的 POST 会在 release 上留一条 state=starter 的占位资产，重试前必须先删掉；
# - 上传完按 API 返回的 digest（sha256:...）与本地 SHA256 比对。
#
# 凭据：优先 $env:GITHUB_TOKEN；没有就用 git credential fill 从 Windows 凭据管理器取。
param(
  [Parameter(Mandatory = $true)][string]$Tag,
  [string]$Title = '',
  [string]$Notes = '',
  [string]$NotesFile = '',
  [string[]]$Assets = @(),
  [string]$TargetCommitish = 'main',
  [string]$RateLimit = '150k',
  [int]$MaxTry = 12
)

$ErrorActionPreference = 'Stop'
$repo = 'ciaotanjiajun/music'
$root = Split-Path -Parent $PSScriptRoot

if (-not $env:GITHUB_TOKEN) {
  $git = 'C:\Users\Admin\Downloads\git\cmd\git.exe'
  $out = "protocol=https`nhost=github.com`n`n" | & $git credential fill
  foreach ($line in $out) {
    if ($line -match '^password=(.+)$') { $env:GITHUB_TOKEN = $Matches[1] }
  }
}
if (-not $env:GITHUB_TOKEN) { throw '没有 GitHub 令牌（GITHUB_TOKEN / git credential 都取不到）' }

$h = @{
  Authorization              = "Bearer $($env:GITHUB_TOKEN)"
  'User-Agent'               = 'Music-Release-Publisher'
  Accept                     = 'application/vnd.github+json'
  'X-GitHub-Api-Version'     = '2022-11-28'
}
if ($NotesFile) {
  $Notes = [IO.File]::ReadAllText((Join-Path $root $NotesFile), [Text.Encoding]::UTF8)
}

$isTestTag = $Tag -match '^v\d{4}\.\d{1,2}\.\d{1,2}\.1$'
$isStableTag = $Tag -match '^v\d{4}\.\d{1,2}\.\d{1,2}$'
if (-not ($isTestTag -or $isStableTag)) {
  throw "非法 tag '$Tag'：正式版应为 vYYYY.MM.DD，测试版应为 vYYYY.MM.DD.1（旧的四段序号已弃用）"
}

# 带重试的 GitHub API 调用（只把预期内的状态码当结果返回，其余状态码与网络异常都重试）
function Invoke-GhApi {
  param([string]$Method = 'GET', [string]$Uri, [string]$JsonBody = '', [int[]]$Accept = @(200, 201, 204, 404, 422))
  for ($i = 1; $i -le 10; $i++) {
    try {
      $p = @{ Uri = $Uri; Method = $Method; Headers = $h; SkipHttpErrorCheck = $true; TimeoutSec = 60 }
      if ($JsonBody) {
        $p.Body = [Text.Encoding]::UTF8.GetBytes($JsonBody)
        $p.ContentType = 'application/json'
      }
      $resp = Invoke-WebRequest @p
      if ($resp.StatusCode -in $Accept) { return $resp }
      Write-Host "  api $Method $($Uri.Substring(30)) -> HTTP $($resp.StatusCode)，重试($i)"
    } catch {
      Write-Host "  api $Method $($Uri.Substring(30)) 异常：$($_.Exception.Message)，重试($i)"
    }
    Start-Sleep -Seconds 5
  }
  throw "API 请求失败：$Method $Uri"
}

function Get-Assets {
  $resp = Invoke-GhApi -Uri "https://api.github.com/repos/$repo/releases/$($rel.id)/assets?per_page=100" -Accept @(200)
  return @($resp.Content | ConvertFrom-Json)
}

# 0) 测试版（v<日期>.1）：只打 Git Tag，不创建 GitHub Release；只出现在仓库 Tags 页
if ($isTestTag) {
  $tr = Invoke-GhApi -Uri "https://api.github.com/repos/$repo/git/ref/tags/$Tag"
  if ($tr.StatusCode -eq 200) {
    Write-Host "TEST tag already exists tag=$Tag (no Release)"
    return
  }
  if ($tr.StatusCode -ne 404) { throw "查询 tag 失败 HTTP $($tr.StatusCode): $($tr.Content)" }
  $head = Invoke-GhApi -Uri "https://api.github.com/repos/$repo/commits/$TargetCommitish" -Accept @(200)
  $sha = ($head.Content | ConvertFrom-Json).sha
  $body = @{ ref = "refs/tags/$Tag"; sha = $sha } | ConvertTo-Json -Depth 5
  $c = Invoke-GhApi -Method Post -Uri "https://api.github.com/repos/$repo/git/refs" -JsonBody $body -Accept @(200, 201, 422)
  if ($c.StatusCode -eq 422) {
    Write-Host "TEST tag already exists tag=$Tag (no Release)"
  } else {
    Write-Host "CREATED test tag $Tag -> $sha (no Release)"
  }
  return
}

if (-not $Title) { $Title = '音乐 ' + ($Tag -replace '^v', '') }
if (-not $Assets -or $Assets.Count -eq 0) { throw '正式版发布必须提供 -Assets（测试版只打 Tag，不需要资产）' }

# 1) 找 / 建 release（仅正式版）
$r = Invoke-GhApi -Uri "https://api.github.com/repos/$repo/releases/tags/$Tag"
if ($r.StatusCode -eq 200) {
  $rel = $r.Content | ConvertFrom-Json
  # 重跑发布时把标题/说明同步成这次传入的（资产重传了，说明也得跟上）。
  if (($rel.name -ne $Title) -or ($Notes -ne '' -and $rel.body -ne $Notes)) {
    $patch = @{ name = $Title; body = $Notes } | ConvertTo-Json -Depth 5
    $u = Invoke-GhApi -Method Patch -Uri "https://api.github.com/repos/$repo/releases/$($rel.id)" -JsonBody $patch -Accept @(200)
    Write-Host "UPDATED release id=$($rel.id) name/body"
  }
  Write-Host "REUSE release id=$($rel.id) tag=$Tag"
} elseif ($r.StatusCode -eq 404) {
  $body = @{
    tag_name         = $Tag
    name             = $Title
    body             = $Notes
    draft            = $false
    prerelease       = $false
    target_commitish = 'main'
  } | ConvertTo-Json -Depth 5
  $c = Invoke-GhApi -Method Post -Uri "https://api.github.com/repos/$repo/releases" -JsonBody $body -Accept @(200, 201)
  $rel = $c.Content | ConvertFrom-Json
  Write-Host "CREATED release id=$($rel.id) tag=$Tag url=$($rel.html_url)"
} else {
  throw "查询 release 失败 HTTP $($r.StatusCode): $($r.Content)"
}

# 2) 上传资产（同名先删，幂等可重跑）
$existing = Get-Assets
foreach ($a in $Assets) {
  $f = Get-Item -LiteralPath (Join-Path $root $a)
  $name = $f.Name
  if ($name -match '[^\x00-\x7F]') { throw "资产文件名必须为 ASCII（GitHub 上传接口会把非 ASCII 名截成 '-.zip'）：$name" }
  foreach ($o in @($existing | Where-Object { $_.name -eq $name })) {
    $d = Invoke-GhApi -Method Delete -Uri "https://api.github.com/repos/$repo/releases/assets/$($o.id)" -Accept @(200, 204, 404)
    Write-Host "DELETED old asset $name id=$($o.id) HTTP $($d.StatusCode)"
  }

  $url = "https://uploads.github.com/repos/$repo/releases/$($rel.id)/assets?name=$([uri]::EscapeDataString($name))"
  $body = Join-Path $env:TEMP ("gh-upload-{0}.json" -f $name)
  $uploaded = $null
  for ($try = 1; $try -le $MaxTry -and -not $uploaded; $try++) {
    # 上次失败留下的 starter 占位
    foreach ($s in @((Get-Assets) | Where-Object { $_.name -eq $name -and $_.state -ne 'uploaded' })) {
      Invoke-GhApi -Method Delete -Uri "https://api.github.com/repos/$repo/releases/assets/$($s.id)" -Accept @(200, 204, 404) | Out-Null
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $code = (& curl.exe -sS -o $body -w '%{http_code}' --http1.1 --max-time 1500 --limit-rate $RateLimit `
        -H "Authorization: Bearer $($env:GITHUB_TOKEN)" -H 'Expect:' -H 'Content-Type: application/octet-stream' `
        --data-binary "@$($f.FullName)" $url 2>$null) -join ''
    $code = $code.Trim()
    Write-Host ("  try#{0} {1} -> HTTP {2} ({3:N0}s)" -f $try, $name, $code, $sw.Elapsed.TotalSeconds)
    if ($code -eq '201') {
      $uploaded = Get-Content -Raw -LiteralPath $body | ConvertFrom-Json
      break
    }
    Start-Sleep -Seconds 12
  }
  if (-not $uploaded) { throw "上传失败（重试 $MaxTry 次）：$name" }

  $localSha = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash.ToLower()
  $remoteHex = ('' + $uploaded.digest) -replace '^sha256:', ''
  $same = ($remoteHex -eq $localSha)
  Write-Host ("UPLOADED {0} bytes={1} digest={2} localSha={3} match={4} id={5}" -f $uploaded.name, $uploaded.size, $uploaded.digest, $localSha, $same, $uploaded.id)
  if (-not $same) { throw "摘要不一致：$name" }
}
Write-Host "DONE tag=$Tag url=$($rel.html_url)"