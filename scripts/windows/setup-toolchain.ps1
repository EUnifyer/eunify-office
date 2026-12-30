<#
.SYNOPSIS
  Provision a GitHub-hosted windows-2022 runner for the EUnifyer Office build.
  Idempotent. Installs Cygwin, native Python + meson/ninja, native pkgconf
  2.4.3, and native ccache; verifies VS 2022 with ATL and clang-cl.
  Expects the checkout at D:\lo (short path) and build output on D:.
#>
[CmdletBinding()]
param()
$ErrorActionPreference = "Stop"

function Assert-Sha256($Path, $Expected) {
    $actual = (Get-FileHash -Algorithm SHA256 -Path $Path).Hash.ToLowerInvariant()
    if ($actual -ne $Expected.ToLowerInvariant()) {
        throw "SHA256 mismatch for $Path`n  expected $Expected`n  actual   $actual"
    }
    Write-Host ">> SHA256 OK: $(Split-Path $Path -Leaf)"
}

function Download-Verified($Url, $Path, $Sha256) {
    if (Test-Path $Path) { Assert-Sha256 $Path $Sha256; return }
    Write-Host ">> Downloading $Url"
    Invoke-WebRequest -Uri $Url -OutFile $Path
    Assert-Sha256 $Path $Sha256
}

$CygwinRoot = "D:\cygwin64"
$ToolsDir   = "D:\nativetools"
$PythonDir  = "D:\python313"
New-Item -ItemType Directory -Force -Path $ToolsDir, "D:\tools" | Out-Null

# --- Visual Studio 2022 with ATL (runner ships Enterprise; do not install) ---
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
if (-not (Test-Path $vswhere)) { throw "vswhere.exe not found - VS 2022 is required" }
$vsPath = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.ATL -property installationPath
if (-not $vsPath) { throw "No VS 2022 installation with VC ATL found (vswhere)" }
Write-Host ">> VS 2022 (with ATL): $vsPath"

# --- clang-cl (runner ships LLVM; install only if missing) ---
if (-not (Get-Command clang-cl.exe -ErrorAction SilentlyContinue) -and -not (Test-Path "C:\Program Files\LLVM\bin\clang-cl.exe")) {
    choco install -y llvm
}
if (-not (Test-Path "C:\Program Files\LLVM\bin\clang-cl.exe")) { throw "clang-cl.exe not found" }
Write-Host ">> clang-cl: C:\Program Files\LLVM\bin\clang-cl.exe"

# --- Cygwin ---
if (-not (Test-Path "$CygwinRoot\bin\bash.exe")) {
    $setup = "D:\tools\setup-x86_64.exe"
    # Cygwin publishes no checksum for setup-x86_64.exe and the file changes
    # regularly, so this one download cannot be hash-pinned; it is fetched
    # over HTTPS from cygwin.com only, and the install is verified below.
    Invoke-WebRequest -Uri "https://www.cygwin.com/setup-x86_64.exe" -OutFile $setup
    Write-Host ">> Installing Cygwin (this takes several minutes)..."
    # setup-x86_64.exe can return while its child still installs; wait on it.
    $p = Start-Process -FilePath $setup -Wait -PassThru -ArgumentList @(
        "-q", "-n", "-N", "-d", "-B", "-R", $CygwinRoot,
        "-s", "https://mirrors.kernel.org/sourceware/cygwin/",
        "-l", "$CygwinRoot\packages",
        "-P", "autoconf,automake,bison,flex,gcc-g++,gdb,git,gnupg2,gperf,make,nasm,openssl,perl,perl-Archive-Zip,pkg-config,python3,python39,unzip,wget,zip,zstd,m4,patch,diffutils,findutils,file,dos2unix,meson,ninja",
        "--no-shortcuts")
    if ($p.ExitCode -ne 0) { throw "Cygwin setup failed: $($p.ExitCode)" }
}
if (-not (Test-Path "$CygwinRoot\bin\bash.exe")) { throw "Cygwin bash.exe missing after setup" }
Write-Host ">> Cygwin: $CygwinRoot"

# --- Native Python 3.13.3 (embeddable zip; the MSI installer fails with
# 1603 on the runner) ---
if (-not (Test-Path "$PythonDir\python.exe")) {
    $zip = "D:\tools\python-3.13.3-embed-amd64.zip"
    Download-Verified "https://www.python.org/ftp/python/3.13.3/python-3.13.3-embed-amd64.zip" $zip "59ff76e16e6597de47474fb22be69e7191a89116910d728ab735079b078e52db"
    Expand-Archive -Path $zip -DestinationPath $PythonDir -Force
    # The shipped python313._pth does not include Lib\site-packages, so python
    # cannot see what pip installs; add the path before installing anything.
    $pth = Get-ChildItem "$PythonDir\python3*._pth" | Select-Object -First 1
    if ($pth -and -not (Select-String -Path $pth.FullName -SimpleMatch "Lib\site-packages" -Quiet)) {
        Add-Content -Path $pth.FullName -Value "Lib\site-packages"
    }
}
# Embeddable python ships without pip, so run pip from its wheel. These tools
# build a release, so all of them are pinned by hash.
$pip = "D:\tools\pip-26.3.1-py3-none-any.whl"
Download-Verified "https://files.pythonhosted.org/packages/81/58/267b69da183283de67d6f1567dca30b7725f556a5a96451a096e426097e4/pip-26.3.1-py3-none-any.whl" $pip "5a08f47025d7d2502ca1434017098ba9ad26ab253cbfde8065aa4accc0d22afb"
& "$PythonDir\python.exe" "$pip/pip" install --disable-pip-version-check --no-deps --only-binary=:all: --require-hashes -r "$PSScriptRoot\requirements-build.txt"
if ($LASTEXITCODE -ne 0) { throw "Installing meson and ninja failed: $LASTEXITCODE" }
if (-not (Test-Path "$PythonDir\Scripts\meson.exe")) { throw "meson.exe missing after pip install" }
if (-not (Test-Path "$PythonDir\Scripts\ninja.exe")) { throw "ninja.exe missing after pip install" }
Write-Host ">> Native meson/ninja: $PythonDir\Scripts"

# --- Native pkgconf 2.4.3 (built with native meson + MSVC) ---
& "$PSScriptRoot\build-native-pkgconf.ps1" -VsPath $vsPath -ToolsDir $ToolsDir -PythonDir $PythonDir
if (-not (Test-Path "$ToolsDir\pkgconf-2.4.3.exe")) { throw "pkgconf-2.4.3.exe missing after build" }

# --- Native ccache (MSVC support; configure auto-detects it from PATH) ---
if (-not (Test-Path "$ToolsDir\ccache.exe")) {
    $zip = "D:\tools\ccache-4.11.2-windows-x86_64.zip"
    Download-Verified "https://github.com/ccache/ccache/releases/download/v4.11.2/ccache-4.11.2-windows-x86_64.zip" $zip "1f39f3ad5aae3fe915e99ad1302633bc8f6718e58fa7c0de2b0ba7e080f0f08c"
    Expand-Archive -Path $zip -DestinationPath "D:\tools\ccache" -Force
    Copy-Item -Path "D:\tools\ccache\ccache-4.11.2-windows-x86_64\ccache.exe" -Destination "$ToolsDir\ccache.exe" -Force
}
# --- Native GNU Make (LibreOffice's own build of it) ---
# With Cygwin make, configure passes the compiler as /cygdrive/c/..., which the
# native ccache cannot start. The native make switches configure to C:/ paths.
# Configure picks this file up by itself, so leave it out for Cygwin make.
$nativeMake = $env:MAKE_FLAVOR -ne "cygwin"
if ($nativeMake -and -not (Test-Path "$CygwinRoot\opt\lo\bin\make.exe")) {
    $make = "D:\tools\make-4.2.1-msvc.exe"
    Download-Verified "https://dev-www.libreoffice.org/bin/cygwin/make-4.2.1-msvc.exe" $make "146d6f2b0ea57647b11b506a95048a7be73232e1feeeccbc1013651f992423d8"
    New-Item -ItemType Directory -Force -Path "$CygwinRoot\opt\lo\bin" | Out-Null
    Copy-Item -Path $make -Destination "$CygwinRoot\opt\lo\bin\make.exe" -Force
}

$env:CCACHE_DIR = "D:\ccache"
New-Item -ItemType Directory -Force -Path $env:CCACHE_DIR | Out-Null
& "$ToolsDir\ccache.exe" --version | Select-Object -First 1
& "$ToolsDir\ccache.exe" --set-config max_size=5G
& "$ToolsDir\ccache.exe" --set-config base_dir=D:/lo

# Report every missing tool together instead of stopping at the first one.
$missing = @()
if (-not $vsPath) { $missing += "VS 2022 with VC ATL" }
if (-not (Test-Path "C:\Program Files\LLVM\bin\clang-cl.exe")) { $missing += "clang-cl.exe" }
if (-not (Test-Path "$CygwinRoot\bin\bash.exe")) { $missing += "Cygwin bash.exe" }
if (-not (Test-Path "$CygwinRoot\bin\nasm.exe")) { $missing += "Cygwin nasm" }
if (-not (Test-Path "$PythonDir\python.exe")) { $missing += "native python.exe" }
if (-not (Test-Path "$PythonDir\Scripts\meson.exe")) { $missing += "native meson.exe" }
if (-not (Test-Path "$PythonDir\Scripts\ninja.exe")) { $missing += "native ninja.exe" }
if (-not (Test-Path "$ToolsDir\pkgconf-2.4.3.exe")) { $missing += "native pkgconf-2.4.3.exe" }
if (-not (Test-Path "$ToolsDir\ccache.exe")) { $missing += "native ccache.exe" }
if ($nativeMake -and -not (Test-Path "$CygwinRoot\opt\lo\bin\make.exe")) { $missing += "native make.exe" }
if ($missing.Count) { throw "Toolchain incomplete, missing: $($missing -join ', ')" }

"CCACHE_DIR=D:/ccache" >> $env:GITHUB_ENV
"NATIVE_MESON=D:/python313/Scripts/meson.exe" >> $env:GITHUB_ENV
"NATIVE_TOOLS_WIN=D:/nativetools" >> $env:GITHUB_ENV
"CYGWIN_ROOT=D:/cygwin64" >> $env:GITHUB_ENV
Write-Host ">> Toolchain ready"
