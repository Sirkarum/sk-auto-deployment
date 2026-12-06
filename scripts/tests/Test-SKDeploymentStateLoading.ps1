#Requires -Version 7.5

<#
.SYNOPSIS
    Verifies persistent synchronization state loading.

.DESCRIPTION
    Tests loading a missing isolated state and an
    existing isolated synchronization state.

    Verifies that loading does not modify saved files.
#>

[CmdletBinding()]
param ()

Set-StrictMode -Version Latest

$ErrorActionPreference = 'Stop'

Import-Module `
    -Name (Join-Path $PSScriptRoot '..\SK-Deployment.psm1') `
    -Force

$Deployment = Initialize-SKDeployment

$OriginalPath = $Deployment.Config.paths.localState

$ProductionPath = Resolve-SKDeploymentStatePath
$ProductionExisted = Test-Path -LiteralPath $ProductionPath -PathType Leaf
$ProductionHash = if ($ProductionExisted) {
    (Get-FileHash -LiteralPath $ProductionPath -Algorithm SHA256).Hash
} else { $null }
$TestId = [guid]::NewGuid().ToString('N')
$TestDirectory = Join-Path $Deployment.WorkspaceRoot "tmp/sync-state/test-$TestId"
$StatePath = $null
$TestDirectoryCreated = $false
$TestFileCreated = $false

$Passed = 0
$Failed = 0

try {

    # Create a private fixture directory under the validated state parent.
    $Deployment.Config.paths.localState = "tmp/sync-state/probe-$TestId.json"
    $null = Resolve-SKDeploymentStatePath
    if (Test-Path -LiteralPath $TestDirectory) {
        throw "Test directory already exists."
    }
    New-Item -ItemType Directory -Path $TestDirectory | Out-Null
    $TestDirectoryCreated = $true
    $Deployment.Config.paths.localState = "tmp/sync-state/test-$TestId/state.json"
    $StatePath = Resolve-SKDeploymentStatePath
    if (Test-Path -LiteralPath $StatePath) {
        throw "Test state already exists."
    }
    Write-Host "=== Load missing isolated state ==="
    $EmptyState = Get-SKDeploymentState
    $MissingStateNotCreated = -not (Test-Path -LiteralPath $StatePath)

    # Generate a deterministic metadata fixture without application writes.
    $Fixture = New-SKDeploymentState
    $Fixture.UpdatedUtc = [DateTime]::UtcNow.ToString('o')
    $Fixture.Entries['public/index.php'] = @{
        ObjectType = 'FILE'
        Size = 249
        SHA256 = 'a8e1ec2f4b1aa13d9cb01d9eb86d31bddede7140c66526457b67288ca82fbf3c'
    }
    $Fixture.Entries['public/assets/css'] = @{ ObjectType = 'DIRECTORY' }
    $TestFileCreated = $true
    $null = Save-SKDeploymentState -State $Fixture

    # Record the original state checksum.
    $OriginalHash = (
        Get-FileHash `
            -LiteralPath $StatePath `
            -Algorithm SHA256
    ).Hash.ToLowerInvariant()

    Write-Host "`n=== Load existing synchronization state ==="

    $State = Get-SKDeploymentState

    $State | Format-List

    Write-Host "`n=== Loaded synchronization entries ==="

    $State.Entries |
        ConvertTo-Json -Depth 10

    # Verify that loading did not modify the state file.
    $CurrentHash = (
        Get-FileHash `
            -LiteralPath $StatePath `
            -Algorithm SHA256
    ).Hash.ToLowerInvariant()

    # Validate the loaded synchronization state.
    $Tests = [ordered]@{
        'Missing state initialized' = (
            $EmptyState.SchemaVersion -eq 1
        )
        'Missing state entries empty' = (
            $EmptyState.Entries.Count -eq 0
        )
        'Missing state update timestamp null' = (
            $null -eq $EmptyState.UpdatedUtc
        )
        'Missing state not created by loading' = $MissingStateNotCreated
        'Existing state schema version' = (
            $State.SchemaVersion -eq 1
        )
        'Project identity preserved' = (
            $State.ProjectName -ceq $Deployment.ProjectName
        )
        'Remote host identity preserved' = (
            $State.RemoteHost -ceq $Deployment.Config.ssh.host
        )
        'Remote application preserved' = (
            $State.RemoteApplication -ceq $Deployment.RemoteApplication
        )
        'Creation timestamp preserved' = (
            $State.CreatedUtc -ceq $Fixture.CreatedUtc
        )
        'Update timestamp preserved' = (
            $State.UpdatedUtc -ceq $Fixture.UpdatedUtc
        )
        'Synchronization entry count' = (
            $State.Entries.Count -eq 2
        )
        'File metadata preserved' = (
            $State.Entries['public/index.php']['SHA256'] -ceq
                'a8e1ec2f4b1aa13d9cb01d9eb86d31bddede7140c66526457b67288ca82fbf3c' -and
            $State.Entries['public/index.php']['Size'] -eq 249 -and
            $State.Entries['public/index.php']['ObjectType'] -ceq 'FILE'
        )
        'Directory metadata preserved' = (
            $State.Entries['public/assets/css']['ObjectType'] -ceq 'DIRECTORY'
        )
        'Case-sensitive dictionary preserved' = (
            $State.Entries.ContainsKey('public/index.php') -and
            -not $State.Entries.ContainsKey('public/INDEX.php')
        )
        'State file unchanged' = (
            $OriginalHash -ceq $CurrentHash
        )
        'Loaded state validation' = (
            Test-SKDeploymentState -State $State
        )
    }

    Write-Host "`n=== Synchronization state loading verification ==="

    foreach ($Test in $Tests.Keys) {

        if ($Tests[$Test]) {

            Write-Host "${Test}: PASSED" `
                -ForegroundColor Green

            $Passed++
        }
        else {

            Write-Host "${Test}: FAILED" `
                -ForegroundColor Red

            $Failed++
        }
    }
}
finally {

    try {
        if ($TestDirectoryCreated) {
            # Revalidate the isolated path before removing the fixture.
            $null = Resolve-SKDeploymentStatePath
            if ($TestFileCreated -and (Test-Path -LiteralPath $StatePath -PathType Leaf)) {
                Remove-Item -LiteralPath $StatePath -Force
            }
            # Never recursively delete unexpected files.
            [System.IO.Directory]::Delete($TestDirectory, $false)
        }
    }
    finally {
        $Deployment.Config.paths.localState = $OriginalPath
    }
}

Write-Host "`n=== Restored state configuration ==="

Write-Host "State path: $(Resolve-SKDeploymentStatePath)"
Write-Host "Production state exists: $(Test-Path -LiteralPath (Resolve-SKDeploymentStatePath))"

$ProductionExistsNow = Test-Path -LiteralPath $ProductionPath -PathType Leaf
$ProductionPreserved = ($ProductionExisted -eq $ProductionExistsNow)
if ($ProductionPreserved -and $ProductionExisted) {
    $ProductionPreserved = ($ProductionHash -ceq (
        Get-FileHash -LiteralPath $ProductionPath -Algorithm SHA256
    ).Hash)
}
Write-Host "Production state preserved: $ProductionPreserved"
Write-Host "Test directory remains: $(Test-Path -LiteralPath $TestDirectory)"
if (-not $ProductionPreserved -or (Test-Path -LiteralPath $TestDirectory)) {
    throw "State protection or cleanup verification failed."
}

Write-Host "`n=== State loading test summary ==="

Write-Host "Passed: $Passed"
Write-Host "Failed: $Failed"
Write-Host "Total:  $($Passed + $Failed)"

if ($Failed -gt 0) {
    throw "Regression test failures: $Failed"
}
