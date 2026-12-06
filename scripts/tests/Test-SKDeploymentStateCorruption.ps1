#Requires -Version 7.5

<#
.SYNOPSIS
    Verifies corrupted synchronization state file rejection.

.DESCRIPTION
    Creates isolated invalid state files and verifies
    that the state loading mechanism rejects them without
    modifying their contents.

    The production synchronization state is not modified.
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

$TestPath = "tmp/sync-state/corruption-test-$TestId.json"

$Passed = 0
$Failed = 0

$StatePath = $null
$TestFileCreated = $false

$Encoding = [System.Text.UTF8Encoding]::new($false)

# Generate valid state content for controlled corruption.
$ValidState = New-SKDeploymentState

$ValidJson = $ValidState |
    ConvertTo-Json -Depth 20

# Generate incorrect identities without assuming a project or host name.
$WrongProject = $ValidJson | ConvertFrom-Json -AsHashtable -DateKind String
$WrongProject['ProjectName'] = "incorrect-project-$TestId"
$WrongHost = $ValidJson | ConvertFrom-Json -AsHashtable -DateKind String
$WrongHost['RemoteHost'] = "incorrect-host-$TestId"

# Define invalid synchronization state documents.
$Tests = @(
    @{
        Name = 'Empty state file'
        Bytes = [byte[]]@()
        ExpectedError = 'state file is empty'
    }
    @{
        Name = 'Truncated JSON document'
        Bytes = $Encoding.GetBytes('{"SchemaVersion":1,')
        ExpectedError = 'JSON validation failed'
    }
    @{
        Name = 'Invalid JSON root'
        Bytes = $Encoding.GetBytes('[]')
        ExpectedError = 'root must be an object'
    }
    @{
        Name = 'Missing required metadata'
        Bytes = $Encoding.GetBytes('{}')
        ExpectedError = 'Missing synchronization state property'
    }
    @{
        Name = 'Duplicate schema property'
        Bytes = $Encoding.GetBytes(
            '{"SchemaVersion":1,"SchemaVersion":99}'
        )
        ExpectedError = 'Duplicate or conflicting JSON property'
    }
    @{
        Name = 'Unsupported schema version'
        Bytes = $Encoding.GetBytes(
            ($ValidJson -replace
                '"SchemaVersion":\s*1',
                '"SchemaVersion":99')
        )
        ExpectedError = 'Unsupported synchronization state schema'
    }
    @{
        Name = 'Incorrect project identity'
        Bytes = $Encoding.GetBytes(
            ($WrongProject | ConvertTo-Json -Depth 20)
        )
        ExpectedError = 'project identity mismatch'
    }
    @{
        Name = 'Incorrect remote host'
        Bytes = $Encoding.GetBytes(
            ($WrongHost | ConvertTo-Json -Depth 20)
        )
        ExpectedError = 'remote host mismatch'
    }
    @{
        Name = 'Unexpected root metadata'
        Bytes = $Encoding.GetBytes(
            '{"UnexpectedProperty":true,' +
            $ValidJson.TrimStart().Substring(1)
        )
        ExpectedError = 'Unexpected synchronization state properties'
    }
    @{
        Name = 'Invalid UTF-8 encoding'
        Bytes = [byte[]]@(0xFF, 0xFF, 0xFF)
        ExpectedError = 'Synchronization state loading failed'
    }
)

try {

    # Redirect state operations to an isolated test file.
    $Deployment.Config.paths.localState = $TestPath

    $StatePath = Resolve-SKDeploymentStatePath

    if (Test-Path -LiteralPath $StatePath) {
        throw "Corruption test destination already exists."
    }

    Write-Host "=== Corrupted state file tests ==="

    foreach ($Test in $Tests) {

        # Write the intentionally corrupted test document.
        [System.IO.File]::WriteAllBytes(
            $StatePath,
            $Test.Bytes
        )

        $TestFileCreated = $true

        # Record the original corrupted file checksum.
        $OriginalHash = (
            Get-FileHash `
                -LiteralPath $StatePath `
                -Algorithm SHA256
        ).Hash

        $Rejected = $false
        $Details = ''

        try {

            $null = Get-SKDeploymentState

            $Details = 'Invalid state unexpectedly accepted.'
        }
        catch {

            $Details = $_.Exception.Message

            $Rejected = (
                $Details -match
                [regex]::Escape($Test.ExpectedError)
            )
        }

        # Verify that the rejected state remains unchanged.
        $Preserved = $false

        if (Test-Path -LiteralPath $StatePath -PathType Leaf) {

            $CurrentHash = (
                Get-FileHash `
                    -LiteralPath $StatePath `
                    -Algorithm SHA256
            ).Hash

            $Preserved = (
                $OriginalHash -ceq $CurrentHash
            )
        }

        if ($Rejected -and $Preserved) {

            Write-Host "PASSED | $($Test.Name)" `
                -ForegroundColor Green

            $Passed++
        }
        else {

            Write-Host "FAILED | $($Test.Name)" `
                -ForegroundColor Red

            $Failed++
        }

        Write-Host "         $Details"
        Write-Host "         Original file preserved: $Preserved"
    }
}
finally {

    # Remove only the isolated test file.
    if ($TestFileCreated -and $null -ne $StatePath) {

        if (Test-Path -LiteralPath $StatePath -PathType Leaf) {

            $null = Resolve-SKDeploymentStatePath

            Remove-Item `
                -LiteralPath $StatePath `
                -Force
        }
    }

    # Restore the production state configuration.
    $Deployment.Config.paths.localState = $OriginalPath
}

Write-Host "`n=== Test environment cleanup ==="

Write-Host "Corruption test file remains: $(Test-Path -LiteralPath $StatePath)"

Write-Host "`n=== Production state verification ==="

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
if (-not $ProductionPreserved -or (Test-Path -LiteralPath $StatePath)) {
    throw "State protection or cleanup verification failed."
}

Write-Host "`n=== Corrupted state test summary ==="

Write-Host "Passed: $Passed"
Write-Host "Failed: $Failed"
Write-Host "Total:  $($Passed + $Failed)"

if ($Failed -gt 0) {
    throw "Regression test failures: $Failed"
}
