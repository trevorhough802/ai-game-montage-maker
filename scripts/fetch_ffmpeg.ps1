# Download an FFmpeg build with NVENC, Quick Sync and AMF support (BtbN GPL
# build) into app\windows\ffmpeg so it ships next to the app.
$ErrorActionPreference = "Stop"
$dest = "$PSScriptRoot\..\app\windows\ffmpeg"
$url = "https://github.com/BtbN/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-gpl-shared.zip"
$zip = Join-Path $env:TEMP "ffmpeg-win64.zip"
Write-Host "Downloading $url"
Invoke-WebRequest -Uri $url -OutFile $zip
$tmp = Join-Path $env:TEMP "ffmpeg-win64"
if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
Expand-Archive $zip -DestinationPath $tmp
New-Item -ItemType Directory -Force -Path $dest | Out-Null
Get-ChildItem "$tmp\*\bin\*" | Copy-Item -Destination $dest -Force
Write-Host "FFmpeg copied to $dest"
