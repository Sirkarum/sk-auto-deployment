# SK Auto Deployment - Development Instructions

## 1. Project objectives

SK Auto Deployment is a standalone, reusable, PowerShell-based deployment utility.

The project must remain independent of third-party VS Code extensions and dedicated remote deployment services.

Prioritize:

- Security.
- Reliability.
- Data integrity.
- Backward compatibility.
- Maintainability.
- Minimal external dependencies.

## 2. Development workflow

- Work on one clearly defined task at a time.
- Do not introduce unrelated changes.
- Prioritize release blockers: normal deployment/recovery, integrity, excluded content and existing security guarantees.
- Combine related corrections and regression checks; reuse verified evidence. Defer non-blocking improvements to docs/ROADMAP.md.
- Do not expand the approved development scope without approval.
- Explain proposed architectural changes before implementing them.
- Validate changes before committing them.
- Document meaningful implementation decisions and limitations.
- Never expose credentials, private infrastructure information or sensitive configuration.

## 3. Version management

The `scripts/SK-Deployment.version` file is the authoritative package version.

SK Auto Deployment must maintain its version independently of the consuming project. Never create, modify or remove a consuming project's own `VERSION` file as part of package version management.

Use stable Semantic Versioning:

`MAJOR.MINOR.PATCH`

Every development task affecting a future release must be classified using one of the following labels.

### PATCH

Use for:

- Bug fixes.
- Security fixes.
- Backward-compatible corrections.
- Compatible performance improvements.
- Documentation corrections.

Command:

```powershell
.\scripts\dev\Update-SKDeploymentVersion.ps1 -Patch
```

### MINOR

Use for:

- New backward-compatible functionality.
- New optional configuration properties.
- New public module functions.
- Significant backward-compatible improvements.

Command:

```powershell
.\scripts\dev\Update-SKDeploymentVersion.ps1 -Minor
```

Minor version increments require maintainer approval.

### MAJOR

Use for:

- Breaking public interface changes.
- Incompatible configuration changes.
- Incompatible synchronization state changes.
- Removal of previously supported functionality.
- Changes requiring incompatible installation or migration procedures.

Command:

```powershell
.\scripts\dev\Update-SKDeploymentVersion.ps1 -Major
```

Major version increments require maintainer approval.

### Version management procedure

For every development task:

1. Identify the appropriate version classification.
2. Read the current package version.
3. Implement the approved changes.
4. Update the relevant documentation.
5. Execute the required regression tests.
6. Increment the version using the development utility.
7. Update CHANGELOG.md.
8. Verify the resulting version.
9. Include the version change in the Git commit.
10. Report the previous version, new version and classification in the task summary.

Apply only one version increment per release. Repository-only governance and planning documentation may be committed without creating a new package release; record notable changes under Unreleased in CHANGELOG.md and preserve existing release tags.

When multiple changes are included in the same release, use the highest applicable classification.

Do not increment the version for every individual implementation step or Git commit.

Do not increment the initial 1.0.0 version before its first public release.

Do not manually modify `scripts/SK-Deployment.version` when the version management utility can perform the operation.

The package version, consuming project version and synchronization state schema version are independent.

## 4. Git workflow

- Use main as the stable branch.
- Create a local feature branch for each approved development task.
- Implement and validate changes on the feature branch.
- Commit the completed changes.
- Push the feature branch to GitHub.
- Switch to main.
- Merge the validated feature branch locally.
- Prefer a non-fast-forward merge when appropriate.
- Push main to GitHub.
- Delete the completed local feature branch.
- Preserve the remote feature branch history.

Do not create GitHub pull requests unless explicitly requested.

Do not automatically publish releases or create release tags without maintainer approval.

Release tags must correspond to validated package versions.

Use the following tag format:

`vMAJOR.MINOR.PATCH`

## 5. PowerShell coding standards

- Maintain compatibility with PowerShell 7.5 or later.
- Use descriptive function and variable names.
- Include PowerShell comment-based help for public functions and scripts.
- Document non-obvious implementation decisions.
- Prefer ASCII-compatible source code and comments.
- Maintain consistent indentation.
- Use literal paths when handling filesystem locations.
- Use explicit error handling.
- Use try/finally when temporary resources require cleanup.
- Avoid unnecessary external dependencies.
- Preserve existing public interfaces unless a breaking change is approved.
- Do not suppress meaningful errors or warnings.

## 6. Security requirements

Preserve the following security controls:

- Strict SSH host key verification.
- Non-interactive SSH authentication.
- Local and remote path validation.
- Local reparse point protection.
- Remote symbolic link protection.
- Remote staging directory ownership and permission validation.
- SHA-256 transfer integrity verification.
- Atomic remote file replacement.
- Atomic synchronization state replacement.
- Strict synchronization state validation.
- Automatic remote deletion propagation disabled.
- Consistent ancestor exclusions, root/parent permissions and staged hard-link rejection.
- Persistent recovery markers and shared workspace transaction protection.

Do not weaken security controls to simplify implementation or resolve compatibility issues without explicit approval.

Never include private credentials, SSH keys, project-specific deployment configurations or runtime synchronization data in the public repository.

## 7. Testing requirements

- Validate PowerShell syntax after modifying scripts or modules.
- Execute relevant regression tests after implementation.
- Execute the complete regression suite before publishing a release.
- Require all regression tests to pass.
- Use isolated temporary environments when testing destructive operations.
- Preserve production configuration, version and synchronization state during tests.
- Clean up temporary test resources.
- Distinguish automated regression testing from manual integration testing.
- Do not claim validation of an environment or behavior that has not been tested.

## 8. Documentation requirements

Maintain the following files:

- README.md
- CHANGELOG.md
- scripts/SK-Deployment.version
- LICENSE
- AGENTS.md
- docs/CONFIGURATION.md
- docs/TESTING.md
- docs/ROADMAP.md
- docs/RELIABILITY-AUDIT.md
- SECURITY.md
- CONTRIBUTING.md

Update documentation when implementation changes affect:

- Installation.
- Configuration.
- Public functions.
- Runtime behavior.
- Security.
- Compatibility.
- Version management.
- Testing.
- Known limitations.

Preserve the AI-assisted development disclosure without identifying a specific AI provider or model.

## 9. Completion requirements

Every completed development task must report:

- Changes implemented.
- Version classification.
- Previous package version.
- Resulting package version.
- Validation results.
- Known limitations.
- Outstanding issues.
- Git status.

Do not report an implementation as complete when required validation has failed or remains outstanding.
