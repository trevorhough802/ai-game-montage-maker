# Build the Rust engine for Windows.
#   .\scripts\build_core.ps1            # portable release build
#   .\scripts\build_core.ps1 -Native    # tuned for this CPU (e.g. i9-14900K: AVX2, FMA)
param([switch]$Native)
$ErrorActionPreference = "Stop"
Push-Location "$PSScriptRoot\..\core"
try {
  if ($Native) { $env:RUSTFLAGS = "-C target-cpu=native" }
  cargo build --release -p montage-ffi -p montage-cli
  Write-Host "Engine built: core\target\release\montage_ffi.dll"
} finally { Pop-Location }
