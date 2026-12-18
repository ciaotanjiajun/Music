param([string]$Token)
$ErrorActionPreference = 'Stop'
$rid = 487848579
$repo = 'ciaotanjiajun/music'
$h = @{ Authorization = "Bearer $Token"; 'User-Agent' = 'x'; Accept = 'application/vnd.github+json'; 'X-GitHub-Api-Version' = '2022-11-28' }

function Get-Assets {
  Invoke-RestMethod -Uri "https://api.github.com/repos/$repo/releases/$rid/assets" -Headers $h
}
function Remove-Starter([string]$name) {
  foreach ($a in Get-Assets) {
    if ($a.name -eq $name -and $a.state -ne 'uploaded') {
      Invoke-RestMethod -Method Delete -Uri "https://api.github.com/repos/$repo/releases/assets/$($a.id)" -Headers $h
      Write-Output "  removed stale $name"
    }
  }
}
function Upload([string]$path, [string]$ctype) {
  $name = [IO.Path]::GetFileName($path)
  $url = "https://uploads.github.com/repos/$repo/releases/$rid/assets?name=$name"
  for ($i = 1; $i -le 14; $i++) {
    Remove-Starter $name
    $code = & curl.exe -sS -o NUL -w "%{http_code}" --http1.1 --max-time 900 --limit-rate 120k `
      -H "Authorization: Bearer $Token" -H "Expect:" -H "Content-Type: $ctype" `
      --data-binary "@$path" $url 2>$null
    Write-Output "  try#$i $name -> $code"
    if ($code -eq '201') { return $true }
    Start-Sleep -Seconds 15
  }
  return $false
}

$jobs = @(
  @('D:\music\发布\release\music-setup-2026.12.18.10.exe', 'application/octet-stream'),
  @('D:\music\发布\release\music-win64-2026.12.18.10.zip', 'application/zip'),
  @('D:\music\发布\android\music-android-2026.12.18.10-arm64.apk', 'application/vnd.android.package-archive')
)
foreach ($j in $jobs) {
  Write-Output "== $([IO.Path]::GetFileName($j[0]))"
  $ok = Upload $j[0] $j[1]
  Write-Output "== $([IO.Path]::GetFileName($j[0])) done=$ok"
}
Write-Output '--- final assets ---'
Get-Assets | ForEach-Object { Write-Output "$($_.name) $($_.size) $($_.state)" }