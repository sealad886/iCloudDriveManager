# Documentation

Start with the root [README](../README.md) for building from source and first use. These pages describe the current native app; recorded counts and screenshots are observations, not a live status feed.

The app inventories outstanding system downloads and can stop eligible selected files. Whole-queue cancellation remains unqualified. See [verification](verification.md) for current and historical evidence.

## Using the app

| Guide | Use it for |
|---|---|
| [Troubleshooting and account FAQ](troubleshooting.md) | Understanding metadata warnings, system backlog, published batches, diagnostic records, and folder metadata, account ownership, unavailable counts, and slow scans |
| [Runbook](runbook.md) | Building, normal operation, bookmark recovery, diagnostics, and release gates |
| [Verification](verification.md) | Exact local checks, actual real-data evidence, and untested behavior/platforms |

## Developing the app

| Guide | Use it for |
|---|---|
| [Xcode development](xcode.md) | Native project, Run/Test/debugging, signing, resources, and shared SwiftPM modules |
| [Contributing](contributing.md) | Change workflow, invariants, focused checks, and milestone commits |
| [Architecture](architecture.md) | Sandboxed app, direct folder metadata, inventory, and embedded XPC service |
| [Service API](api.md) | Folder observation, inventory paging, scoped stops, and XPC contracts |
| [Data model](data-model.md) | Sync states, inventory, stop outcomes, bookmarks, and preference lifetimes |
| [Architecture decisions](adr/001-native-stack.md) | Native stack, [authorization](adr/002-local-authorization.md), and [storage/jobs](adr/003-storage-and-jobs.md) |

## Design and assurance

| Guide | Use it for |
|---|---|
| [Branding kit](branding/README.md) | Selected Tidal identity, alternatives, and editable Icon Composer source |
| [Product Design audit](product-design-audit.md) | Historical November 1 UI evidence and its scope |
| [Historical design QA](../design-qa.md) | Initial comparison with the selected board and platform differences |
| [Security](security.md) | Permission/process boundaries, fixed-command controls, and sensitive metadata |
| [DPIA-lite](dpia-lite.md) and [compliance mapping](compliance.md) | Privacy data flows and assurance themes; no certification is implied |
| [Risk register](risk-register.md) | Known limits and remaining qualification |
| [Delivery plan](plan.md) | Current local delivery and commit milestones |
