# Runbook

## Environments and ownership

The development environment is a Mac with full Xcode 16 or later and a Swift 6 toolchain. Open `iCloudDriveManager.xcodeproj` for the native app. The deployment target is macOS 15; runtime families 15, 26, and 27 remain subject to the [verification matrix](verification.md). There is no application server or database to operate.

The current bundle is a local development artifact. A release owner must qualify, sign, notarize, and distribute a public build only after explicit authorization. The app is not a backup, repair, or daemon-administration tool.

## Configuration and secrets

No environment variables are required. Never put Apple Account passwords, app-specific passwords, certificate private keys, or notarization credentials in source files or local diagnostics.

The app uses the Apple Account already configured in macOS. It has no account API or app-managed authentication flow. Fixed diagnostic tools and public Progress observation use that existing session; Foundation resource values and the optional query read local/provider metadata. A per-file metadata message does not establish that the account or all transfers failed. The [account and troubleshooting FAQ](troubleshooting.md) explains the distinction.

The user authorizes one folder through the macOS picker. The app persists `schemaVersion: 1` and opaque bookmark data in `Application Support/iCloudDriveManager/connection.json`. A sandboxed app's application-support directory is inside its container. No queue or file snapshot is persisted.

## Build, launch, and checks

```sh
./script/build_and_run.sh --build Release
./script/build_and_run.sh run Debug
./script/build_and_run.sh test Debug
./script/build_and_run.sh --verify Debug
swift test
./script/check.sh
```

`dist/iCloud Drive Manager.app` is the staged ad hoc-signed Xcode bundle. `build`, `--build`, and `--build-only` stage it without launching. `run` opens it. Existing `dist/iCloudDriveManager.app` artifacts remain in place. `test` runs the hosted Xcode tests and requires the app to be closed. `--verify` runs the tests and checks that the exact staged app starts. Use `swift test` for the shared-package fast-test route.

Use `./script/build_and_run.sh --universal` to request both Intel and Apple silicon slices. Inspect the binary with `lipo -archs "dist/iCloud Drive Manager.app/Contents/MacOS/iCloudDriveManager"`. Producing both slices is not hardware acceptance.

The optional `--logs` and `--telemetry` modes open the app and stream its macOS logs. Review logs before sharing. `--debug` loads the app into Xcode’s LLDB. `signed-build` and `signed-run` verify Apple Development signing for the configured team and stage under `dist/signed/Debug` or `dist/signed/Release`. `--install` is available with these signed modes and verifies `/Applications/iCloud Drive Manager.app`. `--help` prints the full contract.

The Xcode app embeds `ICloudStatusService.xpc` for provider backlog, inventory pages, brctl status, public Progress observations, and exact published batch stop requests. The main app remains sandboxed. The helper authenticates the enclosing app and accepts a live publication ID and kind for a stop. Inventory paging takes a snapshot ID, search text, and offset. Localized descriptions stay in memory for local display.

## Normal operating procedure

1. Open **System Downloads** and confirm the visible **Read Only** state. Backlog, published batches, and brctl records have different units and may overlap. Open a file-browser section for detailed resource metadata. Browse the partial results during discovery and treat missing results as unknown coverage. Cancel scan retains those results and stops the app's discovery. Refresh starts discovery again. After 60 seconds, Continue dismisses the long-scan notice.
2. Review **Outstanding downloads**. Search and page the current snapshot. Use **Refresh list** for a fresh read. A job ID remains visible if path resolution fails.
3. Choose the iCloud Drive folder you intend to inspect and confirm its scope.
4. To stop an existing download, turn on **Allow Stops** and select eligible files in **All files** or **Sync activity**. Choose **Stop selected downloads**, or open **File details** and choose **Stop download** for a single file. Confirm if asked. Check each file for **Download stopped**. A file may finish, show **Stop unavailable**, or show **Stop unconfirmed** while macOS manages the request.
5. For a group, open **Stop downloads** in All Files or Sync Activity and choose All in this view, Queued, or Active. Active matches explicitly running jobs, and Queued matches jobs File Provider reports as waiting. Review the selected folder, search, and count before confirming. The group covers matching discovered files across all pages. The progress strip separates confirmed stops, missing or unavailable handles, and files whose request or identity could not be verified. **Stop checking** ends the group's wait or remaining checks.
6. Find **Stop batch** in a published report near the top of **System downloads**. A disabled control explains the reported availability. For an eligible report, turn on **Allow Stops**, review the description, and confirm. **Stop requested** means the cancel signal was sent. The operation's publisher controls whether it accepts cancellation.
7. Use Finder for document management and the owning app for conflict resolution.
8. Disconnect when access should no longer be remembered.

## Troubleshooting

| Symptom | Checks and recovery | Meaning |
|---|---|---|
| No files appear | Confirm the selected folder is in iCloud Drive, verify Finder access, open a file-browser section, allow background discovery to finish, and refresh | Direct discovery does not require Spotlight; an empty result does not prove all files are synchronized |
| A file says it could not access iCloud | Check the same item in Finder and compare the fresh system-activity card; read the inspector's macOS file metadata attribution | It is not an app login response or proof all transfers failed. Use System Settings only if macOS itself reports an account problem |
| System activity is unavailable | Check the embedded service/signatures and retry. Unsupported OS output, read failure, or output cap must remain unavailable | No hard processing timeout is imposed; do not publish raw status output or treat failure as zero activity |
| Status differs from Finder | Wait for metadata delivery and refresh; inspect the same file in Finder | Provider and query metadata may lag or be incomplete |
| Download fails | Read the local error, inspect Finder, resolve account or file access problems, then use Finder if a new download is needed | Do not restart system daemons or delete provider databases |
| Conflict appears | Use Finder or the owning application to review versions | The app does not choose or discard a version |
| Protected saved folder cannot be restored | Preserve the record and diagnostic error. The app validates the existing record before saving another, so use the picker for ordinary stale access once the record is readable | The November 1 failure did not reproduce in the December 8 native check and app launch |
| App will not open on another Mac | Check OS minimum, architecture slice, signing/notarization, and Gatekeeper's report | A local development artifact is not a qualified distribution build |

## Persistence recovery and rollback

Disconnect intentionally forgets the app’s saved folder connection. If a protected record cannot be reopened, preserve it for diagnosis.

If the app cannot load its record, quit the app and retain the original `connection.json` locally for diagnosis before any manual recovery. Inspect only the schema and version shape to protect the bookmark bytes. Preserve unknown future schemas and the record’s file protection. Reconnect ordinary stale authorization through the picker once the record is readable.

There is no historic schema to migrate in this new repository. A future migration must back up the existing record locally, convert it once, validate it, and atomically replace it. Never transplant another user's bookmark.

To roll back application code, use a previously verified build after preserving the current source and relevant diagnostics. No app database rollback is needed. macOS manages its own outstanding requests independently of app version.

## Monitoring and incidents

There is no remote health check, pager, analytics dashboard, or automated crash upload. The user observes query gathering, state, request outcomes, and errors in the app. Local OSLog supports developer diagnosis without intentionally recording file names, paths, bookmark bytes, or document contents.

Provider backlog and brctl counts come from separate bounded local diagnostic reads, not from the selected-folder table. Published batches use public Progress. Counts and logical sizes can overlap and are not exact remaining traffic or speed. Raw production status output stays in helper memory. Private development captures must remain in ignored local storage with restricted permissions; reports use aggregates. Published localized descriptions can contain private names and require redaction before screenshots or issue reports.

For a suspected authorization bug, return to Read Only, disconnect, quit, retain sanitized reproduction details, and inspect the containment and stop preflight before another live test. Do not use destructive files or valuable unique documents for reproduction. Report the OS, processor, app/source revision, expected/actual behavior, and redacted relative paths rather than private names.

For an Apple service outage or account problem, use macOS and Apple's support channels. The app must not attempt account-password collection, global synchronization repair, or provider database modification.

## Public release gate

Before a release, obtain evidence for:

- Real authenticated iCloud observation and eligible download stops on macOS 15, 26, and 27.
- Intel and Apple silicon launch, bookmark restoration, inventory, scoped stops, and permission failures.
- Read-only observation with no unexpected file downloads, writes, or broadening of access.
- Offline/online transitions, stale metadata, errors, conflicts, large folders, and root switching during stop checks.
- Keyboard navigation, VoiceOver, reduced motion, high contrast, and light/dark presentation.
- Final App Sandbox entitlements, Developer ID signing, notarization, and Gatekeeper validation.
- A release-specific version, privacy notice, support owner, and update strategy.

Record results in [verification](verification.md). No push, publication, deployment, signing identity enrollment, or release action is authorized by this runbook alone.

## Real-data read-only workflow

Use the native iCloudDriveManager scheme or normal script. Verify that System Downloads can show an inventory without opening the file browser. Select a folder separately to inspect scoped metadata. For a deliberate stop trial, use an explicitly authorized fixture and enable Allow Stops. Verify that No leaves its provider state unchanged. Return to Read Only for handoff.

Keep historical screenshots and totals with their original evidence. Record current default-mode, inventory, Settings, and confirmation results separately. [Xcode guide](xcode.md) · [Verification](verification.md)
