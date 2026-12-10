# ADR-003: Minimal bookmark persistence and process-lifetime request queue

Date: 2026-10-31
Status: Accepted

## Context

Remembering one folder improves usability. Persisting metadata or replayable file operations would retain sensitive names and could trigger unexpected downloads after relaunch. The operating system already owns durable synchronization.

## Decision

Persist a versioned bookmark envelope in `Application Support/iCloudDriveManager/connection.json`, inside the sandbox container when bundled. Schema version 1 contains `schemaVersion` and `bookmarkData`. Use same-directory atomic writes and POSIX mode `0600`; reject unsupported versions. Renew a stale bookmark through the authorized flow. The separate local UserDefaults preference `askBeforeLiveActions` remembers Ask each time, defaulting to true. The alert saves an opt-out only after Yes. Live mode itself is never persisted. There are no previous production records requiring a legacy-data migration.

Keep snapshots, inventory pages, and stop outcomes in memory. Root changes invalidate old scoped work. The app starts in Read Only and has no download-submission queue.

The original decision used a session-only queue with dry-run plans, explicit submission, and a two-request cap. That decision is superseded by the removal of app-initiated downloads.

The production library contains only real selected-folder metadata; there is no seeded dataset. Provider/account aggregates and public Progress snapshots, including localized descriptions, are also memory-only. The current system view starts without automatically enumerating detailed folder metadata. The sandboxed app can stop an eligible selected file using an exact-file Progress publication. Whole-queue cancellation remains unqualified. The helper provides read-only inventory pages independent of folder discovery. No SQL migration engine, Redis worker, or durable job service is necessary.

## Alternatives considered

- SQLite metadata and queue database: retains sensitive data and creates replay/migration complexity without an MVP requirement.
- Durable background worker: duplicates macOS scheduling and risks surprising post-relaunch behavior.
- No saved folder: simple but forces repeated selection for ordinary read-only use.

## Consequences

Quitting clears queue history, so the app is not an audit trail. A lost bookmark can be recovered through the picker. Already submitted transfers can continue after disconnect or exit because they belong to macOS. Future storage changes require a local backup and explicit one-time conversion before replacing an existing record.

## References

- [Request a ubiquitous item download](https://developer.apple.com/documentation/foundation/filemanager/startdownloadingubiquitousitem(at:))
- [URL resource values](https://developer.apple.com/documentation/foundation/urlresourcevalues)
