param(
    # Zip to install; defaults to the newest dist\Innlight-*.zip.
    [string]$Zip,
    [string]$ConfigPath = (Join-Path (Join-Path $PSScriptRoot '..') 'deploy.config.json')
)

<#
.SYNOPSIS
    Installs a release zip the way a player would: removes the installed add-on folder and
    extracts the zip into Interface\AddOns, then lists what landed. Use it to test the
    package end to end before uploading (the dev mirror from deploy.ps1 is replaced).
#>

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path

if (-not $Zip) {
    $candidate = Get-ChildItem (Join-Path $repoRoot 'dist') -Filter 'Innlight-*.zip' -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $candidate) { throw 'No dist\Innlight-*.zip found. Run scripts\publish.ps1 first.' }
    $Zip = $candidate.FullName
}
if (-not (Test-Path -LiteralPath $Zip)) { throw "Zip not found: $Zip" }

if (-not (Test-Path -LiteralPath $ConfigPath)) { throw "Deploy config not found at '$ConfigPath'." }
$config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
$addonsDir = Join-Path $config.wowDir 'Interface\AddOns'
$target = Join-Path $addonsDir 'Innlight'
if (-not (Test-Path -LiteralPath $addonsDir)) { throw "AddOns folder not found: $addonsDir" }

Write-Host "Installing $([System.IO.Path]::GetFileName($Zip)) into $addonsDir"
if (Test-Path -LiteralPath $target) {
    Remove-Item -LiteralPath $target -Recurse -Force
    Write-Host '  removed the installed Innlight folder'
}

# The zip carries a top-level Innlight\ folder, so extracting into AddOns recreates it.
Expand-Archive -LiteralPath $Zip -DestinationPath $addonsDir -Force
if (-not (Test-Path -LiteralPath (Join-Path $target 'Innlight.toc'))) {
    throw 'Extraction finished but Innlight\Innlight.toc is missing.'
}

$files = Get-ChildItem -LiteralPath $target -Recurse -File
$top = Get-ChildItem -LiteralPath $target | Sort-Object Name | ForEach-Object { $_.Name }
Write-Host ("  installed {0} files; top level: {1}" -f $files.Count, ($top -join ', '))
$version = (Select-String -LiteralPath (Join-Path $target 'Innlight.toc') -Pattern '^## Version:\s*(.+)$').Matches[0].Groups[1].Value
Write-Host "  installed version: $version"
Write-Host 'Done. Restart the game (new textures need a full client start) and run Docs\03-Testing.md.'
