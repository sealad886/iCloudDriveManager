# iCloud Drive Manager

A native macOS utility for viewing iCloud Drive download activity and inspecting selected-folder metadata. Built with SwiftUI, AppKit, and Foundation, using the Apple Account already configured in macOS.

The app includes a scoped stop action for selected files whose downloads expose an eligible macOS operation. Earlier signed Release trials covered mixed-origin and active downloads. Whole-queue cancellation remains unqualified.

Start with the [documentation index](docs/README.md), [troubleshooting FAQ](docs/troubleshooting.md), or [current verification](docs/verification.md).

## Requirements

- macOS 15 or later. This target covers Sequoia 15, Tahoe 26, and Golden Gate 27, listed in [Apple security releases](https://support.apple.com/en-us/100100) as receiving updates on 26 October 2026. Build compatibility does not establish runtime qualification on every release.
- Full Xcode with a Swift 6 toolchain. File-system synchronized groups require Xcode 16 or later. Current local checks used Xcode 27, macOS 27.2, and Apple silicon.
- An existing macOS Apple Account with iCloud Drive enabled. There is no app sign-in, credential collection, or API key.

## Build and run

Open [iCloudDriveManager.xcodeproj](iCloudDriveManager.xcodeproj), select **iCloudDriveManager** and **My Mac**, then press **Command-R**. **Command-U** runs the three native XCTest targets. Local Debug uses ad hoc signing with debugger access; no Apple development team is required. See the [Xcode guide](docs/xcode.md).

The shell and Codex Run action use the same native project:

```sh
./script/build_and_run.sh                 # Build, stage, and open
./script/build_and_run.sh --verify        # Also verify the exact app process
./script/build_and_run.sh --build-only    # Stage without opening
./script/build_and_run.sh --universal     # Intel and Apple silicon slices
./script/check.sh                        # Syntax, formatting, native tests
swift test                               # Shared-module fast tests
```

The development bundle is staged at `dist/iCloud Drive Manager.app`. SwiftPM shares the same module sources; it is not a second app implementation. There is no Demo scheme or production sample library. Developer ID signing, notarization, and platform acceptance remain separate distribution work.

## Read the system view first

**System downloads** is the default view and can open before choosing a folder. Choose a folder when you want to inspect scoped metadata. Detailed enumeration starts when you open a selected-folder browser.

| Display | Source | Meaning and limits |
|---|---|---|
| System download backlog | Fixed provider-scoped `fileproviderctl dump -l` read | Outstanding materialization items and their requested logical size; not remaining network bytes or an ordered filename queue |
| Outstanding downloads | One provider diagnostic snapshot and metadata-only ID lookup | Searchable, paged job rows. Unresolved paths retain their job IDs, and counter mismatches are shown. |
| Published transfer batches | Public Foundation `Progress` subscription | macOS-published descriptions, byte progress when explicitly file-kind, and advertised capabilities; a batch can cover many files and its direction can be unknown |
| Additional diagnostics | Fixed `brctl status` read | Recognized records, including explicit downloading progress; a subset, not Finder's complete queued-item count |
| Selected-folder browser | Foundation resource metadata and optional root-scoped query | Per-file state, metadata warnings, conflicts, and available progress in the selected folder |

These sources can overlap and are **never added together**. Finder's roughly 300 GB batch can coexist with only dozens of explicit downloading records: one is a byte total for an operation, the other a count of recognized records. A provider backlog observation of 84,715 items / 257,188,454,073 logical bytes is another distinct measurement, recorded during investigation on 1 November 2026. None establishes exact remaining network traffic.

Descriptions are shown as macOS supplies them. The public operation kind supplies direction. The publisher controls whether macOS advertises cancellation for a reported operation.

All Files displays partial results as bounded metadata batches finish. One directory walk feeds four workers, and file search and sorting run in the background. The table displays up to 200 rows per page. Search, sorting, and bulk stops cover the full filtered results. You can browse while the scan runs, and Refresh retains the rows already displayed. Cancel scan keeps the rows already found. After 60 seconds, Continue dismisses the long-scan notice.

## Observe and stop outstanding downloads

**Outstanding downloads** can be opened without connecting a folder or scanning its files. It shows the job list reported in one provider snapshot. Search and paging reuse that snapshot. The app uses private macOS metadata lookup to resolve job IDs to paths without opening file data. If lookup fails, the job ID remains visible. Inventory rows provide no inferred cancellation handles.

Only one app instance runs at a time. **Open Manager** brings its main window forward.

Every launch starts in **Read Only**. Turn on **Allow Stops** in Settings to stop eligible downloads in **All files** or **Sync activity**. For individual files, select them and choose **Stop download** or **Stop selected downloads**. **Ask each time** defaults on and persists separately.

To check a group, open **Stop downloads** and choose **All in this view**, **Queued**, or **Active**. Queued and Active match known files to waiting and running jobs respectively in a fresh File Provider observation. The confirmation names the selected folder, category, search, and exact candidate count. The result separates confirmed stops, finished downloads, missing or unavailable cancellation handles, and files whose request or identity could not be verified. **Stop checking** ends the group's wait or remaining checks.

In **Published transfer batches**, each report shows **Stop batch** for its whole operation. An eligible report has an exact live cancellation handle and a location the app can verify in iCloud Drive. Enable **Allow Stops** and confirm the scope. The app marks a request sent to macOS as **Stop requested**. Published reports can overlap, and the publisher controls the result.

The app does not start downloads, open files in Finder, evict local copies, delete files, or force uploads. Selected-folder access is remembered with a security-scoped bookmark. Disconnect forgets it.

## Row details

File/folder, sidebar navigation, and observation rows have passive hover cards using existing snapshots. Hovering performs no new metadata, network, or document-content read and triggers no action. The user confirmed physical card appearance for the existing implementation; exhaustive row/state/column and new system-row runtime coverage are not claimed. Select a file and use **File details** or **Show details** for a persistent inspector alternate.

## Privacy and account ownership

macOS handles iCloud authentication and transport. The app contains no URLSession, CloudKit, CKContainer, account endpoint, or credential flow. A **Metadata warning** such as “Couldn't access iCloud” comes from macOS file metadata; it is not an app sign-in response or proof that all transfers failed. See the [account FAQ](docs/troubleshooting.md).

The main app remains sandboxed. An embedded same-user, unprivileged, unsandboxed XPC service uses fixed read-only diagnostics, metadata-only job ID lookup, and public progress observation. Inventory paging accepts a snapshot ID, search text, and offset. A batch stop targets a live progress publication by its session identifier and reported direction. Raw diagnostic output stays in bounded memory. Published descriptions and resolved inventory paths cross XPC for local display and stay in memory. The app stores its bookmark and Ask each time preference locally.

## Project and identity

| Location | Purpose |
|---|---|
| `iCloudDriveManager.xcodeproj/` | Canonical app, XPC, tests, resources, and debugging |
| `Sources/DriveCore/` | Metadata, typed observations, parsers, authorization, scoped download stops |
| `Sources/DrivePersistence/` | Versioned bookmark persistence |
| `Sources/iCloudDriveManager/` | Native UI, model, scoped access, and XPC clients |
| `Sources/ICloudStatusService/` | Authenticated same-user observations and exact published batch stops |
| `Tests/` and `script/` | Behavioral checks and native build workflows |
| `docs/` | Architecture, contracts, privacy, operation, and evidence |

The user selected Tidal from three generated identity boards. The product name remains **iCloud Drive Manager**. The [branding kit](docs/branding/README.md) includes the bespoke icon assembled in Apple Icon Composer, editable [AppIcon.icon](Resources/Branding/Tidal/AppIcon.icon), and [source mark](Resources/Branding/Tidal/TidalMark.png). Normal builds use precompiled Apple resources. Deliberate icon changes can be exported with:

```sh
./script/export_icon.sh Resources/Branding/Tidal/AppIcon.icon Resources/CompiledIcon
```

The December 10 native check passed all 43 tests and confirmed scoped stops for eligible downloads on macOS 27.3. Whole-queue cancellation remains unqualified. See the [verification record](docs/verification.md), [contributor guide](docs/contributing.md), [architecture](docs/architecture.md), [security model](docs/security.md), [historical design QA](design-qa.md), and [runbook](docs/runbook.md).
