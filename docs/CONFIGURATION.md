# SK Auto Deployment - Configuration Reference

This reference documents the 27 properties in `scripts/deployment.config.example.json` for the initial 1.0.0 package. Copy the example to `scripts/deployment.config.json` (or run the workspace initializer), then edit the active configuration for your project.

Use standard JSON, without comments or trailing commas. JSON booleans are `true` and `false`, numbers are unquoted, and paths and host names are strings. Use forward slashes in paths to avoid JSON escaping issues. Never commit the active configuration or SSH credentials.

See [README.md](../README.md) for installation, SSH setup, baseline creation and normal usage.

## Quick setup

1. Set `projectName` to your project's name.
2. Set `ssh.host` to your configured Windows OpenSSH host alias.
3. Set `paths.localApplication` to your local application directory relative to the workspace root.
4. Set `paths.remoteApplication` and `paths.remoteStaging` to the actual canonical absolute remote paths.
5. Review exclusions for secrets, runtime data, databases and other files that must not be deployed.
6. Prepare the local and remote directories, verify SSH host trust and establish a baseline before starting the watcher.

Stop the watcher before editing the configuration. Restart it after reviewing the changes. Back up the target application before the first deployment.

## 1. Project identification (1 property)

| Property | Type | Example/default |
| --- | --- | --- |
| `projectName` | String | `My Project` |

Identifies the project in the deployment context and persistent synchronization state. Use a nonempty, stable name. Changing it invalidates the identity of an existing state file; see [Changing deployment targets](#changing-deployment-targets).

## 2. SSH connection (`ssh`, 9 properties)

| Property | Type | Default/example | Purpose and guidance |
| --- | --- | --- | --- |
| `host` | String | `my-deployment-host` | OpenSSH host alias, normally defined in `%USERPROFILE%/.ssh/config`. Configure the remote user, address, port and identity there. Use a trusted, dedicated deployment destination. |
| `batchMode` | Boolean | `true` | Disables interactive authentication prompts. Required: `true`. Arrange key authentication and unlock the key or load it into the SSH agent before starting. |
| `strictHostKeyChecking` | Boolean | `true` | Requires a trusted server host key. Required: `true`. Verify the fingerprint independently before establishing trust; never bypass a host-key mismatch. |
| `connectTimeoutSeconds` | Integer | `10` | SSH connection establishment timeout in seconds. Use a positive value; increase for slow or high-latency networks if necessary. |
| `serverAliveIntervalSeconds` | Integer | `5` | Interval between SSH protocol keep-alive probes in seconds when no data is received. Keep positive for outage detection. |
| `serverAliveCountMax` | Integer | `3` | Number of unanswered server-alive messages tolerated by SSH. Keep positive. This is not the deployment retry count. |
| `commandTimeoutSeconds` | Integer | `30` | Overall time limit for an individual remote SSH command. Native process wrapper accepts 1-3600 seconds. Increase if remote hashing or other operations legitimately take longer. |
| `transferTimeoutSeconds` | Integer | `120` | Overall time limit for an individual SCP transfer. Native process wrapper accepts 1-3600 seconds. Allow enough time for the largest file and slowest expected connection. |
| `transferBandwidthLimitKbps` | Integer | `0` | SCP bandwidth limit in kilobits per second. Zero disables limiting; a positive value is passed to SCP as its bandwidth limit. Ensure the transfer timeout remains adequate. |

The current implementation uses native Windows OpenSSH executables, not an editor extension or Git's bundled SSH client. Batch mode does not replace encryption or authentication. Host-key verification protects the server identity; SSH keys authenticate the client.

Timeouts apply to individual operations, not to an entire deployment or reconciliation cycle. A file deployment can involve several remote commands and a transfer. Retries add additional time.

## 3. Paths (`paths`, 6 properties)

| Property | Type | Default/example | Purpose |
| --- | --- | --- | --- |
| `localApplication` | String | `webapp` | Authoritative local application directory to monitor and inventory. |
| `localStaging` | String | `tmp/sync-state/staging` | Temporary local snapshots of files before transfer. |
| `localLogs` | String | `tmp/sync-logs` | Deployment activity, warning and error logs. |
| `localState` | String | `tmp/sync-state/deployment-state.json` | Persistent record of verified deployment metadata. |
| `remoteApplication` | String | `/home/deploy/webapp` | Remote application destination root. |
| `remoteStaging` | String | `/home/deploy/deployment-staging` | Remote temporary transfer directory before atomic installation. |

### Local path requirements

Local paths are relative to the project workspace root, which is the parent of the `scripts` directory. They are not relative to the terminal's current directory. Keep the layout used by the installer.

- Application, staging and log directories must exist before initializing the deployment module. The workspace initializer can create missing directories.
- Keep staging, logs and state outside the monitored application directory; otherwise runtime activity could trigger deployments.
- State must be a `.json` file inside `tmp/sync-state/`, outside staging and other protected directories. Its parent must exist.
- Do not use traversal components, alternate data streams, Windows reserved names or junctions/symbolic links to bypass path restrictions.
- Do not manually edit or routinely delete the state file. It records the last verified deployments, not a live remote inventory.

### Remote path requirements

Use canonical absolute Unix paths, not `~`, environment variables or Windows paths. The examples must be replaced with the paths on your server.

The remote application and staging directories must already exist. They must be accessible to and owned by the deployment user, with the directory permissions expected by the current implementation (`700`). Do not point staging at the application tree or expose it through a web server. Staging and destination files must be on the same filesystem to permit atomic replacement. Symlinked paths and unsupported filesystem objects are rejected by the relevant deployment checks.

The deployment runtime must be able to read owner-only files (`600`) and traverse owner-only directories (`700`). This is particularly important when an application server uses a different account from the SSH deployment user. Do not deploy into a shared hosting layout without first verifying compatibility with this model.

## 4. Deployment behavior (`deployment`, 6 properties)

| Property | Type | Default | Purpose and guidance |
| --- | --- | --- | --- |
| `verifyChecksum` | Boolean | `true` | Requires SHA-256 integrity verification. Required: `true`. |
| `atomicReplacement` | Boolean | `true` | Requires atomic installation of verified files. Required: `true`. |
| `createDirectories` | Boolean | `true` | Enables creation of missing remote application directories. Keep `true` for the validated workflow. |
| `propagateDeletions` | Boolean | `false` | Prevents automatic deletion of remote objects when local objects are removed. Required: `false`. |
| `maxRetries` | Integer | `3` | Additional attempts after the initial deployment attempt. Three means four total attempts. Use a nonnegative integer. |
| `retryDelaySeconds` | Integer | `5` | Delay in seconds between failed attempts. Keep a positive delay to avoid aggressive retries. |

Retries attempt deployment again using current local contents. An exhausted retry sequence does not mark the file as synchronized. Later reconciliation can recover outstanding changes, including marked paths whose local checksum matches old state. Preserve recovery markers along with the state; do not reuse them for a different target.

Local renames can deploy the new path while retaining the old remote path. Remove obsolete remote objects deliberately, after reviewing dependencies and backups. The tool does not synchronize deletions or resolve file-to-directory conflicts by deleting remote objects.

## 5. Filesystem watcher (`watcher`, 3 properties)

| Property | Type | Default | Purpose and guidance |
| --- | --- | --- | --- |
| `includeSubdirectories` | Boolean | `true` | Watch filesystem events throughout the application tree. Keep enabled for normal development. Reconciliation inventories the application tree separately. |
| `debounceMilliseconds` | Integer | `1000` | Delay after the latest event for a path before processing it. Accepted range: 100-60000 milliseconds. Consolidates events from editor saves. |
| `reconciliationIntervalSeconds` | Integer | `60` | Time between reconciliation cycles, measured after completion of the previous cycle. Minimum: 1 second. Short intervals increase local inventory and hashing activity. |

Startup reconciliation is performed whenever the watcher is started with `-EnableDeployment`. It compares eligible local entries against persisted state and deploys differences rather than unconditionally uploading all files. Periodic reconciliation does not wait for an empty pending event queue. Active deployment and retry operations remain sequential, so the interval is not a guaranteed maximum recovery time. Failed automatic deployments and buffer overflow request reconciliation; fatal watcher errors stop monitoring until restarted.

Without `-EnableDeployment`, the watcher reports eligible filesystem events but does not perform automatic deployment or reconciliation. VS Code automatic task activation is controlled separately by `.vscode/tasks.json` and the application-level `task.allowAutomaticTasks` setting; see the README for the security implications.

## 6. Exclusions (`exclusions`, 2 properties)

Both properties are arrays of strings. Review them before establishing the first baseline. They are application-specific safety rules, not a complete secret-detection mechanism.

### `directories`

Directory names and application-relative directory paths to exclude. Matching is conservative and not type-aware: a regular file matching a directory rule is also excluded. A single directory name can match at any depth; a nested path such as `storage/cache` is relative to the application root. Use forward slashes.

| Default entry | Purpose |
| --- | --- |
| `.git` | Git repository metadata. |
| `.vscode` | Editor and task configuration. |
| `logs` | Application-generated logs. |
| `storage/cache` | Application cache. |
| `storage/sessions` | Session data. |
| `storage/uploads` | Uploaded user content. |

### `files`

Filename patterns matched case-insensitively using wildcard matching against every path component, including ancestors. These are wildcard patterns, not regular expressions. A matching directory excludes its entire subtree: `example.db/nested/data.txt` is excluded by `*.db`, while `example.db.php/data.txt` is allowed by that pattern.

| Default entry | Purpose |
| --- | --- |
| `.gitignore` | Git ignore configuration. |
| `.env` | Environment configuration, potentially containing secrets. |
| `.env.*` | Environment-specific variants. |
| `*.sqlite` | SQLite database files. |
| `*.sqlite-*` | SQLite auxiliary files such as journals and WAL files. |
| `*.sqlite3` | SQLite3 database files. |
| `*.sqlite3-*` | SQLite3 auxiliary files. |
| `*.db` | Database files using the `.db` extension. |
| `*.db-*` | Associated database auxiliary files. |
| `*.log` | Log files. |
| `*.tmp` | Temporary files. |
| `*.sync-tmp` | Temporary synchronization files. |
| `*.bak` | Backup files. |
| `*.swp` | Editor swap files. |
| `*~` | Editor backup files. |

For example, a project that stores private keys and credentials in its application tree should add suitable exclusions such as `*.pem`, `*.key` or specific credential filenames. Prefer keeping secrets outside the monitored tree entirely. The repository's `.gitignore` does not control deployment eligibility. Likewise, deployment exclusions do not prevent files from being committed to Git.

Changing exclusions can invalidate previously recorded state entries. Stop the watcher, preserve state and recovery markers and review the baseline before changing exclusion rules. Existing state containing newly excluded entries is rejected; there is no automatic migration. Excluding a path does not remove any copies already deployed remotely.

## Fixed implementation behavior

These are not configuration properties in the initial package:

| Behavior | Value |
| --- | --- |
| Remote file mode | `600` |
| Remote directory mode | `700` |
| Startup reconciliation | Enabled when automatic deployment is enabled |
| State schema version | `1` |
| Recovery markers | Separate per-path JSON files beside configured state; managed operations only |
| Transaction lock | One workspace on one Windows computer; immediate contention rejection |
| Partial inventory | Safe independent candidates processed; deletion scan deferred |
| Integrity algorithm | SHA-256 |
| Synchronization direction | Local to remote only |
| Automatic deletion propagation | Not supported |

The unused historical properties `filePermissions`, `directoryPermissions` and `deployOnStartup` were removed from the template because they did not control runtime behavior. Do not add them expecting to change these behaviors.

## Changing deployment targets

An existing synchronization state is bound to the project name, SSH host alias and remote application path. Do not reuse a state file for another destination. In particular, changing the actual host behind an unchanged SSH alias may not be detected by state identity checks. Confirm the host identity and establish a new baseline for the intended destination.

1. Stop the watcher and back up the active configuration, state and remote application.
2. Review the new host and paths and establish SSH trust independently.
3. Use a fresh state filename within `tmp/sync-state/` instead of overwriting the existing state.
4. Run the baseline initializer and review all differences before starting automatic deployment.

## Configuration validation

From the workspace root in PowerShell 7.5 or later:

```powershell
& {
    $ErrorActionPreference = 'Stop'
    $ConfigPath = '.\scripts\deployment.config.json'
    if (-not (Get-Content -LiteralPath $ConfigPath -Raw | Test-Json)) {
        throw 'Invalid JSON configuration.'
    }
    Import-Module '.\scripts\SK-Deployment.psm1' -Force
    $Deployment = Initialize-SKDeployment
    $StatePath = Resolve-SKDeploymentStatePath
    Write-Host "Project: $($Deployment.ProjectName)"
    Write-Host "Application: $($Deployment.LocalApplication)"
    Write-Host "State: $StatePath"
}
```

This checks JSON syntax and the module's local initialization and state-path requirements. It does not prove connectivity, remote permissions, application compatibility or that every optional setting is valid. Follow the README's SSH, remote preparation and baseline checks before deployment.

## Validation scope

The default configuration and local initializer were exercised on Windows with PowerShell 7.7.0. The deployment engine was previously exercised against Android Termux, including verified transfers, retries and network outage recovery. Targeted conventional Linux validation also passed using a Debian-based Docker container on WSL2, including staged hard-link rejection. Other remote environments require compatibility testing. The recommendations in this reference are intended to preserve the validated defaults; they do not imply that every possible combination of settings has been tested.
