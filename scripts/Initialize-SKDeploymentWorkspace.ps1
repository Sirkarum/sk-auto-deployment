#Requires -Version 7.5

<#
.SYNOPSIS
    Initializes a workspace for SK Auto Deployment.

.DESCRIPTION
    Prepares the local workspace for automatic deployment.

    Verifies required dependencies, creates the deployment
    configuration from the example template, and prepares
    the required application and runtime directories.

    Existing configuration files and application contents
    are preserved.

    No remote connections or deployments are performed.

.EXAMPLE
    .\scripts\Initialize-SKDeploymentWorkspace.ps1
#>

[CmdletBinding()]
param ()

Set-StrictMode -Version Latest

$ErrorActionPreference = 'Stop'

# Resolve workspace and configuration paths.
$WorkspaceRoot = Split-Path -Parent $PSScriptRoot

$ExampleConfigPath = Join-Path `
    $PSScriptRoot `
    'deployment.config.example.json'

$ConfigPath = Join-Path `
    $PSScriptRoot `
    'deployment.config.json'

Write-Host "=== SK Auto Deployment workspace initialization ==="

Write-Host "Workspace: $WorkspaceRoot"

# Verify the supported operating system.
if (-not $IsWindows) {
    throw "This version requires Windows."
}

Write-Host "`n=== Verify required dependencies ==="

Write-Host "PowerShell version: $($PSVersionTable.PSVersion)"

# Verify native Windows OpenSSH executables.
$OpenSSHDirectory = Join-Path `
    $env:SystemRoot `
    'System32\OpenSSH'

foreach ($Executable in @('ssh.exe', 'scp.exe')) {

    $ExecutablePath = Join-Path `
        $OpenSSHDirectory `
        $Executable

    if (-not (Test-Path -LiteralPath $ExecutablePath -PathType Leaf)) {

        throw "Required OpenSSH executable missing: $ExecutablePath"
    }

    Write-Host "${Executable}: AVAILABLE" -ForegroundColor Green
}

# Verify required production scripts.
$RequiredFiles = @(
    'SK-Deployment.psm1'
    'Watch-SKDeployment.ps1'
    'Initialize-SKDeploymentBaseline.ps1'
    'deployment.config.example.json'
)

foreach ($File in $RequiredFiles) {

    $FilePath = Join-Path $PSScriptRoot $File

    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {

        throw "Required package file missing: $FilePath"
    }

    Write-Host "${File}: AVAILABLE" -ForegroundColor Green
}

# Verify the centralized package version file.
$VersionPath = Join-Path $PSScriptRoot 'SK-Deployment.version'

if (-not (Test-Path -LiteralPath $VersionPath -PathType Leaf)) {

    throw "Required package file missing: $VersionPath"
}

# Load the deployment module and validate the package version.
Import-Module `
    -Name (Join-Path $PSScriptRoot 'SK-Deployment.psm1') `
    -Force `
    -ErrorAction Stop

$PackageVersion = Get-SKDeploymentVersion

Write-Host "SK-Deployment.version: AVAILABLE" -ForegroundColor Green
Write-Host "Package version: $PackageVersion"
Write-Host "`n=== Initialize deployment configuration ==="

# Create a project configuration without overwriting an existing one.
if (Test-Path -LiteralPath $ConfigPath) {

    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {

        throw "Configuration path is not a file: $ConfigPath"
    }

    Write-Host "Existing configuration preserved."
}
else {

    # Validate the example configuration before copying it.
    $null = Get-Content `
        -LiteralPath $ExampleConfigPath `
        -Raw |
        ConvertFrom-Json -ErrorAction Stop

    [System.IO.File]::Copy(
        $ExampleConfigPath,
        $ConfigPath,
        $false
    )

    Write-Host "Deployment configuration created." -ForegroundColor Green
}

# Load the active deployment configuration.
$Config = Get-Content `
    -LiteralPath $ConfigPath `
    -Raw |
    ConvertFrom-Json -ErrorAction Stop

Write-Host "`n=== Prepare local directories ==="

$RequiredDirectories = @(
    [string]$Config.paths.localApplication
    [string]$Config.paths.localStaging
    [string]$Config.paths.localLogs
    (Split-Path -Parent ([string]$Config.paths.localState))
)

$WorkspacePrefix = (
    [System.IO.Path]::GetFullPath($WorkspaceRoot).TrimEnd('\', '/') + '\'
)

# Validate all configured directory paths before creating directories.
$ResolvedDirectories = @(
    foreach ($Directory in $RequiredDirectories) {

        if (
            [string]::IsNullOrWhiteSpace($Directory) -or
            [System.IO.Path]::IsPathRooted($Directory)
        ) {

            throw "Invalid workspace-relative directory: $Directory"
        }

        $FullPath = [System.IO.Path]::GetFullPath(
            (Join-Path $WorkspaceRoot $Directory)
        )

        if (-not $FullPath.StartsWith(
            $WorkspacePrefix,
            [System.StringComparison]::OrdinalIgnoreCase
        )) {

            throw "Directory is outside the workspace: $FullPath"
        }

        # Reject symbolic links and junctions in existing ancestors.
        $CurrentPath = $FullPath

        while (-not [string]::IsNullOrWhiteSpace($CurrentPath)) {

            if (Test-Path -LiteralPath $CurrentPath) {

                $Item = Get-Item `
                    -LiteralPath $CurrentPath `
                    -Force

                if (-not $Item.PSIsContainer) {

                    throw "Path is not a directory: $CurrentPath"
                }

                if (
                    $Item.Attributes -band
                    [System.IO.FileAttributes]::ReparsePoint
                ) {

                    throw "Reparse points are not permitted: $CurrentPath"
                }
            }

            $CurrentPath = Split-Path -Parent $CurrentPath
        }

        $FullPath
    }
)

# Create only missing directories.
foreach ($Directory in ($ResolvedDirectories | Select-Object -Unique)) {

    if (Test-Path -LiteralPath $Directory -PathType Container) {

        Write-Host "Preserved: $Directory"
    }
    else {

        [System.IO.Directory]::CreateDirectory(
            $Directory
        ) | Out-Null

        Write-Host "Created: $Directory" -ForegroundColor Green
    }
}

Write-Host "`n=== Validate deployment configuration ==="

$Deployment = Initialize-SKDeployment -ConfigPath $ConfigPath

Write-Host "Project: $($Deployment.ProjectName)"
Write-Host "Configuration: $ConfigPath"
Write-Host "Local application: $($Deployment.LocalApplication)"

Write-Host "`n=== Workspace initialization completed ===" `
    -ForegroundColor Green

Write-Host ""
Write-Host "Next steps:"
Write-Host "1. Review and edit scripts/deployment.config.json."
Write-Host "2. Configure the SSH host alias and authentication."
Write-Host "3. Prepare the remote application and staging directories."
Write-Host "4. Establish the initial synchronization baseline."
Write-Host "5. Start the SK Auto Deployment VS Code task."
Write-Host ""
Write-Host "No remote connections or deployments were performed."