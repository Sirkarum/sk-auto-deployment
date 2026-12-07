# SK Auto Deployment

SK Auto Deployment is a PowerShell-based, one-way application deployment utility for Windows development workspaces. It automatically transfers eligible local files to an SSH-accessible remote system when files are created or saved, and reconciles outstanding changes after interruptions.

The project originated from a real application development environment running on an Android tablet with Termux. It is designed to be reusable without requiring a third-party VS Code extension or a dedicated deployment service on the remote host.

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Installation](#installation)
- [SSH configuration](#ssh-configuration)
- [Remote preparation](#remote-preparation)
- [Deployment configuration](#deployment-configuration)
- [Initial synchronization](#initial-synchronization)
- [Starting and stopping deployment](#starting-and-stopping-deployment)
- [Automatic startup in VS Code](#automatic-startup-in-vs-code)
- [Development workflow](#development-workflow)
- [Security and data protection](#security-and-data-protection)
- [Recovery and troubleshooting](#recovery-and-troubleshooting)
- [Version management](#version-management)
- [Regression testing](#regression-testing)
- [Updating and removing the utility](#updating-and-removing-the-utility)
- [Limitations](#limitations)
- [AI-assisted development](#ai-assisted-development)
- [Project maintenance and contributions](#project-maintenance-and-contributions)
- [License](#license)

## Features

- Automatic file and directory deployment using native Windows OpenSSH.
- Filesystem monitoring with configurable event debouncing.
- SHA-256 verification of transferred file snapshots.
- Atomic replacement of individual remote files using a separate staging directory.
- Automatic creation of remote application subdirectories.
- Persistent synchronization state, durable per-path recovery markers and periodic reconciliation.
- Bounded SSH and SCP execution timeouts and configurable deployment retries.
- Recovery of local changes made while the watcher is stopped or the remote host is unavailable.
- Configurable file and directory exclusions.
- No automatic propagation of local deletions.
- Workspace-wide transaction locking for supported operations on the same Windows computer, including across sessions where mutex access is permitted.
- VS Code task integration and local deployment logs.
- Centralized package version identification and development-side version management.

## Requirements

### Development computer

| Component | Requirement |
| --- | --- |
| Operating system | Windows |
| PowerShell | 7.5 or later; tested with 7.7.0 |
| SSH client | Native Windows OpenSSH Client (`ssh.exe` and `scp.exe`) |
| Authentication | SSH public-key authentication configured for non-interactive use |
| VS Code | Optional; required only for the supplied VS Code task integration |
| Git | Optional; useful for downloading and maintaining the package |
| VS Code extensions | None required |

The module explicitly uses the OpenSSH executables under `%SystemRoot%\System32\OpenSSH`. Having another SSH implementation on the PATH is not sufficient.

Verify the dependencies in PowerShell 7:

```powershell
$PSVersionTable.PSVersion
Get-Item "$env:SystemRoot\System32\OpenSSH\ssh.exe"
Get-Item "$env:SystemRoot\System32\OpenSSH\scp.exe"
& "$env:SystemRoot\System32\OpenSSH\ssh.exe" -V
```

If OpenSSH Client is missing, install the Windows optional feature through Windows Settings, or run the following from an elevated PowerShell session:

```powershell
Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0
```

PowerShell installation instructions: <https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows>.

### Remote system

The remote system must provide an SSH server with SCP support (including the SFTP subsystem when required by the client), a POSIX-compatible shell, and compatible command-line utilities, including `sha256sum`, `stat`, `realpath`, `mkdir`, `chmod`, `mv` (supporting `-T`), and `rm`.

The SSH account must own and have access to the application and staging directories. Both directories must reside on the same filesystem. Remote directory paths must be absolute, canonical and free of symbolic-link components where checked by the deployment engine.

The implementation has been exercised against Android 10/Termux and a conventional Debian-based Linux container on WSL2 with OpenSSH. Compatibility with every distribution, hosting provider or container environment has not been established.

## Installation

### 1. Obtain the package

Clone the repository into a separate directory, or obtain a copy of its published source files:

```powershell
git clone https://github.com/Sirkarum/sk-auto-deployment.git
```

Review the source and configuration before executing the utility.

### 2. Integrate the package into your project

Copy the following files from the package into your existing project's root, preserving their relative paths:

```text
YourProject/
|-- .vscode/
|   `-- tasks.json
|-- scripts/
|   |-- SK-Deployment.psm1
|   |-- SK-Deployment.version
|   |-- Watch-SKDeployment.ps1
|   |-- Initialize-SKDeploymentWorkspace.ps1
|   |-- Initialize-SKDeploymentBaseline.ps1
|   `-- deployment.config.example.json
`-- webapp/                         # Example local application directory
```

If your project already has `.vscode/tasks.json`, merge the SK Auto Deployment task into its existing `tasks` array instead of replacing the file. Do not overwrite unrelated scripts or application files. Keep the package's license notice with redistributed copies.

The `scripts/SK-Deployment.version` file is required for runtime version identification. Keep it together with the matching production scripts. SK Auto Deployment maintains its own version independently of the consuming project. An existing project-level `VERSION` file is not required, accessed or modified by the deployment utility as part of package version management.

The `scripts/dev` directory is intended for package maintainers and is not required for normal deployment. The `scripts/tests` directory is optional for normal deployment. It contains the reusable local regression tests. No archived historical test scripts are required.

### 3. Protect project-specific information

Add these patterns to the receiving project's existing `.gitignore` as appropriate:

```gitignore
/scripts/deployment.config.json
/tmp/sync-state/
/tmp/sync-logs/
*.code-workspace
```

Adjust the exclusions if you choose different runtime locations. Do not commit SSH private keys, credentials or sensitive deployment logs. Git ignore rules do not remove files already tracked by Git.

### 4. Initialize the local workspace

Open PowerShell 7 in the receiving project's root and execute:

```powershell
.\scripts\Initialize-SKDeploymentWorkspace.ps1
```

The initializer verifies local dependencies, creates `scripts/deployment.config.json` from the example if it is missing, prepares local directories and initializes the module configuration. Existing configuration files and application directories are preserved. The initializer does not connect to the remote host or initiate deployment.

With the default configuration, the generated structure includes:

```text
YourProject/
|-- scripts/
|   `-- deployment.config.json
|-- tmp/
|   |-- sync-logs/
|   `-- sync-state/
|       `-- staging/
`-- webapp/
```

If your existing application uses a different directory, edit `paths.localApplication` in the active configuration and rerun the initializer if necessary. Ensure the directory points to the intended application source and not to a parent containing secrets or deployment runtime files.

## SSH configuration

Use a dedicated SSH account where practical and follow your remote platform's supported procedure for configuring public-key authentication.

### 1. Create a dedicated key if needed

Use the native Windows OpenSSH key generator. Choose a unique filename so you do not overwrite an existing key:

```powershell
& "$env:SystemRoot\System32\OpenSSH\ssh-keygen.exe" `
    -t ed25519 `
    -f "$env:USERPROFILE\.ssh\sk-deployment-ed25519"
```

Use a passphrase. Install only the corresponding `.pub` key in the remote account's authorized keys using a trusted administrative connection. Never copy the private key to the remote server.

If using a passphrase-protected key, configure the Windows OpenSSH authentication agent and load the key before starting deployment. Enabling or starting the agent service may require an elevated PowerShell session:

```powershell
Set-Service -Name ssh-agent -StartupType Automatic
Start-Service -Name ssh-agent
```

In your normal user session:

```powershell
& "$env:SystemRoot\System32\OpenSSH\ssh-add.exe" `
    "$env:USERPROFILE\.ssh\sk-deployment-ed25519"
```

### 2. Define an SSH host alias

Edit `%USERPROFILE%\.ssh\config`. The following values are illustrative; replace them with your own server details:

```sshconfig
Host my-deployment-host
    HostName deployment.example.com
    User deploy
    Port 22
    IdentityFile ~/.ssh/sk-deployment-ed25519
    IdentitiesOnly yes
    StrictHostKeyChecking yes
```

For Termux, the configured SSH port is commonly 8022 rather than 22. Use the actual port configured on your target.

### 3. Establish host trust and verify connectivity

Obtain the remote SSH host key fingerprint through a trusted independent channel, such as the server's local console. Establish the corresponding trusted host key in the Windows OpenSSH `known_hosts` file. If using an interactive first connection to accept a key, compare the displayed fingerprint against the independently obtained fingerprint before accepting it. Do not blindly accept a host key or disable host verification.

Then verify non-interactive connectivity using the same SSH client as the module:

```powershell
& "$env:SystemRoot\System32\OpenSSH\ssh.exe" `
    -o BatchMode=yes `
    -o StrictHostKeyChecking=yes `
    my-deployment-host 'printf "SSH connection successful\\n"'
```

If authentication fails, resolve SSH configuration or agent issues before starting deployment.

## Remote preparation

Prepare a dedicated application directory and a separate staging directory under the remote SSH account. For example, from a remote shell as the intended deployment user:

```sh
mkdir -p "$HOME/webapp" "$HOME/deployment-staging"
chmod 700 "$HOME/webapp" "$HOME/deployment-staging"
realpath "$HOME/webapp" "$HOME/deployment-staging"
stat -c '%d %a %U %n' "$HOME/webapp" "$HOME/deployment-staging"
```

These commands are intended for a new deployment directory. Do not blindly change ownership or permissions on an existing application tree; inspect the target first and confirm that the application can operate with the required permissions.

The device identifiers reported by `stat` must match. Use the canonical paths printed by `realpath` in the configuration.

Important remote requirements:

- The staging directory must be outside the remote application directory and must never be publicly served.
- Staging and application destinations must be on the same filesystem for atomic replacement.
- The remote deployment account must own the directories and be able to create and replace application files.
- The current implementation uses file permissions `600` and directory permissions `700`. The application runtime must be able to access files under this ownership and permission model.
- Do not expose a general application root or private configuration files through your web server. Configure the web server's public document root separately.

SK Auto Deployment does not install SSH servers, configure firewalls, install application runtimes, provision web servers or manage application databases.

## Deployment configuration

Edit the generated `scripts/deployment.config.json`. This is the active, project-specific configuration. The tracked `deployment.config.example.json` remains a reusable example.

The configuration uses standard JSON. Do not insert comments or trailing commas. See [Configuration reference](docs/CONFIGURATION.md) for detailed explanations of all 27 properties.

At minimum, review these settings:

| Property | Purpose |
| --- | --- |
| `projectName` | Identifies your application and its synchronization state. |
| `ssh.host` | SSH host alias in the Windows OpenSSH configuration. |
| `paths.localApplication` | Local authoritative application directory, relative to the workspace root. |
| `paths.remoteApplication` | Absolute remote application destination. |
| `paths.remoteStaging` | Absolute remote staging directory. |
| `exclusions.directories` | Application directories not eligible for deployment. |
| `exclusions.files` | Case-insensitive wildcard patterns applied to every path component; matching ancestors exclude their entire subtree. |

The default local runtime paths are:

- `tmp/sync-logs/`: deployment logs.
- `tmp/sync-state/staging/`: temporary local file snapshots.
- `tmp/sync-state/deployment-state.json`: persistent verified deployment state.
- `tmp/sync-state/deployment-state.json.recovery-<hash>.json`: per-path recovery markers beside the configured state file.

The state file must remain inside `tmp/sync-state/` and outside the staging directory. Keep runtime paths separate from the monitored application directory.

## Initial synchronization

**The local application directory is authoritative.** Before proceeding, make a backup of the remote application and ensure that the local application contains the versions of the files you intend to deploy.

If adopting this tool for an existing remote application, first obtain a trusted local copy using your preferred backup or transfer procedure. The tool does not perform a remote-to-local download.

With the watcher stopped, execute:

```powershell
.\scripts\Initialize-SKDeploymentBaseline.ps1
```

The baseline script compares eligible local entries against the remote filesystem. Matching directories and files are recorded as synchronized; files are compared using SHA-256 checksums. Missing or different entries are not marked as synchronized. The baseline script does not upload application files.

Review the baseline results. The first automatic reconciliation will deploy outstanding eligible local entries, including files that differ from their remote counterparts. Do not start the watcher if the comparison identifies unexpected differences.

The baseline script refuses to overwrite an existing synchronization state. Do not routinely delete or recreate the state file. If you deliberately change project identity or deployment target, stop the watcher, preserve the old state, recovery markers and remote backup, review the new configuration, and establish a new baseline using a fresh state file path.

## Starting and stopping deployment

### From VS Code

Open the receiving project as a folder or workspace. Ensure it is a trusted workspace containing the supplied task configuration.

1. Open the Command Palette (`Ctrl+Shift+P`).
2. Select **Tasks: Run Task**.
3. Select **SK Auto Deployment: Start**.

The task launches a dedicated PowerShell process, independent of your personal PowerShell profile.

To stop the watcher, use **Tasks: Terminate Task** or interrupt the watcher in its terminal using `Ctrl+C`.

### From PowerShell

From the receiving project's root:

```powershell
.\scripts\Watch-SKDeployment.ps1 -EnableDeployment
```

Press `Ctrl+C` to stop monitoring. To monitor filesystem events without automatic deployment, omit `-EnableDeployment`:

```powershell
.\scripts\Watch-SKDeployment.ps1
```

Stop the watcher before manual deployment or baseline initialization. Supported operations share a workspace-wide Windows mutex; contention fails immediately. One authoritative workspace must own each remote target. Low-level helpers are not a substitute for a managed transaction.

## Automatic startup in VS Code

Automatic startup is **disabled by default** in the distributed task configuration. Manual task execution does not require application-wide automatic task permission.

To opt in, edit the SK Auto Deployment task in `.vscode/tasks.json`:

```json
"runOptions": {
    "runOn": "folderOpen",
    "instanceLimit": 1
}
```

In VS Code's Default profile User Settings JSON, the application-level setting may also need to be enabled:

```json
"task.allowAutomaticTasks": "on"
```

Open **Preferences: Open User Settings (JSON)** from the Command Palette while using the Default profile. In a standard Windows installation, its settings file is `%APPDATA%\Code\User\settings.json`.

This setting is application-scoped in the VS Code version used during development. It cannot be restricted to an individual workspace through `.code-workspace` or `.vscode/settings.json` settings. If VS Code marks a workspace-level entry as invalid or dims it, remove that entry and use the Default profile's User Settings instead.

**Security warning:** Enabling this setting permits automatic tasks across trusted workspaces, not just this project. Any trusted workspace containing an automatic task can potentially execute commands with your user permissions. Review tasks and scripts before trusting projects, especially downloaded repositories. Workspace Trust is not a sandbox.

To disable automatic startup, restore `runOn` to `default`. To disable automatic tasks application-wide, set `task.allowAutomaticTasks` to `off`. Manual task execution remains available.

Do not enable automatic startup until SSH configuration, remote preparation and the initial baseline have been reviewed.

## Development workflow

1. Start the watcher manually or through the optional automatic startup configuration.
2. Edit application files within the configured local application directory.
3. Save your changes.
4. Observe deployment and state update results in the watcher terminal.
5. Verify the running remote application using its normal application interface.

A typical successful file deployment produces messages similar to:

```text
[SUCCESS] READY | FILE | public/index.php
[INFO] Deployment started: public/index.php
[SUCCESS] File deployed: public/index.php
[SUCCESS] STATE-UPDATED | public/index.php
[SUCCESS] AUTO-DEPLOYED | FILE | public/index.php
```

### Default behavior

| Setting | Default |
| --- | --- |
| Direction | Local to remote |
| Debounce interval | 1 second |
| Reconciliation interval | 60 seconds |
| Maximum deployment attempts | 4 (initial attempt plus 3 retries) |
| Retry delay | 5 seconds |
| SSH connection timeout | 10 seconds |
| Individual SSH command timeout | 30 seconds |
| Individual SCP transfer timeout | 120 seconds |
| File integrity | SHA-256 |
| Remote file permissions | 600 |
| Remote directory permissions | 700 |
| Local deletion propagation | Disabled |

Startup reconciliation compares local contents to the last recorded synchronization state. It deploys differences, not an unconditional full application upload. Periodic reconciliation repeats this comparison independently of pending event queue emptiness. Active transfers and retries remain sequential and can delay a pass. Failed automatic deployments and event buffer overflow request reconciliation.

Renames deploy the new name but preserve the previous remote name. Remote-only files are not automatically removed. Manage intentional remote deletions separately after confirming they are safe.

## Security and data protection

The deployment engine uses non-interactive SSH authentication and strict host key checking, and requires checksum verification and atomic file replacement. It validates deployment paths, rejects unsafe path components and symbolic links or reparse points where checked, and keeps temporary transferred files outside the destination application tree.

The deployment process is approximately:

```text
Local file
    -> Persistent recovery marker (managed deployment)
    -> Stable local snapshot
    -> SCP to remote staging directory
    -> SHA-256 and metadata verification
    -> Atomic replacement of destination file
    -> Persistent synchronization state update
    -> Recovery marker clearance (after verified persistence)
```

These mechanisms reduce the risk of partial-file deployment, but they are not a complete security boundary or independent security audit. Use a trusted workstation, trusted scripts, a least-privilege remote account and appropriately restricted network access.

Remote application root, destination parents and staging are checked for required ownership and modes. Staged snapshots with multiple hard links are rejected before permission modification. Exclusions are conservative: matching any ancestor component protects its descendants, and directory-name rules may also match regular files.

The default exclusions cover Git metadata, selected runtime directories, environment files, SQLite and database file patterns, logs and common temporary files. They are not a comprehensive secret detection mechanism. Review and extend them for your application. Never assume that an arbitrary credential file is automatically excluded.

Keep backups. The utility is not a backup system, a transactional release manager or a database synchronization tool. Deployment logs and state files can reveal project metadata and should be treated as private.

## Recovery and troubleshooting

If a network connection fails, individual deployments are retried. Managed deployments retain a recovery marker until state persistence succeeds. Reconciliation selects eligible marked paths even when their local checksum matches previously recorded state (`RECOVERY_PENDING`). Recovery markers survive process restart; missing local sources remain pending without remote deletion. Do not delete markers to silence errors. The watcher can recover automatically when connectivity returns without being restarted, provided monitoring remains operational.

A filesystem event buffer overflow requests reconciliation; other fatal monitoring errors stop the watcher explicitly. Restart after investigating the error. Incomplete inventories allow independent eligible files to deploy, but defer deletion classification and report unsuccessful partial reconciliation.

If the watcher is stopped, continue working locally. The next startup reconciliation detects outstanding changes. During heavy activity or repeated network failures, reconciliation can take longer than the configured interval because deployment operations are sequential.

| Symptom | Checks |
| --- | --- |
| SSH connection timed out | Check network connectivity, SSH server status, host alias and port. |
| Permission denied or authentication failed | Check the SSH account, authorized keys, private key and SSH agent. |
| Host key verification failed | Independently verify the server's host key; investigate unexpected changes. Do not disable strict verification. |
| Another watcher is already running | Locate and stop the existing watcher or VS Code task. |
| Remote directory or staging validation failed | Check canonical paths, ownership, permissions, symbolic links and filesystem identifiers. |
| File did not deploy | Confirm it is within the monitored directory, is not excluded, and is not locked by another process. Review logs and reconciliation results. |
| State loading failed | Stop the watcher, preserve the state file and investigate its contents or configuration identity. Do not delete it blindly. |
| Task does not start automatically | Check the task's `runOn` value, Workspace Trust and Default profile application settings. |
| Application response unchanged | Check the remote file checksum, application document root, runtime caching and web server configuration. |

### Read-only diagnostics

From the project root:

```powershell
Import-Module .\scripts\SK-Deployment.psm1 -Force
$Deployment = Initialize-SKDeployment
$State = Get-SKDeploymentState
Get-SKDeploymentChanges -State $State | Format-List
```

The comparison identifies local changes and pending recovery against the recorded state. It does not independently verify all current remote files. Reconciliation reports `Scope = RECONCILIATION_PASS` and `RemoteAuditPerformed = False`; skipped candidates, inventory errors or deployment failures prevent a successful pass. Avoid editing the state JSON or recovery markers manually.

### Managed manual deployment

With the watcher stopped, from an initialized module context:

```powershell
Invoke-SKDeploymentTransaction -Operation {
    $State = Get-SKDeploymentState
    $Result = Invoke-SKDeploymentWithRetry -RelativePath 'public/index.php' -TrackRecovery
    Update-SKDeploymentState -State $State -DeploymentResult $Result
}
```

Use synchronous operations inside the transaction; do not launch background jobs in it. Reload state inside the lock. Separate low-level calls are not a transaction and untracked deployment does not provide durable recovery. Stale state updates are rejected.

For additional information, inspect the daily deployment logs in `tmp/sync-logs/` (or the configured log directory). During a complete outage, a partially transferred remote staging file may remain if cleanup cannot reach the server. Inspect staging only with the watcher stopped and remove only artifacts you have positively identified as abandoned.

## Version management

The `scripts/SK-Deployment.version` file is the authoritative package version. The initial public release is planned as `1.0.0`. The package supports stable `MAJOR.MINOR.PATCH` versions, independently of the consuming project's version and the synchronization state schema version.

To identify the installed version without connecting to a remote host:

```powershell
Import-Module .\scripts\SK-Deployment.psm1 -Force
Get-SKDeploymentVersion
```

The workspace initializer reports the package version. The watcher is designed to display it at startup and record it in its deployment log. A missing or invalid version file is rejected.

Package maintainers can use the development utility from the repository root:

```powershell
.\scripts\dev\Update-SKDeploymentVersion.ps1 -Show
.\scripts\dev\Update-SKDeploymentVersion.ps1 -Patch -WhatIf
```

| Classification | Command | Purpose |
| --- | --- | --- |
| PATCH | `-Patch` | Backward-compatible fixes |
| MINOR | `-Minor` | Backward-compatible features |
| MAJOR | `-Major` | Breaking changes |

The utility also supports `-Version '2.0.0'` for an explicit version, `-WhatIf` for previews, and `-Confirm` for confirmation. It rejects invalid versions and downgrades, verifies the replacement, and does not automatically edit the changelog, commit changes, create tags or publish releases. Version components are limited by .NET `System.Version` in the development utility. Concurrent writers are not fully synchronized.

Use one increment per release, based on the highest applicable classification. Major and minor increments require maintainer approval. See [AGENTS.md](AGENTS.md) for the development workflow and release rules. Do not increment the initial `1.0.0` before its first public release.

## Regression testing

The package includes eight local regression scripts for synchronization state and version management. Against the final runtime, 99 checks passed on Windows with PowerShell 7.7.0:

| Script | Checks |
| --- | ---: |
| `Test-SKDeploymentStateJson.ps1` | 17 |
| `Test-SKDeploymentStatePath.ps1` | 14 |
| `Test-SKDeploymentStateReparsePoint.ps1` | 3 |
| `Test-SKDeploymentStateValidation.ps1` | 19 |
| `Test-SKDeploymentStateCorruption.ps1` | 10 |
| `Test-SKDeploymentStateLoading.ps1` | 16 |
| `Test-SKDeploymentStateReplacement.ps1` | 12 |
| `Test-SKDeploymentVersion.ps1` | 8 |
| **Total** | **99** |

Run these tests in a separate initialized test workspace with the default example configuration, not in an active production deployment workspace. The tests require no remote connection. They exercise temporary state files, path checks, Windows junctions, JSON validation, state replacement and isolated version updates. The version test also requires the development utility and `scripts/SK-Deployment.version` file. Some fixtures assume the default paths and exclusions.

After running the local workspace initializer in the test workspace:

```powershell
$ErrorActionPreference = 'Stop'
Get-ChildItem .\scripts\tests\Test-*.ps1 -File |
    Sort-Object Name |
    ForEach-Object {
        Write-Host "Running $($_.Name)"
        & $_.FullName
    }
```

Review each script's reported Passed, Failed and Total counts. Not every historical test script necessarily signals failure through a terminating exception, so successful command completion alone is not proof that every check passed.

The 99 local checks do not represent complete deployment engine coverage. End-to-end file deployment, retry exhaustion, network recovery, automatic reconciliation, VS Code integration and duplicate watcher rejection were separately exercised in the original Termux development environment. Targeted isolated integration validation also covered recovery, concurrency, security and native Linux hard-link rejection. See [Testing](docs/TESTING.md), [Reliability audit](docs/RELIABILITY-AUDIT.md) and [Roadmap](docs/ROADMAP.md). The reusable integration harness is separate from the original eight local regression scripts; private run-specific evidence is not shipped.

## Updating and removing the utility

To update an installed copy, stop the watcher, back up the local configuration, state and all recovery markers, review the package changelog, and replace the package's production scripts and matching `scripts/SK-Deployment.version` file with the intended new version. Merge any required configuration or task changes without overwriting unrelated project settings. Validate the new installation before resuming deployment.

To remove the utility, stop the watcher and remove its specific VS Code task. Remove the package scripts, `scripts/SK-Deployment.version` and example configuration if no longer needed. Preserve the consuming project's own version file, if present. Preserve or securely archive deployment logs, the active configuration and state file as appropriate. Remove runtime directories only after verifying their contents. Remove the dedicated SSH key or remote authorization only if it is no longer needed by any other workflow.

Removing SK Auto Deployment does not require deleting the local or remote application. Do not remove application data or remote directories as part of routine uninstallation.

## Limitations

- Windows is the supported development platform for this implementation; other client operating systems have not been validated.
- The remote target must provide compatible Unix-style filesystem commands and permissions. Compatibility outside the tested Termux and Debian-based Linux container environments must be verified.
- Reconciliation detects local changes relative to recorded deployment state. It does not continuously detect independent remote modifications or remote deletions.
- Atomic replacement applies to one file at a time, not an entire application release.
- A network outage, long transfer, retry sequence or lengthy inventory can delay reconciliation and normal event processing. The interval is not a hard deadline.
- Local deletions are deliberately not propagated. File-to-directory or directory-to-file conflicts may require manual resolution.
- Fixed owner-only remote permissions may be incompatible with deployments using a separate web server account unless the environment is designed accordingly.
- Transaction locking is scoped to one normalized workspace path on one Windows computer. Independent workspaces, other computers and unsupported low-level operations are not coordinated. Cross-session mutex access depends on Windows permissions; different-session execution was not independently tested.
- No third-party security audit has been completed.

## AI-assisted development

This project was designed and developed with the assistance of artificial intelligence (AI).

AI was used to assist with architecture, implementation, documentation, troubleshooting and testing. Project direction, technical decisions, implementation validation and real-world testing are managed by the project maintainer.

AI assistance does not replace independent code review, security assessment or validation in the intended deployment environment.

## Project maintenance and contributions

See the [security policy](SECURITY.md) for vulnerability reporting, [contribution guidelines](CONTRIBUTING.md) for proposed changes, and [roadmap](docs/ROADMAP.md) for future development candidates. The roadmap is not a release schedule or support guarantee.

## License

SK Auto Deployment is distributed under the [MIT License](LICENSE).

Copyright (c) 2026 SirKarum.
