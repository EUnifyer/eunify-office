<#
.SYNOPSIS
  Smoke test an unpacked EUnifyer Office: the reported version, the bundled C++
  runtime, and headless .txt -> .pdf and .txt -> .docx conversions with a fresh
  user profile.
#>
[CmdletBinding()]
param(
    [string]$Program = "",
    [string]$Version = "",
    [int]$TimeoutSeconds = 300
)
$ErrorActionPreference = "Stop"
if (-not $Program) {
    $Program = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) "libreoffice\instdir\program"
}
# soffice.exe is a window program and prints nothing; soffice.com is the console one.
$Soffice = Join-Path $Program "soffice.com"
if (-not (Test-Path $Soffice)) { throw "soffice.com not found: $Soffice" }

$work = Join-Path ($env:RUNNER_TEMP ?? [IO.Path]::GetTempPath()) "eunifyer-smoke"
if (Test-Path $work) { Remove-Item $work -Recurse -Force }
New-Item -ItemType Directory -Force -Path $work | Out-Null
$userInstall = "-env:UserInstallation=file:///$((Join-Path $work 'profile') -replace '\\','/')"

function Start-Office([string[]]$Arguments, [string]$Label) {
    $p = Start-Process -FilePath $Soffice -ArgumentList $Arguments -PassThru -NoNewWindow -RedirectStandardOutput "$work\$Label.out" -RedirectStandardError "$work\$Label.err"
    $null = $p.Handle  # without this, ExitCode stays empty after WaitForExit
    return $p
}

function Invoke-Office([string[]]$Arguments, [string]$Label) {
    $p = Start-Office $Arguments $Label
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
        $p.Kill($true); throw "$Label timed out after ${TimeoutSeconds}s"
    }
    if ($p.ExitCode -ne 0) {
        throw "$Label failed (exit $($p.ExitCode)): $(Get-Content "$work\$Label.err" -Raw -ErrorAction SilentlyContinue)"
    }
}

Write-Host ">> Smoke: soffice --version"
Invoke-Office @("--version") version
$reported = "$(Get-Content "$work\version.out" -Raw)".Trim()
Write-Host "   $reported"
# The program reports the LibreOffice version it was built from. The release
# version can have a higher last number and is in the version file.
$env_file = Join-Path (Split-Path -Parent (Split-Path -Parent $PSScriptRoot)) "config\libreoffice.env"
$lo = (Select-String -Path $env_file -Pattern '^LO_VERSION=(.*)$').Matches[0].Groups[1].Value.Trim()
if ($reported -notlike "* $lo *") { throw "Expected LibreOffice $lo, got '$reported'" }
if ($Version) {
    $release = (Get-Content (Join-Path (Split-Path -Parent $Program) "version") -Raw).Trim()
    if ($release -ne $Version) { throw "Expected release $Version, the version file says '$release'" }
}

$defaults = Join-Path (Split-Path -Parent $Program) "share\registry\eunify-defaults.xcd"
if (-not (Test-Path $defaults)) { throw "Our default settings are missing: $defaults" }

$sample = Join-Path $work "hello.txt"
Set-Content $sample "EUnifyer Office smoke test.`nSecond line." -Encoding ascii
foreach ($format in "pdf", "docx") {
    Invoke-Office @("--headless", $userInstall, "--norestore", "--convert-to", $format, "--outdir", $work, $sample) $format
    $f = Join-Path $work "hello.$format"
    if (-not (Test-Path $f) -or (Get-Item $f).Length -eq 0) { throw "Smoke output missing or empty: hello.$format" }
    Write-Host ">> Smoke OK: hello.$format ($((Get-Item $f).Length) bytes)"
}

# The build machine has the C++ runtime installed, so a missing one would go
# unnoticed here: check that the running program loads our own copy.
Write-Host ">> Smoke: bundled C++ runtime"
$p = Start-Office @("--headless", $userInstall, "--norestore", "--accept=pipe,name=eunifyersmoke;urp;") runtime
try {
    $runtime = @()
    foreach ($i in 1..30) {
        Start-Sleep -Seconds 2
        $runtime = @(Get-Process -Name "soffice.bin" -ErrorAction SilentlyContinue |
            ForEach-Object { $_.Modules } |
            Where-Object { $_.ModuleName -match '^(vcruntime|msvcp)140' } |
            Select-Object -ExpandProperty FileName -Unique)
        if ($runtime.Count -ge 2) { break }
    }
    $runtime | ForEach-Object { Write-Host "   $_" }
    if ($runtime.Count -lt 2) { throw "soffice.bin did not load the C++ runtime" }
    $prefix = (Resolve-Path $Program).Path
    $foreign = @($runtime | Where-Object { -not $_.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) })
    if ($foreign.Count) { throw "C++ runtime loaded from outside the package: $($foreign -join ', ')" }
} finally {
    if (-not $p.HasExited) { $p.Kill($true) }
    Get-Process -Name "soffice.bin" -ErrorAction SilentlyContinue | Stop-Process -Force
}
Write-Host ">> Smoke test passed"
