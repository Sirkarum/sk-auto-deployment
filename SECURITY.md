# Security Policy

## Supported versions

Security reports are welcome for the current stable version, `1.0.0`. Older releases, when available, may not receive fixes. Support is best-effort; no response or remediation deadline is guaranteed.

## Reporting a vulnerability

Use the repository's **Security and quality > Advisories > Report a vulnerability** feature when private vulnerability reporting is enabled. If it is unavailable, open an issue requesting a private reporting channel without describing the vulnerability or including sensitive information.

Include the affected package version, relevant environment, a minimal reproduction, expected and actual behavior, impact and any proposed mitigation. Use an isolated environment you control or are authorized to test. Redact credentials, private hostnames, personal information, deployment configuration and production data. Do not post exploit details or sensitive logs in public issues or pull requests.

The maintainer will assess reports and coordinate disclosure where practical. Fixes, release timing and advisory publication are decided by the maintainer. No bounty or guaranteed support service is offered.

## Deployment security

Review [configuration](docs/CONFIGURATION.md), [testing](docs/TESTING.md) and the [reliability audit](docs/RELIABILITY-AUDIT.md) before deploying. Use strict SSH host verification, least-privilege access and isolated test targets. Do not disable security controls to work around configuration errors.

This project has not undergone an independent security audit. The MIT [license](LICENSE) governs distribution and use.
