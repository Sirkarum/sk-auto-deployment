# Changelog

All notable changes to SK Auto Deployment will be documented
in this file.

This project follows Semantic Versioning (SemVer).

## [Unreleased]

## [1.0.0]

Initial public release of SK Auto Deployment.

### Added

#### Deployment engine

- One-way application synchronization from Windows to a remote
  SSH-accessible system.
- Native Windows OpenSSH integration.
- Immutable local file snapshots before transfer.
- SHA-256 integrity verification.
- Atomic remote file replacement.
- Automatic remote directory creation.
- Configurable deployment retries and connection timeouts.
- Configurable SCP transfer bandwidth limits.
- File and directory exclusion rules.
- Timestamped deployment logging.

#### Automatic synchronization

- Filesystem change monitoring.
- Configurable filesystem event debouncing.
- Automatic deployment of new and modified files.
- Persistent synchronization state.
- Initial synchronization baseline verification.
- Startup reconciliation.
- Configurable periodic reconciliation.
- Recovery of changes made while the watcher was stopped.
- Automatic recovery following network interruptions.
- Single-instance watcher protection using a named mutex.

#### Security

- Mandatory strict SSH host key verification.
- Mandatory non-interactive SSH authentication.
- Local and remote path validation.
- Local reparse point protection.
- Remote symbolic link protection.
- Remote staging directory ownership and permission checks.
- Strict synchronization state JSON validation.
- Duplicate and conflicting state property detection.
- Atomic synchronization state replacement.
- Automatic remote deletion propagation disabled.

#### Workspace integration

- Non-destructive workspace initialization script.
- Reusable deployment configuration template.
- Native VS Code task integration.
- Optional automatic startup when opening a workspace.
- Standalone PowerShell execution without VS Code.
- No third-party VS Code extensions required.

#### Version management

- Centralized package version tracking through `scripts/SK-Deployment.version`,
  independent of the consuming project's version.
- Public Get-SKDeploymentVersion module function.
- Package version identification during workspace initialization.
- Package version identification during watcher startup.
- Package version recording in deployment logs.
- Development-side semantic version management utility.
- Major, minor, patch and explicit version increments.
- Invalid version and downgrade protection.
- Atomic version file replacement.
- Support for WhatIf previews and confirmation.
- Independent package, consuming project and synchronization state schema versions.
- Persistent development instructions through AGENTS.md.

#### Testing

- Eight reusable local regression test scripts.
- 99 successfully validated regression checks.
- Isolated version management and replacement testing.
- Production version preservation testing.
- Synchronization state path validation.
- Strict JSON validation.
- Reparse point protection.
- Synchronization state metadata validation.
- Corrupted state rejection.
- Persistent state loading.
- Atomic state replacement.
- Manual end-to-end deployment validation.
- Manual network outage and recovery validation.

#### Documentation

- Comprehensive installation and operation guide.
- Configuration reference covering all 27 properties.
- SSH configuration and authentication instructions.
- Remote environment preparation instructions.
- VS Code automatic startup security considerations.
- Troubleshooting and recovery instructions.
- Regression testing instructions.
- Known implementation limitations.
- AI-assisted development disclosure.
- MIT License.

### Validated environment

- Windows 10.
- PowerShell 7.7.0.
- Native Windows OpenSSH.
- Visual Studio Code.
- Android 10 with Termux as the remote environment.

### Known limitations

- Windows is currently required on the development computer.
- Remote systems must provide compatible Unix filesystem
  operations and command-line utilities.
- Remote environments other than Termux have not been
  formally validated.
- Synchronization is one-way.
- Remote deletions are not automatically propagated.
- Atomic replacement is performed per file, not per release.
- Reconciliation does not independently detect remote changes.
- Remote file permissions are fixed at 600.
- Remote directory permissions are fixed at 700.
- Watcher duplicate-instance protection is limited to the
  same Windows session and workspace.

[Unreleased]: https://github.com/Sirkarum/sk-auto-deployment/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/Sirkarum/sk-auto-deployment/releases/tag/v1.0.0