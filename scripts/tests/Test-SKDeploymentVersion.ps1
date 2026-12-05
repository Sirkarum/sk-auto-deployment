#Requires -Version 7.5

<#
.SYNOPSIS
    Verifies package version management.

.DESCRIPTION
    Creates an isolated package environment and verifies
    actual version increments, explicit version changes,
    preview protection and atomic version replacement.

    The production SK-Deployment.version file remains unchanged.

    No remote connections are performed.
#>

[CmdletBinding()]
param ()

Set-StrictMode -Version Latest

$ErrorActionPreference = 'Stop'

$ScriptsDirectory = Split-Path -Parent $PSScriptRoot
$PackageRoot = Split-Path -Parent $ScriptsDirectory

$ProductionVersionPath = Join-Path $ScriptsDirectory 'SK-Deployment.version'

$OriginalHash = (
    Get-FileHash `
        -LiteralPath $ProductionVersionPath `
        -Algorithm SHA256
).Hash

$TestId = [guid]::NewGuid().ToString('N')

$TestRoot = Join-Path $PackageRoot "tmp/version-test-$TestId"

$TestScripts = Join-Path $TestRoot 'scripts'
$TestDev = Join-Path $TestScripts 'dev'
$TestVersionPath = Join-Path $TestScripts 'SK-Deployment.version'

$TestUtility = Join-Path `
    $TestDev `
    'Update-SKDeploymentVersion.ps1'

$Passed = 0
$Failed = 0
$TestCreated = $false

try {

    if (Test-Path -LiteralPath $TestRoot) {
        throw "Version test directory already exists."
    }

    # Create the isolated package environment.
    New-Item `
        -ItemType Directory `
        -Path $TestRoot | Out-Null

    $TestCreated = $true

    New-Item `
        -ItemType Directory `
        -Path $TestDev `
        -Force | Out-Null

    Copy-Item `
        -LiteralPath (Join-Path $ScriptsDirectory 'SK-Deployment.psm1') `
        -Destination $TestScripts

    Copy-Item `
        -LiteralPath (Join-Path $ScriptsDirectory 'dev/Update-SKDeploymentVersion.ps1') `
        -Destination $TestDev

    # Establish an independent initial version.
    [System.IO.File]::WriteAllText(
        $TestVersionPath,
        "1.0.0`n",
        [System.Text.UTF8Encoding]::new($false)
    )

    $Tests = @(
        @{
            Name = 'Patch increment'
            Arguments = @{ Patch = $true }
            Expected = '1.0.1'
        }
        @{
            Name = 'Minor increment'
            Arguments = @{ Minor = $true }
            Expected = '1.1.0'
        }
        @{
            Name = 'Major increment'
            Arguments = @{ Major = $true }
            Expected = '2.0.0'
        }
        @{
            Name = 'Explicit version update'
            Arguments = @{ Version = '2.5.7' }
            Expected = '2.5.7'
        }
        @{
            Name = 'Patch preview protection'
            Arguments = @{
                Patch = $true
                WhatIf = $true
            }
            Expected = '2.5.7'
        }
        @{
            Name = 'Identical version preservation'
            Arguments = @{ Version = '2.5.7' }
            Expected = '2.5.7'
        }
    )

    Write-Host "=== Isolated version management tests ==="

    foreach ($Test in $Tests) {

        Write-Host "`n=== $($Test.Name) ==="

        $Arguments = $Test.Arguments

        & $TestUtility @Arguments

        $Actual = (
            Get-Content -LiteralPath $TestVersionPath -Raw
        ).Trim()

        $TemporaryFiles = @(
            Get-ChildItem `
                -LiteralPath $TestScripts `
                -Filter '.version-*.tmp' `
                -Force
        )

        if (
            $Actual -ceq $Test.Expected -and
            $TemporaryFiles.Count -eq 0
        ) {

            Write-Host "PASSED | $($Test.Name)" `
                -ForegroundColor Green

            $Passed++
        }
        else {

            Write-Host "FAILED | $($Test.Name)" `
                -ForegroundColor Red

            $Failed++
        }

        Write-Host "Expected: $($Test.Expected)"
        Write-Host "Actual:   $Actual"
        Write-Host "Temporary files: $($TemporaryFiles.Count)"
    }
}
finally {

    # Unload the isolated module before removing its files.
    Remove-Module `
        -Name SK-Deployment `
        -ErrorAction SilentlyContinue

    # Remove only the generated test environment.
    if ($TestCreated -and (Test-Path -LiteralPath $TestRoot)) {

        Remove-Item `
            -LiteralPath $TestRoot `
            -Recurse -Force
    }
}

Write-Host "`n=== Production version protection ==="

$CurrentHash = (
    Get-FileHash `
        -LiteralPath $ProductionVersionPath `
        -Algorithm SHA256
).Hash

$ProductionPreserved = ($OriginalHash -ceq $CurrentHash)

$CleanupSuccessful = -not (
    Test-Path -LiteralPath $TestRoot
)

Write-Host "Production version preserved: $ProductionPreserved"
Write-Host "Test environment removed: $CleanupSuccessful"

foreach ($Result in @($ProductionPreserved, $CleanupSuccessful)) {

    if ($Result) {
        $Passed++
    }
    else {
        $Failed++
    }
}

Write-Host "`n=== Version management test summary ==="

Write-Host "Passed: $Passed"
Write-Host "Failed: $Failed"
Write-Host "Total:  $($Passed + $Failed)"

if ($Failed -gt 0) {
    throw "Version management regression tests failed."
}