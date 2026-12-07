# Contributing to SK Auto Deployment

Bug reports, suggestions and focused contributions are welcome. The project maintainer determines scope, architecture, acceptance of changes and release timing. A contribution does not confer write access or a guarantee of acceptance.

## Proposing changes

- Check the [README](README.md), [roadmap](docs/ROADMAP.md) and existing issues before proposing work.
- For bugs, provide the version, environment, reproduction steps and expected and observed behavior, with sensitive information removed.
- Discuss substantial features, public interface changes and security-sensitive design decisions before implementing them.
- Report vulnerabilities using the [security policy](SECURITY.md), not a public issue containing vulnerability details.

## Development and submission

1. Fork the repository and create a focused branch from `main`.
2. Follow [development instructions](AGENTS.md) and existing PowerShell style. Preserve compatibility with PowerShell 7.5 or later.
3. Keep changes scoped, documented and backward compatible unless a breaking change has been agreed.
4. Validate syntax and run relevant tests in isolated, non-production workspaces. See [testing](docs/TESTING.md). Report results and limitations accurately.
5. Submit a pull request describing the problem, changes, proposed PATCH/MINOR/MAJOR classification and validation. Do not bump the package version or create release tags unless requested by the maintainer.

The maintainer may review, request revisions, decline or integrate contributions through the project's established workflow. External pull requests are welcome; the maintainer's own workflow uses local merges unless otherwise agreed.

## Privacy and licensing

Use a public alias and a privacy-preserving commit email if desired. Never commit private keys, tokens, real deployment configurations, synchronization state, raw logs or personal infrastructure information. Submit only material you have the right to contribute under the project's [MIT license](LICENSE). Respect other contributors and keep discussion constructive and technical.
