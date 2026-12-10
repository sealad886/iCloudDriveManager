# Xcode development

The native [iCloudDriveManager.xcodeproj](../iCloudDriveManager.xcodeproj) is the IDE entry point. It builds the app from existing sources. SwiftPM supplies DriveCore and DrivePersistence and remains a shared-source fast-test workflow; no implementation is mirrored.

## Open and run

1. Open iCloudDriveManager.xcodeproj in Xcode 16 or later.
2. Select **iCloudDriveManager** and **My Mac**.
3. Press **Command-R** to build and run with the debugger.
4. System Downloads opens in **Read Only**. Choose an iCloud Drive folder when you want scoped file metadata. Opening a file-browser section starts detailed discovery.

The repository has one shared app scheme. The Demo scheme, sample library, and synthetic preview workflow have been removed from the current product direction. No special launch argument is needed for normal read-only use.

## Read Only and Allow Stops

System downloads can show the provider inventory without a folder grant. Choose a folder for scoped file metadata or stop actions. The file browser starts detailed discovery on demand, offers a soft notice at 60 seconds, and retains partial results if canceled.

For read-only acceptance, leave the launch default active. When an authorized live fixture is ready, enable Allow Stops in Settings and choose a selected-file stop. With Ask each time enabled, confirm with Yes or decline with No. Verify that declining leaves provider state unchanged. Returning to Read Only ends ongoing checks. [Verification](verification.md)

## Test in Xcode

Press **Command-U** to run the native XCTest targets:

| Target | Scope |
|---|---|
| DriveCoreTests | Classification, metadata, containment, inventory parsing, and stop eligibility |
| DrivePersistenceTests | Versioned bookmark persistence and preservation of unsupported/corrupt records |
| DriveAppTests | App model and native view/action-policy integration, hosted by the app |

The Test action sets **ICLOUD_DRIVE_MANAGER_TESTING=1** and does not inherit Run arguments. The host skips remembered-folder restoration; onboarding may still appear. This flag is test infrastructure, not a user credential or required production setting.

Unit cases do not replace validation against the user's explicitly selected real folder. No production sample library or synthetic acceptance screen is retained.

## Signing and debugging

Debug uses local ad hoc signing and Xcode's base-entitlement injection without an Apple development team. Signed Debug entitlements were inspected and include get-task-allow, App Sandbox, user-selected folder access, and scoped bookmarks.

Release disables base-entitlement injection. The November C3 Release app and helper were inspected and had ad hoc signatures with hardened-runtime flags and no Debug entitlement. Debug builds can report that Xcode disables hardened runtime with ad hoc signing; inspect the signature of the actual build. Developer ID signing and notarization remain separate distribution work.

The deployment target is macOS 15. Universal builds explicitly request arm64 and x86_64 with active-architecture-only disabled. Producing both slices does not qualify runtime on each OS/hardware combination.

## Sources and resources

- The synchronized app folder is Sources/iCloudDriveManager; each native test target has its matching folder under Tests.
- New Swift files in those folders use automatic target discovery. Do not duplicate their file references.
- DriveCore and DrivePersistence are products of the local root package and reuse existing Sources directories.
- Sources/ICloudStatusService is a separate embedded XPC target. The app target builds, signs, and embeds it under Contents/XPCServices. The main app retains App Sandbox. The same-user service exposes backlog, inventory pages, status, and public Progress observations, with one stop operation addressed to a live publication. Public descriptions stay in memory. Inspect both nested and outer signatures when changing this boundary.
- The native app decodes TidalMark.png from its main bundle; the SwiftPM executable uses its package resource bundle.
- Precompiled Assets.car and AppIcon.icns are native resources. The editable Icon Composer source is a non-build reference.

Normal app builds do not require Icon Composer. See the [README](../README.md) for deliberate icon regeneration.

## Command-line workflows

```sh
./script/build_and_run.sh
./script/build_and_run.sh --build-only
./script/build_and_run.sh --universal --build-only
./script/check.sh
swift test
```

The build/run script uses xcodebuild, stages the whole Debug app from **.build/Xcode/Build/Products/Debug/**, and preserves its signature. The check script validates configuration/formatting and runs native tests. Local package intermediates are under **.build/SourcePackages/**. SwiftPM remains the fast shared-source test route.

## Historical mode validation

C1 and C2 passed 39 native tests on Xcode 27/macOS 27.2 Apple silicon. Their universal app and embedded service both contained arm64/x86_64 with minimum 15.0, and deep strict signatures passed. Debug debugger/sandbox/folder/bookmark entitlements were inspected. The actual native project opened with My Mac selected; opening alone does not prove a successful Command-R action. New Swift files were discovered without manual references.

Actual real-data discovery completed an initial pass with 50,371 items after Spotlight-only discovery and repeated main-thread sorting were corrected. The natural 60s notice's Continue preserved that pass. Temporary live and restored dry-run Settings were inspected; existing Ask each time off was restored. No/close and discovery Cancel were not exercised; no provider mutation occurred. The user subsequently confirmed actual hover-card appearance in the existing implementation.

On December 8, the full native check passed 37 core, three persistence, and three hosted app tests. The native Debug app restored the existing protected bookmark and showed system activity with the detailed browser still unscanned. The November 1 persistence failure and C3 packaging evidence are preserved in [verification](verification.md). See the verification record for current whole-queue qualification.
