# Security and threat model

## System overview

A sandboxed SwiftUI app reads metadata in one selected folder and can request exact-file stops with explicit user authorization. A separate embedded, same-user, unprivileged XPC service reads fixed provider and account diagnostics, returns inventory pages and published progress, and can dispatch a stop to an eligible live published operation. macOS owns authentication, synchronization, and transport. The app and service run locally.

The development bundle is intended for local evaluation. Its security controls do not establish that it is ready for public distribution.

## Assets

- User documents and the integrity of their local and cloud versions.
- Sensitive file names, relative paths, sizes, dates, and sync error metadata.
- The security-scoped folder bookmark and its authorization capability.
- Accurate presentation of sync state and scoped stop outcomes.
- Availability of the Mac while processing large metadata queries.
- Private whole-account diagnostic output, which is confined to bounded helper memory and must not be logged or returned raw.

## Trust boundaries and entry points

The UI is the user's command boundary. The folder picker and bookmark resolution establish access to one folder. Metadata callbacks and resource values are external observations, not unquestioned proof of file safety or completeness. The stop preflight revalidates each selected target before asking macOS to stop a download.

The status service is unsandboxed under the same user. Inventory parameters are snapshot ID, search text, and offset. For the batch stop action, the service accepts a live publication ID and observed kind, revalidates cancellability, and calls `Progress.cancel()` on just that object. Caller validation requires the same effective UID, valid code, the expected identifier, and the executable path of the enclosing app.

Entry points include folder selection, bookmark loading, metadata notifications, Allow Stops, Yes/No confirmation, exact-file stop requests, and inventory paging. Names and error descriptions are untrusted display data, never shell commands or remote instructions.

## STRIDE analysis

| Threat | Component | Description | Mitigations | Residual risk |
|---|---|---|---|---|
| Spoofing | Folder and file identity | A stale bookmark or changed path could refer to an unexpected item | User selection, scoped bookmark resolution, canonical containment and resource revalidation before requesting a stop | Medium: filesystem state can change between validation and the system call |
| Tampering | User files | An operation could act on a file outside the selected folder or destroy a local version | No delete/evict/write-content operation; containment and symlink checks; reject directories and conflicts before stopping downloads | Low for implemented operations; cloud semantics still belong to macOS |
| Repudiation | Stop status | Sending a stop could be mistaken for a confirmed cancellation | Distinct pending and confirmed states, with same-file metadata revalidation | Low; no durable audit history is provided |
| Information disclosure | Metadata and bookmark | Paths, names, errors, or bookmark bytes could leak through logs or exports | Local-only display; no analytics or export; logging excludes paths and content; bookmark file mode `0600` | Medium on shared/unlocked Macs; screenshots expose visible metadata |
| Denial of service | Metadata query and rendering | Large folders or delayed observations can consume resources | Async scoped observation, paged inventory, bounded lookup batches, and session invalidation | Medium pending large-library profiling and real-provider acceptance |
| Elevation of privilege | Folder access | A symlink or old async callback could escape the root or reuse obsolete access | Canonical path guard; scoped authorization; session invalidation; no privileged helper or daemon control | Medium pending physical integration testing |

## Security controls summary

Authentication is the local macOS user session. The app neither collects Apple Account credentials nor supplies an independent login. Authorization is the selected folder's scope plus per-request validation. A bookmark is not an authentication token for iCloud and must still be protected as a capability.

The source contains no URLSession, CloudKit, CKContainer, or account API. The status tool uses the existing macOS iCloud session. Per-file resource/query error text is attributed as macOS metadata, not an app authentication result. This attribution does not itself resolve an underlying account, provider, or file-access problem.

Persistent state is `Application Support/iCloudDriveManager/connection.json`, relative to the process's macOS application-support directory. The sandboxed bundle resolves that directory inside its container. The envelope has `schemaVersion: 1` and opaque `bookmarkData`. Writes are atomic within that directory and the file uses POSIX mode `0600`. Unknown schema versions are rejected. This new project has no existing legacy store to migrate.

The app does not provide encryption of its own. Local storage protection depends on macOS permissions and the user's device configuration, including FileVault where enabled. iCloud transport and server storage protection depend on Apple's services and account settings.

OSLog is the diagnostic boundary. Application logging must exclude names, paths, bookmark bytes, and document content by default. There is no remote error capture hook enabled. System frameworks can produce their own diagnostics under macOS policy.

Inventory and stop results stay in memory. Disconnect and root switching invalidate pending scoped stop checks. The app offers no file opening, Finder reveal, download initiation, global queue reorder, sync pause, forced upload, or automatic conflict resolution.

## Embedded status-service controls

The service executes only fixed `/usr/bin/brctl status` and `/usr/bin/fileproviderctl dump -l com.apple.CloudDocs.iCloudDriveFileProvider`; it uses no shell or client-supplied path/argument. A singleton serial worker admits at most one pending request of each command kind. Public Progress proxies are observed separately on the main run loop with NSRunLoop and the requesting app audit session. Output is drained while the child runs, capped at 128 MiB, and processed only in memory; stderr is discarded. Per the requested processing behavior, there is no hard elapsed-time deadline in the service or client. Read errors and output-cap failures can terminate only the operation's own child, followed by a one-second kill fallback; no cloud daemon or unrelated process is targeted.

Raw CLI output stays inside the helper. The read-only inventory includes provider job IDs and optional paths. Private macOS SPI performs fixed metadata-only lookups in 128-ID batches with up to four workers and materialization disabled. Lookup failures retain the ID. Paths and localized descriptions cross XPC for local display only and stay out of logs and persistence. Client request/session guards prevent overlapping same-kind reads. The main app's sandbox remains enabled. The helper's batch stop operates on an observed Progress object in memory, with no path or command argument.

For a selected-file stop, the sandboxed app checks containment, stable identity, a confirmed cloud copy, fresh download state, and one eligible Progress publication. For a confirmed batch stop, the embedded service rechecks the live Progress object and relays one cancel signal. The [verification record](verification.md) distinguishes stop requests from confirmed provider outcomes.

## Backup and recovery

The app is not a backup tool. Documents remain under the user's backup/iCloud policies. Losing the bookmark requires choosing the folder again; losing the separate confirmation preference restores its safe default. Never restore another user's bookmarks.

A corrupt record should produce a recoverable connection error without generating file operations. An unsupported future schema should remain intact for diagnosis rather than being silently overwritten. See the [runbook](runbook.md).

## Verification and release gates

Tests must cover canonical containment, sibling-prefix rejection, symlink escape, stop eligibility, session invalidation, and inventory parsing and scope. These tests cannot establish the behavior of a signed app with a real iCloud account.

Before distribution: verify App Sandbox entitlements, real bookmark access after relaunch, read-only inventory and eligible stops on each supported OS, a Developer ID signature, notarization, keyboard/VoiceOver behavior, and metadata performance. No security scan or certification is implied by this document.

## Primary references

- [NSMetadataQuery](https://developer.apple.com/documentation/foundation/nsmetadataquery)
- [URL resource values](https://developer.apple.com/documentation/foundation/urlresourcevalues)
- [Security-scoped bookmark data](https://developer.apple.com/documentation/foundation/url/bookmarkdata(options:includingresourcevaluesforkeys:relativeto:))
- [App Sandbox](https://developer.apple.com/documentation/security/app-sandbox)

## Read Only and stop authorization

Every session starts in Read Only. Allow Stops opts into explicit file and batch stops for the current session. Ask each time defaults on for selected files. A batch stop always requires confirmation of the entire published operation. No is the Return-key default. Returning to Read Only invalidates selected-file checks and disables new batch stop requests. [Verification](verification.md)
