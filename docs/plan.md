# Delivery plan

Updated 2026-12-09. The first release target is the local Apple silicon Mac, with single and bulk cancellation of waiting and active system downloads within one user-authorized folder. Public distribution follows separate qualification.

- [x] Establish the native Xcode app, shared Swift modules, scoped access, default dry-run policy, Tidal identity, and actual Icon Composer source.
- [x] Remove the production sample-data/Demo path; validate real-folder discovery, read-only diagnostics, responsive large-library rendering, and Settings.
- [x] Create signed local C1 `cd1afcf094cfc7bfcb5049f44451d58b3f0eebd4` — `feat: add native iCloud Drive monitoring app`.
- [x] Add passive row hover cards; source/build checks passed, user confirmed actual card appearance; create signed local C2 `da80b9bc6e2c1e2401e26a47fc8e166dad0afe52` — `feat(ui): add passive hover cards to app rows`.
- [x] Identify the material contract gap: diagnostic downloading records are not the full Finder backlog, and app-request controls cannot cancel pre-existing system requests.
- [x] Create signed local C3 `94ddafbccb8463a1759ff4c35a4ce6484c23034e` — `fix(sync): separate system backlog from diagnostic records`, preserving the unresolved main use case and red persistence gate.
- [x] Repeat a live stop of an already-requested, app-triggered download with zero bytes completed. File Provider confirmed the stop while a separate untreated download completed with its original bytes.
- [x] Stop a Finder-started request through an isolated signed app with its restored Test Uploads bookmark. Decline once before approving. Verify the untouched synthetic control completes with its original bytes.
- [x] Verify a mixed Finder batch in the isolated signed app. It stopped both eligible downloads, skipped two ineligible rows, and left the independent control's download to complete byte for byte.
- [x] Qualify a transfer with nonzero progress. The signed Release stopped the 16 MiB fixture after 1,035,550 bytes. File Provider confirmed the exact stop, and an explicit retry matched the original SHA-256.
- [x] Recheck status and existing-folder restoration on the local Mac. The December 8 native tests and actual restoration passed.
- [x] Add bulk cancellation of app-owned plans and waiting requests. The native regression confirms that all eligible changes publish together before further submission. The staged app passed single and bulk cancellation of dry-run plans.
- [x] Verify local Release signing, hardened runtime, existing-folder restoration, and visible status and app-request views on Apple silicon.
- [x] Wire the exact-file stop into the native file table and inspector for single and bulk selection. Preserve the live confirmation policy and show individual results. Run the native test suite.
- [x] Verify actual provider cancellation in the canonical Release with its restored Test Uploads bookmark. Both mixed-origin stops were confirmed, the app recorded its own submitted request as cancelled, and the independent control completed byte for byte.
- [x] Retry both stopped files through the canonical Release. Verify that both prior stop labels clear, both recovered files match their original SHA-256, and both submitted requests leave the active list.
- [x] Verify passive directory discovery in Dry Run and Live against a cloud-only fixture. The fixture stayed dataless with both download flags clear.
- [x] Add and test a thread-local macOS guard that disables data materialization during filesystem discovery and stop preflight.
- [x] Refresh and verify the C3 universal app/archive; preserve a truthful documentation progress milestone with current failed gates stated.
- [ ] Qualify cancellation of every outstanding request in the authorized iCloud Drive, Documents, and Desktop trees. A read-only census resolved 117,914 distinct fetch-job IDs to in-scope regular files with materialization disabled. Exact Finder selections canceled 1,325 original live jobs and preserved the cloud copies. The native app reported Stop unavailable for three older pending files, and a separate observation received zero exact Progress publications for those files. In Test Uploads, repeating an unpublished request exposed a cancellation handle and the original provider job stopped. Foundation can start a new transfer if the pending request clears before the repeat, so the existing Stop action uses passive observation. The 23:55 provider counter and job list both recorded 114,444 downloads. Whole-scope cancellation remains open.
- [x] Implement independent read-only inventory, remove app download initiation, and retain scoped stop actions.
- [x] Verify the signed read-only inventory with no folder selected. The provider count, listed jobs, and resolved paths matched at 113,787. Verify the first and last pages, full-snapshot search, and the untouched Test Uploads control.
- [x] Verify single-instance enforcement with an additional Launch Services open and a direct executable launch. Both left the original running process as the sole instance.
- [ ] Resolve the remaining functional and acceptance gates before claiming overall delivery.
- [ ] Handoff with unresolved platform/action and distribution qualifications stated explicitly.

The user authorized one test folder. Two already-synced files supplied live app-triggered and Finder-triggered download tests on December 9. No Foundation proxy passed the target URL and download-kind checks, and Finder offered no stop action for the sampled requests. Both cloud copies stayed confirmed. The originals matched the pre-trial Time Machine snapshot after recovery, and the Word control stayed local and unchanged during the separate Finder trial. A local calibration delivered exact-file subscriptions from a known publisher even though the returned proxies lacked their file URL and kind. The subsequent read-only live sample received zero raw exact callbacks for 12 downloads. See [verification](verification.md).

A 70-byte synthetic fixture uploaded directly in Test Uploads. The 16 MiB and 12 MiB companions remained pending at the 30-minute readiness deadline. Canceling a coordinated read left the earlier download queued. In a separate trial, File Provider recorded a user cancellation for the exact app-triggered request 119 seconds after the scoped Progress cancel. The item remained cloud-only, unpaused, and backed by iCloud. The macOS pending-file open alert still needs a working desktop connection and a previously observed Finder request to verify its effect.

## Phase ownership

| Owner | Responsibility |
|---|---|
| Integration | Model/client lifecycle, native build/test/runtime, exact app identity, artifacts, and exclusive staging/committing |
| Backend research | Public API contract, provider diagnostic grammar, typed snapshots, and focused parser tests |
| Native service | Same-app authorization, fixed read-only command allowlist, public progress registry, session/run loop, privacy |
| Native UI | System Downloads, independent inventory, separate backlog, batches and diagnostics, and on-demand file browser |
| Agents Orchestrator / Project Shepherd | Independent material review, source/actual-evidence distinction, concise canonical documentation and quality gates |

## Required contracts

The primary system view must not present dozens of explicit downloading records as a complete list of queued files or compare that count directly with Finder's byte total. Provider backlog, published batches, and brctl records remain separate and may overlap. Logical size is not remaining network traffic. Unknown direction/capabilities remain unknown; no English-description inference or unverified cancellation control is permitted.

Inventory pages accept snapshot ID, search, and offset. A confirmed batch stop sends one cancel signal to a revalidated live Progress proxy identified by ID and kind. Diagnostic subprocesses are internally allowlisted, have a 128 MiB output cap, and serialize without duplicate same-kind reads. Localized published descriptions stay local and in memory. The main app stays sandboxed, and the same-user helper validates its enclosing app.

Detailed file metadata starts on opening the file browser. Directory discovery, metadata updates, search, and inspection must leave cloud-only file contents untouched. The 60-second discovery notice is soft. Continue preserves the scan, and Cancel retains partial results. Read Only is the launch default, and Allow Stops enables explicit selected-file stops with the configured confirmation. Live validation uses explicitly authorized fixtures.

Outstanding downloads uses a provider diagnostic snapshot, independently of folder discovery. Job IDs survive path lookup failures. The list reports count mismatches and pages the same snapshot without claiming a complete queue or inferring cancellation handles. App download initiation and Finder reveal actions were removed.

For a live stop, the sandboxed app uses its selected-folder access to observe an exact regular file. It revalidates the file identity, folder scope, current download request, and absence of an upload before dispatching. The canonical Release confirmed stops through a restored Test Uploads bookmark. In the live probe and synthetic calibration, the proxy omitted its own URL and operation kind, and the subscription exposed no publisher identity. Skip ambiguous, stale, or mismatched candidates and keep the result unconfirmed whenever the provider outcome cannot be determined. [Apple Progress subscription contract](https://developer.apple.com/documentation/foundation/progress/addsubscriber%28forfileurl%3Awithpublishinghandler%3A%29) · [App Sandbox constraints on published Progress](https://developer.apple.com/documentation/foundation/progress/publish%28%29)

A batch applies the same checks to each selected file and reports outcomes per file. Compare each confirmed stop with a separate untreated download. The acceptance matrix needs both Finder and app origins, queued and transferring requests that actually publish an eligible operation, and a mixed selection with a skipped item and an independent control.

## Evidence and completion boundary

C1/C2 checks and artifacts remain preserved evidence for those milestones, not proof that the clarified primary use case is satisfied. Public Progress documentation and the installed SDK expose cooperative published-operation cancellation, not a general complete Finder queue API. The observed aggregate advertised cancellation and pause unavailable. Per-item pause on macOS 26 also affects uploads, persists, and is not queue cancellation. Eviction changes local data and is not a substitute.

A Progress cancellation carries a pending result until the provider state confirms the request cleared while the same cloud item remains available. The provider log is lab evidence. The release acceptance needs an unaffected independent download and verified recovered bytes after starting a new download from Finder.

The December 9 native check covered restoration of the thread I/O policy after a failed metadata read. The December 8 Debug app restored the saved folder and retained partial discovery results when the scan was canceled. The December 10 signed Release qualified the provider inventory and singleton on Apple silicon. The November 1 bookmark failure and C3 universal artifact remain historical evidence. Drive-wide cancellation, full accessibility coverage, and public distribution qualification remain open. See [verification](verification.md).
