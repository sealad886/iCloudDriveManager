import AppKit
import Combine
import DriveCore
import DrivePersistence
import Foundation
import OSLog

enum DownloadStopStatus: Hashable {
    case looking, requested, stopped, completed, unavailable, unconfirmed, interrupted

    var title: String {
        switch self {
        case .looking: return "Checking for a cancellable download…"
        case .requested: return "Stop requested. Waiting for macOS…"
        case .stopped: return "Download stopped"
        case .completed: return "Download finished"
        case .unavailable: return "Stop unavailable"
        case .unconfirmed: return "Stop unconfirmed"
        case .interrupted: return "Stop check ended"
        }
    }

    init(_ outcome: ScopedDownloadStop.Outcome) {
        switch outcome {
        case .stopped: self = .stopped
        case .completed: self = .completed
        case .unavailable, .noPublication, .publicationUnavailable: self = .unavailable
        case .unconfirmed: self = .unconfirmed
        case .interrupted: self = .interrupted
        }
    }
}

@MainActor
final class DriveViewModel: ObservableObject {
    @Published private(set) var items: [DriveItem] = []
    @Published private(set) var stateCounts: [SyncState: Int] = [:]
    @Published private(set) var rootURL: URL?
    @Published private(set) var isGathering = false
    @Published private(set) var isDryRun = true
    @Published private(set) var lastUpdated: Date?
    @Published private(set) var systemActivity: SystemActivitySnapshot?
    @Published private(set) var isReadingSystemActivity = false
    @Published private(set) var systemActivityError: String?
    @Published private(set) var publishedTransfers: [PublishedTransferSnapshot] = []
    @Published private(set) var systemBacklog: SystemBacklogSnapshot?
    @Published private(set) var isReadingBacklog = false
    @Published private(set) var systemProgressError: String?
    @Published private(set) var systemBacklogError: String?
    @Published private(set) var systemRefreshUptime: UInt64 = 0
    @Published private(set) var pendingBatchStopID: String?
    @Published private(set) var batchStopNotice: String?
    @Published private(set) var hasStartedFileObservation = false
    @Published private(set) var isFileDiscoveryComplete = false
    @Published private(set) var downloadStopStatuses: [String: DownloadStopStatus] = [:]
    @Published private(set) var isStoppingDownloadGroup = false
    @Published private(set) var downloadGroupStopSummary: String?
    @Published var notice: String?
    @Published var errorMessage: String?
    @Published private(set) var isShowingLongDiscoveryNotice = false
    @Published var askEachTime = true {
        didSet { preferences.set(askEachTime, forKey: "askBeforeLiveActions") }
    }

    private let monitor = MetadataMonitor()
    private let systemMonitor = SystemActivityMonitor()
    private let transfersMonitor = SystemTransfersMonitor()
    private var isObservingSystem = false
    private var storage: BookmarkStore?
    private var accessedURL: URL?
    private var publishedItemsRevision: UInt64?
    private var downloadStopGeneration = UUID()
    private var downloadStopTasks: [String: Task<Void, Never>] = [:]
    private var downloadGroupTask: Task<Void, Never>?
    private var downloadGroupID: UUID?
    private var attemptedBatchStopIDs = Set<String>()
    private let preferences: UserDefaults
    private let logger = Logger(subsystem: "com.local.iCloudDriveManager", category: "Lifecycle")

    var scopeName: String { rootURL?.lastPathComponent ?? "iCloud Drive" }
    func files(for ids: Set<String>) -> [DriveItem] {
        guard rootURL != nil else { return [] }
        return ids.compactMap { monitor.item(withID: $0) }
    }

    var unknownItemCount: Int { stateCounts[.unknown, default: 0] }
    var cloudOnlyCount: Int { stateCounts[.cloudOnly, default: 0] }
    var reportedIssueCount: Int { stateCounts[.conflict, default: 0] + stateCounts[.error, default: 0] }
    var reportedActivityCount: Int {
        SyncState.allCases.reduce(0) { $0 + ($1.isActive ? stateCounts[$1, default: 0] : 0) }
    }
    var downloadStopSummary: String? {
        guard !downloadStopStatuses.isEmpty else { return nil }
        let counts = downloadStopStatuses.values.reduce(into: [:]) { $0[$1, default: 0] += 1 }
        let groups: [(DownloadStopStatus, String)] = [
            (.looking, "checking"), (.requested, "awaiting macOS"), (.stopped, "stopped"), (.completed, "finished"),
            (.unavailable, "unavailable"), (.unconfirmed, "unconfirmed"), (.interrupted, "check ended"),
        ]
        return groups.compactMap { status, label in
            counts[status].map { "\($0.formatted()) \(label)" }
        }.joined(separator: ", ")
    }

    init(store: BookmarkStore? = nil, restoreConnection: Bool = true, preferences: UserDefaults = .standard) {
        self.preferences = preferences
        askEachTime = preferences.object(forKey: "askBeforeLiveActions") as? Bool ?? true
        storage = store
        monitor.onLongDiscovery = { [weak self] in
            self?.isShowingLongDiscoveryNotice = true
        }
        transfersMonitor.onProgress = { [weak self] transfers, error in
            guard let self else { return }
            if error == nil { self.attemptedBatchStopIDs.formIntersection(transfers.lazy.map(\.id)) }
            self.publishedTransfers = transfers
            self.systemProgressError = error
        }
        transfersMonitor.onBacklog = { [weak self] backlog, isReading, error in
            guard let self else { return }
            self.systemBacklog = backlog
            self.isReadingBacklog = isReading
            self.systemBacklogError = error
        }
        systemMonitor.onChange = { [weak self] snapshot, isReading, error in
            guard let self else { return }
            self.systemActivity = snapshot
            self.isReadingSystemActivity = isReading
            self.systemActivityError = error
            if !isReading, let snapshot, error == nil {
                self.logger.info(
                    "Read-only system status: \(snapshot.itemCount, privacy: .public) records, \(snapshot.pendingUploadCount ?? -1, privacy: .public) pending uploads, \(snapshot.downloadingCount ?? -1, privacy: .public) downloading records"
                )
            } else if error != nil {
                self.logger.error("Read-only system status is unavailable")
            }
        }
        monitor.onSnapshot = { [weak self] snapshot in
            guard let self,
                self.rootURL?.standardizedFileURL == snapshot.root.standardizedFileURL
            else { return }
            let firstRows = self.items.isEmpty && !snapshot.items.isEmpty
            let finished = self.isGathering && !snapshot.isGathering
            if self.publishedItemsRevision != self.monitor.itemsRevision {
                self.publishedItemsRevision = self.monitor.itemsRevision
                self.items = snapshot.items
            }
            if self.stateCounts != self.monitor.stateCounts { self.stateCounts = self.monitor.stateCounts }
            if self.isGathering != snapshot.isGathering { self.isGathering = snapshot.isGathering }
            if self.isFileDiscoveryComplete != snapshot.isDiscoveryComplete {
                self.isFileDiscoveryComplete = snapshot.isDiscoveryComplete
            }
            if finished, self.isShowingLongDiscoveryNotice { self.isShowingLongDiscoveryNotice = false }
            self.lastUpdated = snapshot.observedAt
            if self.notice != snapshot.warning { self.notice = snapshot.warning }
            if firstRows || finished {
                self.logger.notice(
                    "Folder metadata: \(snapshot.items.count, privacy: .public) items, \(self.unknownItemCount, privacy: .public) unknown states; discovering=\(snapshot.isGathering, privacy: .public)"
                )
            }
        }
        if restoreConnection {
            do {
                if storage == nil { storage = try BookmarkStore.applicationStore() }
                try restoreBookmark()
            } catch {
                errorMessage =
                    "Folder access could not be restored. \(error.localizedDescription) Choose your folder again."
                logger.error("Saved folder access could not be restored")
            }
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose an iCloud Drive folder"
        panel.message =
            "Select a folder for file details and scoped stops. System downloads is available independently."
        panel.prompt = "Monitor folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try connect(to: url, remember: true)
        } catch {
            errorMessage = "This folder could not be connected. \(error.localizedDescription)"
            logger.error("Folder connection failed")
        }
    }

    func refresh() {
        isShowingLongDiscoveryNotice = false
        if hasStartedFileObservation { monitor.refresh() }
        refreshSystemTransfers()
    }

    func beginSystemTransfers(minimumObservationUptime: UInt64 = 0) {
        guard !isObservingSystem else { return }
        isObservingSystem = true
        systemMonitor.start()
        transfersMonitor.start(minimumObservationUptime: minimumObservationUptime)
    }

    func refreshSystemTransfers() {
        let uptime = DispatchTime.now().uptimeNanoseconds
        if isObservingSystem {
            systemMonitor.refresh()
            transfersMonitor.refresh(minimumObservationUptime: uptime)
        } else {
            beginSystemTransfers(minimumObservationUptime: uptime)
        }
        systemRefreshUptime = uptime
    }

    func refreshSystemDownloadInventory() {
        systemRefreshUptime = DispatchTime.now().uptimeNanoseconds
    }

    func readSystemDownloadPage(
        snapshotID: UUID?, search: String, offset: Int, minimumObservationUptime: UInt64,
        completion: @escaping (SystemDownloadPage?, String?) -> Void
    ) {
        beginSystemTransfers()
        transfersMonitor.readDownloadPage(
            snapshotID: snapshotID, search: search, offset: offset,
            minimumObservationUptime: minimumObservationUptime, completion: completion)
    }

    /// Detailed folder reads start only when the user opens the file browser.
    func beginFileObservation() {
        guard !hasStartedFileObservation, let rootURL else { return }
        do {
            hasStartedFileObservation = true
            logger.notice("Started folder metadata discovery")
            try monitor.start(root: rootURL)
        } catch {
            hasStartedFileObservation = false
            errorMessage = "Folder metadata could not be read. \(error.localizedDescription)"
        }
    }

    func continueDiscovery() {
        // Discovery was never paused; dismissing the notice keeps the same pass running.
        isShowingLongDiscoveryNotice = false
    }

    func cancelDiscovery() {
        isShowingLongDiscoveryNotice = false
        monitor.cancelDiscovery()
    }

    func setDryRun(_ enabled: Bool) {
        guard enabled != isDryRun else { return }
        isDryRun = enabled
        if enabled {
            invalidateDownloadStops(preserveGroupSummary: true)
            downloadStopStatuses = downloadStopStatuses.mapValues { status in
                switch status {
                case .looking: return .interrupted
                case .requested: return .unconfirmed
                default: return status
                }
            }
        }
        notice =
            enabled
            ? "Read-only mode is active."
            : "You can ask macOS to stop eligible transfers in this session."
    }

    func disconnect() {
        do {
            try storage?.clear()
            endSession()
            notice = nil
            errorMessage = nil
            logger.info("Folder disconnected")
        } catch {
            errorMessage = "Saved folder access could not be removed. \(error.localizedDescription)"
        }
    }

    func canStopSystemDownload(_ item: DriveItem) -> Bool {
        rootURL != nil && !isDryRun && !isStoppingDownloadGroup
            && downloadStopTasks.count < ScopedDownloadStop.maximumConcurrentChecks
            && !item.isDirectory && item.fileIdentity != nil && downloadStopTasks[item.id] == nil
            && (item.state == .queued || item.state == .downloading)
    }

    func canStopPublishedBatch(_ transfer: PublishedTransferSnapshot) -> Bool {
        !isDryRun && pendingBatchStopID == nil && systemProgressError == nil
            && transfer.batchStopState == .available && !attemptedBatchStopIDs.contains(transfer.id)
            && publishedTransfers.contains {
                $0.id == transfer.id && $0.operationKind == transfer.operationKind && $0.batchStopState == .available
            }
    }

    func stopPublishedBatch(_ transfer: PublishedTransferSnapshot) {
        guard canStopPublishedBatch(transfer) else { return }
        let title =
            switch transfer.operationKind {
            case .uploading: "Stop this upload batch?"
            case .downloading: "Stop this download batch?"
            case .unknown: "Stop this published file operation?"
            }
        let generation = downloadStopGeneration
        guard
            confirmLiveAction(
                title, detail: transfer.description,
                warning: "This asks macOS to stop the entire reported operation. "
                    + "It can cover files in multiple folders and overlap other progress reports.",
                alwaysConfirm: true
            ), generation == downloadStopGeneration, canStopPublishedBatch(transfer)
        else { return }

        pendingBatchStopID = transfer.id
        batchStopNotice = nil
        transfersMonitor.stopPublishedBatch(transfer) { [weak self] result in
            guard let self, self.pendingBatchStopID == transfer.id else { return }
            switch result {
            case .requested:
                self.attemptedBatchStopIDs.insert(transfer.id)
                self.batchStopNotice = "Batch stop requested from macOS."
            case .unavailable:
                self.batchStopNotice = "The batch is no longer available to stop."
            case .unconfirmed:
                self.attemptedBatchStopIDs.insert(transfer.id)
                self.batchStopNotice = "The batch stop request could not be confirmed."
            }
            self.pendingBatchStopID = nil
        }
    }

    func stopSystemDownloads(_ selectedItems: [DriveItem]) {
        if selectedItems.count > ScopedDownloadStop.maximumConcurrentChecks {
            stopDownloadGroup(selectedItems, scope: "Selected files", isPartial: false)
            return
        }
        guard !isDryRun, let root = rootURL else { return }
        let selected = Set(selectedItems.map(\.id))
        guard !selected.isEmpty else { return }
        var approvedIDs = Set<String>()
        let approved = selectedItems.filter { item in
            self.canStopSystemDownload(item) && self.monitor.item(withID: item.id)?.fileIdentity == item.fileIdentity
                && approvedIDs.insert(item.id).inserted
        }
        guard !approved.isEmpty else {
            notice = "The selected downloads changed or could not be verified. Select the files again to check them."
            return
        }
        guard downloadStopTasks.count + approved.count <= ScopedDownloadStop.maximumConcurrentChecks else {
            notice = "Wait for the current download checks to finish before stopping more files."
            return
        }

        let generation = downloadStopGeneration
        let title = approved.count == 1 ? "Stop this download?" : "Stop selected downloads?"
        guard
            confirmLiveAction(
                title, detail: "Ask macOS to stop \(approved.count.formatted()) selected download(s).",
                warning:
                    "The app checks each file for a cancellable operation and waits for macOS to confirm its result."
            ), canContinueDownloadStops(generation), rootURL == root, !isStoppingDownloadGroup
        else { return }

        // Keep the original approved identities even if the monitor has since observed replacements at those paths.
        let eligible = approved.filter { canStopSystemDownload($0) }
        guard downloadStopTasks.count + eligible.count <= ScopedDownloadStop.maximumConcurrentChecks else {
            notice = "Wait for the current download checks to finish before stopping more files."
            return
        }
        var statuses = downloadStopStatuses
        let eligibleIDs = Set(eligible.map(\.id))
        for id in selected where downloadStopTasks[id] == nil && !eligibleIDs.contains(id) {
            statuses[id] = .unavailable
        }
        for item in eligible {
            guard downloadStopTasks[item.id] == nil else { continue }
            statuses[item.id] = .looking
            downloadStopTasks[item.id] = Task { [weak self] in
                let result = await ScopedDownloadStop.stop(
                    at: item.url, within: root, expectedFile: item,
                    stillAllowed: { self?.canContinueDownloadStops(generation) == true },
                    onDispatched: {
                        guard let self else { return }
                        self.downloadStopStatuses[item.id] = .requested
                    }
                )
                guard let self, self.canContinueDownloadStops(generation) else { return }
                self.downloadStopTasks[item.id] = nil
                self.downloadStopStatuses[item.id] = DownloadStopStatus(result)
            }
        }
        downloadStopStatuses = statuses
    }

    func stopDownloadGroup(
        _ items: [DriveItem], scope: String, isPartial: Bool, category: FileListQuery.DownloadCategory = .all
    ) {
        guard !isDryRun, let root = rootURL, !isStoppingDownloadGroup, downloadStopTasks.isEmpty else { return }
        let generation = downloadStopGeneration
        let groupID = UUID()
        downloadGroupID = groupID
        isStoppingDownloadGroup = true
        downloadGroupStopSummary = "Preparing download stops for \(scope)…"
        downloadGroupTask = Task { [weak self] in
            guard let self, self.downloadGroupID == groupID else { return }
            defer {
                if self.downloadGroupID == groupID {
                    self.downloadGroupID = nil
                    self.downloadGroupTask = nil
                    self.isStoppingDownloadGroup = false
                }
            }
            let scheduler: SystemDownloadMembership?
            if category != .all || items.count > 24 {
                self.downloadGroupStopSummary = "Checking downloads reported by File Provider…"
                scheduler = await self.transfersMonitor.readDownloadMembership(includeQueued: category == .queued)
            } else {
                scheduler = nil
            }
            guard self.downloadGroupID == groupID else { return }
            guard !Task.isCancelled, self.canContinueDownloadStops(generation), self.rootURL == root else {
                self.downloadGroupStopSummary = nil
                return
            }
            if category != .all, scheduler == nil || (category == .queued && scheduler?.reportedQueuedCount == nil) {
                self.downloadGroupStopSummary =
                    "File Provider couldn’t establish the download group. Try again when its check is available."
                return
            }
            let unresolved =
                scheduler.map {
                    category == .queued
                        ? ($0.reportedQueuedCount ?? 0) - $0.queued.count
                        : $0.reportedRunningCount - $0.running.count
                } ?? 0
            let preparation = Task.detached(priority: .utility) {
                let eligible = ScopedDownloadStop.groupCandidates(items, within: root)
                return category.select(eligible, membership: scheduler)
            }
            let candidates = await withTaskCancellationHandler {
                await preparation.value
            } onCancel: {
                preparation.cancel()
            }
            guard self.downloadGroupID == groupID else { return }
            guard !Task.isCancelled, self.canContinueDownloadStops(generation), self.rootURL == root else {
                self.downloadGroupStopSummary = nil
                return
            }
            guard !candidates.isEmpty else {
                self.downloadGroupStopSummary =
                    unresolved > 0
                    ? "No verified downloads match \(scope). Some File Provider jobs could not be identified."
                    : "No downloads match \(scope)."
                return
            }
            let coverage =
                isPartial
                ? "The scan is partial. This covers only the files found in this group so far."
                : "This covers the files currently listed in this group."
            let phase =
                switch category {
                case .all: ""
                case .active: " Matching files were running in the latest File Provider snapshot."
                case .queued: " Matching files were waiting in the latest File Provider snapshot."
                }
            let incomplete =
                category != .all && unresolved > 0
                ? " Across iCloud Drive, File Provider could not verify the locations of \(unresolved.formatted()) jobs in this category."
                : ""
            guard
                self.confirmLiveAction(
                    "Stop downloads in \(scope)?",
                    detail:
                        "\(root.path)\n\nCheck \(candidates.count.formatted()) downloads. \(coverage)\(phase)\(incomplete)",
                    warning: "Only files with an exact cancellable operation can be stopped. "
                        + "Some files may finish or have no cancellable operation during their check. "
                        + "You can end the remaining checks at any time.",
                    alwaysConfirm: true
                ), !Task.isCancelled, self.canContinueDownloadStops(generation), self.rootURL == root
            else {
                if self.downloadGroupID == groupID {
                    self.downloadGroupStopSummary = nil
                }
                return
            }

            self.downloadGroupStopSummary = "Checking \(candidates.count.formatted()) downloads in \(scope)…"
            let result = await ScopedDownloadStop.stopGroup(
                candidates, within: root,
                runningFiles: scheduler?.running ?? [],
                stillAllowed: { [weak self] in
                    self?.canContinueDownloadStops(generation) == true && self?.rootURL == root
                },
                onProgress: { progress in
                    guard self.canContinueDownloadStops(generation), self.rootURL == root,
                        !Task.isCancelled
                    else { return }
                    self.downloadGroupStopSummary = self.groupSummary(progress, in: scope, active: true)
                }
            )
            self.logger.notice(
                "Group stop: \(result.total, privacy: .public) candidates, \(result.stopped, privacy: .public) stopped, \(result.completed, privacy: .public) finished, \(result.unavailable, privacy: .public) unavailable (\(result.noPublication, privacy: .public) no handle, \(result.publicationUnavailable, privacy: .public) ineligible handle), \(result.unconfirmed, privacy: .public) unconfirmed, \(result.interrupted, privacy: .public) ended, \(result.remaining, privacy: .public) not checked"
            )
            guard self.downloadGroupID == groupID else { return }
            self.downloadGroupStopSummary = self.groupSummary(result, in: scope, active: false)
        }
    }

    func cancelDownloadGroup() {
        guard let downloadGroupTask else { return }
        downloadGroupTask.cancel()
        downloadGroupStopSummary = "Ending group checks…"
    }

    private func groupSummary(
        _ result: ScopedDownloadStop.GroupProgress, in scope: String, active: Bool
    ) -> String {
        let counts = [
            (result.completed, "finished"),
            (result.noPublication, "without a cancellation handle"),
            (result.publicationUnavailable, "with an unavailable handle"),
            (result.unavailable - result.noPublication - result.publicationUnavailable, "couldn’t be verified"),
            (result.unconfirmed, "unconfirmed"), (result.interrupted, "checks ended"),
            (result.remaining, active ? "remaining" : "not checked"),
        ]
        let detail = counts.compactMap { count, title in count > 0 ? "\(count.formatted()) \(title)" : nil }
        return "\(scope) · " + (["\(result.stopped.formatted()) stopped"] + detail).joined(separator: ", ")
    }

    private func canContinueDownloadStops(_ generation: UUID) -> Bool {
        rootURL != nil && !isDryRun && downloadStopGeneration == generation
    }

    private func invalidateDownloadStops(preserveGroupSummary: Bool = false) {
        downloadStopGeneration = UUID()
        if preserveGroupSummary {
            cancelDownloadGroup()
        } else {
            downloadGroupTask?.cancel()
            downloadGroupTask = nil
            downloadGroupID = nil
            isStoppingDownloadGroup = false
            downloadGroupStopSummary = nil
        }
        for task in downloadStopTasks.values { task.cancel() }
        downloadStopTasks.removeAll()
    }

    /// End observation and pending work while leaving the remembered folder available for the next launch.
    func shutdown() {
        endSession()
        systemMonitor.stop()
        transfersMonitor.stop()
        isObservingSystem = false
    }

    /// All UI entry points share the same live-action decision. No/close never changes preferences or dispatches work.
    private func confirmLiveAction(
        _ title: String, detail: String, warning: String, alwaysConfirm: Bool = false
    ) -> Bool {
        guard !isDryRun else { return false }
        guard alwaysConfirm || askEachTime else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail + "\n\n" + warning
        alert.addButton(withTitle: "Yes").keyEquivalent = ""
        alert.addButton(withTitle: "No").keyEquivalent = "\r"
        alert.showsSuppressionButton = !alwaysConfirm
        if !alwaysConfirm {
            alert.suppressionButton?.title = "Ask each time"
            alert.suppressionButton?.state = .on
        }
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        if !alwaysConfirm { askEachTime = alert.suppressionButton?.state != .off }
        return true
    }

    private func restoreBookmark() throws {
        guard let record = try storage?.load() else { return }
        var stale = false
        let url = try URL(
            resolvingBookmarkData: record.bookmarkData, options: [.withSecurityScope, .withoutUI],
            relativeTo: nil, bookmarkDataIsStale: &stale
        )
        try connect(to: url, remember: stale)
    }

    private func connect(to url: URL, remember: Bool) throws {
        let accessStarted = url.startAccessingSecurityScopedResource()
        var retained = false
        defer { if accessStarted && !retained { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isDirectoryKey, .isReadableKey])
        guard values.isDirectory == true, values.isReadable != false else {
            throw CocoaError(.fileReadNoPermission)
        }
        if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil && !accessStarted {
            throw CocoaError(.fileReadNoPermission)
        }
        if remember {
            let bookmark = try url.bookmarkData(
                options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
            if storage == nil { storage = try BookmarkStore.applicationStore() }
            try storage?.save(bookmarkData: bookmark)
        }
        let reconnectingObservedFolder =
            hasStartedFileObservation
            && rootURL?.standardizedFileURL == url.standardizedFileURL
        endSession()
        accessedURL = accessStarted ? url : nil
        retained = true
        rootURL = url
        isGathering = false
        errorMessage = nil
        logger.info("Folder access connected; folder metadata is read on demand")
        if reconnectingObservedFolder { beginFileObservation() }
    }

    private func endSession() {
        invalidateDownloadStops()
        downloadStopStatuses = [:]
        monitor.stop()
        accessedURL?.stopAccessingSecurityScopedResource()
        accessedURL = nil
        rootURL = nil
        items = []
        publishedItemsRevision = nil
        stateCounts = [:]
        isGathering = false
        lastUpdated = nil
        hasStartedFileObservation = false
        isFileDiscoveryComplete = false
        isShowingLongDiscoveryNotice = false
    }
}
