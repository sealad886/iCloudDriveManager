import DriveCore
import Foundation
import OSLog

/// The same worker is shared by accepted connections so diagnostic reads cannot
/// fan out processes. Inventory pages refer to one immutable observation.
final class StatusService: NSObject, SystemTransfersReading, @unchecked Sendable {
    // Provider state is worker-confined, pending observations and inventory requests are locked, and progress is main-actor isolated.
    private let worker = DispatchQueue(label: "com.local.iCloudDriveManager.status-reader", qos: .utility)
    private let activityWorker = DispatchQueue(label: "com.local.iCloudDriveManager.cloud-activity", qos: .utility)
    private let lock = NSLock()
    private let logger = Logger(subsystem: "com.local.iCloudDriveManager", category: "DownloadInventory")
    private var pendingObservations: Set<StatusCommand.Observation> = []
    private let progressRegistry: PublishedTransferRegistry
    private var providerSource: ProviderSource?
    private var inventory: DownloadInventory?
    private var pendingInventoryPages: [InventoryPageRequest] = []
    private var isResolvingDownloadMembership = false

    init(progressRegistry: PublishedTransferRegistry) {
        self.progressRegistry = progressRegistry
        super.init()
    }

    func readStatus(reply: @escaping (Data?, String?) -> Void) {
        performRead(command: .cloudStatus, reply: reply) {
            let output = try StatusCommand.readOutput(for: .cloudStatus)
            return try JSONEncoder().encode(SystemStatusParser.parse(output: output))
        }
    }

    func readBacklog(minimumObservationUptime: UInt64, reply: @escaping (Data?, String?) -> Void) {
        guard minimumObservationUptime <= DispatchTime.now().uptimeNanoseconds else {
            reply(nil, "The system download backlog request is out of range.")
            return
        }
        performRead(command: .fileProviderBacklog, reply: reply) { [self] in
            try JSONEncoder().encode(loadProviderSource(minimumObservationUptime: minimumObservationUptime).backlog)
        }
    }

    func readDownloadMembership(includeQueued: Bool, reply: @escaping (Data?, String?) -> Void) {
        worker.async { [self] in
            guard !isResolvingDownloadMembership else {
                reply(nil, "A download membership check is already in progress.")
                return
            }
            do {
                let source = try loadProviderSource(fresh: true)
                guard let jobs = source.jobs, jobs.count == source.backlog.pendingItemCount else {
                    reply(nil, "The provider did not report a complete download job list.")
                    return
                }
                let runningIDs = jobs.filter(\.isRunning).map(\.id)
                let queuedIDs = includeQueued ? jobs.filter { !$0.isRunning }.map(\.id) : []
                isResolvingDownloadMembership = true
                Task(priority: .utility) { [self] in
                    let resolved = await ProviderDownloadResolver.resolve(runningIDs + queuedIDs)
                    let running = Set(runningIDs.compactMap { resolved[$0]?.identity })
                    let queued = Set(queuedIDs.compactMap { resolved[$0]?.identity })
                    let result = SystemDownloadMembership(
                        observedAt: source.backlog.observedAt,
                        reportedRunningCount: runningIDs.count,
                        running: running.subtracting(queued),
                        reportedQueuedCount: includeQueued ? queuedIDs.count : nil,
                        queued: queued.subtracting(running)
                    )
                    self.worker.async { [self] in
                        isResolvingDownloadMembership = false
                        do {
                            reply(try JSONEncoder().encode(result), nil)
                        } catch {
                            reply(nil, "The download membership could not be read.")
                        }
                    }
                }
            } catch let error as StatusCommand.Failure {
                reply(nil, error.message)
            } catch {
                reply(nil, "The provider download activity could not be interpreted.")
            }
        }
    }

    func readDownloadPage(
        snapshotID: String?, search: String, offset: Int, minimumObservationUptime: UInt64,
        reply: @escaping (Data?, String?) -> Void
    ) {
        guard offset >= 0, search.utf8.count <= 1024, minimumObservationUptime <= DispatchTime.now().uptimeNanoseconds,
            snapshotID == nil || minimumObservationUptime == 0
        else {
            reply(nil, "The download list request is out of range.")
            return
        }
        if let snapshotID {
            worker.async { [self] in
                guard let inventory, inventory.id.uuidString == snapshotID else {
                    reply(nil, "The download list has changed. Refresh to load a new snapshot.")
                    return
                }
                replyWithPage(inventory, search: search, offset: offset, reply: reply)
            }
            return
        }

        guard offset == 0 else {
            reply(nil, "The requested download inventory page is unavailable.")
            return
        }

        let isFirstRequest = lock.withLock {
            pendingInventoryPages.append(
                InventoryPageRequest(search: search, minimumObservationUptime: minimumObservationUptime, reply: reply))
            return pendingInventoryPages.count == 1
        }
        guard isFirstRequest else { return }

        worker.async { [self] in readPendingInventoryPages() }
    }

    private func readPendingInventoryPages() {
        let minimumObservationUptime = lock.withLock {
            pendingInventoryPages.map(\.minimumObservationUptime).max()
        }
        guard let minimumObservationUptime else { return }
        let attemptUptime = DispatchTime.now().uptimeNanoseconds
        do {
            let source = try loadProviderSource(minimumObservationUptime: minimumObservationUptime)
            guard let jobs = source.jobs else {
                failInventoryPages(
                    "This macOS provider report did not contain a recognized download inventory.",
                    through: source.observationUptime)
                return
            }
            Task(priority: .utility) { [self] in
                let files = await ProviderDownloadResolver.resolve(jobs.map(\.id))
                let result = DownloadInventory(
                    backlog: source.backlog,
                    rows: jobs.map {
                        SystemDownloadRow(id: $0.id, path: files[$0.id]?.path, isRunning: $0.isRunning)
                    },
                    resolvedCount: files.count
                )
                self.worker.async { [self] in
                    inventory = result
                    logger.info(
                        "Inventory listed \(result.rows.count, privacy: .public) jobs and resolved \(result.resolvedCount, privacy: .public) paths."
                    )
                    completeInventoryPages(through: source.observationUptime) { request in
                        replyWithPage(result, search: request.search, offset: 0, reply: request.reply)
                    }
                }
            }
        } catch let error as StatusCommand.Failure {
            failInventoryPages(error.message, through: attemptUptime)
        } catch {
            failInventoryPages("The macOS download inventory could not be interpreted.", through: attemptUptime)
        }
    }

    private func failInventoryPages(_ message: String, through observationUptime: UInt64) {
        completeInventoryPages(through: observationUptime) { request in
            request.reply(nil, message)
        }
    }

    private func completeInventoryPages(
        through observationUptime: UInt64, reply: (InventoryPageRequest) -> Void
    ) {
        // Newer refreshes need their own observation, even after an older read fails.
        let (ready, hasNewerRequests) = lock.withLock {
            let ready = pendingInventoryPages.filter { $0.minimumObservationUptime <= observationUptime }
            pendingInventoryPages.removeAll { $0.minimumObservationUptime <= observationUptime }
            return (ready, !pendingInventoryPages.isEmpty)
        }
        ready.forEach(reply)
        if hasNewerRequests {
            worker.async { [self] in readPendingInventoryPages() }
        }
    }

    private func loadProviderSource(fresh: Bool = false, minimumObservationUptime: UInt64 = 0) throws -> ProviderSource
    {
        // Coalesce a dashboard refresh and a list refresh into the same provider read.
        if !fresh, let providerSource, ContinuousClock.now < providerSource.expiration,
            providerSource.observationUptime >= minimumObservationUptime
        {
            return providerSource
        }
        let observationUptime = DispatchTime.now().uptimeNanoseconds
        let output = try StatusCommand.readOutput(for: .fileProviderBacklog)
        let inventory = try? FileProviderBacklogParser.inventory(output: output)
        let backlog = try inventory?.backlog ?? FileProviderBacklogParser.parse(output: output)
        let source = ProviderSource(backlog: backlog, jobs: inventory?.jobs, observationUptime: observationUptime)
        providerSource = source
        logger.info("Provider reported \(backlog.pendingItemCount, privacy: .public) pending items.")
        return source
    }

    private func replyWithPage(
        _ inventory: DownloadInventory, search: String, offset: Int, reply: (Data?, String?) -> Void
    ) {
        let matching =
            search.isEmpty
            ? inventory.rows
            : inventory.rows.filter {
                $0.path?.localizedStandardContains(search) == true || $0.id.localizedStandardContains(search)
            }
        let page = SystemDownloadPage(
            snapshotID: inventory.id, backlog: inventory.backlog,
            listedCount: inventory.rows.count, resolvedCount: inventory.resolvedCount,
            matchingCount: matching.count, offset: min(offset, matching.count),
            rows: Array(matching.dropFirst(offset).prefix(SystemDownloadPage.pageSize))
        )
        do {
            reply(try JSONEncoder().encode(page), nil)
        } catch {
            reply(nil, "The download list page could not be read.")
        }
    }

    func readPublishedTransfers(reply: @escaping (Data?, String?) -> Void) {
        DispatchQueue.main.async { [progressRegistry] in
            do {
                reply(try JSONEncoder().encode(progressRegistry.snapshots()), nil)
            } catch {
                reply(nil, "The progress published by macOS could not be read.")
            }
        }
    }

    func requestPublishedTransferStop(id: String, expectedKind: String, reply: @escaping (Bool) -> Void) {
        guard UUID(uuidString: id) != nil, let kind = PublishedTransferKind(rawValue: expectedKind) else {
            reply(false)
            return
        }
        DispatchQueue.main.async { [progressRegistry] in
            reply(progressRegistry.requestBatchStop(id: id, expectedKind: kind))
        }
    }

    private func performRead(
        command: StatusCommand.Observation,
        reply: @escaping (Data?, String?) -> Void,
        read: @escaping () throws -> Data
    ) {
        lock.lock()
        let alreadyReading = pendingObservations.contains(command)
        if !alreadyReading { pendingObservations.insert(command) }
        lock.unlock()
        guard !alreadyReading else {
            reply(nil, "A matching system activity check is already running or waiting. Try again shortly.")
            return
        }

        let commandWorker = command == .cloudStatus ? activityWorker : worker
        commandWorker.async { [self] in
            let outcome = Result { try read() }
            _ = lock.withLock { pendingObservations.remove(command) }
            switch outcome {
            case .success(let data):
                reply(data, nil)
            case .failure(let error as StatusCommand.Failure):
                reply(nil, error.message)
            case .failure:
                reply(nil, "The system activity output could not be interpreted.")
            }
        }
    }
}

private struct ProviderSource: Sendable {
    let backlog: SystemBacklogSnapshot
    let jobs: [FileProviderDownloadJob]?
    let observationUptime: UInt64
    let expiration = ContinuousClock.now + .seconds(5)
}

private struct InventoryPageRequest {
    let search: String
    let minimumObservationUptime: UInt64
    let reply: (Data?, String?) -> Void
}

private struct DownloadInventory: Sendable {
    let id = UUID()
    let backlog: SystemBacklogSnapshot
    let rows: [SystemDownloadRow]
    let resolvedCount: Int
}

final class StatusServiceDelegate: NSObject, NSXPCListenerDelegate {
    private let service: StatusService

    init(progressRegistry: PublishedTransferRegistry) {
        service = StatusService(progressRegistry: progressRegistry)
        super.init()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard ConnectionAuthorization.isContainingApp(connection) else { return false }
        connection.exportedInterface = NSXPCInterface(with: SystemTransfersReading.self)
        connection.exportedObject = service
        connection.resume()
        return true
    }
}
