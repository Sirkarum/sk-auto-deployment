#Requires -Version 7.0

<#
.SYNOPSIS
    Verifies synchronization state path security.
#>

Set-StrictMode -Version Latest

$ErrorActionPreference = 'Stop'

Import-Module `
    -Name (Join-Path $PSScriptRoot '..\SK-Deployment.psm1') `
    -Force

$Deployment = Initialize-SKDeployment

$OriginalPath = $Deployment.Config.paths.localState

$Passed = 0
$Failed = 0

$Tests = @(
    @{ Path = $OriginalPath; Allowed = $true }
    @{ Path = 'tmp/sync-state/alternate-state.json'; Allowed = $true }
    @{ Path = ''; Allowed = $false }
    @{ Path = 'C:/deployment-state.json'; Allowed = $false }
    @{ Path = '../deployment-state.json'; Allowed = $false }
    @{ Path = 'tmp/../deployment-state.json'; Allowed = $false }
    @{ Path = 'webapp/deployment-state.json'; Allowed = $false }
    @{ Path = 'tmp/sync-logs/deployment-state.json'; Allowed = $false }
    @{ Path = 'tmp/sync-state/staging/deployment-state.json'; Allowed = $false }
    @{ Path = 'tmp/sync-state/deployment-state.txt'; Allowed = $false }
    @{ Path = 'tmp/sync-state/missing-directory/state.json'; Allowed = $false }
    @{ Path = 'tmp/sync-state/CON.json'; Allowed = $false }
    @{ Path = 'tmp/sync-state/state.json:stream'; Allowed = $false }
    @{ Path = 'tmp/sync-state//state.json'; Allowed = $false }
)

try {

    Write-Host "=== Synchronization state path tests ==="

    foreach ($Test in $Tests) {

        $Deployment.Config.paths.localState = $Test.Path

        $Allowed = $false
        $Details = ''

        try {

            $ResolvedPath = Resolve-SKDeploymentStatePath

            $Allowed = $true
            $Details = $ResolvedPath
        }
        catch {

            $Details = $_.Exception.Message
        }

        if ($Allowed -eq $Test.Allowed) {

            Write-Host "PASSED | $($Test.Path)" `
                -ForegroundColor Green

            $Passed++
        }
        else {

            Write-Host "FAILED | $($Test.Path)" `
                -ForegroundColor Red

            $Failed++
        }

        Write-Host "         $Details"
    }
}
finally {

    # Restore the original configuration.
    $Deployment.Config.paths.localState = $OriginalPath
}

Write-Host "`n=== Restored state configuration ==="

$StatePath = Resolve-SKDeploymentStatePath

Write-Host "State path: $StatePath"
Write-Host "State file exists: $(Test-Path -LiteralPath $StatePath)"

Write-Host "`n=== State path verification summary ==="

Write-Host "Passed: $Passed"
Write-Host "Failed: $Failed"
Write-Host "Total:  $($Passed + $Failed)"