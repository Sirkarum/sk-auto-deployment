# SK Auto Deployment - Testing

## Release validation

Version 1.0.0 was validated on Windows 10, PowerShell 7.7.0, native Windows OpenSSH, Android 10/Termux and a Debian-based AMD64 Linux container on WSL2.

## Local regression suite

Use a disposable workspace with the production scripts, example configuration, version file, scripts/dev and eight scripts/tests/Test-*.ps1 files. Initialize the workspace with `Initialize-SKDeploymentWorkspace.ps1`. Never run destructive fixtures in a consumer workspace. Run each test in an independent PowerShell process and inspect exit codes and summaries.

| Suite | Checks |
|---|---:|
| State corruption | 10 |
| Strict JSON | 17 |
| State loading | 16 |
| State paths | 14 |
| Reparse points | 3 |
| State replacement | 12 |
| State validation | 19 |
| Version management | 8 |
| Total | 99 |

Final results: 99 passed, zero failed, all eight exit codes zero.

## Isolated integration testing

The reusable harness in `scripts/tests/integration` provides isolated workspaces, assertions, run locks, barriers and persistent reports. Review its public configuration example and keep actual configuration ignored. Use a dedicated non-production SSH account and test root, strict host verification and same-filesystem application/staging directories. Never target a live application. Confirm the remote account and paths before enabling remote tests. Retain failed reports and inspect fixtures before cleanup.

The release integration scenarios and observed results are recorded in [Reliability audit](RELIABILITY-AUDIT.md), section 13. Run-specific orchestration scripts and raw logs were maintained locally; they are not a claim of a fully shipped automated integration suite. Controlled faults are not equivalent to exhaustive network or race testing.

For future releases run affected targeted tests and the complete local suite, preserve independent local/remote/state checksums, check staging cleanup, and verify production resources remain unchanged. Keep credentials, active configurations, raw logs and private test evidence outside Git.
