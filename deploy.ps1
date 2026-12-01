
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet("main", "cj", "all")]
    [string]$Target,

    [switch]$DryRun,
    [switch]$IncludeConfig
)

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot

$configPath = Join-Path $root "deploy.local.ps1"

if (-not (Test-Path -LiteralPath $configPath)) {
    throw "Missing deploy.local.ps1"
}

$servers = & $configPath

$targets = if ($Target -eq "all") {
    @("main", "cj")
} else {
    @($Target)
}

foreach ($server in $targets) {
    $destination = $servers[$server]

    if (-not $destination) {
        throw "No destination configured for $server"
    }

    if (-not (Test-Path -LiteralPath $destination -PathType Container)) {
        throw "Invalid destination: $destination"
    }

    if (-not (Test-Path -LiteralPath (Join-Path $destination "init.lua"))) {
        throw "Destination does not appear to contain OpenOS"
    }

    $stats = [ordered]@{
        CREATE    = 0
        UPDATE    = 0
        UNCHANGED = 0
        PROTECTED = 0
    }

    $files = @{}

    # Collect shared and server-specific sources.
    foreach ($layer in @("shared", $server)) {
        $source = Join-Path $root $layer

        if (-not (Test-Path -LiteralPath $source)) {
            continue
        }

        Get-ChildItem -LiteralPath $source -Recurse -File |
            Where-Object {
                $_.Extension -eq ".lua" -and
                $_.Name -notlike "*_test.lua"
            } |
            ForEach-Object {
                $relative = $_.FullName.Substring(
                    $source.Length + 1
                )

                if ($files.ContainsKey($relative)) {
                    throw "Duplicate deployment path: $relative"
                }

                $files[$relative] = $_.FullName
            }
    }

    Write-Host ""
    Write-Host "[$server] $destination" -ForegroundColor Cyan

    foreach ($relative in ($files.Keys | Sort-Object)) {
        $src = $files[$relative]
        $dst = Join-Path $destination $relative

        if (-not (Test-Path -LiteralPath $dst)) {
            $action = "CREATE"
        }
        elseif (
            [System.IO.File]::ReadAllText($src).Replace("`r`n", "`n") -ceq
            [System.IO.File]::ReadAllText($dst).Replace("`r`n", "`n")
        ) {
            $action = "UNCHANGED"
        }
        elseif (
            (Split-Path $relative -Leaf) -like "*config.lua" -and
            -not $IncludeConfig
        ) {
            $action = "PROTECTED"
        }
        else {
            $action = "UPDATE"
        }

        $stats[$action]++

        if ($action -eq "UNCHANGED") {
            continue
        }

        $colour = switch ($action) {
            "CREATE"    { "Green" }
            "UPDATE"    { "Yellow" }
            "PROTECTED" { "DarkGray" }
        }

        Write-Host ("{0,-12} {1}" -f $action, $relative) `
            -ForegroundColor $colour

        if (
            -not $DryRun -and
            $action -in @("CREATE", "UPDATE")
        ) {
            New-Item -ItemType Directory -Force `
                -Path (Split-Path $dst -Parent) |
                Out-Null

            Copy-Item -LiteralPath $src `
                -Destination $dst -Force
        }
    }

    Write-Host ""

    foreach ($key in $stats.Keys) {
        Write-Host ("{0,-12} {1}" -f $key, $stats[$key])
    }
}

if ($DryRun) {
    Write-Host ""
    Write-Host "Dry run: no files modified." -ForegroundColor Cyan
}
