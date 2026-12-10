# Architecture

## Scope and current gap

The sandboxed app can request a stop for a selected download when macOS publishes an eligible exact-file operation. It can also request a stop for an entire published operation through its exact live Progress proxy. A prior canonical signed Release stopped app-started and Finder-started downloads, including a mixed batch and a 16 MiB file with 1,035,550 bytes already transferred. Whole-queue cancellation remains unqualified.

The native app targets macOS 15 and shares DriveCore/DrivePersistence sources between its canonical Xcode project and SwiftPM fast-test workflow. It uses the existing macOS account with no app authentication, URLSession, CloudKit, CKContainer, document-body processing, server, browser runtime, or third-party runtime dependency.

## Process and data boundaries

```mermaid
flowchart LR
    User[Mac user] --> UI[Sandboxed native app]
    UI --> Model[DriveViewModel]
    Model -->|Observations and exact batch stop| Service[Embedded same-user service]
    Service -->|Public subscription and cooperative stop| Published[macOS published Progress]
    Service -->|Fixed provider-filtered dump| Backlog[File Provider diagnostics]
    Service -->|Fixed brctl status| Records[iCloud diagnostic records]
    Model -->|Only when file browser opens| Metadata[Selected-folder resource metadata]
    Metadata -->|Optional supplemental fields| Query[Root-scoped NSMetadataQuery]
    Backlog --> Inventory[Read-only job inventory]
    Inventory -->|Metadata-only ID lookup| Paths[Optional paths]
    Model -->|Selected file and live authorization| Stop[Exact-file Progress stop]
    Stop --> OS[macOS owns actual synchronization]
```

System observations and the selected-folder browser have different scopes. A folder bookmark authorizes the latter; it does not scope the helper's account/provider observations or authorize a global mutation.

## Components

| Component | Contract |
|---|---|
| DriveViewModel | Session state, root/scoped access, source-specific observations, action mode, confirmation, and user commands |
| SystemTransfersMonitor | Persistent XPC connection; reads published snapshots every 5s and backlog every 60s; separate in-flight IDs and generation guards |
| SystemActivityMonitor | Supplemental brctl diagnostics, 30s polling, one in-flight request, obsolete-reply guards |
| PublishedTransferRegistry | Main-actor cache of public Progress proxies; stable local IDs until unpublish; public kind only determines direction |
| Status service | Validates enclosing same-user app; exposes observation and inventory reads, two fixed diagnostics, and exact batch stops |
| MetadataMonitor | On-demand discovery with one directory walk, four guarded metadata workers, containment checks, and optional scoped supplementation |
| FileListQuery | Background filtering and sorting with one running query and the newest pending snapshot. Reuses the name order from the previous result |
| FileBrowserTable | Native AppKit table with reusable cells for visible rows, indexed selection, and sortable name order |
| ProviderDownloadResolver | Private macOS SPI for metadata-only lookup of job IDs; fixed 128-ID batches with up to four production workers and materialization disabled |
| ScopedDownloadStop | Observes an exact selected file, validates current metadata, requests a cooperative Progress stop, and waits for the same item to settle |
| RowHoverController | Passive panels from existing snapshots only; no hover-triggered fetch or action |

## Startup and lifetime

Launch defaults to Read Only. System observations can start without a selected-folder bookmark. The model restores or obtains a bookmark and holds security scope for the file browser and stops. **System downloads** is the default view. Detailed file metadata starts only when the user opens a selected-folder browser; connection/refresh alone does not automatically enumerate the library.

Disconnect or root switch invalidates scoped work and releases scope. The bookmark and Ask each time preference persist. Allow Stops applies only to the current session. Stale/error observations retain their time and must not be represented as current zero activity.

Initial discovery has no hard timeout. Cancel scan is available above the table throughout discovery. It ends the pass, preserves partial results and optional supplementation, and shows a warning until refresh or a different folder. At 60 seconds, Continue appears to dismiss the long-scan notice while the same pass runs.

Automatic full rescans wait at least a minute and at least twice the previous pass duration. Manual refresh starts a fresh pass while keeping the current rows visible. The optional metadata query continues to supplement the file observations.

## Observation semantics

Provider backlog is one recognized materialization counter in the explicit iCloud provider section. Its logical size describes requested items, not network bytes remaining. Published Progress can represent a whole batch; exact URL/immediate-child subscription semantics do not supply a recursive complete queue inventory. File-kind units are bytes; missing/invalid byte ranges remain unavailable. Unknown public direction is never inferred from localized English text. The system view displays batch capabilities as observations. Stop actions use separate exact-file subscriptions inside the sandboxed app.

Outstanding downloads pages one diagnostic snapshot independently of the file browser. Job IDs remain visible when paths cannot be resolved. The UI reports differences between the provider counter and the distinct IDs listed, and it offers no inferred stop handles for those rows.

brctl counts structurally recognized records. Dozens of explicit downloading records cannot be equated with Finder's queued-file count or roughly 300 GB operation. These sources can overlap and are never summed. The [API](api.md) and [FAQ](troubleshooting.md) define their fields.

## Helper boundary and privacy

The main app remains sandboxed. Its embedded helper is unsandboxed, unprivileged, same-user, and requires valid caller code, identifier, effective UID, and the executable path of its enclosing app. It has no installer, administrator prompt, network endpoint, or client-supplied command/path.

The fixed reads are `/usr/bin/brctl status` and `/usr/bin/fileproviderctl dump -l com.apple.CloudDocs.iCloudDriveFileProvider`. The singleton serial worker admits at most one pending read of each kind. Public-progress RPCs use the main run loop, independently of a blocked diagnostic read. NSRunLoop and JoinExistingSession service configuration support Foundation callbacks in the application's audit session.

Each subprocess output has a 128 MiB cap and no hard elapsed-time deadline. Read/output failures can terminate only the owned child, with a one-second kill fallback. Raw output stays in memory, is not logged or returned, and unsupported formats fail unavailable. Aggregate DTOs contain numbers and time. Inventory pages and published observations can contain paths and localized names. They remain local, memory-only, and unlogged.

## Actions and distribution

Allow Stops enables cooperative cancellation for an explicit selected-file action. No and close dispatch no work and preserve the preference. Ask each time defaults on, and a dialog opt-out saves only on Yes. Returning to Read Only ends ongoing checks. The app has no download-start or Finder reveal action.

The stop action sends one cooperative cancellation per eligible selected file. Local ad hoc builds establish only the hardware and operating system behavior that has been tested. See [verification](verification.md), [security](security.md), and the [runbook](runbook.md).
