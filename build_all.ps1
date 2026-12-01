$ErrorActionPreference = 'Stop'

$env:JAVA_HOME = "D:\LocalSendDev\jdk\jdk-17"
$env:ANDROID_HOME = "D:\LocalSendDev\android-sdk"
$env:ANDROID_SDK_ROOT = "D:\LocalSendDev\android-sdk"
$env:GRADLE_USER_HOME = "D:\LocalSendDev\gradle-cache"
$env:CARGO_TARGET_DIR = "D:\UniDesk\target"
$flutterBin = "C:\Users\Luke\.antigravity-profiles\account2\home\flutter\bin"
$env:PATH = "$flutterBin;$env:USERPROFILE\.cargo\bin;$env:JAVA_HOME\bin;$env:ANDROID_HOME\cmdline-tools\latest\bin;$env:ANDROID_HOME\platform-tools;$env:PATH"

Write-Output "=== [1/3] Building LinkSend Windows x64 Release ==="
Set-Location "D:\UniDesk\app"
& "$flutterBin\flutter.bat" build windows --release
if ($LASTEXITCODE -ne 0) { throw "Windows build failed ($LASTEXITCODE)" }

$releaseRoot = "D:\UniDesk\releases"
New-Item -ItemType Directory -Force $releaseRoot | Out-Null

$winBuildOut = "D:\UniDesk\app\build\windows\x64\runner\Release"
$winDistDir = Join-Path $releaseRoot "LinkSend-Windows-x64"
if (Test-Path $winDistDir) { Remove-Item -Recurse -Force $winDistDir }
Copy-Item -Recurse -Force $winBuildOut $winDistDir

$winZip = Join-Path $releaseRoot "LinkSend-Windows-x64-Portable.zip"
if (Test-Path $winZip) { Remove-Item -Force $winZip }
Compress-Archive -Path "$winDistDir\*" -DestinationPath $winZip -Force
Write-Output "Windows package ready: $winZip"

Write-Output "=== [2/3] Building LinkSend Android arm64-v8a Release APK ==="
& "$flutterBin\flutter.bat" build apk --release --target-platform android-arm64 --split-per-abi
if ($LASTEXITCODE -ne 0) { throw "Android APK build failed ($LASTEXITCODE)" }

$apkSrc = "D:\UniDesk\app\build\app\outputs\flutter-apk\app-arm64-v8a-release.apk"
$apkDst = Join-Path $releaseRoot "LinkSend-Android-arm64.apk"
Copy-Item -Force $apkSrc $apkDst
Write-Output "Android APK ready: $apkDst"

Write-Output "=== [3/3] Release Artifacts Summary ==="
Get-ChildItem $releaseRoot | Select-Object Name, @{N="SizeMB";E={[math]::Round($_.Length/1MB, 2)}}, LastWriteTime
