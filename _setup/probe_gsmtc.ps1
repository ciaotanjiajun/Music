[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime | Out-Null
$null = [Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager,Windows.Media.Control,ContentType=WindowsRuntime]

# PS 5.1 下 IAsyncOperation<T> 的 __ComObject 不暴露 GetResults()，必须经
# System.WindowsRuntimeSystemExtensions.AsTask<T> 反射适配后取 Result。
$asTaskGeneric = $null
foreach ($m in [System.WindowsRuntimeSystemExtensions].GetMethods()) {
  if ($m.Name -eq 'AsTask' -and $m.GetParameters().Count -eq 1 -and $m.GetParameters()[0].ParameterType.Name -like 'IAsyncOperation*') {
    $asTaskGeneric = $m
    break
  }
}
function Await($op, $resultType) {
  $t = $asTaskGeneric.MakeGenericMethod($resultType).Invoke($null, @($op))
  $t.Wait() | Out-Null
  $t.Result
}

$mgr = Await ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager]::RequestAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionManager])
$sessions = @($mgr.GetSessions())
Write-Output ("GSMTC session count: " + $sessions.Count)
foreach ($s in $sessions) {
  try {
    $info = $s.GetPlaybackInfo()
    $st = $info.PlaybackStatus
    $p = Await ($s.TryGetMediaPropertiesAsync()) ([Windows.Media.Control.GlobalSystemMediaTransportControlsSessionMediaProperties])
    $hasThumb = ($null -ne $p.Thumbnail)
    Write-Output ("---")
    Write-Output ("app    = " + $s.SourceAppUserModelId)
    Write-Output ("status = " + $st)
    Write-Output ("title  = [" + $p.Title + "]")
    Write-Output ("artist = [" + $p.Artist + "]")
    Write-Output ("album  = [" + $p.AlbumTitle + "]")
    Write-Output ("thumb  = " + $hasThumb)
    $tl = $s.GetTimelineProperties()
    Write-Output ("pos    = " + [int]$tl.Position.TotalSeconds + "s / " + [int]$tl.EndTime.TotalSeconds + "s")
  } catch {
    Write-Output ("--- session error: " + $_.Exception.Message)
  }
}
