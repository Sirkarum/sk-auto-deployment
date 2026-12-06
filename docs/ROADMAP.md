# SK Auto Deployment - Roadmap

Version 1.0.0 scope is reliable one-way per-file deployment from one authoritative Windows workspace. The following are planned candidates, not commitments or assigned release dates. Prioritize confirmed defects affecting the supported scope before feature expansion.

| Candidate | Purpose |
|---|---|
| Remote checksum audit | Detect independent remote drift |
| Force synchronization and status reporting | Explicit operator recovery and visibility |
| Configurable permissions and group ownership policy | Broader hosting compatibility |
| Abandoned staging cleanup | Safe recovery of positively identified stale artifacts |
| Exclusion/state migration | Reviewed changes without manual baseline recreation |
| Duplicate deployment suppression | Avoid redundant queued events after reconciliation |
| Multi-workspace and distributed coordination | Separate supported operating model requiring design review |
| Broader platform and failure testing | Hard-linked destination, cross-session locking, watcher exclusion, inaccessible directories, physical network interruptions, diagnostic failure paths and other untested cases |

Application-wide atomic releases and automatic rollback are outside the current tool scope; consider separately only if requirements change. Do not weaken current security guarantees to support new environments. Version changes follow AGENTS.md and require approval for minor or major increments.
