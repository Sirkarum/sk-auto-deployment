# SK Auto Deployment - Roadmap

Version 1.0.0 scope is reliable one-way per-file deployment from one authoritative Windows workspace. The following are proposed candidates, not commitments, assigned release versions or delivery dates. Prioritize confirmed defects affecting the supported scope before feature expansion.

## High priority - Operator visibility and recovery

| Candidate | Proposed scope | Completion criteria |
|---|---|---|
| Remote checksum audit | Read-only comparison of eligible local files, recorded state and actual remote content | Detect missing, changed and inaccessible remote files without modifying them; report incomplete scans explicitly. |
| Synchronization status reporting | Clear local/state/remote comparison results, with remote checks explicitly identified | Distinguish unchanged, pending, recovery, excluded, drift and unknown states; avoid claiming remote verification when none occurred. |
| Force synchronization | Explicit operator-requested redeployment of eligible files | Respect exclusions, locks, snapshot integrity, recovery markers and atomic installation; never propagate deletions. |

Recommended sequence: design the read-only audit and status model first, then implement explicit repair operations. Each is a proposed MINOR change if backward compatible.

## Medium priority - Reliability and compatibility

| Candidate | Proposed scope | Completion criteria |
|---|---|---|
| Duplicate deployment suppression | Avoid redundant queued events after reconciliation | No lost edits or recovery events during concurrent changes. |
| Abandoned staging cleanup | Identify and remove positively verified stale package-owned artifacts | Preserve active transfers and unrelated files; fail safely when ownership or inactivity is uncertain. |
| Configurable permissions and group ownership policy | Broader hosting compatibility through explicit secure options | Retain secure defaults and verify owner/group/mode at relevant operation boundaries. |
| Exclusion/state migration | Reviewed configuration changes without manual baseline recreation | Preview affected entries, preserve recoverability and avoid remote deletions; reject ambiguous migrations. |

## Lower priority - Broader operating models

| Candidate | Proposed scope |
|---|---|
| Broader platform and failure testing | Hard-linked destination, cross-session locking, watcher exclusion, inaccessible directories, physical network interruptions, diagnostic failure paths and other untested cases. Convert useful run-specific scenarios into reusable isolated tests. |
| Multi-workspace and distributed coordination | Separate supported operating model requiring design review, conflict policy and reliable coordination across hosts. |

Application-wide atomic releases and automatic rollback are outside the current tool scope; consider separately only if requirements change. Do not weaken current security guarantees to support new environments.

## Release planning and validation

- PATCH: compatible fixes, security corrections, documentation corrections and compatible performance improvements.
- MINOR: new backward-compatible capabilities, including optional configuration and public functions.
- MAJOR: incompatible interfaces, configuration, state or supported operating models.
- Classify actual changes before implementation. The maintainer approves MINOR and MAJOR increments and publication of release tags. Apply one increment per release, using the highest applicable classification. See [development instructions](../AGENTS.md).
- Before release, validate affected behavior and the complete local regression suite, document limits and migration requirements, update the changelog and confirm compatibility with consuming workspaces where applicable.

No target version numbers or dates are assigned to these candidates. Priorities may change based on defects, user feedback and maintainer decisions.
