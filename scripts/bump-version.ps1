<#
.SYNOPSIS
    Set the Innlight version in one go.

.DESCRIPTION
    Rewrites "## Version:" in Innlight.toc, NS.ADDON_VERSION in Core\Init.lua and the README badge,
    creates Changelogs\v<version>.txt from a template when it does not exist yet,
    and prints the resulting diff. Line endings and encoding are preserved.
    publish.ps1 refuses to package while the changelog still contains TODO.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File scripts\bump-version.ps1 0.2.0
#>
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Version
)

$ErrorActionPreference = 'Stop'

$Version = $Version.Trim() -replace '^[vV]', ''
if ($Version -notmatch '^\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?$') {
    throw "'$Version' is not a version like 1.2.3 (or 1.2.3-beta1)."
}

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$TocPath  = Join-Path $RepoRoot 'Innlight.toc'
$InitPath = Join-Path $RepoRoot 'Core\Init.lua'
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)

function Update-FileLine {
    # Replace the first line matching $Pattern via $Replacement; keep the file's
    # newline style and write UTF-8 without a BOM. Returns the old value.
    param([string]$Path, [string]$Pattern, [scriptblock]$Replacement)
    $text = [System.IO.File]::ReadAllText($Path)
    $regex = New-Object System.Text.RegularExpressions.Regex($Pattern, 'Multiline')
    $m = $regex.Match($text)
    if (-not $m.Success) { throw "Pattern not found in ${Path}: $Pattern" }
    $old = $m.Groups['v'].Value
    $new = $regex.Replace($text, [System.Text.RegularExpressions.MatchEvaluator]$Replacement, 1)
    if ($new -ne $text) { [System.IO.File]::WriteAllText($Path, $new, $Utf8NoBom) }
    return $old
}

$oldToc = Update-FileLine -Path $TocPath `
    -Pattern '^(?<k>##\s*Version\s*:[ \t]*)(?<v>[^\r\n]+?)[ \t]*(?=\r?$)' `
    -Replacement { param($m) $m.Groups['k'].Value + $Version }

$oldLua = Update-FileLine -Path $InitPath `
    -Pattern '^(?<k>\s*NS\.ADDON_VERSION\s*=\s*")(?<v>[^"]*)(?<q>")' `
    -Replacement { param($m) $m.Groups['k'].Value + $Version + $m.Groups['q'].Value }

# The README's version badge (shields.io text badge) carries the version as plain text.
$ReadmePath = Join-Path $RepoRoot 'README.md'
$oldBadge = Update-FileLine -Path $ReadmePath `
    -Pattern '(?<k>img\.shields\.io/badge/version-)(?<v>[^-]+)(?<q>-)' `
    -Replacement { param($m) $m.Groups['k'].Value + $Version + $m.Groups['q'].Value }

Write-Host "Innlight.toc       ## Version:      $oldToc -> $Version"
Write-Host "Core\Init.lua      NS.ADDON_VERSION $oldLua -> $Version"
Write-Host "README.md          version badge   $oldBadge -> $Version"

$changelogDir = Join-Path $RepoRoot 'Changelogs'
$changelog    = Join-Path $changelogDir "v$Version.txt"
if (Test-Path -LiteralPath $changelog) {
    Write-Host "Changelogs\v$Version.txt already exists; left as is."
}
else {
    New-Item -ItemType Directory -Path $changelogDir -Force | Out-Null
    # Player-facing notes. Keep only the sections that end up with content.
    $template = @(
        "v$Version",
        '',
        'New Features',
        '- TODO',
        '',
        'Improvements',
        '- TODO',
        '',
        'Fixes',
        '- TODO',
        ''
    ) -join "`n"
    [System.IO.File]::WriteAllText($changelog, $template, $Utf8NoBom)
    Write-Host "Created Changelogs\v$Version.txt from the template (fill in the TODOs)."
}

Write-Host ''
$git = Get-Command git -ErrorAction SilentlyContinue
if ($git) {
    Push-Location $RepoRoot
    try {
        & git --no-pager diff --no-color -- Innlight.toc Core/Init.lua README.md
    }
    finally {
        Pop-Location
    }
}
