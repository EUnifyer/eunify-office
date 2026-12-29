<#
.SYNOPSIS
  Smoke test libreoffice\instdir: soffice --version plus headless
  .txt -> .pdf and .txt -> .docx conversions with a fresh user profile.
#>
[CmdletBinding()]
param([string]$Soffice = "", [int]$TimeoutSeconds = 300)
$ErrorActionPreference = "Stop"
if (-not $Soffice) {
    $Root = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
    $Soffice = Join-Path $Root "libreoffice\instdir\program\soffice.exe"
}
if (-not (Test-Path $Soffice)) { throw "soffice.exe not found: $Soffice" }

function Invoke-WithTimeout {
    param([string[]]$Arguments, [string]$Label)
    $p = Start-Process -FilePath $Soffice -ArgumentList $Arguments -PassThru -NoNewWindow -RedirectStandardOutput "$env:TEMP\smoke-$Label.out" -RedirectStandardError "$env:TEMP\smoke-$Label.err"
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
        $p.Kill(); throw "$Label timed out after ${TimeoutSeconds}s"
    }
    if ($p.ExitCode -ne 0) {
        throw "$Label failed (exit $($p.ExitCode)): $(Get-Content "$env:TEMP\smoke-$Label.err" -Raw -ErrorAction SilentlyContinue)"
    }
}

Write-Host ">> Smoke: soffice --version"
Invoke-WithTimeout -Arguments @("--version") -Label version
Get-Content "$env:TEMP\smoke-version.out"

$work = Join-Path $env:RUNNER_TEMP "eunifyer-smoke"
if (Test-Path $work) { Remove-Item $work -Recurse -Force }
New-Item -ItemType Directory -Force -Path $work | Out-Null
$userDir = Join-Path $work "profile"
$sample = Join-Path $work "hello.txt"
Set-Content $sample "EUnifyer Office smoke test.`nSecond line." -Encoding ascii
$userInstall = "-env:UserInstallation=file:///$($userDir -replace '\\','/')"

Invoke-WithTimeout -Arguments @("--headless", $userInstall, "--norestore", "--convert-to", "pdf", "--outdir", $work, $sample) -Label pdf
Invoke-WithTimeout -Arguments @("--headless", $userInstall, "--norestore", "--convert-to", "docx", "--outdir", $work, $sample) -Label docx

foreach ($out in @("hello.pdf", "hello.docx")) {
    $f = Join-Path $work $out
    if (-not (Test-Path $f) -or (Get-Item $f).Length -eq 0) { throw "Smoke output missing or empty: $out" }
    Write-Host ">> Smoke OK: $out ($((Get-Item $f).Length) bytes)"
}
