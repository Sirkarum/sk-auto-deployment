#Requires -Version 7.0

<#
.SYNOPSIS
    Verifies synchronization state reparse point protection.

.DESCRIPTION
    Creates an isolated Windows directory junction pointing
    outside the permitted synchronization state directory.

    Verifies that state path resolution rejects the junction
    for both existing and nonexistent destination files.
#>

Set-StrictMode -Version Latest

$ErrorActionPreference = 'Stop'

Import-Module `
    -Name (Join-Path $PSScriptRoot '..\SK-Deployment.psm1') `
    -Force

$Deployment = Initialize-SKDeployment

$OriginalPath = $Deployment.Config.paths.localState

$TestId = [guid]::NewGuid().ToString('N')

$TargetDirectory = Join-Path `
    $Deployment.WorkspaceRoot `
    "tmp/state-target-$TestId"

$JunctionDirectory = Join-Path `
    $Deployment.WorkspaceRoot `
    "tmp/sync-state/state-junction-$TestId"

$TargetFile = Join-Path `
    $TargetDirectory `
    'existing-state.json'

$Passed = 0
$Failed = 0

try {

    Write-Host "=== Prepare junction test environment ==="

    # Create an isolated target outside the state directory.
    New-Item `
        -ItemType Directory `
        -Path $TargetDirectory | Out-Null

    Set-Content `
        -LiteralPath $TargetFile `
        -Value '{"test":true}'

    $OriginalHash = (
        Get-FileHash `
            -LiteralPath $TargetFile `
            -Algorithm SHA256
    ).Hash

    # Create a directory junction inside the state directory.
    New-Item `
        -ItemType Junction `
        -Path $JunctionDirectory `
        -Target $TargetDirectory | Out-Null

    Get-Item -LiteralPath $JunctionDirectory |
        Format-List FullName, Attributes, LinkType, Target

    # Define existing and nonexistent state destinations.
    $Tests = @(
        @{
            Name = 'Existing state through junction'
            Path = "tmp/sync-state/state-junction-$TestId/existing-state.json"
        }
        @{
            Name = 'Missing state through junction'
            Path = "tmp/sync-state/state-junction-$TestId/missing-state.json"
        }
    )

    Write-Host "`n=== Junction protection tests ==="

    foreach ($Test in $Tests) {

        $Deployment.Config.paths.localState = $Test.Path

        try {

            $ResolvedPath = Resolve-SKDeploymentStatePath

            Write-Host "$($Test.Name): FAILED" `
                -ForegroundColor Red

            Write-Host "Unexpected path: $ResolvedPath"

            $Failed++
        }
        catch {

            Write-Host $_.Exception.Message

            if (
                $_.Exception.Message -match
                'State directory reparse point rejected'
            ) {

                Write-Host "$($Test.Name): PASSED" `
                    -ForegroundColor Green

                $Passed++
            }
            else {

                Write-Host "$($Test.Name): FAILED" `
                    -ForegroundColor Red

                $Failed++
            }
        }
    }

    Write-Host "`n=== Target file integrity verification ==="

    $CurrentHash = (
        Get-FileHash `
            -LiteralPath $TargetFile `
            -Algorithm SHA256
    ).Hash

    if ($OriginalHash -ceq $CurrentHash) {

        Write-Host "Target file unchanged: PASSED" `
            -ForegroundColor Green

        $Passed++
    }
    else {

        Write-Host "Target file unchanged: FAILED" `
            -ForegroundColor Red

        $Failed++
    }
}
finally {

    # Restore the original state configuration.
    $Deployment.Config.paths.localState = $OriginalPath

    Write-Host "`n=== Clean up junction test environment ==="

    # Remove only the junction, without following its target.
    if (Test-Path -LiteralPath $JunctionDirectory) {

        $Junction = Get-Item `
            -LiteralPath $JunctionDirectory `
            -Force

        if ($Junction.LinkType -ne 'Junction') {
            throw "Unexpected test junction object type."
        }

        [System.IO.Directory]::Delete(
            $JunctionDirectory,
            $false
        )
    }

    # Independently remove the isolated target file.
    if (Test-Path -LiteralPath $TargetFile) {
        Remove-Item -LiteralPath $TargetFile -Force
    }

    # Remove the empty target directory.
    if (Test-Path -LiteralPath $TargetDirectory) {

        [System.IO.Directory]::Delete(
            $TargetDirectory,
            $false
        )
    }

    Write-Host "Junction remains: $(Test-Path -LiteralPath $JunctionDirectory)"
    Write-Host "Target directory remains: $(Test-Path -LiteralPath $TargetDirectory)"
}

Write-Host "`n=== Restored state configuration ==="

$StatePath = Resolve-SKDeploymentStatePath

Write-Host "State path: $StatePath"
Write-Host "State file exists: $(Test-Path -LiteralPath $StatePath)"

Write-Host "`n=== State reparse point test summary ==="

Write-Host "Passed: $Passed"
Write-Host "Failed: $Failed"
Write-Host "Total:  $($Passed + $Failed)"