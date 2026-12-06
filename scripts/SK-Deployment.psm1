#Requires -Version 7.5

# ==================================================
# SK Auto Deployment - Deployment Module
# ==================================================

Set-StrictMode -Version Latest

$ErrorActionPreference = 'Stop'

# Module-level deployment configuration.
$script:DeploymentConfig = $null


<#
.SYNOPSIS
    Initializes the deployment module.

.DESCRIPTION
    Loads the deployment configuration, resolves local
    workspace paths and validates mandatory security
    requirements.

.PARAMETER ConfigPath
    Path to the deployment JSON configuration file.

.OUTPUTS
    PSCustomObject containing the deployment context.
#>
function Initialize-SKDeployment {

    [CmdletBinding()]
    param (
        [Parameter()]
        [string]$ConfigPath = (
            Join-Path $PSScriptRoot 'deployment.config.json'
        )
    )

    # Verify configuration file existence.
    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        throw "Deployment configuration not found: $ConfigPath"
    }

    # Load deployment configuration.
    $Config = Get-Content `
        -LiteralPath $ConfigPath `
        -Raw | ConvertFrom-Json

    # Enforce mandatory security requirements.
    if ($Config.ssh.strictHostKeyChecking -ne $true) {
        throw "Strict SSH host verification must be enabled."
    }

    if ($Config.ssh.batchMode -ne $true) {
        throw "SSH batch mode must be enabled."
    }

    if ($Config.deployment.verifyChecksum -ne $true) {
        throw "Checksum verification must be enabled."
    }

    if ($Config.deployment.atomicReplacement -ne $true) {
        throw "Atomic file replacement must be enabled."
    }

    if ($Config.deployment.propagateDeletions -ne $false) {
        throw "Remote deletion propagation must be disabled."
    }

    # Resolve the local workspace root.
    $WorkspaceRoot = [System.IO.Path]::GetFullPath(
        (Join-Path $PSScriptRoot '..')
    )

    # Resolve local deployment paths.
    $LocalPaths = [ordered]@{
        Application = [System.IO.Path]::GetFullPath(
            (Join-Path $WorkspaceRoot $Config.paths.localApplication)
        )

        Staging = [System.IO.Path]::GetFullPath(
            (Join-Path $WorkspaceRoot $Config.paths.localStaging)
        )

        Logs = [System.IO.Path]::GetFullPath(
            (Join-Path $WorkspaceRoot $Config.paths.localLogs)
        )
    }

    # Verify that local paths remain inside the workspace.
    $WorkspacePrefix = $WorkspaceRoot.TrimEnd('\', '/') + '\'

    foreach ($Path in $LocalPaths.Values) {

        if (-not $Path.StartsWith(
            $WorkspacePrefix,
            [System.StringComparison]::OrdinalIgnoreCase
        )) {
            throw "Deployment path is outside the workspace: $Path"
        }

        if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
            throw "Required deployment directory not found: $Path"
        }
    }

    # Verify that local staging is outside the application.
    $ApplicationPrefix = $LocalPaths.Application.TrimEnd('\', '/') + '\'

    if (
        $LocalPaths.Staging -eq $LocalPaths.Application -or
        $LocalPaths.Staging.StartsWith(
            $ApplicationPrefix,
            [System.StringComparison]::OrdinalIgnoreCase
        )
    ) {
        throw "Local staging must be outside the application directory."
    }

    # Validate the configured remote staging location.
    $RemoteApplication = $Config.paths.remoteApplication.TrimEnd('/')
    $RemoteStaging = $Config.paths.remoteStaging.TrimEnd('/')

    if (
        $RemoteStaging -ceq $RemoteApplication -or
        $RemoteStaging.StartsWith(
            "$RemoteApplication/",
            [System.StringComparison]::Ordinal
        )
    ) {
        throw "Remote staging must be outside the application directory."
    }

    # Resolve native Windows OpenSSH executables.
    $OpenSSHDirectory = Join-Path $env:SystemRoot 'System32\OpenSSH'

    $SshExecutable = Join-Path $OpenSSHDirectory 'ssh.exe'
    $ScpExecutable = Join-Path $OpenSSHDirectory 'scp.exe'

    # Verify that the required executables exist.
    foreach ($Executable in @($SshExecutable, $ScpExecutable)) {

        if (-not (Test-Path -LiteralPath $Executable -PathType Leaf)) {
            throw "Required Windows OpenSSH executable not found: $Executable"
        }
    }

    # Store the initialized deployment context.
    $script:DeploymentConfig = [PSCustomObject]@{
        ProjectName       = $Config.projectName
        ConfigPath        = $ConfigPath
        WorkspaceRoot     = $WorkspaceRoot
        LocalApplication  = $LocalPaths.Application
        LocalStaging      = $LocalPaths.Staging
        LocalLogs         = $LocalPaths.Logs
        RemoteApplication = $RemoteApplication
        RemoteStaging     = $RemoteStaging
        SshExecutable     = $SshExecutable
        ScpExecutable     = $ScpExecutable
        Config            = $Config
    }

    return $script:DeploymentConfig
}

<#
.SYNOPSIS
    Writes a deployment log entry.

.DESCRIPTION
    Records timestamped deployment messages in a daily
    log file and optionally displays them in the terminal.

.PARAMETER Message
    Message to record.

.PARAMETER Level
    Severity level of the log entry.

.PARAMETER Silent
    Prevents terminal output while retaining file logging.
#>
function Write-SKDeploymentLog {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Message,

        [Parameter()]
        [ValidateSet('INFO', 'SUCCESS', 'WARNING', 'ERROR')]
        [string]$Level = 'INFO',

        [Parameter()]
        [switch]$Silent
    )

    # Verify module initialization.
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }

    # Generate timestamp and daily log filename.
    $Now = Get-Date

    $Timestamp = $Now.ToString('yyyy-MM-dd HH:mm:ss.fff')

    $LogFile = Join-Path `
        $script:DeploymentConfig.LocalLogs `
        "$($Now.ToString('yyyy-MM-dd'))_deployment.log"

    # Format the log entry.
    $Entry = "[$Timestamp] [$Level] $Message"

    # Append the entry using UTF-8 without BOM.
    [System.IO.File]::AppendAllText(
        $LogFile,
        $Entry + "`n",
        [System.Text.UTF8Encoding]::new($false)
    )

    # Display the message unless silent mode is enabled.
    if (-not $Silent) {

        $Color = switch ($Level) {
            'INFO'    { 'Gray' }
            'SUCCESS' { 'Green' }
            'WARNING' { 'Yellow' }
            'ERROR'   { 'Red' }
        }

        Write-Host $Entry -ForegroundColor $Color
    }
}

<#
.SYNOPSIS
    Determines whether a deployment path is excluded.

.DESCRIPTION
    Evaluates a relative application path against the
    configured directory and file exclusion rules.

.PARAMETER RelativePath
    Path relative to the local application directory.

.OUTPUTS
    Boolean. True if the path is excluded from deployment.
#>
function Test-SKDeploymentExcluded {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    # Verify module initialization.
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }

    # Normalize directory separators.
    $NormalizedPath = $RelativePath.Replace('\', '/')

    # Reject invalid relative paths.
    if (
        [string]::IsNullOrWhiteSpace($NormalizedPath) -or
        [System.IO.Path]::IsPathRooted($NormalizedPath) -or
        $NormalizedPath -match '(^|/)\.\.?(/|$)' -or
        $NormalizedPath -match '[\x00-\x1F:]'
    ) {
        throw "Invalid relative deployment path: $RelativePath"
    }

    $NormalizedPath = $NormalizedPath.TrimEnd('/')

    # Retrieve configured exclusion rules.
    $Exclusions = $script:DeploymentConfig.Config.exclusions

    # Evaluate excluded directories.
    foreach ($Directory in $Exclusions.directories) {

        $ExcludedDirectory = $Directory.Replace('\', '/').TrimEnd('/')

        if (
            $NormalizedPath -eq $ExcludedDirectory -or
            $NormalizedPath.StartsWith(
                "$ExcludedDirectory/",
                [System.StringComparison]::OrdinalIgnoreCase
            )
        ) {
            return $true
        }

        # Exclude matching directory names at any depth.
        if ($ExcludedDirectory -notmatch '/') {

            if (($NormalizedPath -split '/') -contains $ExcludedDirectory) {
                return $true
            }
        }
    }

    # Apply filename patterns to every component to preserve excluded subtrees.
    # This intentionally retains the conservative, type-independent policy.
    foreach ($Component in ($NormalizedPath -split '/')) {

        foreach ($Pattern in $Exclusions.files) {

            if ($Component -like $Pattern) {
                return $true
            }
        }
    }

    return $false
}

<#
.SYNOPSIS
    Resolves and validates a local deployment path.

.DESCRIPTION
    Converts a relative application path into an absolute
    filesystem path, verifies application containment and
    rejects symbolic links and other reparse points.

.PARAMETER RelativePath
    Path relative to the local application directory.

.OUTPUTS
    String containing the validated absolute path.
#>
function Resolve-SKDeploymentLocalPath {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    # Verify module initialization.
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }

    # Validate the relative path and exclusion rules.
    if (Test-SKDeploymentExcluded -RelativePath $RelativePath) {
        throw "Deployment path is excluded: $RelativePath"
    }

    # Normalize path separators.
    $NormalizedPath = $RelativePath.Replace('\', '/')
    $Segments = $NormalizedPath.Split('/')

    # Reject ambiguous or unsupported path components.
    foreach ($Segment in $Segments) {

        if (
            [string]::IsNullOrWhiteSpace($Segment) -or
            $Segment.EndsWith('.') -or
            $Segment.EndsWith(' ') -or
            $Segment.IndexOfAny(
                [System.IO.Path]::GetInvalidFileNameChars()
            ) -ge 0 -or
            $Segment -match '^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(\.|$)'
        ) {
            throw "Invalid deployment path component: $Segment"
        }
    }

    # Resolve the application root and destination.
    $ApplicationRoot = $script:DeploymentConfig.LocalApplication

    $ApplicationPrefix = $ApplicationRoot.TrimEnd('\', '/') + '\'

    $FullPath = [System.IO.Path]::GetFullPath(
        (Join-Path $ApplicationRoot $NormalizedPath)
    )

    # Verify lexical containment within the application.
    if (-not $FullPath.StartsWith(
        $ApplicationPrefix,
        [System.StringComparison]::OrdinalIgnoreCase
    )) {
        throw "Deployment path escapes application root: $RelativePath"
    }

    # Verify the application root and its ancestors.
    $CurrentPath = $ApplicationRoot

    while ($CurrentPath) {

        $Item = Get-Item -LiteralPath $CurrentPath -Force

        if ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Reparse point detected: $CurrentPath"
        }

        $Parent = [System.IO.Directory]::GetParent($CurrentPath)

        if ($null -eq $Parent) {
            break
        }

        $CurrentPath = $Parent.FullName
    }

    # Inspect each existing component below the application root.
    $CurrentPath = $ApplicationRoot

    foreach ($Segment in $Segments) {

        $CurrentPath = Join-Path $CurrentPath $Segment

        try {
            $Item = Get-Item `
                -LiteralPath $CurrentPath `
                -Force `
                -ErrorAction Stop
        }
        catch [System.Management.Automation.ItemNotFoundException] {
            break
        }

        if ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Reparse point detected: $CurrentPath"
        }
    }

    return $FullPath
}

<#
.SYNOPSIS
    Resolves a remote deployment path.

.DESCRIPTION
    Validates a relative application path and maps it
    to its corresponding absolute Linux path on the
    remote deployment server.

.PARAMETER RelativePath
    Path relative to the application directory.

.OUTPUTS
    String containing the remote deployment path.
#>
function Resolve-SKDeploymentRemotePath {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    # Verify module initialization.
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }

    # Apply local path validation and exclusion rules.
    $null = Resolve-SKDeploymentLocalPath `
        -RelativePath $RelativePath

    # Normalize Linux path separators.
    $NormalizedPath = $RelativePath.Replace('\', '/')

    # Retrieve the configured remote application root.
    $RemoteRoot = $script:DeploymentConfig.RemoteApplication

    # Validate the remote application root.
    if (
        -not $RemoteRoot.StartsWith('/') -or
        $RemoteRoot -match '(^|/)\.\.?(/|$)' -or
        $RemoteRoot -match '[\x00-\x1F\\]' -or
        $RemoteRoot -match '//'
    ) {
        throw "Invalid remote application root: $RemoteRoot"
    }

    # Construct the absolute remote destination.
    $RemotePath = "$RemoteRoot/$NormalizedPath"

    # Verify lexical containment within the remote root.
    if (-not $RemotePath.StartsWith(
        "$RemoteRoot/",
        [System.StringComparison]::Ordinal
    )) {
        throw "Remote path escapes application root: $RelativePath"
    }

    return $RemotePath
}

<#
.SYNOPSIS
    Escapes a Linux shell argument.

.DESCRIPTION
    Converts a string into a safely quoted POSIX shell
    argument, preventing shell interpretation of special
    characters.

.PARAMETER Value
    Literal string to escape.

.OUTPUTS
    String containing the escaped shell argument.
#>
function ConvertTo-SKShellArgument {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Value
    )

    # Reject unsupported control characters.
    if ($Value -match '[\x00-\x1F\x7F]') {
        throw "Shell argument contains unsupported control characters."
    }

    # Define shell quoting characters.
    $SingleQuote = [string][char]39
    $Backslash = [string][char]92

    # Escape embedded single quotes using POSIX syntax.
    $EscapedQuote = (
        $SingleQuote +
        $Backslash +
        $SingleQuote +
        $SingleQuote
    )

    $EscapedValue = $Value.Replace(
        $SingleQuote,
        $EscapedQuote
    )

    # Enclose the complete argument in single quotes.
    return (
        $SingleQuote +
        $EscapedValue +
        $SingleQuote
    )
}

<#
.SYNOPSIS
    Executes a secure remote SSH command.

.DESCRIPTION
    Executes a command on the deployment server using
    native Windows OpenSSH, strict host verification,
    non-interactive authentication and hard execution
    timeout enforcement.

.PARAMETER Command
    Remote shell command to execute.

.OUTPUTS
    PSCustomObject containing the command exit code,
    captured output, timeout status and execution duration.
#>
function Invoke-SKDeploymentSSH {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Command
    )

    # Verify module initialization.
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }

    # Retrieve SSH configuration.
    $SSHConfig = $script:DeploymentConfig.Config.ssh

    # Construct mandatory secure SSH arguments.
    $SSHArguments = @(
        '-T'
        '-o'
        'BatchMode=yes'
        '-o'
        'StrictHostKeyChecking=yes'
        '-o'
        "ConnectTimeout=$($SSHConfig.connectTimeoutSeconds)"
        '-o'
        "ServerAliveInterval=$($SSHConfig.serverAliveIntervalSeconds)"
        '-o'
        "ServerAliveCountMax=$($SSHConfig.serverAliveCountMax)"
        $SSHConfig.host
        $Command
    )

    # Execute SSH with hard timeout enforcement.
    $Result = Invoke-SKNativeProcess `
        -Executable $script:DeploymentConfig.SshExecutable `
        -Arguments $SSHArguments `
        -TimeoutSeconds $SSHConfig.commandTimeoutSeconds

    # Preserve compatibility with existing module functions.
    $OutputLines = @(
        foreach ($Stream in @(
            $Result.StandardOutput
            $Result.StandardError
        )) {

            if (-not [string]::IsNullOrEmpty($Stream)) {

                $Reader = [System.IO.StringReader]::new($Stream)

                try {

                    while ($null -ne ($Line = $Reader.ReadLine())) {
                        $Line
                    }
                }
                finally {
                    $Reader.Dispose()
                }
            }
        }
    )

    # Record execution timeout information.
    if ($Result.TimedOut) {

        $TimeoutMessage = (
            "SSH command exceeded the configured timeout " +
            "of $($Result.TimeoutSeconds) seconds."
        )

        $OutputLines += $TimeoutMessage

        Write-SKDeploymentLog `
            -Message $TimeoutMessage `
            -Level WARNING
    }

    # Return the structured execution result.
    return [PSCustomObject]@{
        Success              = $Result.Success
        TimedOut             = $Result.TimedOut
        ExitCode             = $Result.ExitCode
        Output               = $OutputLines
        StandardOutput       = $Result.StandardOutput
        StandardError        = $Result.StandardError
        TimeoutSeconds       = $Result.TimeoutSeconds
        DurationMilliseconds = $Result.DurationMilliseconds
    }
}

<#
.SYNOPSIS
    Validates a remote deployment filesystem path.

.DESCRIPTION
    Verifies the remote application root and checks
    existing destination path components for symbolic
    links and unexpected filesystem object types.

.PARAMETER RelativePath
    Path relative to the application directory.

.OUTPUTS
    PSCustomObject containing the validated remote path
    and its current filesystem object type.
#>
function Test-SKDeploymentRemoteFilesystem {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    # Verify module initialization.
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }

    # Resolve and validate the destination path.
    $RemotePath = Resolve-SKDeploymentRemotePath `
        -RelativePath $RelativePath

    $RemoteRoot = $script:DeploymentConfig.RemoteApplication

    # Safely escape Linux shell arguments.
    $EscapedRoot = ConvertTo-SKShellArgument -Value $RemoteRoot
    $EscapedPath = ConvertTo-SKShellArgument -Value $RemotePath

    # Define remote filesystem validation commands.
    $RemoteScript = @'
set -eu

# Validate the application root.
if [ ! -d "$root" ] || [ -L "$root" ]; then
    echo "INVALID_APPLICATION_ROOT"
    exit 20
fi

if [ "$(realpath -e -- "$root")" != "$root" ]; then
    echo "APPLICATION_ROOT_MISMATCH"
    exit 21
fi

# Inspect each destination component.
relative="${destination#"$root"/}"
current="$root"

while [ -n "$relative" ]; do

    component="${relative%%/*}"

    if [ "$component" = "$relative" ]; then
        relative=""
    else
        relative="${relative#*/}"
    fi

    current="$current/$component"

    # Reject symbolic links, including dangling links.
    if [ -L "$current" ]; then
        printf 'SYMLINK_DETECTED: %s\n' "$current"
        exit 22
    fi

    # Missing components are permitted.
    if [ ! -e "$current" ]; then
        echo "MISSING"
        exit 0
    fi

    # Intermediate components must be directories.
    if [ -n "$relative" ] && [ ! -d "$current" ]; then
        printf 'INVALID_PARENT: %s\n' "$current"
        exit 23
    fi
done

# Determine the destination filesystem object type.
if [ -d "$destination" ]; then
    echo "DIRECTORY"
elif [ -f "$destination" ]; then
    echo "FILE"
else
    echo "UNSUPPORTED_OBJECT"
    exit 24
fi
'@

    # Combine escaped variables with the validation script.
    $Command = (
        "root=$EscapedRoot`n" +
        "destination=$EscapedPath`n" +
        $RemoteScript
    ).Replace("`r`n", "`n")

    # Execute remote filesystem validation.
    $Result = Invoke-SKDeploymentSSH -Command $Command

    if (-not $Result.Success) {
        throw (
            "Remote filesystem validation failed " +
            "(exit code $($Result.ExitCode)): " +
            ($Result.Output -join ' ')
        )
    }

    # Validate the remote response.
    $ObjectType = $Result.Output -join "`n"

    if ($ObjectType -cnotin @('FILE', 'DIRECTORY', 'MISSING')) {
        throw "Unexpected remote validation response: $ObjectType"
    }

    # Return the validated destination information.
    return [PSCustomObject]@{
        RelativePath         = $RelativePath.Replace('\', '/')
        RemotePath           = $RemotePath
        Exists               = ($ObjectType -ne 'MISSING')
        ObjectType           = $ObjectType
        DurationMilliseconds = $Result.DurationMilliseconds
    }
}

<#
.SYNOPSIS
    Creates a verified local deployment snapshot.

.DESCRIPTION
    Copies an eligible application file into the local
    staging directory while preventing concurrent writes
    to the opened source file.

    Verifies the snapshot against the source using SHA-256.

.PARAMETER RelativePath
    Path relative to the local application directory.

.OUTPUTS
    PSCustomObject containing snapshot information.
#>
function New-SKDeploymentSnapshot {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    # Verify module initialization.
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }

    # Resolve and validate the source file.
    $SourcePath = Resolve-SKDeploymentLocalPath `
        -RelativePath $RelativePath

    if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) {
        throw "Deployment source file not found: $RelativePath"
    }

    # Validate the staging directory and its ancestors.
    $CurrentPath = $script:DeploymentConfig.LocalStaging

    while ($CurrentPath) {

        $Item = Get-Item -LiteralPath $CurrentPath -Force

        if (-not $Item.PSIsContainer) {
            throw "Invalid staging directory: $CurrentPath"
        }

        if ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            throw "Staging reparse point detected: $CurrentPath"
        }

        $Parent = [System.IO.Directory]::GetParent($CurrentPath)

        if ($null -eq $Parent) {
            break
        }

        $CurrentPath = $Parent.FullName
    }

    # Generate a unique staging filename.
    $SnapshotId = [guid]::NewGuid().ToString('N')

    $SnapshotPath = Join-Path `
        $script:DeploymentConfig.LocalStaging `
        "$SnapshotId.snapshot"

    $SourceStream = $null
    $SnapshotStream = $null
    $Completed = $false
    $SnapshotCreated = $false

    $Timer = [System.Diagnostics.Stopwatch]::StartNew()

    try {

        # Open the source while preventing concurrent
        # writes and deletion during snapshot creation.
        $SourceStream = [System.IO.File]::Open(
            $SourcePath,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::Read
        )

        # Revalidate the source path after opening it.
        $null = Resolve-SKDeploymentLocalPath `
            -RelativePath $RelativePath

        # Create a new staging file without overwriting
        # any existing filesystem object.
        $SnapshotStream = [System.IO.File]::Open(
            $SnapshotPath,
            [System.IO.FileMode]::CreateNew,
            [System.IO.FileAccess]::ReadWrite,
            [System.IO.FileShare]::None
        )

        $SnapshotCreated = $true

        # Copy the source into the staging file.
        $SourceStream.CopyTo($SnapshotStream)

        # Flush snapshot contents to disk.
        $SnapshotStream.Flush($true)

        # Calculate the source checksum.
        $SourceStream.Position = 0

        $SourceHash = (
            Get-FileHash `
                -InputStream $SourceStream `
                -Algorithm SHA256
        ).Hash.ToLowerInvariant()

        # Calculate the snapshot checksum.
        $SnapshotStream.Position = 0

        $SnapshotHash = (
            Get-FileHash `
                -InputStream $SnapshotStream `
                -Algorithm SHA256
        ).Hash.ToLowerInvariant()

        # Verify snapshot integrity.
        if ($SourceHash -cne $SnapshotHash) {
            throw "Snapshot checksum mismatch: $RelativePath"
        }

        if ($SourceStream.Length -ne $SnapshotStream.Length) {
            throw "Snapshot size mismatch: $RelativePath"
        }

        $SnapshotSize = $SnapshotStream.Length

        $Completed = $true
    }
    finally {

        # Release filesystem handles.
        if ($null -ne $SnapshotStream) {
            $SnapshotStream.Dispose()
        }

        if ($null -ne $SourceStream) {
            $SourceStream.Dispose()
        }

        # Remove incomplete snapshots created by this operation.
        if (
            -not $Completed -and
            $SnapshotCreated -and
            (Test-Path -LiteralPath $SnapshotPath)
        ) {
            Remove-Item -LiteralPath $SnapshotPath -Force
        }

        $Timer.Stop()
    }

    # Return verified snapshot information.
    return [PSCustomObject]@{
        SnapshotId           = $SnapshotId
        RelativePath         = $RelativePath.Replace('\', '/')
        SourcePath           = $SourcePath
        SnapshotPath         = $SnapshotPath
        SHA256               = $SnapshotHash
        Size                 = $SnapshotSize
        DurationMilliseconds = $Timer.ElapsedMilliseconds
    }
}

<#
.SYNOPSIS
    Transfers a verified deployment snapshot.

.DESCRIPTION
    Uploads a local deployment snapshot to the secure
    remote staging directory using native Windows SCP.

    Verifies remote staging permissions, file size
    and SHA-256 integrity before returning the result.

.PARAMETER Snapshot
    Snapshot object returned by New-SKDeploymentSnapshot.

.OUTPUTS
    PSCustomObject containing verified transfer information.
#>
function Send-SKDeploymentSnapshot {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [PSCustomObject]$Snapshot
    )

    $TransactionMutex = Enter-SKDeploymentTransactionLock
    try {

        # Verify module initialization.
        if ($null -eq $script:DeploymentConfig) {
            throw "Deployment module has not been initialized."
        }

        # Validate snapshot metadata.
        if ($Snapshot.SnapshotId -cnotmatch '^[a-f0-9]{32}$') {
            throw "Invalid snapshot identifier."
        }

        if ($Snapshot.SHA256 -cnotmatch '^[a-f0-9]{64}$') {
            throw "Invalid snapshot checksum."
        }

        # Reconstruct the expected local snapshot path.
        $ExpectedPath = Join-Path `
            $script:DeploymentConfig.LocalStaging `
            "$($Snapshot.SnapshotId).snapshot"

        if ($Snapshot.SnapshotPath -ne $ExpectedPath) {
            throw "Unexpected snapshot path."
        }

        # Validate the remote staging root.
        $RemoteStaging = $script:DeploymentConfig.RemoteStaging

        if ($RemoteStaging -cnotmatch '^(/[a-zA-Z0-9._-]+)+$' -or
            $RemoteStaging -match '(^|/)\.\.?(/|$)') {
            throw "Invalid remote staging path."
        }

        # Construct a safe remote staging filename.
        $RemoteFile = "$RemoteStaging/$($Snapshot.SnapshotId).snapshot"

        $EscapedRoot = ConvertTo-SKShellArgument -Value $RemoteStaging
        $EscapedFile = ConvertTo-SKShellArgument -Value $RemoteFile
        $EscapedHash = ConvertTo-SKShellArgument -Value $Snapshot.SHA256

        $SourceStream = $null
        $TransferAttempted = $false
        $Completed = $false

        $Timer = [System.Diagnostics.Stopwatch]::StartNew()

        try {

            # Reject staging directory reparse points.
            $CurrentPath = $script:DeploymentConfig.LocalStaging

            while ($CurrentPath) {

                $Item = Get-Item -LiteralPath $CurrentPath -Force

                if (
                    -not $Item.PSIsContainer -or
                    ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
                ) {
                    throw "Unsafe local staging directory: $CurrentPath"
                }

                $Parent = [System.IO.Directory]::GetParent($CurrentPath)

                if ($null -eq $Parent) {
                    break
                }

                $CurrentPath = $Parent.FullName
            }

            # Validate the local snapshot filesystem object.
            $Item = Get-Item -LiteralPath $ExpectedPath -Force

            if (
                $Item.PSIsContainer -or
                ($Item.Attributes -band [System.IO.FileAttributes]::ReparsePoint)
            ) {
                throw "Unsafe local snapshot file."
            }

            # Prevent modification or deletion during transfer.
            $SourceStream = [System.IO.File]::Open(
                $ExpectedPath,
                [System.IO.FileMode]::Open,
                [System.IO.FileAccess]::Read,
                [System.IO.FileShare]::Read
            )

            # Verify snapshot integrity before transmission.
            $LocalHash = (
                Get-FileHash `
                    -InputStream $SourceStream `
                    -Algorithm SHA256
            ).Hash.ToLowerInvariant()

            if (
                $LocalHash -cne $Snapshot.SHA256 -or
                $SourceStream.Length -ne $Snapshot.Size
            ) {
                throw "Local snapshot integrity verification failed."
            }

            # Validate remote staging directory.
            $ValidationScript = @'
set -eu

test -d "$root"
test ! -L "$root"
test "$(realpath -e -- "$root")" = "$root"
test "$(stat -c %a -- "$root")" = "700"
test "$(stat -c %u -- "$root")" = "$(id -u)"
test ! -e "$file"
test ! -L "$file"

echo "STAGING_READY"
'@

            $ValidationCommand = (
                "root=$EscapedRoot`n" +
                "file=$EscapedFile`n" +
                $ValidationScript
            ).Replace("`r`n", "`n")

            $Validation = Invoke-SKDeploymentSSH `
                -Command $ValidationCommand

            if (
                -not $Validation.Success -or
                ($Validation.Output -join "`n") -cne 'STAGING_READY'
            ) {
                throw "Remote staging validation failed."
            }

            # Construct secure SCP arguments.
            $SSHConfig = $script:DeploymentConfig.Config.ssh

            $ScpArguments = @(
                '-q'
                '-o'
                'BatchMode=yes'
                '-o'
                'StrictHostKeyChecking=yes'
                '-o'
                "ConnectTimeout=$($SSHConfig.connectTimeoutSeconds)"
                '-o'
                "ServerAliveInterval=$($SSHConfig.serverAliveIntervalSeconds)"
                '-o'
                "ServerAliveCountMax=$($SSHConfig.serverAliveCountMax)"
                '-S'
                $script:DeploymentConfig.SshExecutable
                $ExpectedPath
                "$($SSHConfig.host):$RemoteFile"
            )

            # Retrieve the optional SCP bandwidth limit.
            $BandwidthLimit = [int]$SSHConfig.transferBandwidthLimitKbps

            # Validate the configured bandwidth limit.
            if ($BandwidthLimit -lt 0) {
                throw "Invalid SCP bandwidth limit."
            }

            # Apply the bandwidth limit when explicitly enabled.
            if ($BandwidthLimit -gt 0) {

                $ScpArguments = @(
                    '-l'
                    "$BandwidthLimit"
                ) + $ScpArguments
            }

            # Transfer the verified local snapshot with timeout enforcement.
            $TransferAttempted = $true

            $TransferResult = Invoke-SKNativeProcess `
                -Executable $script:DeploymentConfig.ScpExecutable `
                -Arguments $ScpArguments `
                -TimeoutSeconds $SSHConfig.transferTimeoutSeconds

            # Handle file transfer timeouts.
            if ($TransferResult.TimedOut) {

                throw (
                    "SCP transfer exceeded the configured timeout " +
                    "of $($TransferResult.TimeoutSeconds) seconds."
                )
            }

            # Handle unsuccessful file transfers.
            if (-not $TransferResult.Success) {

                $TransferOutput = @(
                    $TransferResult.StandardOutput
                    $TransferResult.StandardError
                ) -join "`n"

                throw (
                    "SCP transfer failed " +
                    "(exit code $($TransferResult.ExitCode)): " +
                    $TransferOutput.Trim()
                )
            }

            # Verify the uploaded snapshot.
            $VerificationScript = @'
set -eu

test -d "$root"
test ! -L "$root"
test "$(realpath -e -- "$root")" = "$root"
test "$(stat -c %a -- "$root")" = "700"
test "$(stat -c %u -- "$root")" = "$(id -u)"

test -f "$file"
test ! -L "$file"
test "$(stat -c %u -- "$file")" = "$(id -u)"
test "$(stat -c %h -- "$file")" = "1"

chmod 600 -- "$file"

actual_hash="$(sha256sum -- "$file" | cut -d ' ' -f 1)"
actual_size="$(stat -c %s -- "$file")"

test "$actual_hash" = "$expected_hash"
test "$actual_size" = "$expected_size"
test "$(stat -c %a -- "$file")" = "600"

echo "TRANSFER_VERIFIED"
'@

            $VerificationCommand = (
                "root=$EscapedRoot`n" +
                "file=$EscapedFile`n" +
                "expected_hash=$EscapedHash`n" +
                "expected_size=$([long]$Snapshot.Size)`n" +
                $VerificationScript
            ).Replace("`r`n", "`n")

            $Verification = Invoke-SKDeploymentSSH `
                -Command $VerificationCommand

            if (
                -not $Verification.Success -or
                ($Verification.Output -join "`n") -cne 'TRANSFER_VERIFIED'
            ) {
                throw "Remote snapshot integrity verification failed."
            }

            $Completed = $true
        }
        finally {

            # Release the local snapshot lock.
            if ($null -ne $SourceStream) {
                $SourceStream.Dispose()
            }

            # Attempt to remove incomplete remote transfers.
            if ($TransferAttempted -and -not $Completed) {

                $CleanupCommand = (
                    "root=$EscapedRoot; file=$EscapedFile; " +
                    'test -d "$root" && ' +
                    'test ! -L "$root" && ' +
                    'test "$(realpath -e -- "$root")" = "$root" && ' +
                    'rm -f -- "$file"'
                )

                try {
                    $Cleanup = Invoke-SKDeploymentSSH `
                        -Command $CleanupCommand

                    if (-not $Cleanup.Success) {
                        Write-Warning "Remote snapshot cleanup failed: $RemoteFile"
                    }
                }
                catch {
                    Write-Warning "Remote snapshot cleanup unavailable: $RemoteFile"
                }
            }

            $Timer.Stop()
        }

        # Return verified transfer information.
        return [PSCustomObject]@{
            SnapshotId           = $Snapshot.SnapshotId
            RelativePath         = $Snapshot.RelativePath
            RemotePath           = $RemoteFile
            SHA256               = $Snapshot.SHA256
            Size                 = $Snapshot.Size
            Permissions          = '600'
            DurationMilliseconds = $Timer.ElapsedMilliseconds
            Success              = $true
        }
    }
    finally {
        try { $TransactionMutex.ReleaseMutex() }
        finally { $TransactionMutex.Dispose() }
    }
}

<#
.SYNOPSIS
    Installs a verified remote deployment snapshot.

.DESCRIPTION
    Validates the remote staging file and destination
    filesystem before atomically replacing or creating
    an application file.

    Verifies the deployed file's checksum, permissions,
    size and inode after installation.

.PARAMETER Transfer
    Transfer object returned by Send-SKDeploymentSnapshot.

.OUTPUTS
    PSCustomObject containing the deployment result.
#>
function Install-SKDeploymentSnapshot {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [PSCustomObject]$Transfer
    )

    $TransactionMutex = Enter-SKDeploymentTransactionLock
    try {

        # Verify module initialization.
        if ($null -eq $script:DeploymentConfig) {
            throw "Deployment module has not been initialized."
        }

        # Validate transfer metadata.
        if ($Transfer.Success -ne $true) {
            throw "Cannot install an unsuccessful transfer."
        }

        if ($Transfer.SnapshotId -cnotmatch '^[a-f0-9]{32}$') {
            throw "Invalid snapshot identifier."
        }

        if ($Transfer.SHA256 -cnotmatch '^[a-f0-9]{64}$') {
            throw "Invalid snapshot checksum."
        }

        if ([long]$Transfer.Size -lt 0) {
            throw "Invalid snapshot size."
        }

        # Resolve the application destination.
        $Destination = Resolve-SKDeploymentRemotePath `
            -RelativePath $Transfer.RelativePath

        $RemoteRoot = $script:DeploymentConfig.RemoteApplication
        $StagingRoot = $script:DeploymentConfig.RemoteStaging

        # Reconstruct the expected remote snapshot path.
        $ExpectedSnapshot = "$StagingRoot/$($Transfer.SnapshotId).snapshot"

        if ($Transfer.RemotePath -cne $ExpectedSnapshot) {
            throw "Unexpected remote snapshot path."
        }

        # Safely escape remote shell arguments.
        $EscapedRoot = ConvertTo-SKShellArgument -Value $RemoteRoot
        $EscapedStaging = ConvertTo-SKShellArgument -Value $StagingRoot
        $EscapedSnapshot = ConvertTo-SKShellArgument -Value $ExpectedSnapshot
        $EscapedDestination = ConvertTo-SKShellArgument -Value $Destination
        $EscapedHash = ConvertTo-SKShellArgument -Value $Transfer.SHA256

        # Define the atomic installation procedure.
        $RemoteScript = @'
set -eu
umask 077

# Validate the application root.
test -d "$root"
test ! -L "$root"
test "$(realpath -e -- "$root")" = "$root"
test "$(stat -c %a -- "$root")" = "700"
test "$(stat -c %u -- "$root")" = "$(id -u)"

# Validate the staging root.
test -d "$staging"
test ! -L "$staging"
test "$(realpath -e -- "$staging")" = "$staging"
test "$(stat -c %a -- "$staging")" = "700"
test "$(stat -c %u -- "$staging")" = "$(id -u)"

# Validate the staged file.
test -f "$snapshot"
test ! -L "$snapshot"
test "$(stat -c %u -- "$snapshot")" = "$(id -u)"
test "$(stat -c %a -- "$snapshot")" = "600"
test "$(stat -c %h -- "$snapshot")" = "1"

# Verify the staged file's integrity.
actual_hash="$(sha256sum -- "$snapshot" | cut -d ' ' -f 1)"
actual_size="$(stat -c %s -- "$snapshot")"

test "$actual_hash" = "$expected_hash"
test "$actual_size" = "$expected_size"

# Verify destination containment.
case "$destination" in
    "$root"/*) ;;
    *)
        echo "DESTINATION_OUTSIDE_APPLICATION"
        exit 30
        ;;
esac

# Inspect destination parent directories.
parent="${destination%/*}"
relative="${parent#"$root"}"
relative="${relative#/}"
current="$root"

while [ -n "$relative" ]; do

    component="${relative%%/*}"

    if [ "$component" = "$relative" ]; then
        relative=""
    else
        relative="${relative#*/}"
    fi

    current="$current/$component"

    if [ -L "$current" ]; then
        echo "SYMLINK_PARENT_REJECTED"
        exit 31
    fi

    if [ ! -d "$current" ]; then
        echo "DESTINATION_PARENT_MISSING_OR_INVALID"
        exit 32
    fi

    test "$(stat -c %a -- "$current")" = "700"
    test "$(stat -c %u -- "$current")" = "$(id -u)"
done

# Validate the final parent directory.
test "$(realpath -e -- "$parent")" = "$parent"

# Reject symbolic links and unsupported destinations.
if [ -L "$destination" ]; then
    echo "SYMLINK_DESTINATION_REJECTED"
    exit 33
fi

if [ -e "$destination" ] && [ ! -f "$destination" ]; then
    echo "INVALID_DESTINATION_TYPE"
    exit 34
fi

# Verify that atomic replacement is possible.
if [ "$(stat -c %d -- "$snapshot")" != "$(stat -c %d -- "$parent")" ]; then
    echo "CROSS_FILESYSTEM_REPLACEMENT_REJECTED"
    exit 35
fi

# Record the staged file inode.
snapshot_inode="$(stat -c %i -- "$snapshot")"

# Atomically install the application file.
mv -fT -- "$snapshot" "$destination"

# Verify the installed file.
test -f "$destination"
test ! -L "$destination"

test "$(stat -c %i -- "$destination")" = "$snapshot_inode"
test "$(stat -c %a -- "$destination")" = "600"
test "$(stat -c %u -- "$destination")" = "$(id -u)"
test "$(stat -c %s -- "$destination")" = "$expected_size"

deployed_hash="$(sha256sum -- "$destination" | cut -d ' ' -f 1)"

test "$deployed_hash" = "$expected_hash"

# Verify that the staging file no longer exists.
test ! -e "$snapshot"
test ! -L "$snapshot"

echo "DEPLOYMENT_VERIFIED"
'@

        # Construct the remote installation command.
        $Command = (
            "root=$EscapedRoot`n" +
            "staging=$EscapedStaging`n" +
            "snapshot=$EscapedSnapshot`n" +
            "destination=$EscapedDestination`n" +
            "expected_hash=$EscapedHash`n" +
            "expected_size=$([long]$Transfer.Size)`n" +
            $RemoteScript
        ).Replace("`r`n", "`n")

        # Execute the atomic installation.
        $Result = Invoke-SKDeploymentSSH -Command $Command

        if (
            -not $Result.Success -or
            ($Result.Output -join "`n") -cne 'DEPLOYMENT_VERIFIED'
        ) {
            throw (
                "Atomic deployment failed " +
                "(exit code $($Result.ExitCode)): " +
                ($Result.Output -join ' ')
            )
        }

        # Return the verified deployment result.
        return [PSCustomObject]@{
            SnapshotId           = $Transfer.SnapshotId
            RelativePath         = $Transfer.RelativePath
            RemotePath           = $Destination
            SHA256               = $Transfer.SHA256
            Size                 = $Transfer.Size
            Permissions          = '600'
            DurationMilliseconds = $Result.DurationMilliseconds
            Success              = $true
        }
    }
    finally {
        try { $TransactionMutex.ReleaseMutex() }
        finally { $TransactionMutex.Dispose() }
    }
}

<#
.SYNOPSIS
    Creates a secure remote application directory.

.DESCRIPTION
    Creates missing application directories while
    validating each filesystem path component.

    Rejects symbolic links, unsupported filesystem
    objects and unexpected directory permissions.

.PARAMETER RelativePath
    Directory path relative to the application root.

.OUTPUTS
    PSCustomObject containing the directory deployment
    result.
#>
function New-SKDeploymentRemoteDirectory {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$RelativePath
    )

    $TransactionMutex = Enter-SKDeploymentTransactionLock
    try {

        # Verify module initialization.
        if ($null -eq $script:DeploymentConfig) {
            throw "Deployment module has not been initialized."
        }

        # Verify directory creation is enabled.
        if ($script:DeploymentConfig.Config.deployment.createDirectories -ne $true) {
            throw "Remote directory creation is disabled."
        }

        # Resolve and validate the local directory.
        $LocalPath = Resolve-SKDeploymentLocalPath `
            -RelativePath $RelativePath

        if (-not (Test-Path -LiteralPath $LocalPath -PathType Container)) {
            throw "Local application directory not found: $RelativePath"
        }

        # Resolve the remote directory destination.
        $RemotePath = Resolve-SKDeploymentRemotePath `
            -RelativePath $RelativePath

        $RemoteRoot = $script:DeploymentConfig.RemoteApplication

        # Safely escape remote shell arguments.
        $EscapedRoot = ConvertTo-SKShellArgument -Value $RemoteRoot
        $EscapedPath = ConvertTo-SKShellArgument -Value $RemotePath

        # Define secure remote directory creation.
        $RemoteScript = @'
set -eu
umask 077

# Validate the application root.
test -d "$root"
test ! -L "$root"
test "$(realpath -e -- "$root")" = "$root"
test "$(stat -c %u -- "$root")" = "$(id -u)"
test "$(stat -c %a -- "$root")" = "700"

# Verify destination containment.
case "$destination" in
    "$root"/*) ;;
    *)
        echo "DIRECTORY_OUTSIDE_APPLICATION"
        exit 40
        ;;
esac

# Initialize directory traversal.
relative="${destination#"$root"/}"
current="$root"
created=0

while [ -n "$relative" ]; do

    component="${relative%%/*}"

    if [ "$component" = "$relative" ]; then
        relative=""
    else
        relative="${relative#*/}"
    fi

    # Reject invalid directory components.
    case "$component" in
        ""|"."|"..")
            echo "INVALID_DIRECTORY_COMPONENT"
            exit 41
            ;;
    esac

    current="$current/$component"

    # Reject symbolic links, including dangling links.
    if [ -L "$current" ]; then
        echo "SYMLINK_DIRECTORY_REJECTED"
        exit 42
    fi

    # Validate or create the directory.
    if [ -e "$current" ]; then

        if [ ! -d "$current" ]; then
            echo "INVALID_DIRECTORY_TYPE"
            exit 43
        fi

    else

        mkdir -m 700 -- "$current"
        created=$((created + 1))

    fi

    # Verify the resulting directory.
    test -d "$current"
    test ! -L "$current"
    test "$(realpath -e -- "$current")" = "$current"
    test "$(stat -c %u -- "$current")" = "$(id -u)"
    test "$(stat -c %a -- "$current")" = "700"

done

printf 'DIRECTORY_VERIFIED:%s\n' "$created"
'@

        # Construct the remote directory command.
        $Command = (
            "root=$EscapedRoot`n" +
            "destination=$EscapedPath`n" +
            $RemoteScript
        ).Replace("`r`n", "`n")

        # Execute secure directory creation.
        $Result = Invoke-SKDeploymentSSH -Command $Command

        $Response = $Result.Output -join "`n"

        if (
            -not $Result.Success -or
            $Response -cnotmatch '^DIRECTORY_VERIFIED:[0-9]+$'
        ) {
            throw (
                "Remote directory deployment failed " +
                "(exit code $($Result.ExitCode)): " +
                $Response
            )
        }

        # Extract the number of newly created directories.
        $CreatedDirectories = [int]($Response.Split(':')[1])

        # Return the verified directory deployment result.
        return [PSCustomObject]@{
            RelativePath         = $RelativePath.Replace('\', '/')
            LocalPath            = $LocalPath
            RemotePath           = $RemotePath
            CreatedDirectories   = $CreatedDirectories
            Permissions          = '700'
            DurationMilliseconds = $Result.DurationMilliseconds
            Success              = $true
        }
    }
    finally {
        try { $TransactionMutex.ReleaseMutex() }
        finally { $TransactionMutex.Dispose() }
    }
}

<#
.SYNOPSIS
    Deploys an application file or directory.

.DESCRIPTION
    Coordinates path validation, directory creation,
    snapshot creation, secure transfer, atomic installation,
    logging and temporary file cleanup.

.PARAMETER RelativePath
    Path relative to the local application directory.

.OUTPUTS
    PSCustomObject containing the deployment result.
#>
function Invoke-SKDeployment {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$RelativePath,

        [switch]$TrackRecovery
    )

    $TransactionMutex = Enter-SKDeploymentTransactionLock
    try {

        # Verify module initialization.
        if ($null -eq $script:DeploymentConfig) {
            throw "Deployment module has not been initialized."
        }

        $NormalizedPath = $RelativePath.Replace('\', '/')

        $Snapshot = $null
        $Transfer = $null

        $Timer = [System.Diagnostics.Stopwatch]::StartNew()

        try {

            # Skip excluded application paths.
            if (Test-SKDeploymentExcluded -RelativePath $NormalizedPath) {

                Write-SKDeploymentLog `
                    -Message "Excluded path skipped: $NormalizedPath"

                return [PSCustomObject]@{
                    RelativePath         = $NormalizedPath
                    Status               = 'SKIPPED'
                    Reason               = 'EXCLUDED'
                    ObjectType           = $null
                    Success              = $true
                    DurationMilliseconds = $Timer.ElapsedMilliseconds
                }
            }

            # Resolve and validate the local source path.
            $LocalPath = Resolve-SKDeploymentLocalPath `
                -RelativePath $NormalizedPath

            # Never propagate local deletions.
            if (-not (Test-Path -LiteralPath $LocalPath)) {

                Write-SKDeploymentLog `
                    -Message "Missing local path skipped: $NormalizedPath"

                return [PSCustomObject]@{
                    RelativePath         = $NormalizedPath
                    Status               = 'SKIPPED'
                    Reason               = 'MISSING'
                    ObjectType           = $null
                    Success              = $true
                    DurationMilliseconds = $Timer.ElapsedMilliseconds
                }
            }

            Write-SKDeploymentLog `
                -Message "Deployment started: $NormalizedPath"

            # Determine the local filesystem object type.
            $Item = Get-Item -LiteralPath $LocalPath -Force

            # Persist uncertainty before any remote application mutation.
            if ($TrackRecovery) {
                Set-SKDeploymentRecoveryMarker -RelativePath $NormalizedPath
            }

            # Deploy a directory.
            if ($Item.PSIsContainer) {

                $Directory = New-SKDeploymentRemoteDirectory `
                    -RelativePath $NormalizedPath

                Write-SKDeploymentLog `
                    -Message "Directory verified: $NormalizedPath (Created: $($Directory.CreatedDirectories))" `
                    -Level SUCCESS

                return [PSCustomObject]@{
                    RelativePath         = $NormalizedPath
                    RemotePath           = $Directory.RemotePath
                    Status               = 'DEPLOYED'
                    RecoveryTracked      = [bool]$TrackRecovery
                    ObjectType           = 'DIRECTORY'
                    CreatedDirectories   = $Directory.CreatedDirectories
                    Success              = $true
                    DurationMilliseconds = $Timer.ElapsedMilliseconds
                }
            }

            # Validate and create the file's parent directories.
            $ParentPath = [System.IO.Path]::GetDirectoryName(
                $NormalizedPath
            )

            if (-not [string]::IsNullOrEmpty($ParentPath)) {

                $null = New-SKDeploymentRemoteDirectory `
                    -RelativePath $ParentPath
            }

            # Create a verified local snapshot.
            $Snapshot = New-SKDeploymentSnapshot `
                -RelativePath $NormalizedPath

            # Transfer the snapshot to remote staging.
            $Transfer = Send-SKDeploymentSnapshot `
                -Snapshot $Snapshot

            # Atomically install the verified snapshot.
            $Installation = Install-SKDeploymentSnapshot `
                -Transfer $Transfer

            Write-SKDeploymentLog `
                -Message "File deployed: $NormalizedPath ($($Installation.Size) bytes)" `
                -Level SUCCESS

            # Return the deployment result.
            return [PSCustomObject]@{
                RelativePath         = $NormalizedPath
                RemotePath           = $Installation.RemotePath
                Status               = 'DEPLOYED'
                RecoveryTracked      = [bool]$TrackRecovery
                ObjectType           = 'FILE'
                SHA256               = $Installation.SHA256
                Size                 = $Installation.Size
                Success              = $true
                DurationMilliseconds = $Timer.ElapsedMilliseconds
            }
        }
        catch {

            Write-SKDeploymentLog `
                -Message "Deployment failed: $NormalizedPath - $($_.Exception.Message)" `
                -Level ERROR

            throw
        }
        finally {

            # Remove any remaining remote staging file.
            if ($null -ne $Transfer) {

                try {

                    $Root = ConvertTo-SKShellArgument `
                        -Value $script:DeploymentConfig.RemoteStaging

                    $RemoteFile = ConvertTo-SKShellArgument `
                        -Value $Transfer.RemotePath

                    $CleanupCommand = (
                        "root=$Root; file=$RemoteFile; " +
                        'test -d "$root" && ' +
                        'test ! -L "$root" && ' +
                        'test "$(realpath -e -- "$root")" = "$root" && ' +
                        'rm -f -- "$file"'
                    )

                    $Cleanup = Invoke-SKDeploymentSSH `
                        -Command $CleanupCommand

                    if (-not $Cleanup.Success) {
                        throw "Remote staging cleanup failed."
                    }
                }
                catch {

                    Write-SKDeploymentLog `
                        -Message "Remote staging cleanup failed: $($Transfer.RemotePath)" `
                        -Level WARNING
                }
            }

            # Remove the local staging snapshot.
            if ($null -ne $Snapshot) {

                try {

                    if (Test-Path -LiteralPath $Snapshot.SnapshotPath) {

                        Remove-Item `
                            -LiteralPath $Snapshot.SnapshotPath `
                            -Force
                    }
                }
                catch {

                    Write-SKDeploymentLog `
                        -Message "Local staging cleanup failed: $($Snapshot.SnapshotPath)" `
                        -Level WARNING
                }
            }

            $Timer.Stop()
        }
    }
    finally {
        try { $TransactionMutex.ReleaseMutex() }
        finally { $TransactionMutex.Dispose() }
    }
}

<#
.SYNOPSIS
    Executes an application deployment with retry handling.

.DESCRIPTION
    Retries failed deployment operations according to
    the configured retry count and delay.

    Each attempt performs a fresh deployment operation,
    including source validation and snapshot creation.

.PARAMETER RelativePath
    Path relative to the local application directory.

.OUTPUTS
    PSCustomObject containing the deployment result,
    attempt count and total execution duration.
#>
function Invoke-SKDeploymentWithRetry {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$RelativePath,

        [switch]$TrackRecovery
    )

    $TransactionMutex = Enter-SKDeploymentTransactionLock
    try {

        # Verify module initialization.
        if ($null -eq $script:DeploymentConfig) {
            throw "Deployment module has not been initialized."
        }

        # Retrieve retry configuration.
        $MaxRetries = [int]$script:DeploymentConfig.Config.deployment.maxRetries
        $RetryDelay = [int]$script:DeploymentConfig.Config.deployment.retryDelaySeconds

        # Validate retry configuration.
        if ($MaxRetries -lt 0 -or $MaxRetries -gt 10) {
            throw "Invalid deployment retry count."
        }

        if ($RetryDelay -lt 1 -or $RetryDelay -gt 300) {
            throw "Invalid deployment retry delay."
        }

        # Validate paths before entering the retry loop.
        # Invalid and unsafe paths should fail immediately.
        if (-not (Test-SKDeploymentExcluded -RelativePath $RelativePath)) {

            $null = Resolve-SKDeploymentLocalPath `
                -RelativePath $RelativePath
        }

        # The initial attempt is not counted as a retry.
        $MaxAttempts = $MaxRetries + 1

        $Timer = [System.Diagnostics.Stopwatch]::StartNew()

        try {

            for ($Attempt = 1; $Attempt -le $MaxAttempts; $Attempt++) {

                try {

                    Write-SKDeploymentLog `
                        -Message "Deployment attempt $Attempt/$MaxAttempts`: $RelativePath"

                    # Execute a fresh deployment operation.
                    $Result = Invoke-SKDeployment `
                        -RelativePath $RelativePath `
                        -TrackRecovery:$TrackRecovery

                    # Include retry information in the result.
                    $Result | Add-Member `
                        -NotePropertyName Attempts `
                        -NotePropertyValue $Attempt `
                        -Force

                    $Result | Add-Member `
                        -NotePropertyName Retries `
                        -NotePropertyValue ($Attempt - 1) `
                        -Force

                    $Result | Add-Member `
                        -NotePropertyName TotalDurationMilliseconds `
                        -NotePropertyValue $Timer.ElapsedMilliseconds `
                        -Force

                    return $Result
                }
                catch {

                    $Failure = $_

                    # Stop when all attempts are exhausted.
                    if ($Attempt -ge $MaxAttempts) {

                        Write-SKDeploymentLog `
                            -Message "Deployment attempts exhausted: $RelativePath" `
                            -Level ERROR

                        throw
                    }

                    # Revalidate the local path before retrying.
                    if (-not (Test-SKDeploymentExcluded -RelativePath $RelativePath)) {

                        $null = Resolve-SKDeploymentLocalPath `
                            -RelativePath $RelativePath
                    }

                    Write-SKDeploymentLog `
                        -Message "Attempt $Attempt failed: $($Failure.Exception.Message)" `
                        -Level WARNING

                    Write-SKDeploymentLog `
                        -Message "Retrying in $RetryDelay seconds: $RelativePath" `
                        -Level WARNING

                    Start-Sleep -Seconds $RetryDelay
                }
            }
        }
        finally {
            $Timer.Stop()
        }
    }
    finally {
        try { $TransactionMutex.ReleaseMutex() }
        finally { $TransactionMutex.Dispose() }
    }
}

<#
.SYNOPSIS
    Executes a native OpenSSH process with a timeout.

.DESCRIPTION
    Executes an approved native executable, captures
    standard output and standard error asynchronously,
    and terminates the process tree if the configured
    execution timeout is exceeded.

.PARAMETER Executable
    Absolute path to an approved OpenSSH executable.

.PARAMETER Arguments
    Individual native process arguments.

.PARAMETER TimeoutSeconds
    Maximum process execution duration in seconds.

.OUTPUTS
    PSCustomObject containing the process execution result.
#>
function Invoke-SKNativeProcess {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [string]$Executable,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]]$Arguments,

        [Parameter(Mandatory)]
        [ValidateRange(1, 3600)]
        [int]$TimeoutSeconds
    )

    # Verify module initialization.
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }

    # Restrict execution to approved native executables.
    $ApprovedExecutables = @(
        $script:DeploymentConfig.SshExecutable
        $script:DeploymentConfig.ScpExecutable
    )

    if ($Executable -notin $ApprovedExecutables) {
        throw "Native executable is not approved: $Executable"
    }

    # Configure native process execution.
    $StartInfo = [System.Diagnostics.ProcessStartInfo]::new()

    $StartInfo.FileName = $Executable
    $StartInfo.UseShellExecute = $false
    $StartInfo.CreateNoWindow = $true
    $StartInfo.RedirectStandardOutput = $true
    $StartInfo.RedirectStandardError = $true
    $StartInfo.RedirectStandardInput = $true
    $StartInfo.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $StartInfo.StandardErrorEncoding = [System.Text.Encoding]::UTF8

    # Pass arguments individually without shell interpretation.
    foreach ($Argument in $Arguments) {
        $StartInfo.ArgumentList.Add($Argument)
    }

    $Process = [System.Diagnostics.Process]::new()
    $Process.StartInfo = $StartInfo

    $Timer = [System.Diagnostics.Stopwatch]::StartNew()

    $Started = $false
    $TimedOut = $false
    $ExitCode = $null
    $StandardOutput = ''
    $StandardError = ''

    try {

        # Start the native process.
        $Started = $Process.Start()

        if (-not $Started) {
            throw "Unable to start native process."
        }

        # Prevent interactive input requests.
        $Process.StandardInput.Close()

        # Read both output streams asynchronously to
        # prevent process deadlocks caused by full buffers.
        $OutputTask = $Process.StandardOutput.ReadToEndAsync()
        $ErrorTask = $Process.StandardError.ReadToEndAsync()

        # Wait for the configured execution duration.
        if (-not $Process.WaitForExit($TimeoutSeconds * 1000)) {

            $TimedOut = $true

            # Terminate the local process and its descendants.
            if (-not $Process.HasExited) {
                try {
                    $Process.Kill($true)
                }
                catch [System.InvalidOperationException] {
                    if (-not $Process.HasExited) {
                        throw
                    }
                }
            }

            # Allow a bounded period for termination.
            if (-not $Process.WaitForExit(5000)) {
                throw "Native process termination failed."
            }
        }

        # Allow captured output streams to complete.
        $ReadTasks = [System.Threading.Tasks.Task[]]@(
            $OutputTask
            $ErrorTask
        )

        if (-not [System.Threading.Tasks.Task]::WaitAll(
            $ReadTasks,
            5000
        )) {
            throw "Native process output collection timed out."
        }

        $StandardOutput = $OutputTask.GetAwaiter().GetResult()
        $StandardError = $ErrorTask.GetAwaiter().GetResult()

        $ExitCode = $Process.ExitCode
    }
    finally {

        # Prevent abandoned local processes.
        try {
            if ($Started -and -not $Process.HasExited) {
                $Process.Kill($true)
                $null = $Process.WaitForExit(5000)
            }
        }
        finally {
            $Process.Dispose()
            $Timer.Stop()
        }
    }

    # Return the structured execution result.
    return [PSCustomObject]@{
        Success              = (
            -not $TimedOut -and $ExitCode -eq 0
        )
        TimedOut             = $TimedOut
        ExitCode             = $ExitCode
        StandardOutput       = $StandardOutput
        StandardError        = $StandardError
        TimeoutSeconds       = $TimeoutSeconds
        DurationMilliseconds = $Timer.ElapsedMilliseconds
    }
}

<#
.SYNOPSIS
    Generates a local application filesystem inventory.

.DESCRIPTION
    Enumerates eligible application files and directories,
    applies deployment exclusions, rejects reparse points
    and calculates SHA-256 checksums.

    Does not modify local or remote application files.

.OUTPUTS
    PSCustomObject containing inventory information,
    filesystem entries and enumeration errors.
#>
function Get-SKDeploymentInventory {

    [CmdletBinding()]
    param ()

    # Verify module initialization.
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }

    $Root = $script:DeploymentConfig.LocalApplication

    $Timer = [System.Diagnostics.Stopwatch]::StartNew()

    # Maintain inventory entries and enumeration errors.
    $Entries = [System.Collections.Generic.List[object]]::new()
    $Errors = [System.Collections.Generic.List[object]]::new()

    # Traverse directories explicitly to avoid following junctions.
    $Directories = [System.Collections.Generic.Stack[string]]::new()

    $FileCount = 0
    $DirectoryCount = 0
    $ExcludedCount = 0
    $TotalBytes = [long]0

    try {

        # Validate the application root and its ancestors.
        $Current = [System.IO.DirectoryInfo]::new($Root)

        while ($null -ne $Current) {

            if (-not $Current.Exists) {
                throw "Application directory does not exist: $($Current.FullName)"
            }

            if (
                $Current.Attributes -band
                [System.IO.FileAttributes]::ReparsePoint
            ) {
                throw "Reparse point rejected: $($Current.FullName)"
            }

            $Current = $Current.Parent
        }

        $Directories.Push($Root)

        while ($Directories.Count -gt 0) {

            $CurrentDirectory = $Directories.Pop()

            try {

                # Revalidate non-root directories before enumeration.
                if ($CurrentDirectory -ne $Root) {

                    $RelativeDirectory = [System.IO.Path]::GetRelativePath(
                        $Root,
                        $CurrentDirectory
                    ).Replace('\', '/')

                    $null = Resolve-SKDeploymentLocalPath `
                        -RelativePath $RelativeDirectory
                }

                $Children = @(
                    Get-ChildItem `
                        -LiteralPath $CurrentDirectory `
                        -Force `
                        -ErrorAction Stop
                )
            }
            catch {

                # An unreadable application root is not a partial inventory.
                if ($CurrentDirectory -eq $Root) {
                    throw
                }

                $Errors.Add([PSCustomObject]@{
                    Path    = $CurrentDirectory
                    Message = $_.Exception.Message
                })

                continue
            }

            foreach ($Item in $Children) {

                $RelativePath = [System.IO.Path]::GetRelativePath(
                    $Root,
                    $Item.FullName
                ).Replace('\', '/')

                try {

                    # Exclude configured paths.
                    if (Test-SKDeploymentExcluded -RelativePath $RelativePath) {

                        $ExcludedCount++
                        continue
                    }

                    # Reject symbolic links and junctions.
                    if (
                        $Item.Attributes -band
                        [System.IO.FileAttributes]::ReparsePoint
                    ) {
                        throw "Reparse point rejected."
                    }

                    # Validate the complete local path.
                    $LocalPath = Resolve-SKDeploymentLocalPath `
                        -RelativePath $RelativePath

                    # Record eligible directories.
                    if ($Item.PSIsContainer) {

                        $Entries.Add([PSCustomObject]@{
                            RelativePath     = $RelativePath
                            ObjectType       = 'DIRECTORY'
                            Size             = [long]0
                            LastWriteTimeUtc = $Item.LastWriteTimeUtc
                            SHA256           = $null
                        })

                        $DirectoryCount++

                        $Directories.Push($LocalPath)

                        continue
                    }

                    # Open the file without permitting concurrent writes.
                    $Stream = [System.IO.File]::Open(
                        $LocalPath,
                        [System.IO.FileMode]::Open,
                        [System.IO.FileAccess]::Read,
                        [System.IO.FileShare]::Read
                    )

                    try {

                        # Revalidate after acquiring the file handle.
                        $null = Resolve-SKDeploymentLocalPath `
                            -RelativePath $RelativePath

                        $Hash = (
                            Get-FileHash `
                                -InputStream $Stream `
                                -Algorithm SHA256
                        ).Hash.ToLowerInvariant()

                        $Size = $Stream.Length

                        $LastWriteTimeUtc = [System.IO.File]::GetLastWriteTimeUtc(
                            $LocalPath
                        )

                        $Entries.Add([PSCustomObject]@{
                            RelativePath     = $RelativePath
                            ObjectType       = 'FILE'
                            Size             = $Size
                            LastWriteTimeUtc = $LastWriteTimeUtc
                            SHA256           = $Hash
                        })

                        $FileCount++
                        $TotalBytes += $Size
                    }
                    finally {

                        $Stream.Dispose()
                    }
                }
                catch {

                    $Errors.Add([PSCustomObject]@{
                        Path    = $RelativePath
                        Message = $_.Exception.Message
                    })
                }
            }
        }
    }
    finally {

        $Timer.Stop()
    }

    # Return the completed inventory.
    return [PSCustomObject]@{
        ApplicationRoot      = $Root
        GeneratedUtc         = [DateTime]::UtcNow
        FileCount            = $FileCount
        DirectoryCount       = $DirectoryCount
        ExcludedCount        = $ExcludedCount
        TotalBytes           = $TotalBytes
        ErrorCount           = $Errors.Count
        Entries              = @(
            $Entries.ToArray() |
                Sort-Object RelativePath
        )
        Errors               = $Errors.ToArray()
        DurationMilliseconds = $Timer.ElapsedMilliseconds
        Success              = ($Errors.Count -eq 0)
    }
}

<#
.SYNOPSIS
    Resolves the synchronization state file path.

.DESCRIPTION
    Validates the configured state file location,
    workspace containment, parent directory existence,
    and filesystem reparse point protection.

    Does not create or modify the state file.

.OUTPUTS
    String containing the validated absolute state path.
#>
function Resolve-SKDeploymentStatePath {

    [CmdletBinding()]
    param ()

    # Verify module initialization.
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }

    $ConfiguredPath = [string]$script:DeploymentConfig.Config.paths.localState

    # Require a non-empty workspace-relative path.
    if ([string]::IsNullOrWhiteSpace($ConfiguredPath)) {
        throw "Synchronization state path is empty."
    }

    if ([System.IO.Path]::IsPathRooted($ConfiguredPath)) {
        throw "Synchronization state path must be relative."
    }

    # Reject unsafe path components.
    $NormalizedPath = $ConfiguredPath.Replace('\', '/')

    foreach ($Component in $NormalizedPath.Split('/')) {

        if (
            [string]::IsNullOrWhiteSpace($Component) -or
            $Component -in @('.', '..') -or
            $Component.EndsWith('.') -or
            $Component.EndsWith(' ') -or
            $Component.IndexOfAny(
                [System.IO.Path]::GetInvalidFileNameChars()
            ) -ge 0 -or
            $Component -match '^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³])(\.|$)'
        ) {
            throw "Invalid synchronization state path component."
        }
    }

    # Resolve the workspace and state file paths.
    $WorkspaceRoot = [System.IO.Path]::GetFullPath(
        $script:DeploymentConfig.WorkspaceRoot
    ).TrimEnd('\', '/')

    $StatePath = [System.IO.Path]::GetFullPath(
        (Join-Path $WorkspaceRoot $NormalizedPath)
    )

    $Comparison = [System.StringComparison]::OrdinalIgnoreCase

    # Enforce workspace containment.
    if (-not $StatePath.StartsWith(
        "$WorkspaceRoot\",
        $Comparison
    )) {
        throw "Synchronization state path is outside the workspace."
    }

    # Require the configured state directory.
    $StateRoot = [System.IO.Path]::GetFullPath(
        (Join-Path $WorkspaceRoot 'tmp/sync-state')
    ).TrimEnd('\', '/')

    if (-not $StatePath.StartsWith(
        "$StateRoot\",
        $Comparison
    )) {
        throw "Synchronization state path is outside the state directory."
    }

    # Reject application, staging and logging locations.
    foreach ($ProtectedDirectory in @(
        $script:DeploymentConfig.LocalApplication
        $script:DeploymentConfig.LocalStaging
        $script:DeploymentConfig.LocalLogs
    )) {

        $ProtectedRoot = [System.IO.Path]::GetFullPath(
            $ProtectedDirectory
        ).TrimEnd('\', '/')

        if (
            $StatePath.Equals($ProtectedRoot, $Comparison) -or
            $StatePath.StartsWith(
                "$ProtectedRoot\",
                $Comparison
            )
        ) {
            throw "Synchronization state path overlaps a protected directory."
        }
    }

    # Require a JSON state file.
    if ([System.IO.Path]::GetExtension($StatePath) -ne '.json') {
        throw "Synchronization state file must use the JSON extension."
    }

    # Validate the parent directory and all its ancestors.
    $ParentPath = [System.IO.Path]::GetDirectoryName($StatePath)

    $Current = [System.IO.DirectoryInfo]::new($ParentPath)

    while ($null -ne $Current) {

        if (-not $Current.Exists) {
            throw "State directory does not exist: $($Current.FullName)"
        }

        if (
            $Current.Attributes -band
            [System.IO.FileAttributes]::ReparsePoint
        ) {
            throw "State directory reparse point rejected: $($Current.FullName)"
        }

        $Current = $Current.Parent
    }

    # Validate the destination if an object already exists.
    $ExistingItem = Get-Item `
        -LiteralPath $StatePath `
        -Force `
        -ErrorAction SilentlyContinue

    if ($null -ne $ExistingItem) {

        if (
            $ExistingItem.Attributes -band
            [System.IO.FileAttributes]::ReparsePoint
        ) {
            throw "State file reparse point rejected."
        }

        if ($ExistingItem.PSIsContainer) {
            throw "Synchronization state destination is a directory."
        }
    }

    # Return the validated absolute state file path.
    return $StatePath
}

<#
.SYNOPSIS
    Creates an empty deployment synchronization state.

.DESCRIPTION
    Initializes a versioned synchronization state associated
    with the configured project and remote deployment target.

    No application entries are marked as synchronized.
    Does not create or modify any filesystem objects.

.OUTPUTS
    PSCustomObject containing an empty synchronization state.
#>
function New-SKDeploymentState {

    [CmdletBinding()]
    param ()

    # Verify module initialization.
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }

    # Validate the configured state storage location.
    $null = Resolve-SKDeploymentStatePath

    # Create the initial synchronization state.
    return [PSCustomObject]@{
        SchemaVersion     = 1
        ProjectName       = $script:DeploymentConfig.ProjectName
        RemoteHost        = $script:DeploymentConfig.Config.ssh.host
        RemoteApplication = $script:DeploymentConfig.RemoteApplication
        CreatedUtc        = [DateTime]::UtcNow.ToString('o')
        UpdatedUtc        = $null
        Entries           = [System.Collections.Generic.Dictionary[string, object]]::new(
            [System.StringComparer]::Ordinal
        )
    }
}

<#
.SYNOPSIS
    Validates a deployment synchronization state.

.DESCRIPTION
    Validates the state schema, project identity, remote
    destination, timestamps and synchronized entries.

    Throws an exception when invalid state data is detected.

.PARAMETER State
    Synchronization state object to validate.

.OUTPUTS
    Boolean True when the supplied state is valid.
#>
function Test-SKDeploymentState {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [PSCustomObject]$State
    )

    # Verify module initialization.
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }

    # Verify required state properties.
    $RequiredProperties = @(
        'SchemaVersion'
        'ProjectName'
        'RemoteHost'
        'RemoteApplication'
        'CreatedUtc'
        'UpdatedUtc'
        'Entries'
    )

    foreach ($Property in $RequiredProperties) {

        if ($null -eq $State.PSObject.Properties[$Property]) {
            throw "Missing synchronization state property: $Property"
        }
    }

    # Validate the supported schema version.
    if (
        ($State.SchemaVersion -isnot [int] -and
         $State.SchemaVersion -isnot [long]) -or
        $State.SchemaVersion -ne 1
    ) {
        throw "Unsupported synchronization state schema version."
    }

    # Validate project and deployment destination identity.
    if (
        $State.ProjectName -isnot [string] -or
        $State.ProjectName -cne $script:DeploymentConfig.ProjectName
    ) {
        throw "Synchronization state project identity mismatch."
    }

    if (
        $State.RemoteHost -isnot [string] -or
        $State.RemoteHost -cne $script:DeploymentConfig.Config.ssh.host
    ) {
        throw "Synchronization state remote host mismatch."
    }

    if (
        $State.RemoteApplication -isnot [string] -or
        $State.RemoteApplication -cne $script:DeploymentConfig.RemoteApplication
    ) {
        throw "Synchronization state remote application mismatch."
    }

    # Validate UTC timestamps.
    $Timestamps = @{}

    foreach ($Property in @('CreatedUtc', 'UpdatedUtc')) {

        $Value = $State.$Property

        if ($Property -eq 'UpdatedUtc' -and $null -eq $Value) {
            continue
        }

        if (
            $Value -isnot [string] -or
            -not $Value.EndsWith('Z')
        ) {
            throw "Invalid UTC timestamp: $Property"
        }

        $ParsedTimestamp = [DateTimeOffset]::MinValue

        $ValidTimestamp = [DateTimeOffset]::TryParseExact(
            $Value,
            "yyyy-MM-dd'T'HH:mm:ss.fffffff'Z'",
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::AssumeUniversal,
            [ref]$ParsedTimestamp
        )

        if (-not $ValidTimestamp) {
            throw "Invalid UTC timestamp: $Property"
        }

        $Timestamps[$Property] = $ParsedTimestamp
    }

    # Ensure the update timestamp follows state creation.
    if (
        $Timestamps.ContainsKey('UpdatedUtc') -and
        $Timestamps['UpdatedUtc'] -lt $Timestamps['CreatedUtc']
    ) {
        throw "Synchronization state update predates creation."
    }

    # Require dictionary-based synchronization entries.
    if ($State.Entries -isnot [System.Collections.IDictionary]) {
        throw "Invalid synchronization state entries collection."
    }

    # Populated states must have an update timestamp.
    if ($State.Entries.Count -gt 0 -and $null -eq $State.UpdatedUtc) {
        throw "Populated synchronization state has no update timestamp."
    }

    # Detect paths that would collide on Windows.
    $KnownPaths = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::OrdinalIgnoreCase
    )

    foreach ($RelativePath in $State.Entries.Keys) {

        # Require canonical relative paths.
        if (
            $RelativePath -isnot [string] -or
            [string]::IsNullOrWhiteSpace($RelativePath) -or
            $RelativePath.Contains('\') -or
            $RelativePath.EndsWith('/')
        ) {
            throw "Invalid synchronization state entry path."
        }

        if (-not $KnownPaths.Add($RelativePath)) {
            throw "Conflicting synchronization state path: $RelativePath"
        }

        # Apply existing deployment exclusions.
        if (Test-SKDeploymentExcluded -RelativePath $RelativePath) {
            throw "Excluded synchronization state entry: $RelativePath"
        }

        # Apply existing local and remote path validation.
        $null = Resolve-SKDeploymentLocalPath `
            -RelativePath $RelativePath

        $null = Resolve-SKDeploymentRemotePath `
            -RelativePath $RelativePath

        $Entry = $State.Entries[$RelativePath]

        if ($Entry -isnot [System.Collections.IDictionary]) {
            throw "Invalid synchronization state entry: $RelativePath"
        }

        if (-not $Entry.Contains('ObjectType')) {
            throw "Missing entry object type: $RelativePath"
        }

        # Validate metadata according to the filesystem object type.
        switch -CaseSensitive ($Entry['ObjectType']) {

            'DIRECTORY' {

                if ($Entry.Count -ne 1) {
                    throw "Unexpected directory metadata: $RelativePath"
                }
            }

            'FILE' {

                if (
                    $Entry.Count -ne 3 -or
                    -not $Entry.Contains('Size') -or
                    -not $Entry.Contains('SHA256')
                ) {
                    throw "Incomplete file metadata: $RelativePath"
                }

                $Size = $Entry['Size']
                $Hash = $Entry['SHA256']

                if (
                    ($Size -isnot [int] -and
                     $Size -isnot [long]) -or
                    $Size -lt 0
                ) {
                    throw "Invalid file size: $RelativePath"
                }

                if (
                    $Hash -isnot [string] -or
                    $Hash -cnotmatch '^[a-f0-9]{64}\z'
                ) {
                    throw "Invalid SHA-256 checksum: $RelativePath"
                }
            }

            default {
                throw "Unsupported state entry object type: $RelativePath"
            }
        }
    }

    return $true
}

<#
.SYNOPSIS
    Atomically saves deployment synchronization state.

.DESCRIPTION
    Validates the supplied state, serializes it to UTF-8
    JSON, writes and verifies a temporary file, and
    atomically installs the completed state file.

    Preserves the previous state until replacement.

.PARAMETER State
    Valid synchronization state object to persist.

.OUTPUTS
    PSCustomObject containing state save metadata.
#>
function Save-SKDeploymentState {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [PSCustomObject]$State
    )

    $TransactionMutex = Enter-SKDeploymentTransactionLock
    try {

        # Verify module initialization.
        if ($null -eq $script:DeploymentConfig) {
            throw "Deployment module has not been initialized."
        }

        $Timer = [System.Diagnostics.Stopwatch]::StartNew()

        $TemporaryPath = $null
        $TemporaryCreated = $false

        try {

            # Validate the synchronization state.
            $null = Test-SKDeploymentState -State $State

            # Resolve the secure state destination.
            $StatePath = Resolve-SKDeploymentStatePath

            $StateDirectory = [System.IO.Path]::GetDirectoryName(
                $StatePath
            )

            # Serialize the validated state.
            $Json = $State | ConvertTo-Json `
                -Depth 20 `
                -ErrorAction Stop

            $Json += "`n"

            # Encode JSON as UTF-8 without BOM.
            $Encoding = [System.Text.UTF8Encoding]::new($false)

            $Bytes = $Encoding.GetBytes($Json)

            # Calculate the expected content checksum.
            $ExpectedHash = [System.Convert]::ToHexString(
                [System.Security.Cryptography.SHA256]::HashData($Bytes)
            ).ToLowerInvariant()

            # Generate a unique temporary filename.
            $TemporaryName = (
                ".deployment-state-" +
                [guid]::NewGuid().ToString('N') +
                ".tmp"
            )

            $TemporaryPath = Join-Path `
                $StateDirectory `
                $TemporaryName

            # Revalidate the state destination before writing.
            $null = Resolve-SKDeploymentStatePath

            # Create a new temporary file without overwriting
            # any existing filesystem object.
            $Stream = [System.IO.File]::Open(
                $TemporaryPath,
                [System.IO.FileMode]::CreateNew,
                [System.IO.FileAccess]::ReadWrite,
                [System.IO.FileShare]::None
            )

            $TemporaryCreated = $true

            try {

                # Write the complete serialized state.
                $Stream.Write(
                    $Bytes,
                    0,
                    $Bytes.Length
                )

                # Flush buffered data to the storage device.
                $Stream.Flush($true)

                # Verify the written file size.
                if ($Stream.Length -ne $Bytes.Length) {
                    throw "Temporary state file size mismatch."
                }

                # Independently verify the written content.
                $Stream.Position = 0

                $ActualHash = (
                    Get-FileHash `
                        -InputStream $Stream `
                        -Algorithm SHA256
                ).Hash.ToLowerInvariant()

                if ($ActualHash -cne $ExpectedHash) {
                    throw "Temporary state file checksum mismatch."
                }
            }
            finally {

                $Stream.Dispose()
            }

            # Revalidate the destination immediately before
            # installing the temporary state file.
            $VerifiedPath = Resolve-SKDeploymentStatePath

            if ($VerifiedPath -cne $StatePath) {
                throw "Synchronization state destination changed."
            }

            # Verify the temporary filesystem object.
            $TemporaryItem = Get-Item `
                -LiteralPath $TemporaryPath `
                -Force

            if (
                $TemporaryItem.PSIsContainer -or
                ($TemporaryItem.Attributes -band
                 [System.IO.FileAttributes]::ReparsePoint)
            ) {
                throw "Invalid temporary synchronization state file."
            }

            # Atomically replace an existing state file.
            if ([System.IO.File]::Exists($StatePath)) {

                # Pass an actual null string to the .NET method.
                # No backup file is requested.
                [System.IO.File]::Replace(
                    $TemporaryPath,
                    $StatePath,
                    [System.Management.Automation.Language.NullString]::Value
                )
            }
            else {

                # Install the initial state without overwriting
                # an unexpectedly created destination.
                [System.IO.File]::Move(
                    $TemporaryPath,
                    $StatePath
                )
            }

            $TemporaryCreated = $false

            # Verify the installed state file.
            $null = Resolve-SKDeploymentStatePath

            $InstalledHash = (
                Get-FileHash `
                    -LiteralPath $StatePath `
                    -Algorithm SHA256
            ).Hash.ToLowerInvariant()

            if ($InstalledHash -cne $ExpectedHash) {
                throw "Installed synchronization state checksum mismatch."
            }

            $Timer.Stop()

            return [PSCustomObject]@{
                StatePath            = $StatePath
                SchemaVersion        = $State.SchemaVersion
                EntryCount           = $State.Entries.Count
                Size                 = $Bytes.Length
                SHA256               = $InstalledHash
                DurationMilliseconds = $Timer.ElapsedMilliseconds
                Success              = $true
            }
        }
        finally {

            # Remove an incomplete temporary state file.
            if (
                $TemporaryCreated -and
                $null -ne $TemporaryPath
            ) {

                try {

                    $null = Resolve-SKDeploymentStatePath

                    $TemporaryItem = Get-Item `
                        -LiteralPath $TemporaryPath `
                        -Force `
                        -ErrorAction SilentlyContinue

                    if (
                        $null -ne $TemporaryItem -and
                        -not $TemporaryItem.PSIsContainer -and
                        -not ($TemporaryItem.Attributes -band
                              [System.IO.FileAttributes]::ReparsePoint)
                    ) {

                        Remove-Item `
                            -LiteralPath $TemporaryPath `
                            -Force `
                            -ErrorAction Stop
                    }
                }
                catch {

                    Write-SKDeploymentLog `
                        -Message "Temporary state cleanup failed: $($_.Exception.Message)" `
                        -Level WARNING
                }
            }

            $Timer.Stop()
        }
    }
    finally {
        try { $TransactionMutex.ReleaseMutex() }
        finally { $TransactionMutex.Dispose() }
    }
}

<#
.SYNOPSIS
    Loads persistent deployment synchronization state.

.DESCRIPTION
    Resolves the secure state path, reads the saved JSON,
    reconstructs the synchronization state and validates
    its schema, identity and entries.

    Returns an empty in-memory state when no state file
    exists.

    Rejects invalid or corrupted state files without
    modifying their contents.

.OUTPUTS
    PSCustomObject containing the synchronization state.
#>
function Get-SKDeploymentState {

    [CmdletBinding()]
    param ()

    # Verify module initialization.
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }

    # Resolve the secure synchronization state path.
    $StatePath = Resolve-SKDeploymentStatePath

    # Initialize an empty state when no saved state exists.
    if (-not (Test-Path -LiteralPath $StatePath)) {

        return New-SKDeploymentState
    }

    try {

        # Open the state file without permitting concurrent writes.
        $Stream = [System.IO.File]::Open(
            $StatePath,
            [System.IO.FileMode]::Open,
            [System.IO.FileAccess]::Read,
            [System.IO.FileShare]::Read
        )

        try {

            # Revalidate the destination after opening the file.
            $VerifiedPath = Resolve-SKDeploymentStatePath

            if ($VerifiedPath -cne $StatePath) {
                throw "Synchronization state path changed."
            }

            # Require valid UTF-8 encoding.
            $Encoding = [System.Text.UTF8Encoding]::new(
                $false,
                $true
            )

            # Read the complete state while retaining the file lock.
            $Reader = [System.IO.StreamReader]::new(
                $Stream,
                $Encoding,
                $false,
                4096,
                $true
            )

            try {

                $Json = $Reader.ReadToEnd()
            }
            finally {

                $Reader.Dispose()
            }
        }
        finally {

            $Stream.Dispose()
        }

        # Reject empty synchronization state files.
        if ([string]::IsNullOrWhiteSpace($Json)) {
            throw "Synchronization state file is empty."
        }

        # Validate strict JSON syntax and duplicate properties.
        $null = Test-SKDeploymentStateJson -Json $Json

        # Parse JSON while preserving timestamp strings.
        $Document = ConvertFrom-Json `
            -InputObject $Json `
            -AsHashtable `
            -DateKind String `
            -Depth 20 `
            -NoEnumerate `
            -ErrorAction Stop

        # Require a JSON object as the root document.
        if ($Document -isnot [System.Collections.IDictionary]) {
            throw "Invalid synchronization state JSON structure."
        }

        # Verify required state properties.
        $RequiredProperties = @(
            'SchemaVersion'
            'ProjectName'
            'RemoteHost'
            'RemoteApplication'
            'CreatedUtc'
            'UpdatedUtc'
            'Entries'
        )

        foreach ($Property in $RequiredProperties) {

            if (-not ($Document.Keys -ccontains $Property)) {
                throw "Missing synchronization state property: $Property"
            }
        }

        # Reject unexpected root metadata.
        if ($Document.Count -ne $RequiredProperties.Count) {
            throw "Unexpected synchronization state properties."
        }

        # Require dictionary-based synchronization entries.
        if ($Document['Entries'] -isnot [System.Collections.IDictionary]) {
            throw "Invalid synchronization state entries collection."
        }

        # Reconstruct the case-sensitive entries dictionary.
        $Entries = [System.Collections.Generic.Dictionary[string, object]]::new(
            [System.StringComparer]::Ordinal
        )

        foreach ($RelativePath in $Document['Entries'].Keys) {

            $Entries.Add(
                $RelativePath,
                $Document['Entries'][$RelativePath]
            )
        }

        # Reconstruct the synchronization state object.
        $State = [PSCustomObject]@{
            SchemaVersion     = $Document['SchemaVersion']
            ProjectName       = $Document['ProjectName']
            RemoteHost        = $Document['RemoteHost']
            RemoteApplication = $Document['RemoteApplication']
            CreatedUtc        = $Document['CreatedUtc']
            UpdatedUtc        = $Document['UpdatedUtc']
            Entries           = $Entries
        }

        # Validate all reconstructed state metadata.
        $null = Test-SKDeploymentState -State $State

        return $State
    }
    catch {

        throw "Synchronization state loading failed: $($_.Exception.Message)"
    }
}

<#
.SYNOPSIS
    Validates synchronization state JSON documents.

.DESCRIPTION
    Validates strict JSON syntax, rejects duplicate
    property names at every nesting level, and
    requires a JSON object as the root document.

.PARAMETER Json
    Raw JSON document to validate.

.OUTPUTS
    Boolean True when the document is valid.
#>
function Test-SKDeploymentStateJson {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Json
    )

    # Reject empty documents.
    if ([string]::IsNullOrWhiteSpace($Json)) {
        throw "Synchronization state JSON is empty."
    }

    $Document = $null

    try {

        # Configure strict JSON parsing.
        $Options = [System.Text.Json.JsonDocumentOptions]::new()

        $Options.AllowTrailingCommas = $false

        $Options.CommentHandling = (
            [System.Text.Json.JsonCommentHandling]::Disallow
        )

        $Options.MaxDepth = 20

        # Parse the raw JSON document.
        $Document = [System.Text.Json.JsonDocument]::Parse(
            $Json,
            $Options
        )

        # Require a JSON object as the document root.
        if (
            $Document.RootElement.ValueKind -ne
            [System.Text.Json.JsonValueKind]::Object
        ) {
            throw "Synchronization state JSON root must be an object."
        }

        # Traverse the entire JSON document.
        $Elements = [System.Collections.Generic.Stack[System.Text.Json.JsonElement]]::new()

        $Elements.Push($Document.RootElement)

        while ($Elements.Count -gt 0) {

            $Element = $Elements.Pop()

            switch ($Element.ValueKind) {

                ([System.Text.Json.JsonValueKind]::Object) {

                    # Reject duplicate or conflicting property names.
                    $PropertyNames = [System.Collections.Generic.HashSet[string]]::new(
                        [System.StringComparer]::OrdinalIgnoreCase
                    )

                    foreach ($Property in $Element.EnumerateObject()) {

                        if (-not $PropertyNames.Add($Property.Name)) {
                            throw "Duplicate or conflicting JSON property: $($Property.Name)"
                        }

                        $Elements.Push($Property.Value)
                    }
                }

                ([System.Text.Json.JsonValueKind]::Array) {

                    # Inspect objects nested within arrays.
                    foreach ($Child in $Element.EnumerateArray()) {

                        $Elements.Push($Child)
                    }
                }
            }
        }

        return $true
    }
    catch {

        throw "Synchronization state JSON validation failed: $($_.Exception.Message)"
    }
    finally {

        if ($null -ne $Document) {
            $Document.Dispose()
        }
    }
}

<#
.SYNOPSIS
    Updates persistent synchronization state after deployment.

.DESCRIPTION
    Records verified metadata returned by a successful
    deployment operation and atomically saves the state.

    Skipped deployments do not modify synchronization state.

.PARAMETER State
    Current synchronization state object.

.PARAMETER DeploymentResult
    Result returned by the deployment mechanism.

.OUTPUTS
    PSCustomObject containing state update information.
#>
function Update-SKDeploymentState {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [PSCustomObject]$State,

        [Parameter(Mandatory)]
        [PSCustomObject]$DeploymentResult
    )

    $TransactionMutex = Enter-SKDeploymentTransactionLock
    try {

        # Validate the current synchronization state.
        $null = Test-SKDeploymentState -State $State

        # Never record unsuccessful deployments.
        if ($DeploymentResult.Success -ne $true) {
            throw "Cannot record an unsuccessful deployment."
        }

        # Preserve state when deployment was skipped.
        if ($DeploymentResult.Status -ceq 'SKIPPED') {

            return [PSCustomObject]@{
                Status       = 'SKIPPED'
                RelativePath = $DeploymentResult.RelativePath
                EntryCount   = $State.Entries.Count
                Success      = $true
            }
        }

        if ($DeploymentResult.Status -cne 'DEPLOYED') {
            throw "Unexpected deployment result status."
        }

        $RelativePath = $DeploymentResult.RelativePath

        # Validate the deployment destination.
        $ExpectedRemotePath = Resolve-SKDeploymentRemotePath `
            -RelativePath $RelativePath

        if ($DeploymentResult.RemotePath -cne $ExpectedRemotePath) {
            throw "Deployment result remote path mismatch."
        }

        # Build state metadata from the verified deployment result.
        switch -CaseSensitive ($DeploymentResult.ObjectType) {

            'FILE' {

                $Entry = @{
                    ObjectType = 'FILE'
                    Size       = $DeploymentResult.Size
                    SHA256     = $DeploymentResult.SHA256
                }
            }

            'DIRECTORY' {

                $Entry = @{
                    ObjectType = 'DIRECTORY'
                }
            }

            default {

                throw "Unsupported deployment result object type."
            }
        }

        # Reject stale state supplied by a separate manual caller. Managed
        # transactions hold the lock from the initial read through this write.
        if (Test-Path -LiteralPath (Resolve-SKDeploymentStatePath)) {
            $Persisted = Get-SKDeploymentState
            if ($State.CreatedUtc -cne $Persisted.CreatedUtc -or
                $State.UpdatedUtc -cne $Persisted.UpdatedUtc) {
                throw "Synchronization state is stale; reload it and repeat a tracked deployment inside a transaction."
            }
        }

        # Preserve the previous state in case saving fails.
        $PreviousUpdatedUtc = $State.UpdatedUtc

        $PreviousEntries = [System.Collections.Generic.Dictionary[string, object]]::new(
            $State.Entries,
            [System.StringComparer]::Ordinal
        )

        try {

            # Remove previous capitalization variants.
            foreach ($ExistingPath in @($State.Entries.Keys)) {

                if (
                    $ExistingPath -ieq $RelativePath -and
                    $ExistingPath -cne $RelativePath
                ) {

                    $null = $State.Entries.Remove($ExistingPath)
                }
            }

            # Record the successfully deployed object.
            $State.Entries[$RelativePath] = $Entry

            $State.UpdatedUtc = [DateTime]::UtcNow.ToString('o')

            # Validate and atomically persist the updated state.
            $SaveResult = Save-SKDeploymentState -State $State
        }
        catch {

            # Restore the previous in-memory state.
            $State.Entries = $PreviousEntries
            $State.UpdatedUtc = $PreviousUpdatedUtc

            throw
        }

        # Clear only after the installed state was independently verified by Save.
        # A failure here leaves a conservative recovery candidate.
        if ($null -ne $DeploymentResult.PSObject.Properties['RecoveryTracked'] -and
            $DeploymentResult.RecoveryTracked -eq $true) {
            Clear-SKDeploymentRecoveryMarker -RelativePath $RelativePath
        }

        return [PSCustomObject]@{
            Status               = 'UPDATED'
            RelativePath         = $RelativePath
            ObjectType           = $DeploymentResult.ObjectType
            EntryCount           = $State.Entries.Count
            StatePath            = $SaveResult.StatePath
            SHA256               = $SaveResult.SHA256
            DurationMilliseconds = $SaveResult.DurationMilliseconds
            Success              = $true
        }
    }
    finally {
        try { $TransactionMutex.ReleaseMutex() }
        finally { $TransactionMutex.Dispose() }
    }
}


# Recovery markers are independent of the state schema. Each marker is
# installed atomically before remote mutation and survives process restart.
# Managed writers hold the workspace transaction lock.
function Get-SKDeploymentRecoveryMarkerPath {
    param ([Parameter(Mandatory)][string]$RelativePath)

    $StatePath = Resolve-SKDeploymentStatePath
    $Hash = [Convert]::ToHexString(
        [Security.Cryptography.SHA256]::HashData(
            [Text.Encoding]::UTF8.GetBytes($RelativePath)
        )
    ).ToLowerInvariant()
    return "$StatePath.recovery-$Hash.json"
}

function Read-SKDeploymentRecoveryMarker {
    param ([Parameter(Mandatory)][string]$Path)

    $Item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($Item -isnot [IO.FileInfo] -or
        ($Item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Unsafe deployment recovery marker: $Path"
    }
    $Stream = [IO.File]::Open($Path, [IO.FileMode]::Open,
        [IO.FileAccess]::Read, [IO.FileShare]::Read)
    try {
        if ($Stream.Length -gt 65536) {
            throw "Deployment recovery marker is too large."
        }
        $Reader = [IO.StreamReader]::new($Stream,
            [Text.UTF8Encoding]::new($false, $true), $false, 4096, $true)
        try { $Json = $Reader.ReadToEnd() }
        finally { $Reader.Dispose() }
    }
    finally { $Stream.Dispose() }

    $null = Test-SKDeploymentStateJson -Json $Json
    $Record = ConvertFrom-Json -InputObject $Json -AsHashtable -DateKind String -NoEnumerate
    if ($Record -isnot [Collections.IDictionary] -or $Record.Count -ne 4) {
        throw "Invalid deployment recovery marker structure."
    }
    foreach ($Key in @('RelativePath', 'ProjectName', 'RemoteHost', 'RemoteApplication')) {
        if ($Key -cnotin $Record.Keys -or $Record[$Key] -isnot [string] -or
            [string]::IsNullOrWhiteSpace($Record[$Key])) {
            throw "Invalid deployment recovery marker field: $Key"
        }
    }
    if ($Record.ProjectName -cne $script:DeploymentConfig.ProjectName -or
        $Record.RemoteHost -cne $script:DeploymentConfig.Config.ssh.host -or
        $Record.RemoteApplication -cne $script:DeploymentConfig.RemoteApplication) {
        throw "Deployment recovery marker target identity mismatch."
    }
    # Validate path syntax even if the current rules now exclude the path.
    $null = Test-SKDeploymentExcluded -RelativePath $Record.RelativePath
    if ($Record.RelativePath.Contains('\') -or
        (Get-SKDeploymentRecoveryMarkerPath -RelativePath $Record.RelativePath) -cne $Path) {
        throw "Deployment recovery marker path mismatch."
    }
    return $Record.RelativePath
}

function Get-SKDeploymentRecoveryPaths {
    $StatePath = Resolve-SKDeploymentStatePath
    $Parent = [IO.Path]::GetDirectoryName($StatePath)
    $Prefix = [IO.Path]::GetFileName($StatePath) + '.recovery-'
    foreach ($Item in Get-ChildItem -LiteralPath $Parent -Force -ErrorAction Stop) {
        if ($Item.Name.StartsWith($Prefix, [StringComparison]::OrdinalIgnoreCase)) {
            Read-SKDeploymentRecoveryMarker -Path $Item.FullName
        }
    }
}

function Set-SKDeploymentRecoveryMarker {
    param ([Parameter(Mandatory)][string]$RelativePath)

    $Path = Get-SKDeploymentRecoveryMarkerPath -RelativePath $RelativePath
    if (Test-Path -LiteralPath $Path) {
        if ((Read-SKDeploymentRecoveryMarker -Path $Path) -cne $RelativePath) {
            throw "Deployment recovery marker identity mismatch."
        }
        return
    }
    $Record = [ordered]@{
        RelativePath = $RelativePath
        ProjectName = $script:DeploymentConfig.ProjectName
        RemoteHost = $script:DeploymentConfig.Config.ssh.host
        RemoteApplication = $script:DeploymentConfig.RemoteApplication
    }
    $Bytes = [Text.UTF8Encoding]::new($false).GetBytes(
        ($Record | ConvertTo-Json -Compress) + "`n"
    )
    $Temp = Join-Path ([IO.Path]::GetDirectoryName($Path)) (
        '.deployment-recovery-' + [guid]::NewGuid().ToString('N') + '.tmp'
    )
    $Created = $false
    try {
        $Stream = [IO.File]::Open($Temp, [IO.FileMode]::CreateNew,
            [IO.FileAccess]::Write, [IO.FileShare]::None)
        $Created = $true
        try {
            $Stream.Write($Bytes, 0, $Bytes.Length)
            $Stream.Flush($true)
        }
        finally { $Stream.Dispose() }
        $null = Resolve-SKDeploymentStatePath
        [IO.File]::Move($Temp, $Path)
        $Created = $false
        if ((Read-SKDeploymentRecoveryMarker -Path $Path) -cne $RelativePath) {
            throw "Deployment recovery marker verification failed."
        }
    }
    finally {
        if ($Created) { [IO.File]::Delete($Temp) }
    }
}

function Clear-SKDeploymentRecoveryMarker {
    param ([Parameter(Mandatory)][string]$RelativePath)

    $Path = Get-SKDeploymentRecoveryMarkerPath -RelativePath $RelativePath
    if ((Read-SKDeploymentRecoveryMarker -Path $Path) -cne $RelativePath) {
        throw "Deployment recovery marker identity mismatch."
    }
    [IO.File]::Delete($Path)
    if (Test-Path -LiteralPath $Path) {
        throw "Deployment recovery marker removal failed."
    }
}

<#
.SYNOPSIS
    Identifies application entries requiring synchronization.

.DESCRIPTION
    Compares the current local application inventory against
    the last successfully persisted synchronization state.

    Identifies new files, modified files, new directories
    and filesystem object type changes.

    Local deletions are reported but never propagated.

.PARAMETER State
    Current persistent synchronization state.

.OUTPUTS
    PSCustomObject containing synchronization differences.
#>
function Get-SKDeploymentChanges {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [PSCustomObject]$State
    )

    # Validate the current synchronization state.
    $null = Test-SKDeploymentState -State $State

    $Timer = [System.Diagnostics.Stopwatch]::StartNew()

    # Generate the current local application inventory.
    $Inventory = Get-SKDeploymentInventory

    # Isolate failed inventory paths. The root remains a fatal prerequisite.
    # Do not deploy an unreadable directory or anything beneath it.
    $BlockedPaths = [System.Collections.Generic.List[string]]::new()
    foreach ($InventoryError in $Inventory.Errors) {
        $ErrorPath = [string]$InventoryError.Path
        if ([IO.Path]::IsPathRooted($ErrorPath)) {
            $ErrorPath = [IO.Path]::GetRelativePath(
                $Inventory.ApplicationRoot, $ErrorPath
            )
        }
        $ErrorPath = $ErrorPath.Replace('\', '/')
        if ([string]::IsNullOrWhiteSpace($ErrorPath) -or
            $ErrorPath -eq '.' -or $ErrorPath -eq '..' -or
            $ErrorPath.StartsWith('../', [StringComparison]::Ordinal)) {
            throw "Application inventory error cannot be safely isolated."
        }
        $BlockedPaths.Add($ErrorPath)
    }

    $RecoveryPaths = [System.Collections.Generic.HashSet[string]]::new(
        [StringComparer]::Ordinal
    )
    foreach ($Path in Get-SKDeploymentRecoveryPaths) {
        $null = $RecoveryPaths.Add($Path)
    }

    $Changes = [System.Collections.Generic.List[object]]::new()

    $Deleted = [System.Collections.Generic.List[string]]::new()

    $LocalPaths = [System.Collections.Generic.HashSet[string]]::new(
        [System.StringComparer]::Ordinal
    )

    $Unchanged = 0

    foreach ($Entry in $Inventory.Entries) {

        $RelativePath = $Entry.RelativePath

        $Blocked = $false
        foreach ($BlockedPath in $BlockedPaths) {
            if ($RelativePath -ieq $BlockedPath -or
                $RelativePath.StartsWith(
                    "$BlockedPath/", [StringComparison]::OrdinalIgnoreCase
                )) {
                $Blocked = $true
                break
            }
        }
        if ($Blocked) { continue }

        $null = $LocalPaths.Add($RelativePath)

        $Reason = $null

        # A pending remote outcome overrides an otherwise matching state.
        if ($RecoveryPaths.Contains($RelativePath)) {
            $Reason = 'RECOVERY_PENDING'
        }
        # Identify previously unsynchronized entries.
        elseif (-not $State.Entries.ContainsKey($RelativePath)) {

            $Reason = 'NEW'

        }
        else {

            $Previous = $State.Entries[$RelativePath]

            # Detect filesystem object type changes.
            if ($Previous['ObjectType'] -cne $Entry.ObjectType) {

                $Reason = 'TYPE_CHANGED'

            }
            elseif ($Entry.ObjectType -ceq 'FILE') {

                # Detect changes in file contents.
                if (
                    $Previous['SHA256'] -cne $Entry.SHA256 -or
                    $Previous['Size'] -ne $Entry.Size
                ) {

                    $Reason = 'MODIFIED'
                }
            }
        }

        # Record entries requiring deployment.
        if ($null -ne $Reason) {

            $Changes.Add([PSCustomObject]@{
                RelativePath = $RelativePath
                ObjectType   = $Entry.ObjectType
                Reason       = $Reason
                Size         = $Entry.Size
                SHA256       = $Entry.SHA256
            })
        }
        else {

            $Unchanged++
        }
    }

    # Only a complete inventory can establish absence. Defer all deletion
    # classification on a partial scan; never propagate remote deletions.
    if ($Inventory.Success) {
        foreach ($RelativePath in $State.Entries.Keys) {
            if (-not $LocalPaths.Contains($RelativePath)) {
                $Deleted.Add($RelativePath)
            }
        }
    }

    # Process directories before files and parents before children.
    $OrderedChanges = @(
        $Changes.ToArray() |
            Sort-Object `
                @{ Expression = {
                    if ($_.ObjectType -ceq 'DIRECTORY') {
                        0
                    }
                    else {
                        1
                    }
                }},
                @{ Expression = {
                    ($_.RelativePath -split '/').Count
                }},
                RelativePath
    )

    $Timer.Stop()

    return [PSCustomObject]@{
        InventoryCount       = $Inventory.Entries.Count
        StateEntryCount      = $State.Entries.Count
        UnchangedCount       = $Unchanged
        ChangeCount          = $Changes.Count
        DeletedCount         = $Deleted.Count
        Changes              = $OrderedChanges
        Deleted              = $Deleted.ToArray()
        InventoryErrorCount  = $Inventory.ErrorCount
        InventoryErrors      = $Inventory.Errors
        DeletionScanComplete = $Inventory.Success
        DurationMilliseconds = $Timer.ElapsedMilliseconds
        Success              = $Inventory.Success
    }
}

<#
.SYNOPSIS
    Reconciles unsynchronized application changes.

.DESCRIPTION
    Identifies local application changes, deploys eligible
    files and directories, and persists verified deployment
    results.

    Failed deployments remain eligible for subsequent
    reconciliation attempts.

    Local deletions are never propagated.

.PARAMETER State
    Current persistent synchronization state.

.OUTPUTS
    PSCustomObject containing reconciliation results.
#>
function Invoke-SKDeploymentReconciliation {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory)]
        [PSCustomObject]$State
    )

    $TransactionMutex = Enter-SKDeploymentTransactionLock
    try {

        $Timer = [System.Diagnostics.Stopwatch]::StartNew()

        # Read the authoritative persisted state after acquiring the lock.
        $null = Test-SKDeploymentState -State $State
        if (Test-Path -LiteralPath (Resolve-SKDeploymentStatePath)) {
            $Persisted = Get-SKDeploymentState
            $State.Entries = $Persisted.Entries
            $State.CreatedUtc = $Persisted.CreatedUtc
            $State.UpdatedUtc = $Persisted.UpdatedUtc
        }

        # Identify outstanding synchronization changes.
        $Comparison = Get-SKDeploymentChanges -State $State

        $Deployed = 0
        $Skipped = 0
        $Failed = 0

        $Errors = [System.Collections.Generic.List[object]]::new()

        # Report inventory failures independently of deployment failures.
        foreach ($InventoryError in $Comparison.InventoryErrors) {
            $Errors.Add([PSCustomObject]@{
                RelativePath = $InventoryError.Path
                Message      = $InventoryError.Message
                Stage        = 'INVENTORY'
            })
            Write-SKDeploymentLog `
                -Message "INVENTORY-FAILED | $($InventoryError.Path) | $($InventoryError.Message)" `
                -Level ERROR
        }

        if ($Comparison.ChangeCount -gt 0) {

            Write-SKDeploymentLog `
                -Message "Reconciliation started: $($Comparison.ChangeCount) pending changes."

        }

        foreach ($Change in $Comparison.Changes) {

            $RelativePath = $Change.RelativePath

            try {

                Write-SKDeploymentLog `
                    -Message "RECONCILING | $($Change.Reason) | $RelativePath"

                # Deploy the current local object.
                $Result = Invoke-SKDeploymentWithRetry `
                    -RelativePath $RelativePath `
                    -TrackRecovery

                if (-not $Result.Success) {

                    throw "Reconciliation deployment was unsuccessful."
                }

                switch -CaseSensitive ($Result.Status) {

                    'DEPLOYED' {

                        # Persist verified deployment metadata.
                        $null = Update-SKDeploymentState `
                            -State $State `
                            -DeploymentResult $Result

                        $Deployed++

                        Write-SKDeploymentLog `
                            -Message "RECONCILED | $RelativePath" `
                            -Level SUCCESS
                    }

                    'SKIPPED' {

                        $Skipped++

                        Write-SKDeploymentLog `
                            -Message "RECONCILIATION-SKIPPED | $RelativePath | $($Result.Reason)"
                    }

                    default {

                        throw "Unexpected reconciliation deployment status."
                    }
                }
            }
            catch {

                $Failed++

                $Errors.Add([PSCustomObject]@{
                    RelativePath = $RelativePath
                    Message      = $_.Exception.Message
                })

                Write-SKDeploymentLog `
                    -Message "RECONCILIATION-FAILED | $RelativePath | $($_.Exception.Message)" `
                    -Level ERROR

                # A state replacement may have succeeded before an exception.
                # Never continue with the stale in-memory entries. If loading
                # fails, abort the pass without further remote mutations.
                $Persisted = Get-SKDeploymentState
                $State.Entries = $Persisted.Entries
                $State.CreatedUtc = $Persisted.CreatedUtc
                $State.UpdatedUtc = $Persisted.UpdatedUtc
            }
        }

        $Timer.Stop()

        if ($Comparison.ChangeCount -gt 0) {

            Write-SKDeploymentLog `
                -Message "Reconciliation completed: Deployed=$Deployed, Skipped=$Skipped, Failed=$Failed."

        }

        return [PSCustomObject]@{
            CandidateCount       = $Comparison.ChangeCount
            DeployedCount        = $Deployed
            SkippedCount         = $Skipped
            FailedCount          = $Failed
            UnchangedCount       = $Comparison.UnchangedCount
            DeletedCount         = $Comparison.DeletedCount
            StateEntryCount      = $State.Entries.Count
            InventoryErrorCount  = $Comparison.InventoryErrorCount
            DeletionScanComplete = $Comparison.DeletionScanComplete
            Errors               = $Errors.ToArray()
            DurationMilliseconds = $Timer.ElapsedMilliseconds
            Scope                = 'RECONCILIATION_PASS'
            RemoteAuditPerformed = $false
            Success              = ($Failed -eq 0 -and $Skipped -eq 0 -and $Comparison.Success)
        }
    }
    finally {
        try { $TransactionMutex.ReleaseMutex() }
        finally { $TransactionMutex.Dispose() }
    }
}

<#
.SYNOPSIS
    Retrieves the current SK Auto Deployment package version.

.DESCRIPTION
    Reads the centralized SK-Deployment.version file located
    alongside the deployment module.

    Validates the version against the supported
    MAJOR.MINOR.PATCH version format.

    The package version is independent of the persistent
    synchronization state schema version.

.OUTPUTS
    System.String

.EXAMPLE
    Get-SKDeploymentVersion
#>
function Get-SKDeploymentVersion {

    [CmdletBinding()]
    param ()

    # Resolve the deployment-specific version file.
    $VersionPath = Join-Path $PSScriptRoot 'SK-Deployment.version'

    # Verify that the version file exists.
    if (-not (Test-Path -LiteralPath $VersionPath -PathType Leaf)) {

        throw "Package version file missing: $VersionPath"
    }

    # Read the current package version.
    $Version = [System.IO.File]::ReadAllText(
        $VersionPath
    ).Trim()

    # Validate the supported semantic version format.
    $VersionPattern = '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'

    if ($Version -cnotmatch $VersionPattern) {

        throw "Invalid package version: $Version"
    }

    return $Version
}

# Acquire the same workspace-wide mutex used by the watcher. The mutex is
# reentrant on the owning thread, so nested synchronous calls are safe.
function Enter-SKDeploymentTransactionLock {
    if ($null -eq $script:DeploymentConfig) {
        throw "Deployment module has not been initialized."
    }
    $Identity = [IO.Path]::GetFullPath(
        $script:DeploymentConfig.WorkspaceRoot
    ).TrimEnd('\', '/').ToUpperInvariant()
    $Hash = [Convert]::ToHexString(
        [Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Identity))
    )
    $Mutex = [Threading.Mutex]::new($false, "Global\SKDeployment-$Hash")
    try {
        $Acquired = $false
        try { $Acquired = $Mutex.WaitOne(0) }
        catch [Threading.AbandonedMutexException] { $Acquired = $true }
        if (-not $Acquired) {
            throw "Another deployment operation owns the workspace lock. Stop the watcher before manual operations."
        }
        return $Mutex
    }
    catch {
        $Mutex.Dispose()
        throw
    }
}

# Hold the lock around a complete synchronous manual transaction, including
# state loading, tracked deployment and state persistence. Do not start jobs
# or asynchronous operations inside this transaction.
function Invoke-SKDeploymentTransaction {
    [CmdletBinding()]
    param ([Parameter(Mandatory)][scriptblock]$Operation)
    $TransactionMutex = Enter-SKDeploymentTransactionLock
    try {
        & $Operation
    }
    finally {
        try { $TransactionMutex.ReleaseMutex() }
        finally { $TransactionMutex.Dispose() }
    }
}

# Export public module functions.
Export-ModuleMember -Function @(
    'Initialize-SKDeployment'
    'Invoke-SKDeploymentTransaction'
    'Write-SKDeploymentLog'
    'Test-SKDeploymentExcluded'
    'Resolve-SKDeploymentLocalPath'
    'Resolve-SKDeploymentRemotePath'
    'ConvertTo-SKShellArgument'
    'Invoke-SKDeploymentSSH'
    'Test-SKDeploymentRemoteFilesystem'
    'New-SKDeploymentSnapshot'
    'Send-SKDeploymentSnapshot'
    'Install-SKDeploymentSnapshot'
    'New-SKDeploymentRemoteDirectory'
    'Invoke-SKDeployment'
    'Invoke-SKDeploymentWithRetry'
    'Invoke-SKNativeProcess'
    'Get-SKDeploymentInventory'
    'Resolve-SKDeploymentStatePath'
    'New-SKDeploymentState'
    'Test-SKDeploymentState'
    'Save-SKDeploymentState'
    'Get-SKDeploymentState'
    'Test-SKDeploymentStateJson'
    'Update-SKDeploymentState'
    'Get-SKDeploymentChanges'
    'Invoke-SKDeploymentReconciliation'
    'Get-SKDeploymentVersion'
)