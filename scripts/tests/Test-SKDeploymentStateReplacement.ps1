#Requires -Version 7.5

<#
.SYNOPSIS
    Verifies atomic synchronization state replacement.

.DESCRIPTION
    Updates an existing isolated synchronization state,
    verifies the installed JSON content and checksum,
    and confirms that no temporary state files remain.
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
    # Seed a valid empty state to exercise the replacement path.
    $InitialState = New-SKDeploymentState
    $TestFileCreated = $true
    $null = Save-SKDeploymentState -State $InitialState

    Write-Host "=== Existing synchronization state ==="

    Get-Content -LiteralPath $StatePath

    # Record the original state checksum and size.
    $OriginalHash = (
        Get-FileHash `
            -LiteralPath $StatePath `
            -Algorithm SHA256
    ).Hash.ToLowerInvariant()

    $OriginalSize = (
        Get-Item -LiteralPath $StatePath
    ).Length

    # Read the existing JSON for this isolated test.
    $OriginalJson = Get-Content `
        -LiteralPath $StatePath `
        -Raw |
        ConvertFrom-Json -AsHashtable -DateKind String

    # Initialize a new state while preserving creation time.
    $State = New-SKDeploymentState

    $State.CreatedUtc = $OriginalJson['CreatedUtc']
    $State.UpdatedUtc = [DateTime]::UtcNow.ToString('o')

    # Add previously verified application metadata.
    $State.Entries['public/index.php'] = @{
        ObjectType = 'FILE'
        Size       = 249
        SHA256     = 'a8e1ec2f4b1aa13d9cb01d9eb86d31bddede7140c66526457b67288ca82fbf3c'
    }

    $State.Entries['public/assets/css'] = @{
        ObjectType = 'DIRECTORY'
    }

    Write-Host "`n=== Replace existing synchronization state ==="

    $Result = Save-SKDeploymentState -State $State

    $Result | Format-List

    Write-Host "`n=== Updated JSON content ==="

    Get-Content -LiteralPath $StatePath

    # Independently read the installed state.
    $SavedJson = Get-Content `
        -LiteralPath $StatePath `
        -Raw |
        ConvertFrom-Json -AsHashtable -DateKind String

    $InstalledHash = (
        Get-FileHash `
            -LiteralPath $StatePath `
            -Algorithm SHA256
    ).Hash.ToLowerInvariant()

    $InstalledSize = (
        Get-Item -LiteralPath $StatePath
    ).Length

    $TemporaryFiles = @(
        Get-ChildItem `
            -LiteralPath (Split-Path -Parent $StatePath) `
            -Filter '.deployment-state-*.tmp' `
            -Force
    )

    Write-Host "`n=== State replacement comparison ==="

    Write-Host "Original size:   $OriginalSize"
    Write-Host "Installed size:  $InstalledSize"
    Write-Host "Original SHA256: $OriginalHash"
    Write-Host "Current SHA256:  $InstalledHash"

    # Verify the replacement results.
    $Tests = [ordered]@{
        'State replacement successful' = (
            $Result.Success
        )
        'Destination path unchanged' = (
            $Result.StatePath -ceq $StatePath
        )
        'State content changed' = (
            $OriginalHash -cne $InstalledHash
        )
        'Installed checksum correct' = (
            $InstalledHash -ceq $Result.SHA256
        )
        'Installed size correct' = (
            $InstalledSize -eq $Result.Size
        )
        'Creation timestamp preserved' = (
            $SavedJson['CreatedUtc'] -ceq $OriginalJson['CreatedUtc']
        )
        'Update timestamp preserved' = (
            $SavedJson['UpdatedUtc'] -ceq $State.UpdatedUtc
        )
        'Synchronization entry count' = (
            $SavedJson['Entries'].Count -eq 2
        )
        'File metadata preserved' = (
            $SavedJson['Entries']['public/index.php']['SHA256'] -ceq
                $State.Entries['public/index.php']['SHA256'] -and
            $SavedJson['Entries']['public/index.php']['Size'] -eq 249 -and
            $SavedJson['Entries']['public/index.php']['ObjectType'] -ceq 'FILE'
        )
        'Directory metadata preserved' = (
            $SavedJson['Entries']['public/assets/css']['ObjectType'] -ceq 'DIRECTORY'
        )
        'Temporary files removed' = (
            $TemporaryFiles.Count -eq 0
        )
    }

    Write-Host "`n=== State replacement verification ==="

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

Write-Host "`n=== Production state verification ==="

$ProductionExistsNow = Test-Path -LiteralPath $ProductionPath -PathType Leaf
$ProductionPreserved = ($ProductionExisted -eq $ProductionExistsNow)
if ($ProductionPreserved -and $ProductionExisted) {
    $ProductionPreserved = ($ProductionHash -ceq (
        Get-FileHash -LiteralPath $ProductionPath -Algorithm SHA256
    ).Hash)
}
Write-Host "Production state preserved: $ProductionPreserved"
Write-Host "Test directory remains: $(Test-Path -LiteralPath $TestDirectory)"

if ($ProductionPreserved -and -not (Test-Path -LiteralPath $TestDirectory)) {
    Write-Host "Production state protection: PASSED" -ForegroundColor Green
    $Passed++
}
else {
    Write-Host "Production state protection: FAILED" -ForegroundColor Red
    $Failed++
}

Write-Host "`n=== State replacement test summary ==="

Write-Host "Passed: $Passed"
Write-Host "Failed: $Failed"
Write-Host "Total:  $($Passed + $Failed)"

if ($Failed -gt 0) {
    throw "Regression test failures: $Failed"
}
