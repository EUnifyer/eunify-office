<#
.SYNOPSIS
  Apply the simple branding steps (docs/WINDOWS-BUILD.md section 6) to
  libreoffice\instdir after a SKIP_BRAND=1 build. No image tools needed.
#>
[CmdletBinding()]
param([Parameter(Mandatory)][string]$Version)
$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$Inst = Join-Path $Root "libreoffice\instdir"
if (-not (Test-Path (Join-Path $Inst "program\soffice.exe"))) {
    throw "instdir\program\soffice.exe not found - build first"
}
New-Item -ItemType Directory -Force -Path (Join-Path $Inst "share\fonts\truetype"),
    (Join-Path $Inst "share\extensions"),
    (Join-Path $Inst "share\template\common\eunifyer") | Out-Null
Copy-Item "$Root\branding\fonts\*.ttf" (Join-Path $Inst "share\fonts\truetype\") -Force
Copy-Item "$Root\extensions\auth-gate" (Join-Path $Inst "share\extensions\auth-gate") -Recurse -Force
Copy-Item "$Root\branding\templates\*.ot?" (Join-Path $Inst "share\template\common\eunifyer\") -Force
# Our defaults: tabbed interface, Office file formats, auto-save, Sora font
Copy-Item "$Root\config\eunify-defaults.xcd" (Join-Path $Inst "share\registry\") -Force
# Read by eunify-desktop's office.rs
Set-Content -Path (Join-Path $Inst "version") -Value $Version -NoNewline
Write-Host ">> Branding applied (fonts, auth-gate, templates, defaults, version=$Version)"
