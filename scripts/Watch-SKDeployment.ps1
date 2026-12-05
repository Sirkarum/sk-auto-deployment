#Requires -Version 7.5

<#
.SYNOPSIS
    Monitors local application filesystem changes.

.DESCRIPTION
    Detects, validates and consolidates filesystem
    events using a configurable debounce interval.

    Automatic remote deployment remains disabled.
#>

[CmdletBinding()]
param (
    [switch]$EnableDeployment
)

Set-StrictMode -Version Latest

$ErrorActionPreference = 'Stop'

# Import the deployment module.
Import-Module `
    -Name (Join-Path $PSScriptRoot 'SK-Deployment.psm1') `
    -Force `
    -ErrorAction Stop

# Initialize deployment configuration.
# Retrieve the installed deployment package version.
$PackageVersion = Get-SKDeploymentVersion

Write-Host "SK Auto Deployment"
Write-Host "Version: $PackageVersion"
Write-Host ""
$Deployment = Initialize-SKDeployment

# Generate a workspace-specific mutex identifier.
$WorkspaceIdentity = (
    [System.IO.Path]::GetFullPath(
        $Deployment.WorkspaceRoot
    ).TrimEnd('\', '/').ToUpperInvariant()
)

$IdentityBytes = [System.Text.Encoding]::UTF8.GetBytes(
    $WorkspaceIdentity
)

$WorkspaceHash = [System.Convert]::ToHexString(
    [System.Security.Cryptography.SHA256]::HashData(
        $IdentityBytes
    )
)

$MutexName = "Local\SKDeployment-$WorkspaceHash"

# Prevent multiple watcher instances in this workspace.
$WatcherMutex = [System.Threading.Mutex]::new(
    $false,
    $MutexName
)

$MutexAcquired = $false

try {

    try {

        $MutexAcquired = $WatcherMutex.WaitOne(0)

    }
    catch [System.Threading.AbandonedMutexException] {

        # Recover ownership following unexpected termination.
        $MutexAcquired = $true

    }

    if (-not $MutexAcquired) {
        throw "Another deployment watcher is already running for this workspace."
    }

    Write-SKDeploymentLog `
        -Message "Exclusive watcher lock acquired."
    
    # Record the running package version in the deployment log.
    Write-SKDeploymentLog `
        -Message "SK Auto Deployment version: $PackageVersion"

# Load persistent synchronization state when deployment is enabled.
$State = $null

if ($EnableDeployment) {

    $State = Get-SKDeploymentState

    Write-SKDeploymentLog `
        -Message "Synchronization state loaded: $($State.Entries.Count) entries."
}

$DebounceMilliseconds = [int]$Deployment.Config.watcher.debounceMilliseconds

if ($DebounceMilliseconds -lt 100 -or $DebounceMilliseconds -gt 60000) {
    throw "Invalid filesystem debounce interval."
}

$Watcher = $null
$Subscriptions = @()

# Maintain one pending event per relative path.
$PendingEvents = @{}

# Configure periodic synchronization reconciliation.
$ReconciliationIntervalSeconds = [int](
    $Deployment.Config.watcher.reconciliationIntervalSeconds
)

if ($ReconciliationIntervalSeconds -lt 1) {
    throw "Invalid reconciliation interval."
}

$ReconciliationTimer = [System.Diagnostics.Stopwatch]::new()

# Require an initial reconciliation when deployment starts.
$ReconciliationRequired = $true

# Generate unique event subscription identifiers.
$EventPrefix = "SKDeployment.$([guid]::NewGuid().ToString('N'))"

try {

    # Initialize the filesystem watcher.
    $Watcher = [System.IO.FileSystemWatcher]::new()

    $Watcher.Path = $Deployment.LocalApplication
    $Watcher.Filter = '*'

    $Watcher.IncludeSubdirectories = (
        $Deployment.Config.watcher.includeSubdirectories
    )

    $Watcher.NotifyFilter = (
        [System.IO.NotifyFilters]::FileName -bor
        [System.IO.NotifyFilters]::DirectoryName -bor
        [System.IO.NotifyFilters]::LastWrite -bor
        [System.IO.NotifyFilters]::Size
    )

    $Watcher.InternalBufferSize = 32768

    # Register filesystem event subscriptions.
    foreach ($EventName in @(
        'Created'
        'Changed'
        'Renamed'
        'Deleted'
        'Error'
    )) {

        $SourceIdentifier = "$EventPrefix.$EventName"

        Register-ObjectEvent `
            -InputObject $Watcher `
            -EventName $EventName `
            -SourceIdentifier $SourceIdentifier | Out-Null

        $Subscriptions += $SourceIdentifier
    }

    $Watcher.EnableRaisingEvents = $true

    Write-SKDeploymentLog `
        -Message "Filesystem watcher started."

    Write-Host ""
    Write-Host "Application directory:"
    Write-Host $Deployment.LocalApplication
    Write-Host ""
    Write-Host "Debounce interval: $DebounceMilliseconds ms"
    if ($EnableDeployment) {

        Write-Host "Reconciliation interval: $ReconciliationIntervalSeconds seconds"

    }    
    if ($EnableDeployment) {

        Write-Host "Automatic deployment: ENABLED" `
            -ForegroundColor Green

    }
    else {

        Write-Host "Automatic deployment: DISABLED"

    }    
    Write-Host ""
    Write-Host "Press Ctrl+C to stop monitoring."
    Write-Host ""

    while ($true) {

        # Collect pending filesystem events.
        $Events = @(
            Get-Event |
                Where-Object {
                    $_.SourceIdentifier -in $Subscriptions
                }
        )

        foreach ($Event in $Events) {

            try {

                $EventArguments = $Event.SourceEventArgs

                # Detect filesystem monitoring failures.
                if ($Event.SourceIdentifier -eq "$EventPrefix.Error") {

                    Write-SKDeploymentLog `
                        -Message "Filesystem watcher error: $($EventArguments.GetException().Message)" `
                        -Level ERROR

                    continue
                }

                # Resolve the relative application path.
                $RelativePath = [System.IO.Path]::GetRelativePath(
                    $Deployment.LocalApplication,
                    $EventArguments.FullPath
                ).Replace('\', '/')

                $ChangeType = $EventArguments.ChangeType.ToString()

                # Cancel pending events for renamed source paths.
                if ($ChangeType -eq 'Renamed') {

                    $OldRelativePath = [System.IO.Path]::GetRelativePath(
                        $Deployment.LocalApplication,
                        $EventArguments.OldFullPath
                    ).Replace('\', '/')

                    $PendingEvents.Remove($OldRelativePath)

                    if (-not (Test-SKDeploymentExcluded -RelativePath $OldRelativePath)) {

                        Write-SKDeploymentLog `
                            -Message "Previous rename path retained remotely: $OldRelativePath"
                    }
                }

                # Ignore excluded paths.
                if (Test-SKDeploymentExcluded -RelativePath $RelativePath) {
                    continue
                }

                # Never propagate local deletions.
                if ($ChangeType -eq 'Deleted') {

                    $PendingEvents.Remove($RelativePath)

                    Write-SKDeploymentLog `
                        -Message "Local deletion ignored: $RelativePath"

                    continue
                }

                # Validate the local filesystem path.
                $LocalPath = Resolve-SKDeploymentLocalPath `
                    -RelativePath $RelativePath

                if (-not (Test-Path -LiteralPath $LocalPath)) {
                    continue
                }

                $Item = Get-Item `
                    -LiteralPath $LocalPath `
                    -Force

                # Ignore directory timestamp changes.
                if (
                    $Item.PSIsContainer -and
                    $ChangeType -eq 'Changed'
                ) {
                    continue
                }

                # Update an existing pending event.
                if ($PendingEvents.ContainsKey($RelativePath)) {

                    $PendingEvents[$RelativePath].LastEventUtc = (
                        [DateTime]::UtcNow
                    )

                    $PendingEvents[$RelativePath].EventCount++

                }
                else {

                    # Register a new pending event.
                    $PendingEvents[$RelativePath] = @{
                        RelativePath = $RelativePath
                        LastEventUtc = [DateTime]::UtcNow
                        EventCount   = 1
                    }

                }
            }
            catch {

                Write-SKDeploymentLog `
                    -Message "Filesystem event processing failed: $($_.Exception.Message)" `
                    -Level ERROR
            }
            finally {

                Remove-Event `
                    -EventIdentifier $Event.EventIdentifier `
                    -ErrorAction SilentlyContinue
            }
        }

        # Identify events that have completed their quiet period.
        $CurrentTime = [DateTime]::UtcNow

        $ReadyPaths = @(
            foreach ($Path in $PendingEvents.Keys) {

                $Elapsed = (
                    $CurrentTime -
                    $PendingEvents[$Path].LastEventUtc
                ).TotalMilliseconds

                if ($Elapsed -ge $DebounceMilliseconds) {
                    $Path
                }
            }
        )

        foreach ($Path in $ReadyPaths) {

            $Pending = $PendingEvents[$Path]

            try {

                # Revalidate the path after debouncing.
                $LocalPath = Resolve-SKDeploymentLocalPath `
                    -RelativePath $Path

                if (-not (Test-Path -LiteralPath $LocalPath)) {
                    continue
                }

                $Item = Get-Item `
                    -LiteralPath $LocalPath `
                    -Force

                if ($Item.PSIsContainer) {
                    $ObjectType = 'DIRECTORY'
                }
                else {
                    $ObjectType = 'FILE'
                }

                # Report the consolidated deployment candidate.
                Write-SKDeploymentLog `
                    -Message "READY | $ObjectType | $Path | Events: $($Pending.EventCount)" `
                    -Level SUCCESS
                
                # Execute automatic deployment when explicitly enabled.
                if ($EnableDeployment) {

                    try {

                        Write-SKDeploymentLog `
                            -Message "Automatic deployment queued: $Path"

                        # Execute the validated deployment mechanism.
                        $DeploymentResult = Invoke-SKDeploymentWithRetry `
                            -RelativePath $Path

                        # Report the deployment outcome.
                        if ($DeploymentResult.Status -ceq 'DEPLOYED') {
                            # Persist the verified deployment metadata.
                            $StateResult = Update-SKDeploymentState `
                                -State $State `
                                -DeploymentResult $DeploymentResult

                            Write-SKDeploymentLog `
                                -Message "STATE-UPDATED | $Path | Entries: $($StateResult.EntryCount) | Duration: $($StateResult.DurationMilliseconds) ms" `
                                -Level SUCCESS

                            Write-SKDeploymentLog `
                                -Message "AUTO-DEPLOYED | $ObjectType | $Path | Attempts: $($DeploymentResult.Attempts) | Duration: $($DeploymentResult.TotalDurationMilliseconds) ms" `
                                -Level SUCCESS

                        }
                        elseif ($DeploymentResult.Status -ceq 'SKIPPED') {

                            Write-SKDeploymentLog `
                                -Message "AUTO-SKIPPED | $Path | Reason: $($DeploymentResult.Reason)"

                        }
                        else {

                            throw "Unexpected deployment result."
                        }
                    }
                    catch {

                        Write-SKDeploymentLog `
                            -Message "AUTO-FAILED | $Path | $($_.Exception.Message)" `
                            -Level ERROR

                    }
                }
            }
            catch {

                Write-SKDeploymentLog `
                    -Message "Pending event validation failed: $($_.Exception.Message)" `
                    -Level ERROR
            }
            finally {

                $PendingEvents.Remove($Path)
            }
        }

        # Reconcile outstanding synchronization changes.
        if (
            $EnableDeployment -and
            $PendingEvents.Count -eq 0 -and
            (
                $ReconciliationRequired -or
                $ReconciliationTimer.Elapsed.TotalSeconds -ge
                    $ReconciliationIntervalSeconds
            )
        ) {

            try {

                Write-SKDeploymentLog `
                    -Message "Synchronization reconciliation started."

                # Reload the last successfully persisted state.
                $State = Get-SKDeploymentState

                $ReconciliationResult = Invoke-SKDeploymentReconciliation `
                    -State $State

                $LogLevel = 'SUCCESS'

                if (-not $ReconciliationResult.Success) {
                    $LogLevel = 'WARNING'
                }

                Write-SKDeploymentLog `
                    -Message "RECONCILIATION | Candidates: $($ReconciliationResult.CandidateCount) | Deployed: $($ReconciliationResult.DeployedCount) | Failed: $($ReconciliationResult.FailedCount) | Duration: $($ReconciliationResult.DurationMilliseconds) ms" `
                    -Level $LogLevel

            }
            catch {

                Write-SKDeploymentLog `
                    -Message "Reconciliation execution failed: $($_.Exception.Message)" `
                    -Level ERROR

            }
            finally {

                # Schedule the next periodic reconciliation.
                $ReconciliationRequired = $false

                $ReconciliationTimer.Restart()

            }
        }

        # Avoid excessive CPU consumption while monitoring.
        Start-Sleep -Milliseconds 100
    }
}
finally {

    if ($null -ne $Watcher) {
        $Watcher.EnableRaisingEvents = $false
    }

    foreach ($SourceIdentifier in $Subscriptions) {

        Unregister-Event `
            -SourceIdentifier $SourceIdentifier `
            -ErrorAction SilentlyContinue

        Remove-Event `
            -SourceIdentifier $SourceIdentifier `
            -ErrorAction SilentlyContinue
    }

    if ($null -ne $Watcher) {
        $Watcher.Dispose()
    }

    Write-SKDeploymentLog `
        -Message "Filesystem watcher stopped."
}

# Close the outer mutex protection try block.
}
finally {

    # Release exclusive watcher ownership.
    try {

        if ($MutexAcquired) {

            $WatcherMutex.ReleaseMutex()

            Write-SKDeploymentLog `
                -Message "Exclusive watcher lock released."
        }

    }
    finally {

        $WatcherMutex.Dispose()

    }
}