<#
.SYNOPSIS
  Build native (MSVC) pkgconf 2.4.3 as pkgconf-2.4.3.exe, the exact name
  LibreOffice's configure.ac looks up on Windows.

  Runs in PowerShell and cmd on purpose: meson, ninja and cl.exe are native
  Windows programs, and starting them from Cygwin mixes two PATH formats.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$VsPath,
    [string]$ToolsDir = "D:\nativetools",
    [string]$PythonDir = "D:\python313"
)
$ErrorActionPreference = "Stop"

$Version = "2.4.3"
$Sha256  = "cea5b0ed69806b69c1900ce2f6f223a33f15230ad797243634df9fd56e64b156"
$Url     = "https://github.com/pkgconf/pkgconf/archive/refs/tags/pkgconf-$Version.tar.gz"
$Work    = "D:\pkgconf-build"
$Archive = "$Work\pkgconf.tar.gz"
$Src     = "$Work\src"

New-Item -ItemType Directory -Force -Path $ToolsDir, $Work | Out-Null
if (Test-Path $Src) { Remove-Item -Recurse -Force $Src }
New-Item -ItemType Directory -Force -Path $Src | Out-Null
Invoke-WebRequest -Uri $Url -OutFile $Archive
$actual = (Get-FileHash -Algorithm SHA256 -Path $Archive).Hash.ToLowerInvariant()
if ($actual -ne $Sha256) { throw "SHA256 mismatch for ${Url}: $actual" }
& "$env:SystemRoot\System32\tar.exe" -xzf $Archive --strip-components=1 -C $Src
if ($LASTEXITCODE -ne 0) { throw "tar failed: $LASTEXITCODE" }

# vcvars64 puts cl.exe, link.exe, INCLUDE and LIB in place for meson and ninja.
@"
@echo off
call "$VsPath\VC\Auxiliary\Build\vcvars64.bat" || exit /b 1
set "PATH=$PythonDir\Scripts;%PATH%"
set CC=cl
cd /d "$Src" || exit /b 1
meson setup _bn --buildtype=release --default-library=static -Dtests=disabled || exit /b 1
ninja -C _bn || exit /b 1
"@ | Set-Content -Encoding ascii "$Work\build.bat"
& cmd.exe /c "$Work\build.bat"
if ($LASTEXITCODE -ne 0) { throw "pkgconf build failed: $LASTEXITCODE" }

Copy-Item "$Src\_bn\pkgconf.exe" "$ToolsDir\pkgconf-$Version.exe" -Force
Get-ChildItem "$Src\_bn\*.dll" -ErrorAction SilentlyContinue | Copy-Item -Destination $ToolsDir -Force
Copy-Item "$PythonDir\Scripts\ninja.exe" "$ToolsDir\ninja.exe" -Force
& "$ToolsDir\pkgconf-$Version.exe" --version
if ($LASTEXITCODE -ne 0) { throw "pkgconf-$Version.exe does not run" }
Write-Host ">> Native pkgconf ready: $ToolsDir\pkgconf-$Version.exe"
