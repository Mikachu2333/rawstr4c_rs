<#
.SYNOPSIS
    Cross-compile rawstr4c on Windows for Win64, macOS (Apple Silicon), and Linux (x86_64 / aarch64),
    then copy and rename artifacts into <repo_root>/dists/.

.DESCRIPTION
    - win64 (x86_64-pc-windows-msvc): native `cargo build --release`
    - macos-arm64 (aarch64-apple-darwin): `cargo zigbuild --release`
    - linux-x64 / linux-arm64 (default musl static, or gnu): `cargo zigbuild --release`
    - Output naming: dists/<name>-v<version>-<os>-<arch>[-<libc>][.exe]

.EXAMPLE
    .\build.ps1
    Build all targets (win64, macos-arm64, linux-x64, linux-arm64; Linux uses musl by default).

.EXAMPLE
    .\build.ps1 -Targets win64,linux-x64
    Build only selected targets.

.EXAMPLE
    .\build.ps1 -LinuxLibc gnu -GlibcVersion 2.17
    Build Linux targets against glibc 2.17 instead of musl.

.EXAMPLE
    .\build.ps1 -Clean
    Remove existing files in dists/ before building.
#>
[CmdletBinding()]
param(
    [ValidateSet('all', 'win64', 'macos-arm64', 'linux-x64', 'linux-arm64')]
    [string[]]$Targets = @('all'),

    [ValidateSet('musl', 'gnu')]
    [string]$LinuxLibc = 'musl',

    [string]$GlibcVersion = '2.17',

    [switch]$Clean,

    [switch]$SkipTargetInstall,

    [switch]$ContinueOnError
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Assert-CommandExists {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$InstallHint
    )
    if (-not (Get-Command $Name -ErrorAction SilentlyContinue)) {
        throw "Command '$Name' not found. Install it first:`n  $InstallHint"
    }
}

function Get-PackageInfo {
    param([Parameter(Mandatory)][string]$CargoTomlPath)

    $inPackage = $false
    $pkgName = $null
    $pkgVersion = $null

    foreach ($line in Get-Content -LiteralPath $CargoTomlPath -Encoding UTF8) {
        $trimmed = $line.Trim()
        if ($trimmed -match '^\[(.+)\]$') {
            $inPackage = ($Matches[1].Trim() -eq 'package')
            continue
        }
        if ($inPackage) {
            if (-not $pkgName -and $trimmed -match '^name\s*=\s*"([^"]+)"') {
                $pkgName = $Matches[1]
            }
            if (-not $pkgVersion -and $trimmed -match '^version\s*=\s*"([^"]+)"') {
                $pkgVersion = $Matches[1]
            }
        }
    }

    if (-not $pkgName -or -not $pkgVersion) {
        throw "Failed to parse [package] name/version from $CargoTomlPath."
    }

    return @{
        Name    = $pkgName
        Version = $pkgVersion
    }
}

$repoRoot = $PSScriptRoot
$cargoToml = Join-Path $repoRoot 'Cargo.toml'
$distsDir = Join-Path $repoRoot 'dists'

Push-Location $repoRoot
try {
    $pkg = Get-PackageInfo -CargoTomlPath $cargoToml
    $binName = "rawstr4c"
    $version = $pkg.Version

    $allTargetKeys = @('win64', 'macos-arm64', 'linux-x64', 'linux-arm64')
    $selectedKeys = if ($Targets -contains 'all') {
        $allTargetKeys
    } else {
        $Targets | Select-Object -Unique
    }

    $linuxX64Triple = "x86_64-unknown-linux-$LinuxLibc"
    $linuxArm64Triple = "aarch64-unknown-linux-$LinuxLibc"

    $linuxX64BuildTriple = if ($LinuxLibc -eq 'gnu' -and $GlibcVersion) { "$linuxX64Triple.$GlibcVersion" } else { $linuxX64Triple }
    $linuxArm64BuildTriple = if ($LinuxLibc -eq 'gnu' -and $GlibcVersion) { "$linuxArm64Triple.$GlibcVersion" } else { $linuxArm64Triple }

    $targetCatalog = @{
        'win64' = @{
            RustTarget  = 'x86_64-pc-windows-msvc'
            BuildTarget = 'x86_64-pc-windows-msvc'
            UseZigbuild = $false
            ExeExt      = '.exe'
            DistName    = "$binName-v$version-windows-x86_64.exe"
        }
        'macos-arm64' = @{
            RustTarget  = 'aarch64-apple-darwin'
            BuildTarget = 'aarch64-apple-darwin'
            UseZigbuild = $true
            ExeExt      = ''
            DistName    = "$binName-v$version-macos-aarch64"
        }
        'linux-x64' = @{
            RustTarget  = $linuxX64Triple
            BuildTarget = $linuxX64BuildTriple
            UseZigbuild = $true
            ExeExt      = ''
            DistName    = "$binName-v$version-linux-x86_64-$LinuxLibc"
        }
        'linux-arm64' = @{
            RustTarget  = $linuxArm64Triple
            BuildTarget = $linuxArm64BuildTriple
            UseZigbuild = $true
            ExeExt      = ''
            DistName    = "$binName-v$version-linux-aarch64-$LinuxLibc"
        }
    }

    # 1. Check prerequisites
    Assert-CommandExists -Name 'cargo' -InstallHint 'https://rustup.rs/'
    Assert-CommandExists -Name 'rustup' -InstallHint 'https://rustup.rs/'

    $needsZigbuild = $false
    foreach ($key in $selectedKeys) {
        if ($targetCatalog[$key].UseZigbuild) {
            $needsZigbuild = $true
            break
        }
    }

    if ($needsZigbuild) {
        Assert-CommandExists -Name 'zig' -InstallHint 'scoop install zig   OR   winget install zig.zig (reopen terminal after install)'
        Assert-CommandExists -Name 'cargo-zigbuild' -InstallHint 'cargo install cargo-zigbuild'
    }

    # 2. Ensure required rustup targets are installed
    $installedTargets = @(& rustup target list --installed)
    if ($LASTEXITCODE -ne 0) {
        throw "'rustup target list --installed' failed (exit code: $LASTEXITCODE)."
    }

    foreach ($key in $selectedKeys) {
        $rustTarget = $targetCatalog[$key].RustTarget
        if ($installedTargets -notcontains $rustTarget) {
            if ($SkipTargetInstall) {
                throw "Missing Rust target '$rustTarget' (-SkipTargetInstall set). Run: rustup target add $rustTarget"
            }
            Write-Host "[target] Installing rustup target: $rustTarget ..." -ForegroundColor Cyan
            & rustup target add $rustTarget
            if ($LASTEXITCODE -ne 0) {
                throw "Failed to install target '$rustTarget' (exit code: $LASTEXITCODE)."
            }
        }
    }

    # 3. Prepare dists/ directory
    if ($Clean -and (Test-Path -LiteralPath $distsDir)) {
        Remove-Item -LiteralPath $distsDir -Recurse -Force
    }
    if (-not (Test-Path -LiteralPath $distsDir)) {
        New-Item -ItemType Directory -Path $distsDir | Out-Null
    }

    # 4. Build and copy renamed artifacts to dists/
    $results = @()
    $hasFailures = $false

    foreach ($key in $selectedKeys) {
        $spec = $targetCatalog[$key]
        $rustTarget = $spec.RustTarget
        $buildTarget = $spec.BuildTarget
        $distFile = Join-Path $distsDir $spec.DistName

        Write-Host "`n============================================================" -ForegroundColor DarkGray
        Write-Host "[build] $key  ($buildTarget) -> dists/$($spec.DistName)" -ForegroundColor Green
        Write-Host "============================================================" -ForegroundColor DarkGray

        try {
            if ($spec.UseZigbuild) {
                & cargo zigbuild --release --target $buildTarget
            } else {
                & cargo build --release --target $buildTarget
            }

            if ($LASTEXITCODE -ne 0) {
                throw "Build failed (exit code: $LASTEXITCODE)"
            }

            $srcBin = Join-Path $repoRoot "target\$rustTarget\release\$binName$($spec.ExeExt)"
            if (-not (Test-Path -LiteralPath $srcBin)) {
                throw "Built binary not found: $srcBin"
            }

            Copy-Item -LiteralPath $srcBin -Destination $distFile -Force
            $fileSizeKB = [math]::Round((Get-Item -LiteralPath $distFile).Length / 1KB, 1)

            $results += [PSCustomObject]@{
                Target = $key
                Status = 'OK'
                Output = "dists/$($spec.DistName)"
                SizeKB = $fileSizeKB
            }
        } catch {
            $hasFailures = $true
            $errorMsg = $_.Exception.Message
            $results += [PSCustomObject]@{
                Target = $key
                Status = 'FAILED'
                Output = $errorMsg
                SizeKB = 0
            }

            if (-not $ContinueOnError) {
                throw
            }
            Write-Warning "[$key] $errorMsg"
        }
    }

    # 5. Print summary
    Write-Host "`n==================== Build Summary ====================" -ForegroundColor Cyan
    $results | Format-Table -AutoSize

    if ($hasFailures) {
        exit 1
    }
} finally {
    Pop-Location
}
