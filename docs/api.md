# Native service API

Folder services are DriveCore, linked into the SwiftUI app. The embedded XPC service supplies system observations and can ask macOS to stop one eligible published operation. Whole-queue cancellation remains unqualified.

## Authorization model

The principal is the local macOS user and the Apple Account already configured in macOS. The app receives folder access through `NSOpenPanel`, remembers it as a security-scoped bookmark, and holds scope only while observing that root. macOS owns iCloud account authentication. There is no app login, account endpoint, URLSession, CloudKit, or CKContainer integration; folder permission is not account sign-in.

Selected-folder reads and stop operations are confined to the chosen root. The separate status service supplies provider backlog numbers, brctl diagnostic aggregates, and published progress descriptions/capabilities. Localized published descriptions can contain private names; they remain local, memory-only, and unlogged. A stop revalidates canonical containment, stable file identity, iCloud membership, and current download and upload state. Read Only is the session default.

## Metadata observation

```swift
@MainActor
final class MetadataMonitor {
    var onSnapshot: ((MetadataSnapshot) -> Void)?
    var onLongDiscovery: (() -> Void)?
    func start(root: URL) throws
    func refresh()
    func cancelDiscovery()
    func stop()
}
```

The model calls `start` only when a selected-folder browser opens; connecting a root starts system observations without triggering detailed file enumeration. `start` binds the monitor to one root. `refresh` asks the monitor to update its results; it is not a command to force iCloud synchronization. `stop` ends observation and prevents a previous scope from supplying new UI data.

A `MetadataSnapshot` carries items, the authorized root, observation time, gathering and discovery-completion states, and an optional warning. Results reflect available filesystem and provider metadata. A canceled scan, unreadable branches, or unknown file states keep the coverage partial.

Direct background directory enumeration discovers paths independently of Spotlight and progressively reads metadata. Containment and symlink checks restrict the selected scope. Unknown/unreadable metadata remains visible and non-actionable; explicit non-cloud entries are excluded. A separate optional root-bounded iCloud query supplements existing records, including percentages. Stop/root changes invalidate old work. No document bodies are read.

`onLongDiscovery` notifies once when initial discovery remains active after 60 seconds; it does not pause or restart the scan. Continue dismisses the notice. `cancelDiscovery` invalidates only discovery work, keeps partial observations/root and the optional query, and publishes a partial-results warning until refresh/new scope. There is no hard processing timeout and no iCloud-transfer cancellation.

## Frontend orchestration

`DriveViewModel` supplies observed items, stop outcomes, root, stop mode, confirmation preference, refresh time, notices, and errors. Views use the model for folder selection, refresh, mode changes, selected-file stops, and disconnect.

The [row-hover presenter](../Sources/iCloudDriveManager/Views/RowHoverCard.swift) receives existing `DriveItem`, navigation, or system observation values. It has no backend request method. Full-cell anchors cover each file column; navigation and system rows use their view’s controller. The panel is mouse-transparent, non-key, and non-main, with cleanup on row/scope/view/event changes. Source/build review passed, and the user confirmed physical appearance in the existing implementation. Exhaustive row/state/column and new system-row runtime coverage are not claimed. The file inspector is the persistent alternate to hover.

## Errors and diagnostics

Operational errors appear locally with enough detail for the user to retry or choose a folder again. Paths and file names can be sensitive; they must not be emitted to logs by default. The app does not send errors or diagnostics to a vendor service.

Per-file `issue` text can come from Foundation ubiquitous-item download/upload error fields or optional query metadata. It is shown as a macOS file metadata message, with the `error` enum state labeled Metadata warning. This does not establish a global transfer or authentication failure. See the [account FAQ](troubleshooting.md). Whole-account activity is primarily observed through the status XPC path; the per-file resource/query reads remain active.

See [verification](verification.md) for behavior tested through these contracts and [runbook](runbook.md) for platform failures that cannot be diagnosed by a unit test.

## System XPC

```swift
@objc protocol SystemTransfersReading: ICloudStatusReading {
    func readPublishedTransfers(reply: @escaping (Data?, String?) -> Void)
    func requestPublishedTransferStop(id: String, expectedKind: String, reply: @escaping (Bool) -> Void)
    func readBacklog(minimumObservationUptime: UInt64, reply: @escaping (Data?, String?) -> Void)
    func readDownloadMembership(includeQueued: Bool, reply: @escaping (Data?, String?) -> Void)
    func readDownloadPage(
        snapshotID: String?, search: String, offset: Int, minimumObservationUptime: UInt64,
        reply: @escaping (Data?, String?) -> Void
    )
}
```

The status and published-transfer reads take no inputs. For backlog reads and initial inventory pages, `minimumObservationUptime` is a system-uptime timestamp in nanoseconds. Zero accepts a recent cached report. An explicit dashboard refresh uses one timestamp for the backlog and inventory so they can share a provider observation started at or after the request. Paging an existing inventory uses its snapshot ID, search text, offset, and a zero timestamp. A stop accepts the exact live publication ID and its observed kind. Authorization requires the same UID, valid code, expected identifier, and enclosing-app executable path.

| Method | Implementation and DTO |
|---|---|
| `readPublishedTransfers` | Main-actor public Progress proxy cache → `[PublishedTransferSnapshot]`: local stable ID, observed time, localized descriptions, public operation kind, optional file-kind total/completed bytes, advertised capabilities, and batch stop state |
| `requestPublishedTransferStop` | Revalidates one live cancellable Progress proxy and sends one cancel signal. A true reply confirms dispatch to the proxy. |
| `readBacklog` | Fixed `/usr/bin/fileproviderctl dump -l com.apple.CloudDocs.iCloudDriveFileProvider` → `SystemBacklogSnapshot`: observed time, pending item count, requested logical bytes, scope description |
| `readDownloadMembership` | A fresh provider snapshot with matching counter and job coverage → `SystemDownloadMembership`. It reports scheduler counts and matches file identities for running jobs and, when requested, queued jobs. |
| `readDownloadPage` | Open a provider diagnostic snapshot with a nil ID and zero offset, then use its ID to search/page the same snapshot. Each page holds up to 50 job IDs, optional paths, and reported running flags. |
| `readStatus` | Fixed `/usr/bin/brctl status` → `SystemActivitySnapshot`: observation time, optional record/item counts and logical sizes |

Inventory fetches one fixed provider snapshot independently of selected-folder discovery. The resolver uses metadata-only private macOS SPI, with materialization disabled, in fixed 128-ID batches and up to four production workers. A failed lookup leaves the job ID intact. The provider counter and distinct listed-job count are retained separately; a mismatch is shown. Inventory rows expose no stop handles.

The service admits at most one pending CLI read of each kind. Provider and other activity diagnostics have separate workers. Progress observations and stop requests run on the main run loop. Raw output is bounded at 128 MiB, with stderr discarded. Read/output-limit failures may terminate only the owned child.

The persistent SystemTransfersMonitor connection polls progress every 5s and backlog every 60s, with separate in-flight IDs. Stop/restart invalidates connection/generation; interrupted/error results preserve observations with unavailable/stale reporting rather than zero. The supplemental status client polls every 30s with one request in flight. No client deadline is imposed.

Progress subscriptions match an exact URL or immediate child. IDs last until unpublish or service restart. The public operation kind determines direction. If the proxy omits direction and identifies itself as file progress, the app describes the target as a published file operation. A live stop requires advertised cancellation, a matching ID and kind, and a reported location within the canonical CloudDocs folder. The app records **Stop requested** while macOS controls the transfer outcome.

Folder groups use the app's scoped per-file service. One confirmation covers the frozen filtered candidates under the selected root. Active and Queued groups require matching file identities from the corresponding scheduler jobs, and larger groups check verified running items first. Up to 12 checks run concurrently. Each check revalidates file identity, metadata, and the currently published operation before dispatch. Results distinguish missing or ineligible cancellation handles, failed file verification, and unconfirmed requests. A user can end preparation while an outstanding metadata read finishes separately, or stop remaining checks after dispatch begins.

The backlog parser requires one known iCloud provider section and one materialization counter; duplicate sections/counters, unknown/malformed/overflow values fail unavailable. It does not add scheduler layers. Recognized `0 items / 0 bytes` differs from unsupported output. Logical size is requested item size, not remaining network traffic.

brctl counts recognized `needs-upload` records and explicit valid downloading-percentage records, deduplicated by container/record identity. A generic active/retry operation is not counted as downloading; byte aggregates can be unavailable. **These records are not a complete Finder queued-item list.** Provider backlog, published batches, and brctl diagnostics can overlap, are kept separate, and are never summed.

The sandboxed app checks each selected file through its folder bookmark. `ScopedDownloadStop` requires a regular file, stable identity, confirmed cloud copy, download metadata, and one eligible `Progress` publication. It waits up to 120 seconds for a publication and up to 300 seconds for provider confirmation. A stop requires the same cloud-backed file to stay cloud-only with both download flags clear. The app reports unavailable and unconfirmed outcomes per file. See [verification](verification.md) and the [account and queue FAQ](troubleshooting.md).

## Stop authorization

Every session starts in Read Only. Allow Stops is session-only. Ask each time is a local UserDefaults preference for selected-file stops and defaults on. Batch stops always ask for confirmation of the entire published operation, which can cover several folders. Return defaults to No.
