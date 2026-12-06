#Requires -Version 7.5

<#
.SYNOPSIS
    Manages the SK Auto Deployment package version.

.DESCRIPTION
    Reads and updates the centralized SK-Deployment.version file.

    Supports stable semantic version numbers using the
    MAJOR.MINOR.PATCH format.

    Prevents invalid versions and version downgrades.
    Updates the version file using atomic replacement.

    Does not automatically modify the changelog, create
    Git commits, create Git tags or publish releases.

.PARAMETER Show
    Displays the current package version.

.PARAMETER Patch
    Increments the patch version.

.PARAMETER Minor
    Increments the minor version and resets the patch.

.PARAMETER Major
    Increments the major version and resets the minor
    and patch versions.

.PARAMETER Version
    Explicitly specifies a new package version.

.EXAMPLE
    .\scripts\dev\Update-SKDeploymentVersion.ps1 -Show

.EXAMPLE
    .\scripts\dev\Update-SKDeploymentVersion.ps1 -Patch

.EXAMPLE
    .\scripts\dev\Update-SKDeploymentVersion.ps1 -Minor -WhatIf

.EXAMPLE
    .\scripts\dev\Update-SKDeploymentVersion.ps1 -Version "2.0.0"
#>

[CmdletBinding(
    SupportsShouldProcess = $true,
    ConfirmImpact = 'Medium',
    DefaultParameterSetName = 'Show'
)]
param (

    [Parameter(ParameterSetName = 'Show')]
    [switch]$Show,

    [Parameter(Mandatory, ParameterSetName = 'Patch')]
    [switch]$Patch,

    [Parameter(Mandatory, ParameterSetName = 'Minor')]
    [switch]$Minor,

    [Parameter(Mandatory, ParameterSetName = 'Major')]
    [switch]$Major,

    [Parameter(Mandatory, ParameterSetName = 'Version')]
    [ValidateNotNullOrEmpty()]
    [string]$Version
)

Set-StrictMode -Version Latest

$ErrorActionPreference = 'Stop'

# Resolve package paths independently of the working directory.
$ScriptsDirectory = Split-Path -Parent $PSScriptRoot

$PackageRoot = Split-Path -Parent $ScriptsDirectory

$VersionPath = Join-Path $ScriptsDirectory 'SK-Deployment.version'

$ModulePath = Join-Path $ScriptsDirectory 'SK-Deployment.psm1'

# Load centralized version identification.
Import-Module `
    -Name $ModulePath `
    -Force `
    -ErrorAction Stop

$CurrentVersion = Get-SKDeploymentVersion

# Convert the current version into comparable components.
$CurrentParts = [System.Version]::Parse($CurrentVersion)

Write-Host "=== SK Auto Deployment version management ==="

Write-Host "Current version: $CurrentVersion"

# Display the version without modifying the package.
if ($PSCmdlet.ParameterSetName -eq 'Show') {

    return
}

# Determine the requested version.
switch ($PSCmdlet.ParameterSetName) {

    'Patch' {

        $NewVersion = '{0}.{1}.{2}' -f `
            $CurrentParts.Major,
            $CurrentParts.Minor,
            ($CurrentParts.Build + 1)
    }

    'Minor' {

        $NewVersion = '{0}.{1}.0' -f `
            $CurrentParts.Major,
            ($CurrentParts.Minor + 1)
    }

    'Major' {

        $NewVersion = '{0}.0.0' -f `
            ($CurrentParts.Major + 1)
    }

    'Version' {

        $NewVersion = $Version
    }

    default {

        throw "Unsupported version management operation."
    }
}

# Validate the supported semantic version format.
$VersionPattern = '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

if ($NewVersion -cnotmatch $VersionPattern) {

    throw "Invalid semantic version: $NewVersion"
}

$NewParts = [System.Version]::Parse($NewVersion)

# Prevent accidental version downgrades.
if ($NewParts -lt $CurrentParts) {

    throw "Version downgrade is not permitted: $CurrentVersion -> $NewVersion"
}

# Avoid rewriting an unchanged version.
if ($NewParts -eq $CurrentParts) {

    Write-Host "Version unchanged."

    return
}

Write-Host "Requested version: $NewVersion"

# Support preview and confirmation operations.
if (-not $PSCmdlet.ShouldProcess(
    $VersionPath,
    "Update version from $CurrentVersion to $NewVersion"
)) {

    return
}

# Reject symbolic links and reparse points.
$VersionFile = Get-Item -LiteralPath $VersionPath -Force

if (
    $VersionFile.Attributes -band
    [System.IO.FileAttributes]::ReparsePoint
) {

    throw "The SK-Deployment.version file must not be a reparse point."
}

# Prepare an isolated temporary version file.
$TemporaryPath = Join-Path `
    $ScriptsDirectory `
    ".version-$([guid]::NewGuid().ToString('N')).tmp"

$TemporaryCreated = $false

try {

    # Write UTF-8 without BOM and with a consistent LF ending.
    $Encoding = [System.Text.UTF8Encoding]::new($false)

    $VersionBytes = $Encoding.GetBytes("$NewVersion`n")

    $Stream = [System.IO.File]::Open(
        $TemporaryPath,
        [System.IO.FileMode]::CreateNew,
        [System.IO.FileAccess]::Write,
        [System.IO.FileShare]::None
    )

    $TemporaryCreated = $true

    try {

        $Stream.Write(
            $VersionBytes,
            0,
            $VersionBytes.Length
        )

        $Stream.Flush($true)

    }
    finally {

        $Stream.Dispose()

    }

    # Verify temporary version content.
    $TemporaryVersion = [System.IO.File]::ReadAllText(
        $TemporaryPath
    ).Trim()

    if ($TemporaryVersion -cne $NewVersion) {

        throw "Temporary version verification failed."
    }

    # Detect changes made since the original version was read.
    if ((Get-SKDeploymentVersion) -cne $CurrentVersion) {

        throw "The package version changed during the update."
    }

    # Atomically replace the centralized version file.
    [System.IO.File]::Replace(
        $TemporaryPath,
        $VersionPath,
        [System.Management.Automation.Language.NullString]::Value
    )

    # Independently verify the installed version.
    $InstalledVersion = Get-SKDeploymentVersion

    if ($InstalledVersion -cne $NewVersion) {

        throw "Installed version verification failed."
    }

    Write-Host "`n=== Version update completed ===" `
        -ForegroundColor Green

    Write-Host "Previous version: $CurrentVersion"
    Write-Host "Current version:  $InstalledVersion"

    Write-Host ""
    Write-Host "Release preparation:"
    Write-Host "1. Update CHANGELOG.md."
    Write-Host "2. Execute regression tests."
    Write-Host "3. Review and commit the changes."
    Write-Host "4. Create the Git tag after release validation."

}
finally {

    # Remove the temporary file if replacement did not complete.
    if (
        $TemporaryCreated -and
        (Test-Path -LiteralPath $TemporaryPath -PathType Leaf)
    ) {

        Remove-Item -LiteralPath $TemporaryPath -Force

    }
}