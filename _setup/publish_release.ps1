# 发布 GitHub Release（续67）：建 release（已存在则复用）+ 逐个上传资产（同名旧资产先删）。
#
# 用法（pwsh 7）：
#   pwsh -File _setup\publish_release.ps1 -Tag v2026.12.14.32 -Title "音乐 2026.12.14.32" `
#        -NotesFile notes.txt -Assets 发布\release\music-setup-2026.12.14.32.exe,...
#
# tag 约定（更新通道靠它分流，别乱改）：
#   主程序  v<CalVer>        如 v2026.12.14.32  → UpdateService.fetchLatest 只认这种
#   插件    <id>-v<version>  如 netease-v0.1.2   → 插件 checkUpdate 只认自己 id 的前缀
#
# 凭据：优先 $env:GITHUB_TOKEN；没有就用 git credential fill 从 Windows 凭据管理器取。
param(
  [Parameter(Mandatory = $true)][string]$Tag,
  [Parameter(Mandatory = $true)][string]$Title,
  [string]$Notes = '',
  [string]$NotesFile = '',
  [Parameter(Mandatory = $true)][string[]]$Assets
)

$ErrorActionPreference = 'Stop'
$repo = 'ciaotanjiajun/music'
$root = Split-Path -Parent $PSScriptRoot

if (-not $env:GITHUB_TOKEN) {
  $git = 'C:\Users\Admin\Downloads\dev_tools\git\cmd\git.exe'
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
$listResp = Invoke-WebRequest -Uri "https://api.github.com/repos/$repo/releases/$($rel.id)/assets?per_page=100" -Headers $h -SkipHttpErrorCheck -TimeoutSec 30
$existing = @()
if ($listResp.StatusCode -eq 200) { $existing = @($listResp.Content | ConvertFrom-Json) }

foreach ($a in $Assets) {
  $f = Get-Item -LiteralPath (Join-Path $root $a)
  $name = $f.Name
  if ($name -match '[^\x00-\x7F]') { throw "资产文件名必须为 ASCII（GitHub 上传接口会把非 ASCII 名截成 '-.zip'）：$name" }
  foreach ($o in @($existing | Where-Object { $_.name -eq $name })) {
    $d = Invoke-WebRequest -Uri "https://api.github.com/repos/$repo/releases/assets/$($o.id)" -Method Delete -Headers $h -SkipHttpErrorCheck -TimeoutSec 30
    Write-Host "DELETED old asset $name id=$($o.id) HTTP $($d.StatusCode)"
  }
  $up = Invoke-WebRequest -Uri "https://uploads.github.com/repos/$repo/releases/$($rel.id)/assets?name=$([uri]::EscapeDataString($name))" `
    -Method Post -Headers $h -InFile $f.FullName -ContentType 'application/octet-stream' -SkipHttpErrorCheck -TimeoutSec 600
  if ($up.StatusCode -notin 200, 201) { throw "上传失败 $name HTTP $($up.StatusCode): $($up.Content)" }
  $j = $up.Content | ConvertFrom-Json
  $localSha = (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash.ToLower()
  $remoteHex = ('' + $j.digest) -replace '^sha256:', ''
  $same = ($remoteHex -eq $localSha)
  Write-Host ("UPLOADED {0} bytes={1} digest={2} localSha={3} match={4} id={5}" -f $j.name, $j.size, $j.digest, $localSha, $same, $j.id)
  if (-not $same) { throw "摘要不一致：$name" }
}
Write-Host "DONE tag=$Tag url=$($rel.html_url)"