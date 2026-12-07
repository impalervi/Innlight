<#
.SYNOPSIS
    Lists the files the game client needs from this repo. Dot-source it, then call
    Get-ShippedFiles -RepoRoot <repo>.

.DESCRIPTION
    The release zip (scripts\publish.ps1) and the dev mirror (scripts\deploy.ps1) are built
    from this list and nothing else:
      - Innlight.toc
      - every file the TOC loads; XML files are followed (<Script file> / <Include file>)
      - the TOC's IconTexture and every Media\ texture the shipped Lua refers to
      - README.md and the licence files: LICENSE at the repo root, everything under
        LICENSES\, and the upstream LICENSE/COPYING notice inside each bundled library folder
    Anything else (Art, Docs, scripts, library docs, spare textures) stays out.
    A texture only ships when the TOC or the Lua names it.
#>

function Get-ShippedFiles {
    param(
        [Parameter(Mandatory = $true)][string]$RepoRoot,
        [string]$AddonName = 'Innlight'
    )

    $RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path
    $tocRel   = "$AddonName.toc"
    $tocPath  = Join-Path $RepoRoot $tocRel
    if (-not (Test-Path -LiteralPath $tocPath -PathType Leaf)) { throw "TOC not found: $tocPath" }

    $files = New-Object System.Collections.Generic.List[string]
    $seen  = @{}

    function Add-Shipped([string]$Rel, [string]$Because) {
        $Rel = ($Rel -replace '/', '\').Trim()
        $key = $Rel.ToLowerInvariant()
        if ($seen.ContainsKey($key)) { return }
        if (-not (Test-Path -LiteralPath (Join-Path $RepoRoot $Rel) -PathType Leaf)) {
            throw "$Because refers to '$Rel', which is not in the repo."
        }
        $seen[$key] = $true
        $files.Add($Rel)
    }

    function Add-Texture([string]$RelNoExt, [string]$Because) {
        foreach ($ext in @('tga', 'blp', 'png')) {
            $rel = "$RelNoExt.$ext"
            if (Test-Path -LiteralPath (Join-Path $RepoRoot $rel) -PathType Leaf) {
                Add-Shipped $rel $Because
                return
            }
        }
        throw "$Because refers to texture '$RelNoExt' but no .tga/.blp/.png file exists for it."
    }

    function Add-Xml([string]$Rel) {
        Add-Shipped $Rel 'the TOC/XML load list'
        $dir  = Split-Path -Path $Rel -Parent
        $text = [System.IO.File]::ReadAllText((Join-Path $RepoRoot $Rel))
        foreach ($m in [regex]::Matches($text, '<(?:Script|Include)\s+file\s*=\s*"([^"]+)"', 'IgnoreCase')) {
            $child = $m.Groups[1].Value -replace '/', '\'
            if ($dir) { $child = Join-Path $dir $child }
            if ($child -match '\.xml$') { Add-Xml $child } else { Add-Shipped $child $Rel }
        }
    }

    # 1. The TOC and everything it loads.
    Add-Shipped $tocRel 'the package'
    $iconTexture = $null
    foreach ($line in [System.IO.File]::ReadAllLines($tocPath)) {
        $t = $line.Trim()
        if ($t -eq '') { continue }
        if ($t -match '^##\s*IconTexture\s*:\s*(.+?)\s*$') { $iconTexture = $Matches[1]; continue }
        if ($t.StartsWith('#')) { continue }
        $t = ($t -replace '\s*\[.*\]\s*$', '').Trim()   # strip [AllowLoadGameType ...] and friends
        if ($t -eq '') { continue }
        if ($t -match '\.xml$') { Add-Xml $t } else { Add-Shipped $t 'the TOC load list' }
    }

    # 2. Textures: the TOC icon and every Media\ path the shipped Lua names. Lua sources
    #    write "Media\\name" (escaped backslashes) or build the path with BS2 (string.char(92, 92)).
    $ownPrefix = "Interface\AddOns\$AddonName\"
    if ($iconTexture -and $iconTexture.StartsWith($ownPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        Add-Texture $iconTexture.Substring($ownPrefix.Length) '## IconTexture'
    }
    $luaRefPattern = 'Media(?:\\\\|"\s*\.\.\s*BS2\s*\.\.\s*")([A-Za-z0-9_\-]+)'
    foreach ($rel in @($files | Where-Object { $_ -match '\.lua$' -and $_ -notmatch '^Libs\\' })) {
        $text = [System.IO.File]::ReadAllText((Join-Path $RepoRoot $rel))
        foreach ($m in [regex]::Matches($text, $luaRefPattern)) {
            Add-Texture ('Media\' + $m.Groups[1].Value) $rel
        }
    }

    # 3. The README and the licence files: ours at the root, third-party notices under
    #    LICENSES\, and the upstream notice of every bundled library that carries one.
    if (Test-Path -LiteralPath (Join-Path $RepoRoot 'README.md') -PathType Leaf) {
        Add-Shipped 'README.md' 'the package'
    }
    $licenceName = '^(LICENSE|LICENCE|COPYING)(\..*)?$'
    Get-ChildItem -LiteralPath $RepoRoot -File |
        Where-Object { $_.Name -match $licenceName } |
        ForEach-Object { Add-Shipped $_.Name 'the licence files' }
    $licensesDir = Join-Path $RepoRoot 'LICENSES'
    if (Test-Path -LiteralPath $licensesDir -PathType Container) {
        Get-ChildItem -LiteralPath $licensesDir -Recurse -File |
            ForEach-Object { Add-Shipped $_.FullName.Substring($RepoRoot.Length).TrimStart('\') 'the licence files' }
    }
    $libDirs = @($files | Where-Object { $_ -match '^Libs\\[^\\]+\\' } |
        ForEach-Object { ($_ -split '\\')[0..1] -join '\' } | Sort-Object -Unique)
    foreach ($libDir in $libDirs) {
        Get-ChildItem -LiteralPath (Join-Path $RepoRoot $libDir) -File |
            Where-Object { $_.Name -match $licenceName } |
            ForEach-Object { Add-Shipped (Join-Path $libDir $_.Name) "the licence of $libDir" }
    }

    return @($files | Sort-Object { $_.ToLowerInvariant() })
}

function Get-UnshippedRepoFiles {
    # Files under the game-facing folders that the manifest leaves out; reported so a
    # texture nobody references, or a stray file, is noticed rather than silently dropped.
    param(
        [Parameter(Mandatory = $true)][string]$RepoRoot,
        [Parameter(Mandatory = $true)][string[]]$Shipped,
        [string[]]$Folders = @('Core', 'Data', 'UI', 'Libs', 'Media')
    )
    $RepoRoot = (Resolve-Path -LiteralPath $RepoRoot).Path
    $want = @{}
    foreach ($rel in $Shipped) { $want[$rel.ToLowerInvariant()] = $true }
    foreach ($folder in $Folders) {
        $dir = Join-Path $RepoRoot $folder
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
        Get-ChildItem -LiteralPath $dir -Recurse -File -Force | ForEach-Object {
            $rel = $_.FullName.Substring($RepoRoot.Length).TrimStart('\')
            if (-not $want.ContainsKey($rel.ToLowerInvariant())) { $rel }
        }
    }
}
