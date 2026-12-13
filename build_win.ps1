$log = 'C:\Users\Admin\Downloads\music\build_win.log'
"START $(Get-Date -Format 'HH:mm:ss')" | Set-Content $log
$env:PATH = "C:\Users\Admin\Downloads\dev_tools\git\cmd;C:\Users\Admin\Downloads\dev_tools\flutter\bin;" + $env:PATH
$env:PUB_HOSTED_URL = 'https://pub.flutter-io.cn'
$env:FLUTTER_STORAGE_BASE_URL = 'https://storage.flutter-io.cn'
Set-Location 'C:\Users\Admin\Downloads\music\src'
flutter analyze 2>&1 | Select-String 'error|warning|issues found' | Add-Content $log
flutter build windows --release 2>&1 | Add-Content $log
"BUILD_EXIT=$LASTEXITCODE" | Add-Content $log
"DONE $(Get-Date -Format 'HH:mm:ss')" | Add-Content $log
