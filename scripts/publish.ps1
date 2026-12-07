<#
.SYNOPSIS
    Build the Innlight release zip (dist\Innlight-<version>.zip).

.DESCRIPTION
    1. Reads "## Version:" from Innlight.toc and checks it equals NS.ADDON_VERSION
       in Core\Init.lua.
    2. Checks Changelogs\v<version>.txt exists and is filled in (no TODO left from
       the bump-version template).
    3. Runs luacheck (..\HearthAndSeek\Tools\bin\luacheck.exe); stops on errors.
    4. Stages the shipped files under a top-level Innlight\ folder, checks every
       file the TOC loads is present, and zips them with forward-slash entry names.
    5. With -Deploy, runs scripts\deploy.ps1 afterwards.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\publish.ps1
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\publish.ps1 -Deploy
#>
param(
    [switch]$Deploy
)

$ErrorActionPreference = 'Stop'

$AddonName = 'Innlight'
$RepoRoot  = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$TocPath   = Join-Path $RepoRoot "$AddonName.toc"
$InitPath  = Join-Path $RepoRoot 'Core\Init.lua'
$Luacheck  = Join-Path $RepoRoot '..\HearthAndSeek\Tools\bin\luacheck.exe'

# What ships. This is an allowlist: anything not named here (Art, Docs, scripts,
# dist, Tests, .git*, .luacheckrc, CLAUDE.md, deploy.config*.json) stays out.
$ShippedPaths = @(
    "$AddonName.toc",
    'Core',
    'Data',
    'UI',
    'Libs',
    'Media',
    'LICENSE',
    'LICENSES',
    'README.md'
)

# Stray files that must never ship even inside an allowed folder.
$JunkFileNames = @('.DS_Store', 'Thumbs.db', 'desktop.ini')

function Get-TocVersion {
    param([string]$Path)
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        if ($line -match '^\s*##\s*Version\s*:\s*(\S+)\s*$') { return $Matches[1] }
    }
    throw "No '## Version:' line in $Path"
}

function Get-LuaVersion {
    param([string]$Path)
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        if ($line -match '^\s*NS\.ADDON_VERSION\s*=\s*"([^"]+)"') { return $Matches[1] }
    }
    throw "No NS.ADDON_VERSION assignment in $Path"
}

function Get-TocFiles {
    # Files the client loads: every non-blank TOC line that is not a comment/metadata.
    param([string]$Path)
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        $t = $line.Trim()
        if ($t -eq '' -or $t.StartsWith('#')) { continue }
        # Strip trailing load directives such as [AllowLoadGameType ...].
        $t = ($t -replace '\s*\[.*\]\s*$', '').Trim()
        if ($t -ne '') { $t }
    }
}

# --- 1. Version sync ---------------------------------------------------------
$version    = Get-TocVersion -Path $TocPath
$luaVersion = Get-LuaVersion -Path $InitPath
if ($version -ne $luaVersion) {
    throw "Version mismatch: $AddonName.toc says '$version' but Core\Init.lua NS.ADDON_VERSION says '$luaVersion'. Run scripts\bump-version.ps1 <version>."
}
Write-Host "Version: $version (TOC and NS.ADDON_VERSION agree)"

# --- 2. Changelog ------------------------------------------------------------
$changelog = Join-Path $RepoRoot "Changelogs\v$version.txt"
if (-not (Test-Path -LiteralPath $changelog)) {
    throw "Missing changelog: Changelogs\v$version.txt"
}
if ((Get-Content -LiteralPath $changelog -Raw) -match 'TODO') {
    throw "Changelogs\v$version.txt still contains TODO placeholders. Fill it in first."
}
Write-Host "Changelog: Changelogs\v$version.txt"

# --- 3. Lint -----------------------------------------------------------------
if (-not (Test-Path -LiteralPath $Luacheck)) {
    throw "luacheck not found at $Luacheck"
}
Write-Host 'Running luacheck...'
Push-Location $RepoRoot
try {
    $lintOut  = @(& $Luacheck . --config .luacheckrc --codes --no-color)
    $lintCode = $LASTEXITCODE
}
finally {
    Pop-Location
}
# luacheck exit codes: 0 clean, 1 warnings only, 2 errors, 3+ fatal/crash.
if ($lintCode -eq 0) {
    $lintOut | Select-Object -Last 1 | ForEach-Object { Write-Host "  $_" }
}
else {
    $lintOut | Where-Object { $_ -match '\S' -and $_ -notmatch '^Checking .* OK$' } | ForEach-Object { Write-Host "  $_" }
}
if ($lintCode -ge 2) {
    throw "luacheck reported errors (exit $lintCode)."
}
if ($lintCode -eq 1) {
    Write-Warning 'luacheck reported warnings (no errors); packaging anyway.'
}

# --- 4. Stage ----------------------------------------------------------------
$stagingRoot  = Join-Path ([System.IO.Path]::GetTempPath()) ("$AddonName-release-" + [Guid]::NewGuid().ToString('N'))
$stagingAddon = Join-Path $stagingRoot $AddonName
$distDir      = Join-Path $RepoRoot 'dist'
$zipPath      = Join-Path $distDir "$AddonName-$version.zip"

try {
    New-Item -ItemType Directory -Path $stagingAddon -Force | Out-Null
    foreach ($rel in $ShippedPaths) {
        $src = Join-Path $RepoRoot $rel
        if (-not (Test-Path -LiteralPath $src)) {
            throw "Shipped path '$rel' does not exist in the repo."
        }
        Copy-Item -LiteralPath $src -Destination (Join-Path $stagingAddon $rel) -Recurse -Force
    }

    # Every file the TOC loads must be in the package (catches a new folder that
    # was added to the TOC but not to $ShippedPaths).
    $missing = @(Get-TocFiles -Path $TocPath | Where-Object {
        -not (Test-Path -LiteralPath (Join-Path $stagingAddon $_))
    })
    if ($missing.Count -gt 0) {
        throw ("The TOC loads files that are not packaged:`n  " + ($missing -join "`n  "))
    }

    # --- 5. Zip --------------------------------------------------------------
    # Build entries by hand: Compress-Archive on Windows PowerShell 5.1 writes
    # backslash separators, which macOS/Linux unzippers treat as part of the
    # file name. Entry names here always use '/'.
    New-Item -ItemType Directory -Path $distDir -Force | Out-Null
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }

    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    $files = Get-ChildItem -LiteralPath $stagingAddon -Recurse -File -Force |
        Where-Object { $JunkFileNames -notcontains $_.Name -and -not $_.Name.StartsWith('.git') } |
        Sort-Object FullName

    $zip = [System.IO.Compression.ZipFile]::Open($zipPath, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($f in $files) {
            $entry = $f.FullName.Substring($stagingRoot.Length).TrimStart('\', '/').Replace('\', '/')
            [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $zip, $f.FullName, $entry, [System.IO.Compression.CompressionLevel]::Optimal) | Out-Null
        }
    }
    finally {
        $zip.Dispose()
    }
}
finally {
    if (Test-Path -LiteralPath $stagingRoot) {
        Remove-Item -LiteralPath $stagingRoot -Recurse -Force
    }
}

$size = (Get-Item -LiteralPath $zipPath).Length
Write-Host ("Created {0} ({1:N1} KB, {2} files)" -f $zipPath, ($size / 1KB), $files.Count)

# --- 6. Optional deploy ------------------------------------------------------
if ($Deploy) {
    & (Join-Path $PSScriptRoot 'deploy.ps1')
}
