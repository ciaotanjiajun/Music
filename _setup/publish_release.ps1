# 发布 GitHub Release（续67，续96 重写上传段）：建 release（已存在则复用）+ 逐个上传资产（同名旧资产先删）。
#
# 用法（pwsh 7）：
#   pwsh -File _setup\publish_release.ps1 -Tag v2026.12.18 -Title "音乐 2026.12.18" `
#        -NotesFile 发布\release\notes-2026.12.18.md `
#        -Assets 发布\release\music-setup-2026.12.18.exe,发布\release\music-win64-2026.12.18.zip
#
# tag 约定（续96 双通道；更新通道靠它分流，别乱改）：
#   主程序正式版  v<日期>           如 v2026.12.18     （非 prerelease）→ 正式版更新只认这种
#   主程序 debug  v<日期>.1         如 v2026.12.18.1   （prerelease）  → debug 版更新才认
#   插件          <id>-v<version>        如 netease-v2026.12.18.10       → 插件 checkUpdate 只认自己 id 的前缀
#   旧的四段序号 tag（v2026.12.18.9 / .10）已弃用，程序会忽略。
#
# 上传段为什么用 curl：Invoke-WebRequest -InFile 对 15MB+ 资产会超时/连接重置；
# 每次失败的 POST 还会在 release 上留一条 state=starter 的占位资产，重试前必须先删掉。
# curl 走 --http1.1 + --limit-rate（默认 150k）+ 多次重试，上传完再按 API 返回的
# digest（sha256:...）与本地 SHA256 比对。
#
# 凭据：优先 $env:GITHUB_TOKEN；没有就用 git credential fill 从 Windows 凭据管理器取。
param(
  [Parameter(Mandatory = $true)][string]$Tag,
  [Parameter(Mandatory = $true)][string]$Title,
  [string]$Notes = '',
  [string]$NotesFile = '',
  [Parameter(Mandatory = $true)][string[]]$Assets,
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

# 1) 找 / 建 release
$r = Invoke-WebRequest -Uri "https://api.github.com/repos/$repo/releases/tags/$Tag" -Headers $h -SkipHttpErrorCheck -TimeoutSec 30
if ($r.StatusCode -eq 200) {
  $rel = $r.Content | ConvertFrom-Json
  # 重跑发布时把标题/说明同步成这次传入的（资产重传了，说明也得跟上）。
  if (($rel.name -ne $Title) -or ($Notes -ne '' -and $rel.body -ne $Notes)) {
    $patch = @{ name = $Title; body = $Notes } | ConvertTo-Json -Depth 5
    $u = Invoke-WebRequest -Uri "https://api.github.com/repos/$repo/releases/$($rel.id)" -Method Patch -Headers $h `
      -Body ([Text.Encoding]::UTF8.GetBytes($patch)) -ContentType 'application/json' -SkipHttpErrorCheck -TimeoutSec 30
    if ($u.StatusCode -ne 200) { throw "更新 release 说明失败 HTTP $($u.StatusCode): $($u.Content)" }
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
  $c = Invoke-WebRequest -Uri "https://api.github.com/repos/$repo/releases" -Method Post -Headers $h `
    -Body ([Text.Encoding]::UTF8.GetBytes($body)) -ContentType 'application/json' -SkipHttpErrorCheck -TimeoutSec 30
  if ($c.StatusCode -notin 200, 201) { throw "建 release 失败 HTTP $($c.StatusCode): $($c.Content)" }
  $rel = $c.Content | ConvertFrom-Json
  Write-Host "CREATED release id=$($rel.id) tag=$Tag url=$($rel.html_url)"
} else {
  throw "查询 release 失败 HTTP $($r.StatusCode): $($r.Content)"
}

# 2) 上传资产（同名先删，幂等可重跑）
function Get-Assets {
  $resp = Invoke-WebRequest -Uri "https://api.github.com/repos/$repo/releases/$($rel.id)/assets?per_page=100" -Headers $h -SkipHttpErrorCheck -TimeoutSec 30
  if ($resp.StatusCode -ne 200) { throw "列资产失败 HTTP $($resp.StatusCode): $($resp.Content)" }
  return @($resp.Content | ConvertFrom-Json)
}
function Remove-Asset([long]$assetId) {
  $d = Invoke-WebRequest -Uri "https://api.github.com/repos/$repo/releases/assets/$assetId" -Method Delete -Headers $h -SkipHttpErrorCheck -TimeoutSec 30
  return $d.StatusCode
}

$existing = Get-Assets
foreach ($a in $Assets) {
  $f = Get-Item -LiteralPath (Join-Path $root $a)
  $name = $f.Name
  if ($name -match '[^\x00-\x7F]') { throw "资产文件名必须为 ASCII（GitHub 上传接口会把非 ASCII 名截成 '-.zip'）：$name" }
  foreach ($o in @($existing | Where-Object { $_.name -eq $name })) {
    $code = Remove-Asset $o.id
    Write-Host "DELETED old asset $name id=$($o.id) HTTP $code"
  }

  $url = "https://uploads.github.com/repos/$repo/releases/$($rel.id)/assets?name=$([uri]::EscapeDataString($name))"
  $body = Join-Path $env:TEMP ("gh-upload-{0}.json" -f $name)
  $uploaded = $null
  for ($try = 1; $try -le $MaxTry -and -not $uploaded; $try++) {
    # 上次失败留下的 starter 占位
    foreach ($s in @((Get-Assets) | Where-Object { $_.name -eq $name -and $_.state -ne 'uploaded' })) {
      Remove-Asset $s.id | Out-Null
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