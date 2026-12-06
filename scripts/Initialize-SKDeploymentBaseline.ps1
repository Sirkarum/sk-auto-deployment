#Requires -Version 7.5

<#
.SYNOPSIS
    Establishes the initial verified synchronization baseline.

.DESCRIPTION
    Compares eligible local application files and directories
    with their remote counterparts.

    Records only verified matching entries in the persistent
    synchronization state.

    Does not upload, modify or delete application files.
    Refuses to overwrite an existing synchronization state.
#>

[CmdletBinding()]
param ()

Set-StrictMode -Version Latest

$ErrorActionPreference = 'Stop'

Import-Module `
    -Name (Join-Path $PSScriptRoot 'SK-Deployment.psm1') `
    -Force

$Deployment = Initialize-SKDeployment

# Hold the workspace lock throughout remote verification and state creation.
Invoke-SKDeploymentTransaction -Operation {
    $StatePath = Resolve-SKDeploymentStatePath

    # Prevent accidental replacement of an existing baseline.
    if (Test-Path -LiteralPath $StatePath) {
        throw "Synchronization state already exists: $StatePath"
    }

    $Timer = [System.Diagnostics.Stopwatch]::StartNew()

    $State = New-SKDeploymentState

    $Verified = 0
    $Missing = 0
    $Different = 0
    $Failed = 0

    Write-Host "=== Generate local application inventory ==="

    $Inventory = Get-SKDeploymentInventory

    if (-not $Inventory.Success) {

        $Inventory.Errors | Format-Table

        throw "Application inventory contains errors."
    }

    $Total = $Inventory.Entries.Count

    Write-Host "Files:       $($Inventory.FileCount)"
    Write-Host "Directories: $($Inventory.DirectoryCount)"
    Write-Host "Excluded:    $($Inventory.ExcludedCount)"
    Write-Host "Total:       $Total"

    Write-Host "`n=== Verify remote application contents ==="

    $Index = 0

    foreach ($Entry in $Inventory.Entries) {

        $Index++

        $RelativePath = $Entry.RelativePath

        Write-Host "[$Index/$Total] $RelativePath" -NoNewline

        try {

            # Validate the remote filesystem object.
            $Remote = Test-SKDeploymentRemoteFilesystem `
                -RelativePath $RelativePath

            if (-not $Remote.Exists) {

                Write-Host " | MISSING" -ForegroundColor Yellow

                $Missing++

                continue
            }

            # Verify matching filesystem object types.
            if ($Remote.ObjectType -cne $Entry.ObjectType) {

                Write-Host " | TYPE MISMATCH" -ForegroundColor Yellow

                $Different++

                continue
            }

            # Record verified directories.
            if ($Entry.ObjectType -ceq 'DIRECTORY') {

                $State.Entries[$RelativePath] = @{
                    ObjectType = 'DIRECTORY'
                }

                Write-Host " | VERIFIED" -ForegroundColor Green

                $Verified++

                continue
            }

            # Calculate the remote file checksum.
            $RemotePath = ConvertTo-SKShellArgument `
                -Value $Remote.RemotePath

            $Result = Invoke-SKDeploymentSSH `
                -Command "sha256sum -- $RemotePath"

            if (-not $Result.Success) {
                throw "Remote checksum calculation failed."
            }

            $RemoteHash = (
                $Result.Output[0] -split '\s+'
            )[0]

            if ($RemoteHash -cnotmatch '^[a-f0-9]{64}\z') {
                throw "Invalid remote SHA-256 checksum."
            }

            # Compare local and remote file contents.
            if ($RemoteHash -cne $Entry.SHA256) {

                Write-Host " | CONTENT MISMATCH" `
                    -ForegroundColor Yellow

                $Different++

                continue
            }

            # Record verified file metadata.
            $State.Entries[$RelativePath] = @{
                ObjectType = 'FILE'
                Size       = $Entry.Size
                SHA256     = $Entry.SHA256
            }

            Write-Host " | VERIFIED" -ForegroundColor Green

            $Verified++
        }
        catch {

            Write-Host " | FAILED" -ForegroundColor Red

            Write-Host "    $($_.Exception.Message)"

            $Failed++
        }
    }

    Write-Host "`n=== Baseline verification summary ==="

    Write-Host "Verified:  $Verified"
    Write-Host "Missing:   $Missing"
    Write-Host "Different: $Different"
    Write-Host "Failed:    $Failed"
    Write-Host "Total:     $Total"

    # Do not establish a baseline after verification errors.
    if ($Failed -gt 0) {
        throw "Baseline verification failed. State was not saved."
    }

    # Save only successfully verified synchronization entries.
    $State.UpdatedUtc = [DateTime]::UtcNow.ToString('o')

    # Recheck that production state does not already exist.
    if (Test-Path -LiteralPath $StatePath) {
        throw "Synchronization state unexpectedly exists."
    }

    Write-Host "`n=== Save production synchronization state ==="

    $Result = Save-SKDeploymentState -State $State

    $Result | Format-List

    # Independently reload the saved synchronization state.
    $SavedState = Get-SKDeploymentState

    if ($SavedState.Entries.Count -ne $Verified) {
        throw "Saved synchronization entry count mismatch."
    }

    $Timer.Stop()

    Write-Host "`n=== Baseline initialization result ==="

    Write-Host "State entries: $($SavedState.Entries.Count)"
    Write-Host "Duration:      $($Timer.ElapsedMilliseconds) ms"

    Write-Host "Baseline initialization: PASSED" `
        -ForegroundColor Green
}
