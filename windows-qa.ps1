param(
    [Parameter(Mandatory)][string]$Action,
    [Parameter(Mandatory)][string]$Repo
)
$ErrorActionPreference = "Stop"
$work = Join-Path $env:RUNNER_TEMP "office-sign-in"
New-Item -ItemType Directory -Path $work | Out-Null
$archive = Join-Path $work "base.zip"
curl.exe -fsSL --retry 3 -o $archive "https://github.com/EUnifyer/eunify-office-dist/releases/download/v26.8.4.1/EUnifyer-Office-26.8.4.1-windows-x64.zip"
if ($LASTEXITCODE -ne 0) { throw "Could not download the published base ZIP" }
if ((Get-FileHash $archive -Algorithm SHA256).Hash.ToLower() -ne "3e0cc97eeab475149922524f12abe94f1af46d0a4a3322e5326095b1164fca9b") {
    throw "Published Windows base ZIP checksum mismatch"
}
Expand-Archive -LiteralPath $archive -DestinationPath $work
$office = Join-Path $work "EUnifyer Office"
$extension = Join-Path $office "share/extensions/auth-gate"
Remove-Item -Recurse -Force -LiteralPath $extension
Copy-Item -Recurse (Join-Path $Repo "extensions/auth-gate") $extension
[IO.File]::WriteAllText((Join-Path $office "version"), "26.8.4.2")
$dist = Join-Path $work "dist"
$null = New-Item -ItemType Directory $dist
$candidate = Join-Path $dist "EUnifyer-Office-26.8.4.2-windows-x64.zip"
Compress-Archive -LiteralPath $office -DestinationPath $candidate
$unpack = Join-Path $work "unpack"
Expand-Archive -LiteralPath $candidate -DestinationPath $unpack
$program = Join-Path $unpack "EUnifyer Office/program"
& (Join-Path $Repo "scripts/windows/smoke-test.ps1") -Program $program -Version "26.8.4.2"

$env:APPDATA = Join-Path $work "appdata"
$env:LOCALAPPDATA = Join-Path $work "localdata"
$env:EUNIFYER_QA_LAUNCH = Join-Path $work "desktop-launches.txt"
$fakeDir = Join-Path $env:LOCALAPPDATA "DriveSync"
$null = New-Item -ItemType Directory -Force $env:APPDATA, $fakeDir
$fakeExe = Join-Path $fakeDir "eunify-desktop.exe"
$fakeSource = Join-Path $work "DesktopStub.cs"
@'
using System;
using System.IO;
public class DesktopStub {
    public static void Main() {
        File.AppendAllText(Environment.GetEnvironmentVariable("EUNIFYER_QA_LAUNCH"), "launch" + Environment.NewLine);
    }
}
'@ | Set-Content $fakeSource -Encoding ascii
& "$env:WINDIR/Microsoft.NET/Framework64/v4.0.30319/csc.exe" /nologo /target:winexe "/out:$fakeExe" $fakeSource
if ($LASTEXITCODE -ne 0) { throw "Could not build the Desktop test stub" }

$profile = Join-Path $work "profile"
$profileUser = Join-Path $profile "user"
$null = New-Item -ItemType Directory -Force $profileUser
$null = New-Item -ItemType File (Join-Path $profileUser "eunifyer_firstrun_v1"), (Join-Path $profileUser "eunifyer_login_hint_v1")
$profileUrl = ([Uri]::new($profile)).AbsoluteUri
$officeArgs = @("--norestore", "--writer", "-env:UserInstallation=$profileUrl", "--accept=socket,host=127.0.0.1,port=20127;urp;StarOffice.ComponentContext")
$officeProcess = Start-Process -FilePath (Join-Path $program "soffice.exe") -ArgumentList $officeArgs -PassThru
try {
    & (Join-Path $program "python.exe") (Join-Path $Repo "uno-office-check.py") 20127 $env:EUNIFYER_QA_LAUNCH $work $Action
    if ($LASTEXITCODE -ne 0) { throw "Packaged Windows Office sign-in test failed" }
} finally {
    if (-not $officeProcess.HasExited) { $officeProcess.Kill($true) }
}

