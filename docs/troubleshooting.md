# Troubleshooting and account FAQ

## Can this cancel downloads already queued by Finder?

With **Allow Stops** enabled, select one or more downloading files in **All files** or **Sync activity**, then choose **Stop download** or **Stop selected downloads**. macOS must publish an eligible operation for each exact file. The app shows an individual result in All files. A stop may take several minutes to confirm.

**Stop unavailable** can mean that macOS has a pending request without a cancellable operation. The inventory does not supply cancellation handles. Whole-queue cancellation remains unqualified. [Verification](verification.md)

## Why does Finder show roughly 300 GB while this app showed only dozens of downloads?

The earlier display counted explicit downloading-progress **records** in brctl diagnostics. It did not count every requested file. Finder can publish an aggregate byte-progress operation covering many files, while provider diagnostics expose a larger materialization backlog.

| Observation | Scope and unit |
|---|---|
| Provider backlog | Materialization items and requested logical bytes; one provider-scoped counter, without summing duplicate scheduler layers |
| Outstanding downloads | Distinct provider job IDs from one diagnostic snapshot. Paths appear when the metadata lookup resolves them. Search and paging reuse the snapshot. |
| Published batch | macOS operation description and file-kind byte progress; may cover many files, with unknown public direction |
| brctl downloading records | Recognized records with explicit valid progress; a subset, not all pending downloads |
| Selected-folder table | Resource/query metadata in the selected subtree, read only when the browser is opened |

These measurements overlap and are not summed. The exact fixed provider-filtered command returned 84,715 items and 257,188,454,073 logical bytes during investigation on 1 November 2026. An earlier unfiltered capture contained 85,459 items / 259,736,364,226 logical bytes. A separate published operation was roughly 300 GB. These are changing observations from different scopes/times, not remaining network bytes, speed, or promises of one-to-one Finder matching. Unknown/malformed diagnostics are unavailable, not fabricated zeros.

## Does the app need an iCloud login or API key?

No. The app uses the Apple Account already configured in macOS and never collects credentials. There is no app URLSession, CloudKit, CKContainer, or account client. Local tools and public Progress observation use the existing macOS session. Folder permission is a separate security-scoped authorization.

## What does “Couldn't access iCloud” mean in a file's details?

The text can be a localized error supplied by Foundation ubiquitous-item resource fields or optional query metadata. The app labels it **Metadata warning** / **macOS file metadata message**. It is not a response from app authentication and alone does not establish that all transfers failed.

Compare the same item in Finder and refresh. If macOS itself reports an account problem, use its System Settings guidance. Do not enter an Apple Account password, app-specific password, token, or key into this app. The label explains the source; it does not repair an underlying account/provider condition.

## Observation and action problems

| Symptom | Action / interpretation |
|---|---|
| Folder sections say Not scanned | Open a file-browser section to start detailed resource metadata observation; the system view intentionally avoids it |
| Backlog or published progress unavailable | Refresh and inspect the source/error/time; diagnostic format/session availability varies by OS. An unavailable source is not zero work |
| Published direction unavailable | macOS omitted the public operation kind. English descriptions are displayed but are not used to guess direction |
| Scan in progress | Browse partial results or use Cancel scan to keep the results already found and end app discovery. After 60 seconds, Continue dismisses the long-scan notice. |
| A job shows only its ID | macOS did not resolve its path through the metadata lookup. The job stays listed. |
| Provider counter and listed count differ | The same diagnostic snapshot reported different totals. The list shows the jobs it could parse. |
| A protected bookmark cannot be restored | Preserve the existing record and its file protection. Save validates the existing record before replacing it, so choosing the folder again can still fail while that record is unreadable |
| No hover card appears | Activate the app window and pause over a row. The user confirmed cards appear in the existing implementation; exhaustive row/appearance coverage is not established. Use the persistent file inspector alternate |

Every launch starts in Read Only. Allow Stops is session-only. Ask each time is a separate persisted preference. Returning to Read Only ends active stop checks.

## Protected bookmark restoration

On November 1, reopening a protected record failed in native tests and during app startup with Cocoa 257/POSIX EPERM. On December 8, all persistence tests passed and the app restored the existing record on macOS 27.3. The original cause is still unknown. Preserve the record and report the error and OS build if it returns. See [verification](verification.md).

## Sharing a problem safely

Include app revision, macOS/Xcode version, source label, observation time, and redacted aggregate values. Names, localized batch descriptions, account identifiers, paths, bookmark data, raw diagnostic output, and file-list screenshots can be private. Keep raw captures out of the repository and public issue text. See [runbook](runbook.md), [security](security.md), and [verification](verification.md).
