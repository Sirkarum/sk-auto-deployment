#Requires -Version 7.5

Set-StrictMode -Version Latest

function New-SKDeploymentTestWorkspace {
    <#
    .SYNOPSIS
        Creates an isolated local integration test workspace.
    .DESCRIPTION
        Copies verified production runtime files into a unique test run.
        Does not initialize deployment, configure SSH or contact a remote host.
        Incomplete workspaces are retained for inspection.
    .OUTPUTS
        PSCustomObject containing the run identifier and workspace paths.
    #>
    [CmdletBinding()]
    param ()

    $ErrorActionPreference = 'Stop'

    # Resolve the package root relative to this testing module.
    $PackageRoot = [System.IO.Path]::GetFullPath(
        (Join-Path $PSScriptRoot '../../..')
    )

    # Reject reparse points in the existing package ancestry.
    $Current = [System.IO.DirectoryInfo]::new($PackageRoot)
    while ($null -ne $Current) {
        if (-not $Current.Exists -or
            ($Current.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe package directory: $($Current.FullName)"
        }
        $Current = $Current.Parent
    }

    # Verify the fixed runtime source files before creating a workspace.
    $RuntimeFiles = @(
        'SK-Deployment.psm1'
        'SK-Deployment.version'
        'Watch-SKDeployment.ps1'
        'Initialize-SKDeploymentBaseline.ps1'
        'Initialize-SKDeploymentWorkspace.ps1'
        'deployment.config.example.json'
    )

    $SourceDirectory = Join-Path $PackageRoot 'scripts'
    $SourceItem = Get-Item -LiteralPath $SourceDirectory -Force
    if (-not $SourceItem.PSIsContainer -or
        ($SourceItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw 'Unsafe production scripts directory.'
    }

    foreach ($Name in $RuntimeFiles) {
        $Item = Get-Item -LiteralPath (Join-Path $SourceDirectory $Name) -Force
        if ($Item.PSIsContainer -or
            ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe runtime source file: $Name"
        }
    }

    # Create each fixed parent directory separately and validate it.
    $Parent = $PackageRoot
    foreach ($Name in @('tmp', 'integration-tests', 'runs')) {
        $Path = Join-Path $Parent $Name
        if (-not (Test-Path -LiteralPath $Path)) {
            New-Item -Path $Path -ItemType Directory -ErrorAction Stop | Out-Null
        }
        $Item = Get-Item -LiteralPath $Path -Force
        if (-not $Item.PSIsContainer -or
            ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe integration test directory: $Path"
        }
        $Parent = $Path
    }

    $RunId = [guid]::NewGuid().ToString('N')
    $WorkspaceRoot = Join-Path $Parent $RunId

    # Create a new run directory without reusing an existing directory.
    New-Item -Path $WorkspaceRoot -ItemType Directory -ErrorAction Stop | Out-Null

    try {
        # Create the fixed directory hierarchy in parent-first order.
        foreach ($RelativePath in @(
            'scripts', 'webapp', 'tmp', 'tmp/sync-state',
            'tmp/sync-state/staging', 'tmp/sync-logs'
        )) {
            New-Item -Path (Join-Path $WorkspaceRoot $RelativePath) `
                -ItemType Directory -ErrorAction Stop | Out-Null
        }

        $ScriptsDirectory = Join-Path $WorkspaceRoot 'scripts'

        # Copy each runtime file while protecting its source contents.
        foreach ($Name in $RuntimeFiles) {
            $SourcePath = Join-Path $SourceDirectory $Name
            $DestinationPath = Join-Path $ScriptsDirectory $Name
            $SourceStream = [System.IO.File]::Open(
                $SourcePath, [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read
            )
            try {
                $SourceHash = (Get-FileHash -InputStream $SourceStream -Algorithm SHA256).Hash
                $SourceStream.Position = 0
                $DestinationStream = [System.IO.File]::Open(
                    $DestinationPath, [System.IO.FileMode]::CreateNew,
                    [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None
                )
                try {
                    $SourceStream.CopyTo($DestinationStream)
                    $DestinationStream.Flush($true)
                    $DestinationStream.Position = 0
                    $DestinationHash = (Get-FileHash -InputStream $DestinationStream -Algorithm SHA256).Hash
                    if ($SourceHash -cne $DestinationHash -or
                        $SourceStream.Length -ne $DestinationStream.Length) {
                        throw "Runtime copy verification failed: $Name"
                    }
                }
                finally {
                    $DestinationStream.Dispose()
                }
            }
            finally {
                $SourceStream.Dispose()
            }
        }

        return [PSCustomObject]@{
            RunId = $RunId
            WorkspaceRoot = $WorkspaceRoot
            ScriptsDirectory = $ScriptsDirectory
            ModulePath = Join-Path $ScriptsDirectory 'SK-Deployment.psm1'
            ConfigPath = Join-Path $ScriptsDirectory 'deployment.config.json'
            LocalApplication = Join-Path $WorkspaceRoot 'webapp'
            LocalStaging = Join-Path $WorkspaceRoot 'tmp/sync-state/staging'
            LocalState = Join-Path $WorkspaceRoot 'tmp/sync-state/deployment-state.json'
            LocalLogs = Join-Path $WorkspaceRoot 'tmp/sync-logs'
            RuntimeFileCount = $RuntimeFiles.Count
            Success = $true
        }
    }
    catch {
        # Retain incomplete runs; cleanup will be implemented separately.
        throw "Test workspace creation failed; retained run: $WorkspaceRoot. $($_.Exception.Message)"
    }
}


function Invoke-SKDeploymentTestSSH {
    <#
    .SYNOPSIS
        Executes a test-side SSH command with a bounded process wait.
    .DESCRIPTION
        Uses the private integration configuration and native Windows OpenSSH.
        This internal helper is not exported as a public module command.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Command
    )

    $ErrorActionPreference = 'Stop'
    $ConfigPath = Join-Path $PSScriptRoot 'integration.config.json'
    $Config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json -ErrorAction Stop

    if ($Config.schemaVersion -ne 1 -or
        $Config.remote.enabled -isnot [bool] -or
        -not $Config.remote.enabled) {
        throw 'Remote integration testing is not explicitly enabled.'
    }
    if ($Config.remote.directoryName -cne 'sk-deployment-tests') {
        throw 'Unexpected remote test directory name.'
    }

    $HostAlias = [string]$Config.remote.host
    if ($HostAlias -cnotmatch '^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$') {
        throw 'Invalid SSH test host alias.'
    }

    $Timeout = $Config.remote.commandTimeoutSeconds
    if (($Timeout -isnot [int] -and $Timeout -isnot [long]) -or
        $Timeout -lt 1 -or $Timeout -gt 3600) {
        throw 'Invalid remote command timeout.'
    }

    $Executable = Join-Path $env:SystemRoot 'System32/OpenSSH/ssh.exe'
    if (-not (Test-Path -LiteralPath $Executable -PathType Leaf)) {
        throw 'Native Windows OpenSSH is unavailable.'
    }

    $Info = [System.Diagnostics.ProcessStartInfo]::new()
    $Info.FileName = $Executable
    $Info.UseShellExecute = $false
    $Info.RedirectStandardOutput = $true
    $Info.RedirectStandardError = $true
    $Info.RedirectStandardInput = $true
    $Info.CreateNoWindow = $true

    foreach ($Argument in @(
        '-T', '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes',
        '-o', 'ConnectTimeout=10', '-o', 'ServerAliveInterval=5',
        '-o', 'ServerAliveCountMax=3', '--', $HostAlias,
        $Command.Replace("`r`n", "`n")
    )) {
        $Info.ArgumentList.Add($Argument)
    }

    $Process = [System.Diagnostics.Process]::new()
    $Process.StartInfo = $Info
    $Started = $false
    $Timer = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $Started = $Process.Start()
        if (-not $Started) { throw 'Could not start SSH.' }
        $Process.StandardInput.Close()
        $OutputTask = $Process.StandardOutput.ReadToEndAsync()
        $ErrorTask = $Process.StandardError.ReadToEndAsync()
        $Budget = [int]$Timeout * 1000
        $Remaining = [Math]::Max(0, $Budget - [int]$Timer.ElapsedMilliseconds)
        if (-not $Process.WaitForExit($Remaining)) {
            throw "Remote test command timed out after $Timeout seconds. Remote outcome may be unknown."
        }
        $Remaining = [Math]::Max(0, $Budget - [int]$Timer.ElapsedMilliseconds)
        if (-not [System.Threading.Tasks.Task]::WaitAll(
            [System.Threading.Tasks.Task[]]@($OutputTask, $ErrorTask), $Remaining
        )) {
            throw 'Timed out while collecting SSH output.'
        }
        $Output = $OutputTask.GetAwaiter().GetResult()
        $ErrorText = $ErrorTask.GetAwaiter().GetResult()
        if ($Process.ExitCode -ne 0) {
            throw "Remote test command failed (exit $($Process.ExitCode)): $($ErrorText.Trim()) $($Output.Trim())"
        }
        return $Output
    }
    finally {
        try {
            if ($Started -and -not $Process.HasExited) {
                try { $Process.Kill($true) }
                catch { Write-Warning "SSH termination failed: $($_.Exception.Message)" }
                $null = $Process.WaitForExit(2000)
            }
        }
        finally {
            $Process.Dispose()
            $Timer.Stop()
        }
    }
}

function New-SKDeploymentTestRemoteWorkspace {
    <#
    .SYNOPSIS
        Creates a remote workspace matching an existing local test run.
    .DESCRIPTION
        Requires a pre-provisioned private test root. Refuses existing run
        directories and retains partial runs for investigation on failure.
        Does not modify production paths or generate deployment configuration.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidatePattern('^[a-f0-9]{32}$')]
        [string]$RunId
    )

    $ErrorActionPreference = 'Stop'
    if ($RunId -cnotmatch '^[a-f0-9]{32}$') { throw 'Invalid test run identifier.' }
    $PackageRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
    $LocalRun = Join-Path $PackageRoot "tmp/integration-tests/runs/$RunId"
    $Current = [System.IO.DirectoryInfo]::new($LocalRun)
    while ($null -ne $Current) {
        if (-not $Current.Exists -or
            ($Current.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe or missing local test directory: $($Current.FullName)"
        }
        $Current = $Current.Parent
    }

    # Only the strictly validated hexadecimal run ID is interpolated.
    $RemoteScript = "run_id='$RunId'`n" + @'
set -eu
umask 077

# Require canonical, owned directories before creating anything.
verify_dir() {
    test -d "$1"
    test ! -L "$1"
    test "$(realpath -e -- "$1")" = "$1"
    test "$(stat -c %u -- "$1")" = "$(id -u)"
}

verify_private_dir() {
    verify_dir "$1"
    test "$(stat -c %a -- "$1")" = "700"
}

verify_dir "$HOME"
root="$HOME/sk-deployment-tests"
verify_private_dir "$root"
run="$root/$run_id"

# Never reuse, overwrite or remove an existing run.
test ! -e "$run"
test ! -L "$run"
mkdir -m 700 -- "$run"
verify_private_dir "$run"
mkdir -m 700 -- "$run/application"
mkdir -m 700 -- "$run/staging"
verify_private_dir "$run/application"
verify_private_dir "$run/staging"
test "$(stat -c %d -- "$run/application")" = "$(stat -c %d -- "$run/staging")"

printf 'REMOTE_TEST_WORKSPACE_VERIFIED\n%s\n' "$run"
'@

    $Output = Invoke-SKDeploymentTestSSH -Command $RemoteScript
    $Lines = @($Output.TrimEnd("`r", "`n") -split '\r?\n')
    if ($Lines.Count -ne 2 -or $Lines[0] -cne 'REMOTE_TEST_WORKSPACE_VERIFIED') {
        throw 'Unexpected remote test workspace response. Inspect the run before retrying.'
    }
    $RemoteRoot = $Lines[1]
    if ($RemoteRoot -cnotmatch '^(/[a-zA-Z0-9._-]+)+$' -or
        $RemoteRoot -match '(^|/)\.\.?(/|$)' -or
        -not $RemoteRoot.EndsWith("/sk-deployment-tests/$RunId", [System.StringComparison]::Ordinal)) {
        throw 'Unexpected remote workspace path.'
    }

    return [PSCustomObject]@{
        RunId = $RunId
        RemoteWorkspaceRoot = $RemoteRoot
        RemoteApplication = "$RemoteRoot/application"
        RemoteStaging = "$RemoteRoot/staging"
        Success = $true
    }
}

function Resolve-SKDeploymentTestBarrierDirectory {
    # Resolve only fixed paths beneath an existing test run.
    param (
        [Parameter(Mandatory)][string]$RunId,
        [Parameter(Mandatory)][string]$BarrierId,
        [switch]$Create
    )
    $ErrorActionPreference = 'Stop'
    foreach ($Id in @($RunId, $BarrierId)) {
        if ($Id -cnotmatch '^[a-f0-9]{32}$') { throw 'Invalid test identifier.' }
    }
    $Root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
    $Current = [System.IO.DirectoryInfo]::new($Root)
    while ($null -ne $Current) {
        if (-not $Current.Exists -or ($Current.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe package ancestry: $($Current.FullName)"
        }
        $Current = $Current.Parent
    }
    $Path = $Root
    foreach ($Name in @('tmp', 'integration-tests', 'runs', $RunId, 'tmp')) {
        $Path = Join-Path $Path $Name
        $Item = Get-Item -LiteralPath $Path -Force
        if (-not $Item.PSIsContainer -or ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe test run directory: $Path"
        }
    }
    foreach ($Name in @('test-control', 'barriers', $BarrierId)) {
        $Path = Join-Path $Path $Name
        if ($Create -and ($Name -ceq $BarrierId -or -not (Test-Path -LiteralPath $Path))) {
            New-Item -Path $Path -ItemType Directory -ErrorAction Stop | Out-Null
        }
        $Item = Get-Item -LiteralPath $Path -Force
        if (-not $Item.PSIsContainer -or ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe barrier directory: $Path"
        }
    }
    return $Path
}

function Test-SKDeploymentTestSignal {
    # A signal is a regular, empty file. Never follow a reparse point.
    param ([string]$Path)
    $Item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $Item) { return $false }
    if ($Item.PSIsContainer -or ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -or $Item.Length -ne 0) {
        throw "Invalid barrier signal: $Path"
    }
    return $true
}

function New-SKDeploymentTestSignal {
    # Create the empty marker atomically; duplicate signals are errors.
    param ([string]$Path)
    $Stream = [System.IO.File]::Open($Path, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    try { $Stream.Flush($true) }
    finally { $Stream.Dispose() }
}

function Wait-SKDeploymentTestSignal {
    # Poll using a monotonic clock and revalidate containment each time.
    param ([string]$RunId, [string]$BarrierId, [string]$Name, [int]$TimeoutSeconds)
    $Timer = [System.Diagnostics.Stopwatch]::StartNew()
    while ($true) {
        $Directory = Resolve-SKDeploymentTestBarrierDirectory -RunId $RunId -BarrierId $BarrierId
        if (Test-SKDeploymentTestSignal -Path (Join-Path $Directory $Name)) { return }
        if ($Timer.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
            throw "Barrier timeout: $BarrierId ($Name)."
        }
        Start-Sleep -Milliseconds 50
    }
}

function Get-SKDeploymentTestBarrierTimeout {
    # Use the private configuration when present, otherwise the public template.
    $Path = Join-Path $PSScriptRoot 'integration.config.json'
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        $Path = Join-Path $PSScriptRoot 'integration.config.example.json'
    }
    $Config = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $Timeout = $Config.execution.barrierTimeoutSeconds
    if (($Timeout -isnot [int] -and $Timeout -isnot [long]) -or $Timeout -lt 1 -or $Timeout -gt 3600) {
        throw 'Invalid barrier timeout.'
    }
    return [int]$Timeout
}

function New-SKDeploymentTestBarrier {
    <#
    .SYNOPSIS
        Creates a single-use barrier for an existing isolated test run.
    #>
    [CmdletBinding()]
    param ([Parameter(Mandatory)][string]$RunId)
    $ErrorActionPreference = 'Stop'
    $BarrierId = [guid]::NewGuid().ToString('N')
    $Directory = Resolve-SKDeploymentTestBarrierDirectory -RunId $RunId -BarrierId $BarrierId -Create
    return [PSCustomObject]@{ RunId = $RunId; BarrierId = $BarrierId; Directory = $Directory; Success = $true }
}

function Enter-SKDeploymentTestBarrier {
    <#
    .SYNOPSIS
        Signals worker arrival and blocks until the controller releases it.
    .DESCRIPTION
        A timeout throws; the caller must abort the controlled operation.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][string]$RunId,
        [Parameter(Mandatory)][string]$BarrierId,
        [ValidateRange(1,3600)][int]$TimeoutSeconds = (Get-SKDeploymentTestBarrierTimeout)
    )
    $ErrorActionPreference = 'Stop'
    $Directory = Resolve-SKDeploymentTestBarrierDirectory -RunId $RunId -BarrierId $BarrierId
    if (Test-SKDeploymentTestSignal -Path (Join-Path $Directory 'released.signal')) { throw 'Barrier already released.' }
    New-SKDeploymentTestSignal -Path (Join-Path $Directory 'reached.signal')
    Wait-SKDeploymentTestSignal -RunId $RunId -BarrierId $BarrierId -Name 'released.signal' -TimeoutSeconds $TimeoutSeconds
}

function Wait-SKDeploymentTestBarrier {
    <#
    .SYNOPSIS
        Waits for the worker to reach the barrier.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][string]$RunId,
        [Parameter(Mandatory)][string]$BarrierId,
        [ValidateRange(1,3600)][int]$TimeoutSeconds = (Get-SKDeploymentTestBarrierTimeout)
    )
    $ErrorActionPreference = 'Stop'
    Wait-SKDeploymentTestSignal -RunId $RunId -BarrierId $BarrierId -Name 'reached.signal' -TimeoutSeconds $TimeoutSeconds
}

function Release-SKDeploymentTestBarrier {
    <#
    .SYNOPSIS
        Releases a worker after its arrival has been observed.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][string]$RunId,
        [Parameter(Mandatory)][string]$BarrierId
    )
    $ErrorActionPreference = 'Stop'
    $Directory = Resolve-SKDeploymentTestBarrierDirectory -RunId $RunId -BarrierId $BarrierId
    if (-not (Test-SKDeploymentTestSignal -Path (Join-Path $Directory 'reached.signal'))) { throw 'Worker has not reached the barrier.' }
    New-SKDeploymentTestSignal -Path (Join-Path $Directory 'released.signal')
}

function Assert-SKDeploymentTestTrue {
    <#
    .SYNOPSIS
        Asserts that a condition is explicitly Boolean true.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][AllowNull()][object]$Condition,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Message
    )

    if ($Condition -isnot [bool] -or -not $Condition) {
        throw "Assertion failed: $Message"
    }
}

function Assert-SKDeploymentTestEqual {
    <#
    .SYNOPSIS
        Compares scalar values without implicit type conversion.
    .DESCRIPTION
        Strings are compared using ordinal, case-sensitive equality.
        Other scalar values must have the same runtime type and value.
        Null is equal only to null. Collections are not supported.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][AllowNull()][AllowEmptyString()][object]$Expected,
        [Parameter(Mandatory)][AllowNull()][AllowEmptyString()][object]$Actual,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Message
    )

    foreach ($Value in @($Expected, $Actual)) {
        if ($null -ne $Value -and $Value -isnot [string] -and
            $Value -isnot [ValueType]) {
            throw "Assertion requires scalar values: $Message"
        }
    }

    $Equal = $false
    if ($null -eq $Expected -or $null -eq $Actual) {
        $Equal = ($null -eq $Expected -and $null -eq $Actual)
    }
    elseif ($Expected.GetType() -eq $Actual.GetType()) {
        if ($Expected -is [string]) {
            $Equal = [string]::Equals($Expected, $Actual, [StringComparison]::Ordinal)
        }
        else {
            $Equal = $Expected.Equals($Actual)
        }
    }

    if (-not $Equal) {
        $ExpectedType = if ($null -eq $Expected) { 'null' } else { $Expected.GetType().FullName }
        $ActualType = if ($null -eq $Actual) { 'null' } else { $Actual.GetType().FullName }
        throw "Assertion failed: $Message | Expected: [$ExpectedType] '$Expected' | Actual: [$ActualType] '$Actual'"
    }
}

function Assert-SKDeploymentTestThrows {
    <#
    .SYNOPSIS
        Requires an operation to throw an exception matching a regex.
    .DESCRIPTION
        Discards successful pipeline output. Non-terminating PowerShell
        errors are promoted to terminating errors unless explicitly overridden.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][scriptblock]$Operation,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$ExpectedPattern,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Message
    )

    $ErrorActionPreference = 'Stop'
    # Validate the pattern before running the operation.
    $Pattern = [regex]::new($ExpectedPattern, [System.Text.RegularExpressions.RegexOptions]::CultureInvariant, [TimeSpan]::FromSeconds(2))
    $Failure = $null

    try {
        $null = & $Operation
    }
    catch {
        $Failure = $_
    }

    if ($null -eq $Failure) {
        throw "Assertion failed: $Message | Expected an exception, but the operation completed."
    }

    if (-not $Pattern.IsMatch($Failure.Exception.Message)) {
        throw "Assertion failed: $Message | Expected exception pattern: '$ExpectedPattern' | Actual: $($Failure.Exception.Message)"
    }
}

function Assert-SKDeploymentTestFileHash {
    <#
    .SYNOPSIS
        Independently hashes a local file and compares its SHA-256 checksum.
    .DESCRIPTION
        Opens a read-only stream that denies concurrent writes and deletion.
        This assertion does not modify the file.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Path,
        [Parameter(Mandatory)][ValidatePattern('^[a-fA-F0-9]{64}$')][string]$ExpectedHash,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Message
    )

    $ErrorActionPreference = 'Stop'
    $Item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($Item.PSIsContainer -or ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw "Assertion failed: $Message | Expected a regular file: $Path"
    }

    $Stream = [System.IO.File]::Open(
        $Item.FullName,
        [System.IO.FileMode]::Open,
        [System.IO.FileAccess]::Read,
        [System.IO.FileShare]::Read
    )

    try {
        $ActualHash = (Get-FileHash -InputStream $Stream -Algorithm SHA256 -ErrorAction Stop).Hash
    }
    finally {
        $Stream.Dispose()
    }

    Assert-SKDeploymentTestEqual `
        -Expected $ExpectedHash.ToLowerInvariant() `
        -Actual $ActualHash.ToLowerInvariant() `
        -Message $Message
}

function New-SKDeploymentTestReport {
    <#
    .SYNOPSIS
        Initializes a single-controller integration test report.
    .DESCRIPTION
        Uses a run-specific package version and a unique report identifier.
        Reports are stored outside the disposable run directory.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][ValidatePattern('\A[a-f0-9]{32}\z')][string]$RunId,
        [Parameter(Mandatory)][ValidatePattern('\A[0-9]+(?:\.[0-9]+)*\z')][string]$Step,
        [Parameter(Mandatory)][ValidatePattern('\A[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}\z')][string]$Name,
        [Parameter(Mandatory)][ValidateSet('LOCAL','CONTROLLED','REMOTE')][string]$Mode
    )
    $ErrorActionPreference = 'Stop'
    $Root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
    $Current = [System.IO.DirectoryInfo]::new($Root)
    while ($null -ne $Current) {
        if (-not $Current.Exists -or ($Current.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe package ancestry: $($Current.FullName)"
        }
        $Current = $Current.Parent
    }
    $Path = $Root
    foreach ($Part in @('tmp','integration-tests','runs',$RunId,'scripts')) {
        $Path = Join-Path $Path $Part
        $Item = Get-Item -LiteralPath $Path -Force
        if (-not $Item.PSIsContainer -or ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe test directory: $Path"
        }
    }
    $VersionPath = Join-Path $Path 'SK-Deployment.version'
    $Item = Get-Item -LiteralPath $VersionPath -Force
    if ($Item.PSIsContainer -or ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
        throw 'Unsafe test package version file.'
    }
    $Version = (Get-Content -LiteralPath $VersionPath -Raw).Trim()
    if ($Version -cnotmatch '\A(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\z') {
        throw 'Invalid test package version.'
    }
    return [PSCustomObject]@{
        SchemaVersion = 1
        ReportId = [guid]::NewGuid().ToString('N')
        RunId = $RunId
        Step = $Step
        Name = $Name
        Mode = $Mode.ToUpperInvariant()
        PackageVersion = $Version
        StartedUtc = [DateTime]::UtcNow
        Timer = [System.Diagnostics.Stopwatch]::StartNew()
        Cases = [System.Collections.Generic.List[object]]::new()
        Completed = $false
    }
}

function Invoke-SKDeploymentTestCase {
    <#
    .SYNOPSIS
        Records a test outcome without aborting subsequent test cases.
    .DESCRIPTION
        Operations must throw on failure. Explicit skip and infrastructure
        error reasons are recorded without executing a test operation.
    #>
    [CmdletBinding(DefaultParameterSetName='Execute')]
    param (
        [Parameter(Mandatory)][PSCustomObject]$Report,
        [Parameter(Mandatory)][ValidatePattern('\A[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}\z')][string]$Id,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Name,
        [Parameter(Mandatory,ParameterSetName='Execute')][scriptblock]$Operation,
        [Parameter(Mandatory,ParameterSetName='Skip')][ValidateNotNullOrEmpty()][string]$SkipReason,
        [Parameter(Mandatory,ParameterSetName='Error')][ValidateNotNullOrEmpty()][string]$ErrorReason
    )
    $ErrorActionPreference = 'Stop'
    if ($Report.Completed) { throw 'Test report is already completed.' }
    foreach ($Case in $Report.Cases) {
        if ($Case.Id -ieq $Id) { throw "Duplicate test case identifier: $Id" }
    }
    $Started = [DateTime]::UtcNow
    $Timer = [System.Diagnostics.Stopwatch]::StartNew()
    $Status = 'PASSED'
    $Message = $null
    $ErrorId = $null
    $Stack = $null
    try {
        switch ($PSCmdlet.ParameterSetName) {
            'Skip' { $Status = 'SKIPPED'; $Message = $SkipReason }
            'Error' { $Status = 'ERROR'; $Message = $ErrorReason }
            'Execute' { $null = & $Operation }
        }
    }
    catch {
        $Status = 'FAILED'
        $Message = $_.Exception.Message
        $ErrorId = $_.FullyQualifiedErrorId
        $Stack = $_.ScriptStackTrace
    }
    finally { $Timer.Stop() }
    $Result = [PSCustomObject]@{
        Id = $Id
        Name = $Name
        Status = $Status
        StartedUtc = $Started.ToString('o')
        DurationMilliseconds = $Timer.ElapsedMilliseconds
        Message = $Message
        ErrorId = $ErrorId
        ScriptStackTrace = $Stack
    }
    $Report.Cases.Add($Result)
    $Color = switch ($Status) {
        'PASSED' { 'Green' }
        'SKIPPED' { 'Yellow' }
        default { 'Red' }
    }
    Write-Host "$Status | $Id | $Name | $($Result.DurationMilliseconds) ms" -ForegroundColor $Color
    if ($null -ne $Message) { Write-Host "  $Message" }
    return $Result
}

function Complete-SKDeploymentTestReport {
    <#
    .SYNOPSIS
        Writes a human-readable log and structured JSON summary.
    .DESCRIPTION
        A report is successful only when at least one case passed and every
        recorded case passed. Skipped and infrastructure-error cases are
        explicitly incomplete or unsuccessful. Existing files are never
        overwritten. A write failure throws, retaining any partial artifacts.
    #>
    [CmdletBinding()]
    param ([Parameter(Mandatory)][PSCustomObject]$Report)
    $ErrorActionPreference = 'Stop'
    if ($Report.Completed) { throw 'Test report is already completed.' }
    # Revalidate all path-derived fields before constructing filenames.
    if ($Report.RunId -cnotmatch '\A[a-f0-9]{32}\z' -or
        $Report.ReportId -cnotmatch '\A[a-f0-9]{32}\z' -or
        $Report.Step -cnotmatch '\A[0-9]+(?:\.[0-9]+)*\z' -or
        $Report.Name -cnotmatch '\A[a-zA-Z0-9][a-zA-Z0-9_-]{0,63}\z') {
        throw 'Invalid report identity.'
    }
    $Root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
    $Current = [System.IO.DirectoryInfo]::new($Root)
    while ($null -ne $Current) {
        if (-not $Current.Exists -or ($Current.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe package ancestry: $($Current.FullName)"
        }
        $Current = $Current.Parent
    }
    $Directory = $Root
    foreach ($Part in @('tmp','integration-tests','logs')) {
        $Directory = Join-Path $Directory $Part
        if (-not (Test-Path -LiteralPath $Directory)) {
            New-Item -Path $Directory -ItemType Directory -ErrorAction Stop | Out-Null
        }
        $Item = Get-Item -LiteralPath $Directory -Force
        if (-not $Item.PSIsContainer -or ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe test report directory: $Directory"
        }
    }
    $Counts = @{ PASSED = 0; FAILED = 0; SKIPPED = 0; ERROR = 0 }
    foreach ($Case in $Report.Cases) {
        if ($Case.Status -cnotin @('PASSED','FAILED','SKIPPED','ERROR')) {
            throw "Invalid test result status: $($Case.Status)"
        }
        $Counts[$Case.Status]++
    }
    $Report.Timer.Stop()
    $CompletedUtc = [DateTime]::UtcNow
    $Stamp = $Report.StartedUtc.ToLocalTime().ToString('yyyy-MM-dd_HHmmss_fff', [System.Globalization.CultureInfo]::InvariantCulture)
    $BaseName = "${Stamp}_$($Report.Step)_$($Report.Name)_$($Report.RunId)_$($Report.ReportId)"
    $LogPath = Join-Path $Directory "$BaseName.log"
    $JsonPath = Join-Path $Directory "$BaseName.json"
    $Summary = [PSCustomObject]@{
        SchemaVersion = $Report.SchemaVersion
        ReportId = $Report.ReportId
        RunId = $Report.RunId
        Step = $Report.Step
        Name = $Report.Name
        Mode = $Report.Mode
        PackageVersion = $Report.PackageVersion
        StartedUtc = $Report.StartedUtc.ToString('o')
        CompletedUtc = $CompletedUtc.ToString('o')
        DurationMilliseconds = $Report.Timer.ElapsedMilliseconds
        PassedCount = $Counts.PASSED
        FailedCount = $Counts.FAILED
        SkippedCount = $Counts.SKIPPED
        ErrorCount = $Counts.ERROR
        TotalCount = $Report.Cases.Count
        Success = ($Report.Cases.Count -gt 0 -and $Counts.PASSED -eq $Report.Cases.Count)
        Cases = $Report.Cases.ToArray()
        LogPath = $LogPath
        JsonPath = $JsonPath
    }
    $Lines = [System.Collections.Generic.List[string]]::new()
    $Lines.Add("=== $($Summary.Step) - $($Summary.Name) ===")
    foreach ($Property in @('ReportId','RunId','Mode','PackageVersion','StartedUtc','CompletedUtc')) {
        $Lines.Add("${Property}: $($Summary.$Property)")
    }
    foreach ($Case in $Summary.Cases) {
        $Lines.Add("$($Case.Status) | $($Case.Id) | $($Case.Name) | $($Case.DurationMilliseconds) ms")
        if ($null -ne $Case.Message) { $Lines.Add("  Message: $($Case.Message)") }
        if ($null -ne $Case.ErrorId) { $Lines.Add("  ErrorId: $($Case.ErrorId)") }
        if ($null -ne $Case.ScriptStackTrace) { $Lines.Add("  Stack: $($Case.ScriptStackTrace)") }
    }
    $Lines.Add("Passed: $($Summary.PassedCount) | Failed: $($Summary.FailedCount) | Skipped: $($Summary.SkippedCount) | Errors: $($Summary.ErrorCount) | Total: $($Summary.TotalCount)")
    $Lines.Add("Duration: $($Summary.DurationMilliseconds) ms | Success: $($Summary.Success)")
    $Encoding = [System.Text.UTF8Encoding]::new($false)
    $Json = ($Summary | ConvertTo-Json -Depth 10 -ErrorAction Stop) + "`n"
    $Log = ($Lines.ToArray() -join "`n") + "`n"
    foreach ($OutputFile in @(@{Path=$LogPath;Text=$Log}, @{Path=$JsonPath;Text=$Json})) {
        $Bytes = $Encoding.GetBytes($OutputFile.Text)
        $Stream = [System.IO.File]::Open($OutputFile.Path, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $Stream.Write($Bytes,0,$Bytes.Length)
            $Stream.Flush($true)
        }
        finally { $Stream.Dispose() }
    }
    $Report.Completed = $true
    Write-Host "Passed: $($Summary.PassedCount) | Failed: $($Summary.FailedCount) | Skipped: $($Summary.SkippedCount) | Errors: $($Summary.ErrorCount) | Total: $($Summary.TotalCount)"
    Write-Host "Log:  $LogPath"
    Write-Host "JSON: $JsonPath"
    return $Summary
}

function Get-SKDeploymentTestCleanupItem {
    # Validate every ancestor before returning an item for inspection or deletion.
    param ([Parameter(Mandatory)][string]$Path)
    $ErrorActionPreference = 'Stop'
    $Item = Get-Item -LiteralPath $Path -Force
    if ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
        throw "Unsafe cleanup item (reparse point): $Path"
    }
    $Parent = [System.IO.Directory]::GetParent($Item.FullName)
    while ($null -ne $Parent) {
        $Ancestor = Get-Item -LiteralPath $Parent.FullName -Force
        if (-not $Ancestor.PSIsContainer -or
            ($Ancestor.Attributes -band [System.IO.FileAttributes]::ReparsePoint)) {
            throw "Unsafe cleanup ancestry: $($Parent.FullName)"
        }
        $Parent = $Parent.Parent
    }
    return $Item
}

function Remove-SKDeploymentTestLocalWorkspace {
    <#
    .SYNOPSIS
        Removes one explicitly selected, inactive local integration test run.
    .DESCRIPTION
        Performs a complete non-following inspection before deletion. Uses a
        per-run mutex to serialize cooperating cleanup callers. The caller must
        establish inactivity; existing test workers do not yet use this mutex.
        Manual cleanup bypasses report retention only with ConfirmInactive.
        Timeout checks are cooperative and cannot interrupt blocked filesystem IO.
        Does not contact SSH or remove persistent reports.
    .PARAMETER RunId
        Existing local run identifier, in lowercase GUID N format.
    .PARAMETER ConfirmInactive
        Explicit declaration that all workers have stopped and manual removal
        is intended, including removal of retained failed-run artifacts.
    .PARAMETER TimeoutSeconds
        Maximum elapsed time checked between filesystem operations.
    #>
    [CmdletBinding(SupportsShouldProcess=$true, ConfirmImpact='High')]
    param (
        [Parameter(Mandatory)][string]$RunId,
        [switch]$ConfirmInactive,
        [ValidateRange(1,3600)][int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if ($RunId -cnotmatch '\A[a-f0-9]{32}\z') { throw 'Invalid test run identifier.' }
    if ($script:SKDeploymentActiveRuns.Contains($RunId)) { throw 'Test run is active.' }
    $Root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
    $Path = $Root
    foreach ($Part in @('tmp','integration-tests','runs',$RunId)) {
        $Path = Join-Path $Path $Part
        $Item = Get-SKDeploymentTestCleanupItem -Path $Path
        if (-not $Item.PSIsContainer) { throw "Unsafe cleanup directory: $Path" }
    }
    $RunPath = [System.IO.Path]::GetFullPath($Path)
    $Prefix = $RunPath + [System.IO.Path]::DirectorySeparatorChar
    $Comparison = if ($IsWindows) { [StringComparison]::OrdinalIgnoreCase } else { [StringComparison]::Ordinal }
    $Identity = if ($IsWindows) { $RunPath.ToUpperInvariant() } else { $RunPath }
    $Hash = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($Identity)))
    $MutexName = if ($IsWindows) { "Global\SKDeploymentTestRun-$Hash" } else { "SKDeploymentTestRun-$Hash" }
    $Mutex = [System.Threading.Mutex]::new($false,$MutexName)
    $Owned = $false
    $Timer = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        try { $Owned = $Mutex.WaitOne(0) }
        catch [System.Threading.AbandonedMutexException] {
            $Owned = $true
            throw 'Abandoned run mutex; inspect the interrupted run before retrying cleanup.'
        }
        if (-not $Owned) { throw 'Test run cleanup lock is already held.' }
        # Inspect all descendants without recursive traversal through links.
        $Pending = [System.Collections.Generic.Stack[string]]::new()
        $Entries = [System.Collections.Generic.List[object]]::new()
        $Pending.Push($RunPath)
        while ($Pending.Count -gt 0) {
            if ($Timer.Elapsed.TotalSeconds -ge $TimeoutSeconds) { throw 'Local cleanup timeout during inspection.' }
            $CurrentPath = $Pending.Pop()
            $Current = Get-SKDeploymentTestCleanupItem -Path $CurrentPath
            if (-not $Current.FullName.Equals($RunPath,$Comparison) -and
                -not $Current.FullName.StartsWith($Prefix,$Comparison)) {
                throw "Cleanup path escaped run directory: $CurrentPath"
            }
            $Entries.Add([PSCustomObject]@{ Path=$Current.FullName; IsDirectory=[bool]$Current.PSIsContainer })
            if ($Current.PSIsContainer) {
                foreach ($Child in Get-ChildItem -LiteralPath $Current.FullName -Force) {
                    if ($Timer.Elapsed.TotalSeconds -ge $TimeoutSeconds) { throw 'Local cleanup timeout during enumeration.' }
                    $Pending.Push($Child.FullName)
                }
            }
        }
        $Result = [PSCustomObject]@{
            RunId=$RunId; WorkspaceRoot=$RunPath; EntryCount=$Entries.Count
            Removed=$false; Success=$false; Status='NotRemoved'
        }
        if (-not $WhatIfPreference -and -not $ConfirmInactive) {
            throw 'Manual cleanup requires ConfirmInactive after all test workers have stopped.'
        }
        if (-not $PSCmdlet.ShouldProcess($RunPath,'Remove isolated local test workspace')) {
            $Result.Status = if ($WhatIfPreference) { 'WhatIf' } else { 'Declined' }
            return $Result
        }
        # Reverse the parent-first inventory; never use recursive deletion.
        for ($Index = $Entries.Count - 1; $Index -ge 0; $Index--) {
            if ($Timer.Elapsed.TotalSeconds -ge $TimeoutSeconds) { throw 'Local cleanup timeout; workspace may be partially removed.' }
            $Entry = $Entries[$Index]
            $Current = Get-SKDeploymentTestCleanupItem -Path $Entry.Path
            if ([bool]$Current.PSIsContainer -ne $Entry.IsDirectory) { throw "Cleanup item type changed: $($Entry.Path)" }
            if ($Entry.IsDirectory) { [System.IO.Directory]::Delete($Entry.Path,$false) }
            else { [System.IO.File]::Delete($Entry.Path) }
        }
        # Enumerate the verified parent to detect a remaining entry, including a link.
        $ParentPath = [System.IO.Path]::GetDirectoryName($RunPath)
        $null = Get-SKDeploymentTestCleanupItem -Path $ParentPath
        foreach ($Remaining in Get-ChildItem -LiteralPath $ParentPath -Force) {
            if ($Remaining.Name.Equals($RunId,$Comparison)) { throw 'Local workspace still exists after cleanup.' }
        }
        $Result.Removed = $true
        $Result.Success = $true
        $Result.Status = 'Removed'
        return $Result
    }
    finally {
        $Timer.Stop()
        if ($Owned) { $Mutex.ReleaseMutex() }
        $Mutex.Dispose()
    }
}

function Remove-SKDeploymentTestRemoteWorkspace {
    <#
    .SYNOPSIS
        Inspects or removes one explicitly selected remote integration test run.
    .DESCRIPTION
        Uses the configured test SSH host and fixed private test root. Requires
        an existing safe local counterpart and manual inactivity confirmation.
        The per-run mutex serializes cooperating cleanup callers, not workers.
        SSH timeout does not guarantee that remote deletion has stopped.
    #>
    [CmdletBinding(SupportsShouldProcess=$true, ConfirmImpact='High')]
    param (
        [Parameter(Mandatory)][string]$RunId,
        [switch]$ConfirmInactive
    )
    $ErrorActionPreference = 'Stop'
    if ($RunId -cnotmatch '\A[a-f0-9]{32}\z') { throw 'Invalid test run identifier.' }
    if ($script:SKDeploymentActiveRuns.Contains($RunId)) { throw 'Test run is active.' }
    $Root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
    $RunPath = $Root
    foreach ($Part in @('tmp','integration-tests','runs',$RunId)) {
        $RunPath = Join-Path $RunPath $Part
        $Item = Get-SKDeploymentTestCleanupItem -Path $RunPath
        if (-not $Item.PSIsContainer) { throw "Unsafe local test directory: $RunPath" }
    }
    if (-not $WhatIfPreference -and -not $ConfirmInactive) {
        throw 'Manual cleanup requires ConfirmInactive after all test workers have stopped.'
    }
    $Identity = if ($IsWindows) { $RunPath.ToUpperInvariant() } else { $RunPath }
    $Hash = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($Identity)))
    $MutexName = if ($IsWindows) { "Global\SKDeploymentTestRun-$Hash" } else { "SKDeploymentTestRun-$Hash" }
    $Mutex = [System.Threading.Mutex]::new($false,$MutexName)
    $Owned = $false
    try {
        try { $Owned = $Mutex.WaitOne(0) }
        catch [System.Threading.AbandonedMutexException] {
            $Owned = $true
            throw 'Abandoned run mutex; inspect the interrupted run before retrying cleanup.'
        }
        if (-not $Owned) { throw 'Test run cleanup lock is already held.' }
        # Only validated hexadecimal IDs and fixed action tokens enter the shell.
        $Body = @'
set -eu
fail() { printf '%s\n' "$*" >&2; exit 1; }
verify_dir() {
    test -d "$1" && test ! -L "$1" || fail "Unsafe or missing directory: $1"
    test "$(realpath -e -- "$1")" = "$1" || fail "Noncanonical directory: $1"
    test "$(stat -c %u -- "$1")" = "$uid" || fail "Unexpected owner: $1"
}
uid=$(id -u)
verify_dir "$HOME"
root="$HOME/sk-deployment-tests"
run="$root/$run_id"
verify_dir "$root"
verify_dir "$run"
for dir in "$root" "$run"; do
    test "$(stat -c %a -- "$dir")" = 700 || fail "Unexpected permissions: $dir"
done
dev=$(stat -c %d -- "$root")
test "$dev" = "$(stat -c %d -- "$run")" || fail 'Unexpected run filesystem.'
# Check every entry, without following symbolic links or crossing devices.
# find -exec ... {} + propagates a nonzero batch exit status.
find -P "$run" -xdev -exec sh -c '
    set -eu
    uid=$1; dev=$2; shift 2
    for path do
        if test -L "$path"; then printf "Unsafe symbolic link: %s\n" "$path" >&2; exit 1; fi
        test "$(realpath -e -- "$path")" = "$path"
        test "$(stat -c %u -- "$path")" = "$uid"
        test "$(stat -c %d -- "$path")" = "$dev"
        if test -d "$path"; then :
        elif test -f "$path"; then test "$(stat -c %h -- "$path")" = 1
        else printf "Unsafe filesystem object: %s\n" "$path" >&2; exit 1
        fi
    done
' sh "$uid" "$dev" {} + || fail 'Unsafe remote workspace inventory.'
case "$action" in
    inspect) printf 'REMOTE_CLEANUP_VERIFIED\n%s\n' "$run" ;;
    remove)
        # Recheck the root after inventory; find does not follow links by default.
        verify_dir "$root"
        verify_dir "$run"
        test "$(stat -c %d -- "$run")" = "$dev" || fail 'Run filesystem changed.'
        find -P "$run" -xdev -depth -delete || fail 'Remote cleanup failed; workspace may be partially removed.'
        test ! -e "$run" && test ! -L "$run" || fail 'Remote workspace still exists.'
        printf 'REMOTE_CLEANUP_REMOVED\n%s\n' "$run" ;;
    *) fail 'Invalid cleanup action.' ;;
esac
'@
        $Output = Invoke-SKDeploymentTestSSH -Command ("run_id='$RunId'`naction='inspect'`n" + $Body)
        $Lines = @($Output.TrimEnd("`r", "`n") -split '\r?\n')
        if ($Lines.Count -ne 2 -or $Lines[0] -cne 'REMOTE_CLEANUP_VERIFIED') {
            throw 'Unexpected remote cleanup inspection response.'
        }
        $RemoteRoot = $Lines[1]
        if ($RemoteRoot -cnotmatch '\A(/[a-zA-Z0-9._-]+)+\z' -or
            $RemoteRoot -match '(^|/)\.\.?(/|$)' -or
            -not $RemoteRoot.EndsWith("/sk-deployment-tests/$RunId", [StringComparison]::Ordinal)) {
            throw 'Unexpected remote cleanup path.'
        }
        $Result = [PSCustomObject]@{
            RunId=$RunId; RemoteWorkspaceRoot=$RemoteRoot
            Removed=$false; Success=$false; Status='NotRemoved'
        }
        if (-not $PSCmdlet.ShouldProcess($RemoteRoot,'Remove isolated remote test workspace')) {
            $Result.Status = if ($WhatIfPreference) { 'WhatIf' } else { 'Declined' }
            return $Result
        }
        $Output = Invoke-SKDeploymentTestSSH -Command ("run_id='$RunId'`naction='remove'`n" + $Body)
        $Lines = @($Output.TrimEnd("`r", "`n") -split '\r?\n')
        if ($Lines.Count -ne 2 -or $Lines[0] -cne 'REMOTE_CLEANUP_REMOVED' -or $Lines[1] -cne $RemoteRoot) {
            throw 'Unexpected remote cleanup response; inspect the remote run before retrying.'
        }
        $Result.Removed = $true
        $Result.Success = $true
        $Result.Status = 'Removed'
        return $Result
    }
    finally {
        if ($Owned) { $Mutex.ReleaseMutex() }
        $Mutex.Dispose()
    }
}

# Tracks active controller callbacks in this module instance. The named mutex
# additionally protects cooperating callers in other processes.
$script:SKDeploymentActiveRuns = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)

function Invoke-SKDeploymentTestRunLock {
    <#
    .SYNOPSIS
        Executes a synchronous operation under exclusive run ownership.
    .DESCRIPTION
        The controller must hold this lock until all child workers have stopped.
        This is not a distributed lock or an automatic worker supervisor.
    #>
    [CmdletBinding()]
    param (
        [Parameter(Mandatory)][string]$RunId,
        [Parameter(Mandatory)][scriptblock]$Operation
    )
    $ErrorActionPreference = 'Stop'
    if ($RunId -cnotmatch '\A[a-f0-9]{32}\z') { throw 'Invalid test run identifier.' }
    $RunPath = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot "../../../tmp/integration-tests/runs/$RunId"))
    $Item = Get-SKDeploymentTestCleanupItem -Path $RunPath
    if (-not $Item.PSIsContainer) { throw 'Unsafe local test run directory.' }
    $Identity = if ($IsWindows) { $RunPath.ToUpperInvariant() } else { $RunPath }
    $Hash = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($Identity)))
    $MutexName = if ($IsWindows) { "Global\SKDeploymentTestRun-$Hash" } else { "SKDeploymentTestRun-$Hash" }
    $Mutex = [System.Threading.Mutex]::new($false,$MutexName)
    $Owned = $false
    $Registered = $false
    try {
        try { $Owned = $Mutex.WaitOne(0) }
        catch [System.Threading.AbandonedMutexException] {
            $Owned = $true
            throw 'Abandoned run mutex; inspect the interrupted run before retrying.'
        }
        if (-not $Owned) { throw 'Test run lock is already held.' }
        $null = Get-SKDeploymentTestCleanupItem -Path $RunPath
        $Registered = $script:SKDeploymentActiveRuns.Add($RunId)
        if (-not $Registered) { throw 'Test run is already active.' }
        & $Operation
    }
    finally {
        if ($Registered) { $null = $script:SKDeploymentActiveRuns.Remove($RunId) }
        if ($Owned) { $Mutex.ReleaseMutex() }
        $Mutex.Dispose()
    }
}

function Remove-SKDeploymentTestWorkspace {
    <#
    .SYNOPSIS
        Coordinates remote-first cleanup of one inactive test run.
    .DESCRIPTION
        Automatic eligibility requires an explicitly selected persisted report
        for this run. Missing, incomplete, skipped or infrastructure-error
        reports retain the run. Failed-only reports obey retainFailedRuns.
        Manual cleanup explicitly overrides retention, not path safety or locks.
        All child workers must have stopped before cleanup is requested.
    #>
    [CmdletBinding(SupportsShouldProcess=$true, ConfirmImpact='High')]
    param (
        [Parameter(Mandatory)][string]$RunId,
        [string]$ReportId,
        [switch]$Manual,
        [switch]$ConfirmInactive,
        [ValidateRange(1,3600)][int]$TimeoutSeconds = 60
    )
    $ErrorActionPreference = 'Stop'
    if ($RunId -cnotmatch '\A[a-f0-9]{32}\z') { throw 'Invalid test run identifier.' }
    if ($script:SKDeploymentActiveRuns.Contains($RunId)) { throw 'Test run is active.' }
    if ($ReportId -and $ReportId -cnotmatch '\A[a-f0-9]{32}\z') { throw 'Invalid report identifier.' }
    if (-not $WhatIfPreference -and -not $ConfirmInactive) { throw 'Cleanup requires ConfirmInactive after all test workers have stopped.' }
    $Root = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
    $RunPath = Join-Path $Root "tmp/integration-tests/runs/$RunId"
    $Item = Get-SKDeploymentTestCleanupItem -Path $RunPath
    if (-not $Item.PSIsContainer) { throw 'Unsafe local test run directory.' }
    $Identity = if ($IsWindows) { $RunPath.ToUpperInvariant() } else { $RunPath }
    $Hash = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($Identity)))
    $MutexName = if ($IsWindows) { "Global\SKDeploymentTestRun-$Hash" } else { "SKDeploymentTestRun-$Hash" }
    $Mutex = [System.Threading.Mutex]::new($false,$MutexName)
    $Owned = $false
    $Result = [PSCustomObject]@{RunId=$RunId; ReportId=$ReportId; Status='Retained'; Reason=''; RemoteRemoved=$false; LocalRemoved=$false; Success=$false}
    try {
        try { $Owned = $Mutex.WaitOne(0) }
        catch [System.Threading.AbandonedMutexException] {
            $Owned = $true
            throw 'Abandoned run mutex; inspect the interrupted run before retrying cleanup.'
        }
        if (-not $Owned) { throw 'Test run cleanup lock is already held.' }
        if (-not $Manual) {
            $ConfigPath = Join-Path $PSScriptRoot 'integration.config.json'
            $null = Get-SKDeploymentTestCleanupItem -Path $ConfigPath
            $Config = Get-Content -LiteralPath $ConfigPath -Raw | ConvertFrom-Json
            if ($Config.schemaVersion -ne 1 -or $Config.execution.retainFailedRuns -isnot [bool]) { throw 'Invalid cleanup retention configuration.' }
            if (-not $ReportId) { $Result.Reason='No final report selected.'; return $Result }
            $Logs = Join-Path $Root 'tmp/integration-tests/logs'
            if (-not (Test-Path -LiteralPath $Logs)) { $Result.Reason='Report directory missing.'; return $Result }
            $null = Get-SKDeploymentTestCleanupItem -Path $Logs
            $MatchesFound = @(Get-ChildItem -LiteralPath $Logs -File -Force | Where-Object { $_.Name.EndsWith("_${RunId}_${ReportId}.json",[StringComparison]::Ordinal) })
            if ($MatchesFound.Count -ne 1) { $Result.Reason='Final report missing or ambiguous.'; return $Result }
            $Json = Get-SKDeploymentTestCleanupItem -Path $MatchesFound[0].FullName
            $LogPath = [System.IO.Path]::ChangeExtension($Json.FullName,'.log')
            if (-not (Test-Path -LiteralPath $LogPath -PathType Leaf)) { $Result.Reason='Report log missing.'; return $Result }
            $Log = Get-SKDeploymentTestCleanupItem -Path $LogPath
            if ($Log.Length -eq 0 -or $Json.Length -eq 0) { $Result.Reason='Incomplete report files.'; return $Result }
            $Summary = Get-Content -LiteralPath $Json.FullName -Raw | ConvertFrom-Json
            if ($Summary.SchemaVersion -ne 1 -or $Summary.RunId -cne $RunId -or $Summary.ReportId -cne $ReportId -or $Summary.Success -isnot [bool] -or -not $Summary.CompletedUtc) { throw 'Invalid final report identity or schema.' }
            $Cases = @($Summary.Cases)
            $Counts = @{PASSED=0;FAILED=0;SKIPPED=0;ERROR=0}
            foreach ($Case in $Cases) {
                if ($Case.Status -cnotin @('PASSED','FAILED','SKIPPED','ERROR')) { throw 'Invalid final report case status.' }
                $Counts[$Case.Status]++
            }
            $AllPassed = $Cases.Count -gt 0 -and $Counts.PASSED -eq $Cases.Count
            if ($Summary.TotalCount -ne $Cases.Count -or $Summary.PassedCount -ne $Counts.PASSED -or $Summary.FailedCount -ne $Counts.FAILED -or $Summary.SkippedCount -ne $Counts.SKIPPED -or $Summary.ErrorCount -ne $Counts.ERROR -or $Summary.Success -ne $AllPassed) { throw 'Inconsistent final report counts.' }
            if (-not $AllPassed -and ($Cases.Count -eq 0 -or $Counts.ERROR -gt 0 -or $Counts.SKIPPED -gt 0 -or $Config.execution.retainFailedRuns)) { $Result.Reason='Final report requires retention.'; return $Result }
        }
        # Preflight both sides before deleting either. The mutex is reentrant
        # on this synchronous thread; the nested cleanup calls use the same name.
        $null = Remove-SKDeploymentTestLocalWorkspace -RunId $RunId -TimeoutSeconds $TimeoutSeconds -WhatIf
        $null = Remove-SKDeploymentTestRemoteWorkspace -RunId $RunId -WhatIf
        if (-not $PSCmdlet.ShouldProcess($RunPath,'Remove remote and local isolated test workspaces')) {
            $Result.Status = if ($WhatIfPreference) { 'WhatIf' } else { 'Declined' }
            return $Result
        }
        $Remote = Remove-SKDeploymentTestRemoteWorkspace -RunId $RunId -ConfirmInactive -Confirm:$false -WhatIf:$false
        if (-not $Remote.Success -or -not $Remote.Removed) { throw 'Remote cleanup not confirmed; local workspace retained.' }
        $Result.RemoteRemoved = $true
        $Local = Remove-SKDeploymentTestLocalWorkspace -RunId $RunId -ConfirmInactive -Confirm:$false -WhatIf:$false -TimeoutSeconds $TimeoutSeconds
        if (-not $Local.Success -or -not $Local.Removed) { throw 'Remote removed but local cleanup not confirmed.' }
        $Result.LocalRemoved = $true
        $Result.Success = $true
        $Result.Status = 'Removed'
        return $Result
    }
    finally {
        if ($Owned) { $Mutex.ReleaseMutex() }
        $Mutex.Dispose()
    }
}

function New-SKDeploymentTestConfiguration {
    <#
    .SYNOPSIS
        Creates a deployment configuration for an existing isolated test run.
    .DESCRIPTION
        Uses the verified public template and read-only SSH inspection of the
        dedicated remote directories. Never reads the active production config.
        Refuses existing configurations and state. Holds cooperative run ownership.
    #>
    [CmdletBinding()]
    param ([Parameter(Mandatory)][string]$RunId)

    $ErrorActionPreference = 'Stop'
    if ($RunId -cnotmatch '\A[a-f0-9]{32}\z') { throw 'Invalid test run identifier.' }

    Invoke-SKDeploymentTestRunLock -RunId $RunId -Operation {
        $PackageRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
        $RunRoot = Join-Path $PackageRoot "tmp/integration-tests/runs/$RunId"
        foreach ($RelativePath in @('scripts','webapp','tmp/sync-state','tmp/sync-state/staging','tmp/sync-logs')) {
            $Item = Get-SKDeploymentTestCleanupItem -Path (Join-Path $RunRoot $RelativePath)
            if (-not $Item.PSIsContainer) { throw "Expected test directory: $RelativePath" }
        }
        $Target = Join-Path $RunRoot 'scripts/deployment.config.json'
        $State = Join-Path $RunRoot 'tmp/sync-state/deployment-state.json'
        foreach ($Path in @($Target,$State)) {
            if ([System.IO.File]::Exists($Path) -or [System.IO.Directory]::Exists($Path) -or
                (Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue)) {
                throw "Existing configuration or state is not permitted: $Path"
            }
        }
        $Template = Join-Path $RunRoot 'scripts/deployment.config.example.json'
        $Source = Join-Path $PackageRoot 'scripts/deployment.config.example.json'
        $IntegrationPath = Join-Path $PSScriptRoot 'integration.config.json'
        foreach ($Path in @($Template,$Source,$IntegrationPath)) {
            $Item = Get-SKDeploymentTestCleanupItem -Path $Path
            if ($Item.PSIsContainer) { throw "Expected configuration file: $Path" }
        }
        # Hold the integration configuration open against cooperating Windows writers
        # while the SSH helper reads the same file and verifies the remote target.
        $IntegrationStream = [System.IO.File]::Open($IntegrationPath,'Open','Read','Read')
        try {
            $Integration = Get-Content -LiteralPath $IntegrationPath -Raw | ConvertFrom-Json -DateKind String
            if ($Integration.schemaVersion -ne 1 -or $Integration.remote.enabled -isnot [bool] -or
                -not $Integration.remote.enabled -or $Integration.remote.directoryName -cne 'sk-deployment-tests' -or
                $Integration.remote.host -isnot [string] -or
                $Integration.remote.host -cnotmatch '\A[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}\z') {
                throw 'Invalid or disabled remote integration configuration.'
            }
            foreach ($Timeout in @($Integration.remote.commandTimeoutSeconds,$Integration.remote.transferTimeoutSeconds)) {
                if (($Timeout -isnot [int] -and $Timeout -isnot [long]) -or $Timeout -lt 1 -or $Timeout -gt 3600) {
                    throw 'Invalid integration timeout.'
                }
            }
            $TemplateStream = [System.IO.File]::Open($Template,'Open','Read','Read')
            try {
                $TemplateHash = (Get-FileHash -InputStream $TemplateStream -Algorithm SHA256).Hash
                if ($TemplateHash -cne (Get-FileHash -LiteralPath $Source -Algorithm SHA256).Hash) {
                    throw 'Isolated configuration template differs from public source.'
                }
                $Config = Get-Content -LiteralPath $Template -Raw | ConvertFrom-Json -DateKind String
            }
            finally { $TemplateStream.Dispose() }

            $RemoteScript = "run_id='$RunId'`n" + @'
set -eu
verify_dir() {
    test -d "$1"
    test ! -L "$1"
    test "$(realpath -e -- "$1")" = "$1"
    test "$(stat -c %u -- "$1")" = "$(id -u)"
}
verify_private_dir() {
    verify_dir "$1"
    test "$(stat -c %a -- "$1")" = 700
}
verify_dir "$HOME"
root="$HOME/sk-deployment-tests"
run="$root/$run_id"
for path in "$root" "$run" "$run/application" "$run/staging"; do
    verify_private_dir "$path"
    test "$(stat -c %d -- "$path")" = "$(stat -c %d -- "$root")"
done
printf 'REMOTE_TEST_CONFIGURATION_VERIFIED\n%s\n' "$run"
'@
            $Output = Invoke-SKDeploymentTestSSH -Command $RemoteScript
            $Lines = @($Output.TrimEnd("`r", "`n") -split '\r?\n')
            if ($Lines.Count -ne 2 -or $Lines[0] -cne 'REMOTE_TEST_CONFIGURATION_VERIFIED') {
                throw 'Unexpected remote configuration verification response.'
            }
            $RemoteRoot = $Lines[1]
            if ($RemoteRoot -cnotmatch '\A(/[a-zA-Z0-9._-]+)+\z' -or
                $RemoteRoot -match '(^|/)\.\.?(/|$)' -or
                -not $RemoteRoot.EndsWith("/sk-deployment-tests/$RunId", [System.StringComparison]::Ordinal)) {
                throw 'Unexpected remote configuration workspace path.'
            }

            # Override every deployment target and mandatory safety setting.
            $Config.projectName = "SK Deployment Test $RunId"
            $Config.ssh.host = $Integration.remote.host
            $Config.ssh.batchMode = $true
            $Config.ssh.strictHostKeyChecking = $true
            $Config.ssh.commandTimeoutSeconds = $Integration.remote.commandTimeoutSeconds
            $Config.ssh.transferTimeoutSeconds = $Integration.remote.transferTimeoutSeconds
            $Config.paths.localApplication = 'webapp'
            $Config.paths.localStaging = 'tmp/sync-state/staging'
            $Config.paths.localLogs = 'tmp/sync-logs'
            $Config.paths.localState = 'tmp/sync-state/deployment-state.json'
            $Config.paths.remoteApplication = "$RemoteRoot/application"
            $Config.paths.remoteStaging = "$RemoteRoot/staging"
            $Config.deployment.verifyChecksum = $true
            $Config.deployment.atomicReplacement = $true
            $Config.deployment.createDirectories = $true
            $Config.deployment.propagateDeletions = $false

            $Bytes = [System.Text.UTF8Encoding]::new($false).GetBytes(($Config | ConvertTo-Json -Depth 20) + "`n")
            $ExpectedHash = [Convert]::ToHexString([System.Security.Cryptography.SHA256]::HashData($Bytes))
            $null = Get-SKDeploymentTestCleanupItem -Path (Split-Path -Parent $Target)
            # Publish only after writing and verifying a unique temporary file.
            $Temporary = "$Target.$([guid]::NewGuid().ToString('N')).tmp"
            $Stream = [System.IO.File]::Open($Temporary,'CreateNew','ReadWrite','None')
            try {
                $Stream.Write($Bytes,0,$Bytes.Length)
                $Stream.Flush($true)
                $Stream.Position = 0
                if ((Get-FileHash -InputStream $Stream -Algorithm SHA256).Hash -cne $ExpectedHash) {
                    throw 'Test configuration write verification failed.'
                }
            }
            finally { $Stream.Dispose() }
            # No overwrite; retain temporary evidence on failure.
            [System.IO.File]::Move($Temporary,$Target,$false)
            Assert-SKDeploymentTestFileHash -Path $Target -ExpectedHash $ExpectedHash -Message 'Published test configuration integrity'
            [PSCustomObject]@{
                RunId = $RunId
                ConfigPath = $Target
                ConfigSHA256 = $ExpectedHash
                TemplateSHA256 = $TemplateHash
                RemoteHost = $Integration.remote.host
                RemoteApplication = $Config.paths.remoteApplication
                RemoteStaging = $Config.paths.remoteStaging
                Success = $true
            }
        }
        finally { $IntegrationStream.Dispose() }
    }
}

Export-ModuleMember -Function @(
    'New-SKDeploymentTestConfiguration'
    'Invoke-SKDeploymentTestRunLock'
    'Remove-SKDeploymentTestWorkspace'
    'Remove-SKDeploymentTestRemoteWorkspace'
    'Remove-SKDeploymentTestLocalWorkspace'
    'New-SKDeploymentTestWorkspace'
    'New-SKDeploymentTestRemoteWorkspace'
    'New-SKDeploymentTestBarrier'
    'Enter-SKDeploymentTestBarrier'
    'Wait-SKDeploymentTestBarrier'
    'Release-SKDeploymentTestBarrier'
    'Assert-SKDeploymentTestTrue'
    'Assert-SKDeploymentTestEqual'
    'Assert-SKDeploymentTestThrows'
    'Assert-SKDeploymentTestFileHash'
    'New-SKDeploymentTestReport'
    'Invoke-SKDeploymentTestCase'
    'Complete-SKDeploymentTestReport'
)
