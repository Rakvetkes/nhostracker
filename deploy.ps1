param(
    [Parameter(Mandatory = $true)]
    [string]$Target,
    [switch]$DryRun,
    [switch]$IncludeConfig,
    [switch]$Prune,
    [string[]]$Module
)

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot
if ($Prune -and $Module) { throw "Prune requires a full deployment (no -Module)" }
$configPath = Join-Path $root "deploy.local.ps1"
if (-not (Test-Path -LiteralPath $configPath -PathType Leaf)) {
    throw "Missing deploy.local.ps1"
}
$servers = & $configPath
if ($servers -isnot [System.Collections.IDictionary] -or $servers.Count -eq 0) {
    throw "Expected a nonempty server-to-path mapping in deploy.local.ps1"
}

function Test-RelativePath([string]$Path) {
    return ($Path -match '^(home/|bin/|etc/rc\.d/)([A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+\.lua$' -and
        $Path -notmatch '(^|/)\.{1,2}(/|$)' -and $Path -notlike '*_test.lua')
}
function Test-Protected([string]$Path) {
    # sh.lua is an overlay of stock OpenOS; pruning it would break the shell.
    return ($Path -like '*config.lua' -or $Path -eq 'bin/sh.lua')
}
function Test-Selected([string]$Path) {
    if (-not $Module) { return $true }
    foreach ($m in $Module) {
        $m = $m.Replace('\','/').Trim('/')
        if (-not $m) { throw 'Empty module selector' }
        if ($Path -eq $m -or $Path.StartsWith($m + '/', [StringComparison]::OrdinalIgnoreCase) -or
            ($Path.Split('/') -contains $m) -or
            [IO.Path]::GetFileNameWithoutExtension($Path) -eq $m) { return $true }
    }
    return $false
}
function Get-Text([string]$Path) {
    return [IO.File]::ReadAllText($Path).Replace("`r`n", "`n")
}
function Get-Hash([string]$Path) {
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}
# Refuse traversal through reparse points (including junctions and symlinks).
function Assert-NoLinks([string]$Base, [string]$Relative) {
    $p = $Base
    foreach ($part in $Relative.Split('/')) {
        $p = Join-Path $p $part
        if (Test-Path -LiteralPath $p) {
            if ((Get-Item -LiteralPath $p -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
                throw "Reparse point in deployment path: $p"
            }
        }
    }
}
function Read-Manifest([string]$Path) {
    $entries = @{}
    if (-not (Test-Path -LiteralPath $Path)) { return $entries }
    $data = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json
    if ($data.version -ne 1 -or $null -eq $data.files) { throw "Invalid manifest: $Path" }
    foreach ($entry in $data.files) {
        if (-not (Test-RelativePath $entry.path) -or $entry.sha256 -notmatch '^[0-9a-fA-F]{64}$' -or
            $entries.ContainsKey($entry.path)) { throw "Invalid manifest entry: $($entry.path)" }
        $entries[$entry.path] = $entry.sha256
    }
    return $entries
}
function Write-Manifest([string]$Path, [hashtable]$Entries) {
    $rows = @($Entries.Keys | Sort-Object | ForEach-Object {
        [ordered]@{ path = $_; sha256 = $Entries[$_] }
    })
    $json = [ordered]@{ version = 1; files = $rows } | ConvertTo-Json -Depth 4
    if ((Test-Path -LiteralPath $Path) -and [IO.File]::ReadAllText($Path) -ceq $json) { return }
    $temp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($temp, $json, ([System.Text.UTF8Encoding]::new($false)))
        if (Test-Path -LiteralPath $Path) { [IO.File]::Replace($temp, $Path, [NullString]::Value) }
        else { [IO.File]::Move($temp, $Path) }
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
    }
}

# Validate all configured target paths before touching any selected disk.
$destinations = @{}
$seen = @{}
$rootFull = [IO.Path]::GetFullPath($root).TrimEnd([char[]]@('\','/'))
foreach ($name in $servers.Keys) {
    if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]*$' -or $name -in @('all','shared','config','tools')) {
        throw "Invalid server name: $name"
    }
    if (-not $servers[$name] -or -not [IO.Path]::IsPathRooted($servers[$name])) {
        throw "Expected an absolute path for $name"
    }
    $path = [IO.Path]::GetFullPath($servers[$name]).TrimEnd([char[]]@('\','/'))
    if ($path -eq $rootFull -or $path.StartsWith($rootFull + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase) -or
        $rootFull.StartsWith($path + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Destination overlaps source repository: $path"
    }
    if ($seen.ContainsKey($path)) { throw "Duplicate destination: $path" }
    $seen[$path] = $true
    $destinations[$name] = $path
}
if ($Target -ne 'all' -and -not $destinations.ContainsKey($Target)) { throw "Unknown target: $Target" }
$targets = if ($Target -eq 'all') { @($destinations.Keys | Sort-Object) } else { @($Target) }

foreach ($server in $targets) {
    $destination = $destinations[$server]
    if (-not (Test-Path -LiteralPath $destination -PathType Container) -or
        -not (Test-Path -LiteralPath (Join-Path $destination 'init.lua') -PathType Leaf)) {
        throw "Destination does not appear to contain OpenOS: $destination"
    }
    if ((Get-Item -LiteralPath $destination -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "Destination is a reparse point: $destination"
    }
}

foreach ($server in $targets) {
    $destination = $destinations[$server]
    $manifestPath = Join-Path $destination '.nhos-deploy.json'
    Assert-NoLinks $destination '.nhos-deploy.json'
    $previous = Read-Manifest $manifestPath
    $next = $previous.Clone()
    $files = @{}
    foreach ($layer in @('shared', $server)) {
        $source = Join-Path $root $layer
        if (-not (Test-Path -LiteralPath $source -PathType Container)) { continue }
        foreach ($f in (Get-ChildItem -LiteralPath $source -Recurse -File)) {
            if ($f.Extension -ne '.lua' -or $f.Name -like '*_test.lua') { continue }
            $relative = $f.FullName.Substring($source.Length + 1).Replace('\','/')
            if (-not (Test-RelativePath $relative)) { throw "Unsupported deployment path: $relative" }
            if ($files.ContainsKey($relative)) { throw "Duplicate deployment path: $relative" }
            $files[$relative] = $f.FullName
        }
    }
    # Validate every path before writes to this server. The complete file map,
    # not the module-filtered map, determines which entries are stale.
    foreach ($relative in @($files.Keys) + @($previous.Keys)) { Assert-NoLinks $destination $relative }
    $stats = [ordered]@{ CREATE=0; UPDATE=0; UNCHANGED=0; PROTECTED=0; STALE=0; REMOVE=0; KEEP=0 }
    Write-Host "`n[$server] $destination" -ForegroundColor Cyan
    foreach ($relative in ($files.Keys | Sort-Object)) {
        if (-not (Test-Selected $relative)) { continue }
        $src = $files[$relative]
        $dst = Join-Path $destination $relative
        if (-not (Test-Path -LiteralPath $dst)) { $action = 'CREATE' }
        elseif (-not (Test-Path -LiteralPath $dst -PathType Leaf)) { throw "Not a file: $dst" }
        elseif ((Get-Text $src) -ceq (Get-Text $dst)) { $action = 'UNCHANGED' }
        elseif ($relative -like '*config.lua' -and -not $IncludeConfig) { $action = 'PROTECTED' }
        else { $action = 'UPDATE' }
        $stats[$action]++
        if ($action -ne 'UNCHANGED') { Write-Host ("{0,-12} {1}" -f $action, $relative) }
        if ($DryRun -or $action -eq 'PROTECTED') { continue }
        if ($action -in @('CREATE','UPDATE')) {
            New-Item -ItemType Directory -Force -Path (Split-Path $dst -Parent) | Out-Null
            Copy-Item -LiteralPath $src -Destination $dst -Force
        }
        # Adopt identical existing files on first deployment, not unrelated
        # files. Configs and stock overlays must never be auto-pruned.
        if (-not (Test-Protected $relative)) { $next[$relative] = Get-Hash $dst }
    }
    if ($Module -and -not ($files.Keys | Where-Object { Test-Selected $_ } | Select-Object -First 1)) {
        Write-Host 'No matching module files on this server.' -ForegroundColor Yellow
    }
    if (-not $Module) {
        foreach ($relative in ($previous.Keys | Sort-Object)) {
            if ($files.ContainsKey($relative)) { continue }
            $dst = Join-Path $destination $relative
            $why = $null
            if (Test-Protected $relative) { $why = 'protected file' }
            elseif ((Test-Path -LiteralPath $dst) -and (
                -not (Test-Path -LiteralPath $dst -PathType Leaf) -or
                (Get-Hash $dst) -ne $previous[$relative])) { $why = 'changed since deployment' }
            if ($why) { $action = 'KEEP' }
            elseif ($Prune) { $action = 'REMOVE' }
            else { $action = 'STALE' }
            $stats[$action]++
            Write-Host ("{0,-12} {1} {2}" -f $action, $relative, $why)
            if (-not $DryRun -and $action -eq 'REMOVE') {
                if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Force }
                $next.Remove($relative)
            }
        }
    }
    if (-not $DryRun) { Write-Manifest $manifestPath $next }
    Write-Host ''
    foreach ($key in $stats.Keys) { Write-Host ("{0,-12} {1}" -f $key, $stats[$key]) }
}
if ($DryRun) { Write-Host "`nDry run: no files modified." -ForegroundColor Cyan }
