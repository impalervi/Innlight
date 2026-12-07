param(
    [string]$WowDir,
    [string]$ConfigPath = (Join-Path (Join-Path $PSScriptRoot '..') 'deploy.config.json')
)

<#
.SYNOPSIS
    Mirrors the shipped files into the game's Interface\AddOns\Innlight folder.

.DESCRIPTION
    Copies exactly the files scripts\manifest.ps1 lists (what the release zip holds) and
    removes anything else from the mirror, so the installed folder always equals the
    package. Reads wowDir (and optionally addonRelativePath) from deploy.config.json.
#>

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'manifest.ps1')

function Read-DeployConfig {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Deploy config not found at '$Path'. Copy deploy.config.example.json to deploy.config.json and set wowDir."
    }

    $raw = Get-Content -LiteralPath $Path -Raw
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "Deploy config '$Path' is empty."
    }

    return ($raw | ConvertFrom-Json)
}

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$config = Read-DeployConfig -Path $ConfigPath

if ([string]::IsNullOrWhiteSpace($WowDir)) {
    $WowDir = $config.wowDir
}

if ([string]::IsNullOrWhiteSpace($WowDir)) {
    throw 'Missing WoW directory. Pass -WowDir or set wowDir in deploy.config.json.'
}

$addonRelativePath = $config.addonRelativePath
if ([string]::IsNullOrWhiteSpace($addonRelativePath)) {
    $addonRelativePath = 'Interface\AddOns\Innlight'
}

$destinationRoot = Join-Path $WowDir $addonRelativePath
New-Item -ItemType Directory -Path $destinationRoot -Force | Out-Null
$destinationRoot = (Resolve-Path -LiteralPath $destinationRoot).Path

Write-Host "Deploying Innlight to: $destinationRoot"

$shipped = Get-ShippedFiles -RepoRoot $repoRoot
$want = @{}
foreach ($rel in $shipped) {
    $want[$rel.ToLowerInvariant()] = $true
    $source = Join-Path $repoRoot $rel
    $destination = Join-Path $destinationRoot $rel
    $destinationDir = Split-Path -Path $destination -Parent
    if (-not (Test-Path -LiteralPath $destinationDir)) {
        New-Item -ItemType Directory -Path $destinationDir -Force | Out-Null
    }
    Copy-Item -LiteralPath $source -Destination $destination -Force
}
Write-Host ("  copied {0} files" -f $shipped.Count)

# Full sweep: whatever the manifest does not list leaves the mirror.
$removed = 0
Get-ChildItem -LiteralPath $destinationRoot -Recurse -File -Force | ForEach-Object {
    $rel = $_.FullName.Substring($destinationRoot.Length).TrimStart('\')
    if (-not $want.ContainsKey($rel.ToLowerInvariant())) {
        Remove-Item -LiteralPath $_.FullName -Force
        Write-Host "  removed: $rel"
        $removed++
    }
}
Get-ChildItem -LiteralPath $destinationRoot -Recurse -Directory -Force |
    Sort-Object { $_.FullName.Length } -Descending |
    Where-Object { -not (Get-ChildItem -LiteralPath $_.FullName -Force | Select-Object -First 1) } |
    ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force }

Write-Host ("Innlight deployment complete ({0} files, {1} stale removed)." -f $shipped.Count, $removed)
