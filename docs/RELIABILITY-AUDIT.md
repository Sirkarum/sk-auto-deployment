# SK Auto Deployment - Pre-release Reliability Audit

## 1. Audit scope and status

| Property | Value |
|---|---|
| Package version | 1.0.0 (unreleased) |
| Branch | `feature/initial-package` |
| Reviewed package revision | `5cb8f94` |
| Audit date | 2026-12-05 (local time) |
| Publication | Pending documentation review and maintainer approval |
| Audit method | Source inspection and controlled integration testing |

This document records the Phase 1 reliability audit and subsequent integration findings. Source inspection establishes implementation behavior and possible failure paths; it does not establish runtime reproduction or prove that every race condition is absent. Sections 2-6 and 10-11 describe historical evidence before corrections. Final dispositions are in the register and section 13.

Prior validation: 99/99 local regression checks passed; manual isolated Termux deployment and existing consumer application startup validation passed. These results predate the proposed reliability corrections.

## 2. Inspected components

Module line numbers refer to the reviewed revision and may change during implementation.

| Component | Location | Inspection result |
|---|---|---|
| `New-SKDeploymentSnapshot` | `scripts/SK-Deployment.psm1`, 812-967 | Protected source read, verified snapshot hash and size |
| `Send-SKDeploymentSnapshot` | 986-1286 | Protected snapshot transfer, local and remote verification |
| `Install-SKDeploymentSnapshot` | 1306-1508 | Atomic remote replacement and installed content verification |
| `Invoke-SKDeployment` | 1696-1886 | Preserves installation metadata; cleanup attempted |
| `Invoke-SKDeploymentWithRetry` | 1906-2012 | Fresh deployment per attempt; bounded retry count |
| `Get-SKDeploymentInventory` | Module function | Protected file hashing; per-entry error collection |
| `Save-SKDeploymentState` | 2840-3056 | Verified temporary state and atomic replacement; post-replacement ambiguity |
| `Update-SKDeploymentState` | 3358-3476 | Uses deployment metadata; in-memory rollback on exception |
| `Get-SKDeploymentChanges` | 3497-3622 | Hash and size comparison; aborts on inventory errors |
| `Invoke-SKDeploymentReconciliation` | 3644-3754 | Per-candidate deployment and state persistence; failure reporting |
| Watcher | `scripts/Watch-SKDeployment.ps1`, 529 lines | Sequential processing; recovery scheduling and locking limitations |
| Workspace and baseline initialization | Locking reference search | No shared transaction lock identified |

## 3. Verified design invariants

- Source and snapshot contents are protected against ordinary concurrent Windows writes and deletion while their read handles are held.
- Snapshot hash and size flow through transfer, installation, deployment result and state update without rereading the current source for deployed metadata.
- Transfer and installation verify snapshot contents; remote installation uses same-filesystem atomic replacement and verifies the installed file.
- Each retry starts a fresh deployment operation and may capture a newer local version.
- Skipped operations do not create successful deployment state entries.
- State persistence uses a verified temporary file and atomic replacement; this alone does not provide transaction isolation or guarantee crash durability.
- Reconciliation compares local inventory with recorded state, not the live remote filesystem.
- Local deletions are not propagated remotely.

These are source-level observations under the supported operating model, not guarantees against arbitrary external modifications or concurrent independent writers.

### Concurrent modification acceptance scenario

| Event | Local | Remote | Recorded state |
|---|---|---|---|
| Initial | V1 | V1 | V1 |
| Save and capture V2 | V2 | V1 | V1 |
| Transfer V2; save V3 | V3 | V1 | V1 |
| Install and verify V2 | V3 | V2 | V1 |
| Persist V2 result | V3 | V2 | V2 |
| Reconcile V3 | V3 | V3 | V3 |

The intermediate state must record V2 even if V3 has the same size or timestamp. V3 must eventually be deployed after local changes stop, including when its filesystem event is missed. Tests must use controlled synchronization points and independent local, remote and persisted-state checksums.

## 4. Finding register

P0 = critical reliability; P1 = operational reliability; P2 = maintenance. Priority is not a claim of runtime reproduction.

| ID | Priority | Finding | Evidence status | Resolution |
|---|---|---|---|---|
| AUDIT-001 | P0 | Post-replacement state failure ambiguity | Code-level recovery gap | Corrected; R03/R09 passed |
| AUDIT-002 | P0 | Reconciliation starvation | Code-level limitation | Corrected; R04 passed |
| AUDIT-003 | P0 | Incomplete filesystem error recovery | Code-level limitation | Corrected; R04 controlled injection passed |
| AUDIT-004 | P0 | Failed events rely entirely on reconciliation | Existing design; recovery unverified | Corrected; R04/R09 passed |
| AUDIT-005 | P2 | Outdated watcher description | Confirmed documentation issue | Corrected in watcher and release documentation; review pending |
| AUDIT-006 | P0 | Inventory errors abort entire comparison | Confirmed code-level limitation | Corrected; R05 passed |
| AUDIT-007 | P1 | Reconciliation success semantics | Reporting limitation | Corrected; R07/R08/R09 passed |
| AUDIT-008 | P1 | Incomplete deployment transaction locking | Code-level coverage limitation | Corrected within scope; R07/R09 passed |
| AUDIT-009 | P1 | Inconsistent application root permission enforcement | Runtime reproduced (SEC-008) | Corrected; R06 passed |
| AUDIT-010 | P1 | Inconsistent exclusion enforcement across ancestor paths | Runtime reproduced (EXCL-OBS-002) | Corrected; R06 passed |

## 5. Detailed findings and acceptance criteria

### AUDIT-001 - Post-replacement state failure ambiguity (P0)

**Evidence:** `Save-SKDeploymentState` replaces the persistent file without requesting a backup, then validates the installed checksum. `Update-SKDeploymentState` restores the previous in-memory entries and timestamp on any thrown exception. The watcher reloads persistent state before reconciliation, but not immediately on every failed save.

**Risk:** A failure after replacement can leave the in-memory state older than the persistent state. Further updates may operate on stale state. If the persistent file cannot be validated, ordinary reconciliation may fail. A related recovery risk exists when remote replacement succeeds but confirmation is lost.

**Required action:** Distinguish pre-commit failure from ambiguous post-commit failure. Establish a validated authoritative recovery state or stop further state mutations until recovery is safe. Do not silently trust corrupt state or assume an unsuccessful response means the remote file was unchanged.

**Acceptance tests:** Inject failures before and after state replacement, including initial creation; inspect memory and disk independently; verify unrelated entries are preserved, no false deployment success is reported, and recovery or explicit safe failure is deterministic. Test remote installation with lost confirmation as well.

**Plan mapping:** 5.4, 5.7, 7.1-7.2.

### AUDIT-002 - Reconciliation starvation (P0)

**Evidence:** The watcher requires `$PendingEvents.Count -eq 0` before starting reconciliation. Continuous events can keep an unrelated pending path in its debounce period indefinitely.

**Risk:** Missed events and failed deployments may remain unreconciled while unrelated filesystem activity continues.

**Required action:** Give due reconciliation a fair execution opportunity independently of queue emptiness, while maintaining serialized deployment, reasonable debounce behavior and bounded work scheduling. Avoid claiming a strict wall-clock deadline when a native transfer or retry is already running.

**Acceptance tests:** Sustain events on one path while another path has an outstanding change with no delivered event. Verify reconciliation services the outstanding path and ordinary event processing continues. Verify eventual convergence after activity stops.

**Plan mapping:** 4.6-4.9, 7.1-7.2.

### AUDIT-003 - Incomplete filesystem error recovery (P0)

**Evidence:** The watcher subscribes to `Error` but only logs the exception and continues. It does not explicitly request reconciliation or recover a failed monitoring instance.

**Risk:** Buffer overflow may lose notifications; other monitoring errors may leave event delivery impaired.

**Required action:** Request reconciliation after monitoring errors. Distinguish buffer overflow from errors requiring watcher recreation or explicit safe failure. Preserve subscriptions, cleanup and exclusive ownership during recovery.

**Acceptance tests:** Inject a controlled overflow/error condition; verify missed changes are recovered and subsequent valid events are processed. Test recreation or clear failure behavior for a non-overflow monitoring error.

**Plan mapping:** 4.7, 5.9-5.10, 7.1-7.2.

### AUDIT-004 - Failed events depend on reconciliation (P0)

**Evidence:** The watcher logs `AUTO-FAILED` and removes the pending path in `finally`. Retry exhaustion throws. There is no separate failed-path queue.

**Risk:** If reconciliation is starved or cannot inventory the application, outstanding changes may not be recovered.

**Required action:** Validate reliable rediscovery through reconciliation after correcting its scheduling and inventory behavior. A separate failed-path queue is not required unless testing demonstrates a need. Account for ambiguous remote outcomes even if the local file has reverted to its previously recorded checksum.

**Acceptance tests:** Exhaust retries, restore connectivity without another filesystem event, and verify deployment and state convergence. Verify newer contents between attempts, missing/recreated files and restart recovery. Test a lost remote confirmation followed by a local revert; a local hash matching old state must not conceal an unresolved installation outcome.

**Plan mapping:** 4.7-4.9, 5.1-5.6, 5.8-5.11, 7.1-7.2.

### AUDIT-005 - Outdated watcher description (P2)

**Evidence:** The watcher help states that automatic remote deployment remains disabled, but `-EnableDeployment` enables it.

**Required action:** Correct the description to explain monitoring-only operation by default and explicit deployment enablement.

**Acceptance test:** Compare help text to parameter and runtime behavior.

**Plan mapping:** 7.1, 8.1.

### AUDIT-006 - Inventory error isolation (P0)

**Evidence:** `Get-SKDeploymentInventory` records per-file and directory errors and continues enumeration. It reports `Success = ($Errors.Count -eq 0)`. `Get-SKDeploymentChanges` throws whenever inventory success is false.

**Risk:** A single locked or temporarily inaccessible file can prevent unrelated files from being reconciled. Partial enumeration cannot safely establish that omitted paths were deleted.

**Required action:** Introduce explicit error classification and incomplete-inventory handling. Permit safe independent candidates where appropriate, defer affected files/subtrees, preserve security rejection and fail closed for invalid roots or unsafe scope. Do not merely remove the inventory success check. Preserve strict baseline validation and avoid false deletion reporting or complete-success claims on incomplete inventory.

**Acceptance tests:** Hold one file open incompatibly while another file changes; verify the independent safe file is reconciled and the locked file is recovered later. Test disappearing files, inaccessible subtrees, invalid roots, reparse points and exclusion handling. Verify omitted paths are not misclassified as deleted.

**Plan mapping:** 3.7-3.8, 4.1, 4.6-4.9, 7.1-7.2.

### AUDIT-007 - Reconciliation success semantics (P1)

**Evidence:** Reconciliation returns `Success = ($Failed -eq 0)` for the candidates from a single inventory pass. Additional changes may occur while that pass executes.

**Risk:** Operators may interpret a successful pass as proof that the entire application is currently synchronized. The watcher summary also omits the skipped count.

**Required action:** Clearly distinguish successful pass execution from complete synchronization. Report skipped, failed and incomplete-inventory outcomes accurately. Do not claim an independent remote audit or instantaneous global consistency.

**Acceptance tests:** Modify a file after inventory generation; verify the current pass does not claim global synchronization, and a later pass detects the change. Verify reporting for skipped candidates, state-save failures and partial inventory.

**Plan mapping:** 4.4-4.9, 5.7, 7.1-7.2, 8.1.

### AUDIT-008 - Deployment transaction locking (P1)

**Evidence:** The watcher uses `Local\\SKDeployment-$WorkspaceHash`, a session-local Windows mutex based on normalized workspace path. The inspected module and initialization scripts contain no identified shared deployment transaction lock. Individual file handles protect content but not a remote installation plus state persistence transaction.

**Risk:** Concurrent writers can install different versions out of order, persist stale results, or overwrite each other's state entries. Separate workspaces or computers can target the same remote destination without shared protection.

**Required action:** Define and enforce the supported single-authoritative-workspace operating model. Design shared coordination for supported watcher, manual deployment, baseline and state-mutating operations. Cover the relevant state load, remote installation and state persistence sequence, not just individual file writes. Investigate cross-session protection and safe abandoned-lock recovery. Ensure nested calls do not deadlock. Distributed remote locking is deferred unless the release requirements establish a need; document unsupported concurrent writers.

**Acceptance tests:** Reject or safely serialize duplicate watchers and supported manual/baseline operations; test simultaneous state updates, stale-state handling, lock release and reacquisition after interruption, and cross-session behavior if supported. Verify no lost updates or remote/state ordering mismatch under supported concurrency.

**Plan mapping:** 6.1-6.7, 7.1-7.2.

### AUDIT-009 - Inconsistent application root permission enforcement (P1)

**Evidence:** SEC-007 rejected nested file deployment when the remote application root had mode 755. SEC-008 successfully deployed a root-level file under the same invalid root permissions. Independent inspection confirmed the installed file. Root permissions were restored to 700.

**Root cause:** Root-level file deployment bypasses directory creation validation. Atomic installation does not independently enforce application root ownership and permissions.

**Risk:** Security requirements are enforced inconsistently depending on destination depth. Changes to directory security metadata after earlier validation may remain undetected.

**Required action:** Enforce application root and destination parent ownership and permissions consistently before atomic installation. Preserve containment, symbolic link rejection, checksum verification and atomic replacement controls.

**Acceptance tests:** Reject nested and root-level deployments with invalid root permissions; verify parent security metadata at installation time, ownership, destination preservation, staging cleanup and successful deployment under valid conditions.

**Plan mapping:** 3.6, 7.1-7.2, 7.4, 7.7.

**Evidence reference:** SEC-008, report 4f49de4666854bd8a866b6d5ca761295.

### AUDIT-010 - Inconsistent exclusion enforcement (P1)

**Evidence:** EXCL-OBS-002 reproduced a direct deployment of `exclusion-edge-cases/example.db/nested/data.txt` despite its omission from inventory. Independent remote SHA-256 matched the synthetic source. Immediate descendant deployment was rejected; the permitted `example.db.php/data.txt` control succeeded. Original state and remote baseline were preserved. Report: b5b0c133a49245a6a630c004272bf2b5.

**Risk:** Content omitted from inventory may be transferred through direct or event-driven deployment. The latter path has not yet been reproduced. Reconciliation cannot discover changes to such omitted content.

**Required action:** Define consistent exclusion semantics for files, directories and ancestors, preserving ordinary excluded content and legitimate similar names. Apply the same decision to inventory, direct deployment, retries, state validation and watcher processing. Prefer conservative exclusion behavior until the policy is explicit; do not silently broaden deployment eligibility.

**Acceptance tests:** Verify immediate and deeply nested descendants, regular files matching directory rules, directories matching filename patterns, permitted controls, watcher behavior and unchanged remote excluded objects. No excluded state entries or staging residue may result.

**Release mapping:** R06, R10.

## 6. Historical phase plan (superseded)

| Phase | Work | Planned steps |
|---|---|---:|
| 1 | Source code audit | 9 |
| 2 | Automated integration testing infrastructure | 8 |
| 3 | Core deployment integration tests | 9 |
| 4 | Concurrent modifications and state accuracy | 9 |
| 5 | Failure and recovery testing | 11 |
| 6 | Deployment locking validation | 7 |
| 7 | Corrections and final regression validation | 8 |
| 8 | Documentation and publication | 10 |
| Total | | 71 |

The original plan is retained for traceability. Its final historical progress was 24/71 (33.8%) after closure of the exclusion investigation in this revision. Closure is not defect resolution. The approved R01-R12 plan in section 12 supersedes remaining original steps and mappings; no further progress is measured against the original denominator. Earlier detailed acceptance criteria are evidence and guidance, scoped by sections 7 and 12.

## 7. Release acceptance criteria (revised)

- All P0 findings resolved and verified; AUDIT-007 through AUDIT-010 corrected within the single-authoritative-workspace support boundary. AUDIT-005 documentation corrected.
- Recover from missed events, retry exhaustion, connection loss and restart. Verify ambiguous remote installation and state persistence, including local reversion to an old recorded hash. Never silently lose unresolved deployment work.
- Verify concurrent local modifications and eventual convergence, without requiring application-wide atomicity or arbitrary external writer coordination.
- Preserve excluded remote content, no deletion propagation, strict SSH verification, containment, reparse point rejection, file integrity, atomic replacement and existing remote security requirements.
- All 99 existing regression checks and new targeted regression tests pass. Independently compare remote content and state in isolated tests. Verify ordinary staging cleanup and report failures.
- Targeted Termux and conventional Linux validation under a non-root account; complete SEC-005, staged hard-link safety and required ownership/permission checks. A comprehensive group ownership policy is deferred unless needed to satisfy existing guarantees.
- Verify TEST-004 failure reporting in a combined test; no dedicated exploratory milestone is required.
- Revalidate existing consumer application without resetting configuration or baseline. Keep production separate from destructive test fixtures.
- Document limitations, tested environments and actual behavior; review public files/history for private data. Preserve original test evidence.
- Version remains 1.0.0. Publication and tagging require the agreed Git workflow and release approval.

## 8. Deferred roadmap

Deferred unless necessary for a release blocker: distributed locking and simultaneous multi-computer writers; application-wide transactions and automatic rollback (outside the current scope); remote checksum auditing, force synchronization and status dashboard; configurable permissions and comprehensive group ownership policy; advanced exclusion/state migration; general abandoned staging cleanup; exhaustive special-object, platform and fault-injection certification. No future version assignment is committed here.

## 9. Resolution tracking

For each finding, record the implementation commit, test names, observed results, remaining limitations and resolution status before release. The nine runtime findings have been corrected and passed targeted validation. AUDIT-005 help correction was implemented in R04; final documentation review remains part of R12. Section 13 records the final evidence. Commit identity will be established by the release commit.

## 10. Phase 3 remote security validation

Validation date: 2026-12-06.

Environment: Android 10, Termux, non-root SSH account, isolated test workspace. Runtime module unchanged.

### 10.1 Security scenario results

| Test | Scenario | Result |
|---|---|---|
| SEC-001 | Incorrect existing directory permissions | Passed |
| SEC-002 | Incorrect existing destination file permissions | Passed |
| SEC-003 | Symbolic link in destination parent | Passed after assertion correction |
| SEC-004 | Symbolic link at destination file | Passed |
| SEC-005 | Hard-linked destination file | Deferred - environmental restriction |
| SEC-006 | Directory at file destination | Passed |
| SEC-007 | Incorrect application root permissions - nested file | Passed |
| SEC-008 | Incorrect application root permissions - root-level file | Failed - AUDIT-009 confirmed |
| SEC-009 | Incorrect staging directory permissions | Passed |

Summary: nine scenarios investigated, seven passed, one confirmed deployment defect, one environmental limitation.

### 10.2 Additional security observations

| ID | Observation | Status |
|---|---|---|
| SEC-OBS-001 | Missing application root permission enforcement during root-level installation | Confirmed as AUDIT-009 |
| SEC-OBS-002 | Missing parent ownership and permission revalidation during atomic installation | Source observation; runtime verification pending |
| SEC-OBS-003 | Snapshot chmod occurs before explicit hard-link count verification | Source observation; runtime verification pending |
| SEC-OBS-004 | Final installation does not explicitly verify group ownership | Source observation; policy and runtime verification pending |

These observations are not independently reproduced defects until behavior and applicable security requirements are established.

### 10.3 Environmental limitations

**ENV-001 - Hard-link creation denied under Android/Termux**

SEC-005 fixture creation failed. Direct SSH diagnostics confirmed the link utility was available, source and destination were on the same filesystem device, and the synthetic source had correct ownership and permissions. The link command returned exit code 1 and Permission denied. The original file remained unchanged.

The exact operating-system policy responsible was not established. Android security restrictions are suspected. Do not weaken operating-system security settings to enable the test. Repeat SEC-005 and applicable staging hard-link tests on conventional Linux before release.

### 10.4 Testing infrastructure defects

| ID | Description | Status |
|---|---|---|
| TEST-001 | JSON timestamp type mismatch during production integrity comparison | Corrected and verified |
| TEST-002 | Incorrect PSIsContainer use on parent DirectoryInfo objects | Corrected and verified |
| TEST-003 | Missing symbolic link rejection identifier in test assertion | Corrected and verified |
| TEST-004 | Insufficient SSH worker exception reporting | Corrected; failure-path verification pending |
| TEST-005 | Null argument converted to empty backup path during document replacement | Corrected and verified |
| TEST-006 | Nested array passed as one worker path | Corrected and verified |

The runtime already uses NullString.Value for state replacement; TEST-005 is confined to the documentation update script. Original failure reports remain historical evidence and must be retained.

### 10.5 Conventional Linux validation requirements

Use a dedicated, isolated Linux environment with OpenSSH and a standard non-root deployment account.

- Complete SEC-005 and verify preservation of the other hard-linked file.
- Investigate staged snapshot hard-link handling before permission modification.
- Validate application root, parent directory and staged file ownership enforcement.
- Verify existing ownership guarantees; defer a comprehensive group ownership policy unless needed for those guarantees.
- Repeat security regression tests after correcting AUDIT-009.
- Verify correct deployment behavior under valid permissions.
- Verify TEST-004 diagnostic reporting with a deliberately failed test worker.

Conventional Linux validation is a pre-release requirement. It does not replace existing Android/Termux compatibility tests.

### 10.6 Evidence retention

Security integration reports are retained under tmp/integration-tests/logs. The dedicated security workspace and relevant synthetic fixtures are retained for subsequent investigation. Selected production resources were independently verified throughout the security tests. Intentionally altered test directory permissions were restored. No deployment runtime source changes were made during this investigation.

Private workspace paths, SSH configuration, credentials and machine-specific test artifacts must not be published.

## 11. Phase 3 exclusion validation (closed investigation)

All 12 original EXCL scenarios passed on 2026-12-06: 57/57 matching assertions (EXCL-001 to 008), 14/14 direct skips (009), exact seven eligible inventory objects (010), seven successful reconciliation deployments and zero subsequent candidates (011), and preservation of all 14 excluded remote objects through retry-wrapper attempts and an eligible file update (012). Original failed TEST-006 report retained; corrected report b3a8a4d487504c95b0646e861f0399c6. Inventory report 31d55fbb21a440ea8bafafec45212459; reconciliation report d44f3519505e43efb60f110b458bc1d3; preservation report 400ea95f6d9b4e308d44f9d12484e3fe.

| Observation | Disposition |
|---|---|
| EXCL-OBS-001 | Regular file named logs was excluded; resolve/document type semantics with AUDIT-010. |
| EXCL-OBS-002 | Historical deployment inconsistency; corrected by R06. Preserve synthetic evidence. |
| EXCL-OBS-003 | Documented configuration limitation verified: adding index.php to exclusions rejected old state; original configuration restored seven entries without state mutation. Report 727d7fdb51cf4878b2efa536a4ffc79a. Advanced migration deferred. |

The watcher exclusion path remains a targeted regression requirement, not a proven failure. The exclusion workspace contains retained edge-case deployments not represented in its seven-entry state; do not treat it as a clean baseline for unrelated tests. Security and synchronization workspaces and historical reports remain retained. Step 3.7 investigation is closed; R06 corrected the confirmed defect.

## 12. Active 1.0.0 release completion plan

Approved 2026-12-06. Scope: one authoritative Windows workspace deploying locally developed and tested eligible files to a remote Linux/Termux target through SSH/SCP. The tool guarantees individual file integrity and replacement within supported conditions, not application-wide consistency, external remote edits or multiple independent writers. Stop the watcher before configuration changes or unsupported maintenance. No new feature scope without explicit approval.

| ID | Work item | Priority | Status |
|---|---|---|---|
| R01 | Consolidate findings and finalize release scope | Preparation | Passed |
| R02 | Validate local deletion protection and ordinary staging cleanup | P0 | Passed |
| R03 | Correct ambiguous installation and state recovery (AUDIT-001) | P0 | Passed |
| R04 | Correct reconciliation scheduling and watcher recovery (AUDIT-002/003/004) | P0 | Passed |
| R05 | Correct inventory error isolation (AUDIT-006) | P0 | Passed |
| R06 | Correct remote permissions and exclusion enforcement (AUDIT-009/010); address staged hard-link safety | P1 | Passed |
| R07 | Minimum supported locking and reporting (AUDIT-007/008) | P1 | Passed |
| R08 | Combined concurrent modification and state accuracy tests | Validation | Passed |
| R09 | Combined failure, retry and automatic recovery tests | Validation | Passed |
| R10 | Full regression suite, Termux and targeted conventional Linux validation | Validation | Passed |
| R11 | existing consumer application compatibility validation | Validation | Passed |
| R12 | Documentation (AUDIT-005), changelog, roadmap and approved publication | Release | Pending |

Use existing verified evidence rather than repeating tests on unchanged components. Combine related fixes and tests; implement directly when evidence is sufficient. Recheck affected behavior and run final regressions. Preserve source integrity and isolated fixtures, and record failures rather than treating them as passes. New investigations are required only when normal deployment/recovery, data integrity, excluded content or existing security guarantees are at risk. Otherwise record a future improvement. Track the 12 active milestones and open release blockers, not an estimated percentage of engineering effort. The final runtime was validated at package version 1.0.0; this documentation revision does not change runtime or version.

## 13. Final release validation (2026-12-06)

| Milestone | Evidence | Result |
|---|---|---|
| R02 | R02-001: 14 remote objects preserved, three local deletions, staging empty | Passed |
| R03 | R03-001: persistent marker, local revert, restart, state convergence | Passed |
| R04 | R04-001: scheduling, controlled event failure, overflow and fatal handling | Passed |
| R05 | R05-001: actual exclusive file lock, healthy file deployed, later recovery | Passed |
| R06 | R06-001: root/parent permissions and ancestor exclusions | Passed |
| R07 | R07-001: independent process contention, stale state, reporting | Passed |
| R08 | R08-001: modifications at snapshot, transfer and state boundaries | Passed |
| R09 | R09-001: native command failures, four attempts, corrupt snapshot, injected acknowledgement/state failures, terminated worker and restart | Passed |
| R10 | 99/99 original checks; R10-001 native Linux deployment, inode replacement and pre-chmod hard-link rejection | Passed |
| R11 | Existing consumer configuration and state accepted; 15/15 unchanged, HTTP 200, protected files unchanged | Passed |
| R12 | Documentation, repository review, commit and approved tag | Pending |

### Residual scope and evidence limits

The release plan was narrowed to practical blockers. Historical acceptance lists are not claims that every listed scenario was run. SEC-005 (hard-linked destination) was not separately repeated on conventional Linux; R10 validated the distinct staged hard-link safety issue (SEC-OBS-003). Parent/root mode rejection was tested; exhaustive ownership permutations and installation-stage races were not. SEC-OBS-002 was addressed in source; group ownership policy (SEC-OBS-004) remains deferred. TEST-004 diagnostic reporting was improved but its dedicated failure-path acceptance was not separately confirmed. These are explicit residual limitations, not passing tests.

R09 used invalid native SSH/SCP options and controlled faults rather than physical network disconnection; process termination occurred after installation, not during transfer. R04 used injected watcher errors, not actual Windows buffer exhaustion. Cross-session mutex behavior was not independently tested. R06 exercised direct ancestor exclusion and permitted controls; no separate live watcher exclusion regression was recorded. Inaccessible-directory and arbitrary race coverage is not exhaustive. R11 used an isolated consumer copy for local comparison, not a live upgrade.

The tested deployment model is one authoritative Windows workspace and one remote target with no independent writers. No application-wide transaction, continuous remote audit, power-loss durability guarantee or independent security certification is claimed. See [Testing](TESTING.md) and [Roadmap](ROADMAP.md). Private evidence remains outside Git; no run-specific scripts or production configuration should be published without review.
