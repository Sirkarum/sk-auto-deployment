#Requires -Version 7.0

<#
.SYNOPSIS
    Verifies synchronization state validation.
#>

Set-StrictMode -Version Latest

$ErrorActionPreference = 'Stop'

Import-Module `
    -Name (Join-Path $PSScriptRoot '..\SK-Deployment.psm1') `
    -Force

$Deployment = Initialize-SKDeployment

$Passed = 0
$Failed = 0

# Define sample file metadata.
$ValidHash = 'a8e1ec2f4b1aa13d9cb01d9eb86d31bddede7140c66526457b67288ca82fbf3c'

$Tests = @(

    @{
        Name = 'Valid empty state'
        Allowed = $true
        Modify = {}
    }

    @{
        Name = 'Valid file entry'
        Allowed = $true
        Modify = {
            $State.Entries['public/index.php'] = @{
                ObjectType = 'FILE'
                Size = 249
                SHA256 = $ValidHash
            }

            $State.UpdatedUtc = [DateTime]::UtcNow.ToString('o')
        }
    }

    @{
        Name = 'Valid directory entry'
        Allowed = $true
        Modify = {
            $State.Entries['public/assets/css'] = @{
                ObjectType = 'DIRECTORY'
            }

            $State.UpdatedUtc = [DateTime]::UtcNow.ToString('o')
        }
    }

    @{
        Name = 'Unsupported schema'
        Allowed = $false
        Modify = {
            $State.SchemaVersion = 99
        }
    }

    @{
        Name = 'Incorrect project'
        Allowed = $false
        Modify = {
            $State.ProjectName = 'Different project'
        }
    }

    @{
        Name = 'Incorrect remote host'
        Allowed = $false
        Modify = {
            $State.RemoteHost = 'different-host'
        }
    }

    @{
        Name = 'Incorrect remote application'
        Allowed = $false
        Modify = {
            $State.RemoteApplication = '/different/application'
        }
    }

    @{
        Name = 'Missing required property'
        Allowed = $false
        Modify = {
            $State.PSObject.Properties.Remove('SchemaVersion')
        }
    }

    @{
        Name = 'Invalid creation timestamp'
        Allowed = $false
        Modify = {
            $State.CreatedUtc = 'invalid-timestamp'
        }
    }

    @{
        Name = 'Invalid update timestamp'
        Allowed = $false
        Modify = {
            $State.UpdatedUtc = 'invalid-timestamp'
        }
    }

    @{
        Name = 'Update predates creation'
        Allowed = $false
        Modify = {
            $State.UpdatedUtc = '2000-01-01T00:00:00.0000000Z'
        }
    }

    @{
        Name = 'Invalid entries collection'
        Allowed = $false
        Modify = {
            $State.Entries = 'invalid'
        }
    }

    @{
        Name = 'Excluded file entry'
        Allowed = $false
        Modify = {
            $State.Entries['logs/test.log'] = @{
                ObjectType = 'FILE'
                Size = 249
                SHA256 = $ValidHash
            }

            $State.UpdatedUtc = [DateTime]::UtcNow.ToString('o')
        }
    }

    @{
        Name = 'Directory traversal entry'
        Allowed = $false
        Modify = {
            $State.Entries['../outside.php'] = @{
                ObjectType = 'FILE'
                Size = 249
                SHA256 = $ValidHash
            }

            $State.UpdatedUtc = [DateTime]::UtcNow.ToString('o')
        }
    }

    @{
        Name = 'Invalid SHA-256 checksum'
        Allowed = $false
        Modify = {
            $State.Entries['public/index.php'] = @{
                ObjectType = 'FILE'
                Size = 249
                SHA256 = 'invalid-hash'
            }

            $State.UpdatedUtc = [DateTime]::UtcNow.ToString('o')
        }
    }

    @{
        Name = 'Invalid file size'
        Allowed = $false
        Modify = {
            $State.Entries['public/index.php'] = @{
                ObjectType = 'FILE'
                Size = -1
                SHA256 = $ValidHash
            }

            $State.UpdatedUtc = [DateTime]::UtcNow.ToString('o')
        }
    }

    @{
        Name = 'Unsupported object type'
        Allowed = $false
        Modify = {
            $State.Entries['public/index.php'] = @{
                ObjectType = 'SYMLINK'
            }

            $State.UpdatedUtc = [DateTime]::UtcNow.ToString('o')
        }
    }

    @{
        Name = 'Conflicting path capitalization'
        Allowed = $false
        Modify = {
            $State.Entries['public/index.php'] = @{
                ObjectType = 'FILE'
                Size = 249
                SHA256 = $ValidHash
            }

            $State.Entries['public/INDEX.php'] = @{
                ObjectType = 'FILE'
                Size = 249
                SHA256 = $ValidHash
            }

            $State.UpdatedUtc = [DateTime]::UtcNow.ToString('o')
        }
    }

    @{
        Name = 'Populated state without update timestamp'
        Allowed = $false
        Modify = {
            $State.Entries['public/assets/css'] = @{
                ObjectType = 'DIRECTORY'
            }
        }
    }
)

Write-Host "=== Synchronization state validation tests ==="

foreach ($Test in $Tests) {

    # Generate an independent state for each test.
    $State = New-SKDeploymentState

    & $Test.Modify

    $Allowed = $false
    $Details = ''

    try {

        $Allowed = Test-SKDeploymentState -State $State
        $Details = 'State accepted.'
    }
    catch {

        $Details = $_.Exception.Message
    }

    if ($Allowed -eq $Test.Allowed) {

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
}

Write-Host "`n=== State file verification ==="

Write-Host "State file exists: $(Test-Path -LiteralPath (Resolve-SKDeploymentStatePath))"

Write-Host "`n=== State validation test summary ==="

Write-Host "Passed: $Passed"
Write-Host "Failed: $Failed"
Write-Host "Total:  $($Passed + $Failed)"