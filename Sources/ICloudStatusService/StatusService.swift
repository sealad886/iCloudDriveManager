import DriveCore
import Foundation
import OSLog

/// The same worker is shared by accepted connections so diagnostic reads cannot
/// fan out processes. Inventory pages refer to one immutable observation.
final class StatusService: NSObject, SystemTransfersReading, @unchecked Sendable {
    // Provider state is worker-confined, pending observations are locked, and progress is main-actor isolated.
    private let worker = DispatchQueue(label: "com.local.iCloudDriveManager.status-reader", qos: .utility)
    private let activityWorker = DispatchQueue(label: "com.local.iCloudDriveManager.cloud-activity", qos: .utility)
    private let lock = NSLock()
    private let logger = Logger(subsystem: "com.local.iCloudDriveManager", category: "DownloadInventory")
    private var pendingObservations: Set<StatusCommand.Observation> = []
    private let progressRegistry: PublishedTransferRegistry
    private var providerSource: ProviderSource?
    private var inventory: DownloadInventory?
    private var isResolvingInventory = false
    private var isResolvingRunningDownloads = false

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

    func readBacklog(reply: @escaping (Data?, String?) -> Void) {
        performRead(command: .fileProviderBacklog, reply: reply) { [self] in
            try JSONEncoder().encode(loadProviderSource().backlog)
        }
    }

    func readRunningDownloads(reply: @escaping (Data?, String?) -> Void) {
        worker.async { [self] in
            guard !isResolvingRunningDownloads else {
                reply(nil, "A running download check is already in progress.")
                return
            }
            do {
                let source = try loadProviderSource(fresh: true)
                guard let jobs = source.jobs, jobs.count == source.backlog.pendingItemCount else {
                    reply(nil, "The provider did not report a complete download job list.")
                    return
                }
                let runningIDs = jobs.filter(\.isRunning).map(\.id)
                isResolvingRunningDownloads = true
                Task(priority: .utility) { [self] in
                    let resolved = await ProviderDownloadResolver.resolve(runningIDs)
                    let paths = Set(runningIDs.compactMap { resolved[$0] }).sorted()
                    let result = SystemRunningDownloads(
                        observedAt: source.backlog.observedAt, reportedRunningCount: runningIDs.count, paths: paths)
                    self.worker.async { [self] in
                        isResolvingRunningDownloads = false
                        do {
                            reply(try JSONEncoder().encode(result), nil)
                        } catch {
                            reply(nil, "The running downloads could not be read.")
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
        snapshotID: String?, search: String, offset: Int, reply: @escaping (Data?, String?) -> Void
    ) {
        guard offset >= 0, search.utf8.count <= 1024 else {
            reply(nil, "The download list request is out of range.")
            return
        }
        worker.async { [self] in
            if let snapshotID {
                guard let inventory, inventory.id.uuidString == snapshotID else {
                    reply(nil, "The download list has changed. Refresh to load a new snapshot.")
                    return
                }
                replyWithPage(inventory, search: search, offset: offset, reply: reply)
                return
            }

            guard offset == 0, !isResolvingInventory else {
                reply(nil, "A download inventory is already being read, or the requested page is unavailable.")
                return
            }
            do {
                let source = try loadProviderSource()
                guard let jobs = source.jobs else {
                    reply(nil, "This macOS provider report did not contain a recognized download inventory.")
                    return
                }
                isResolvingInventory = true
                Task(priority: .utility) { [self] in
                    let paths = await ProviderDownloadResolver.resolve(jobs.map(\.id))
                    let result = DownloadInventory(
                        backlog: source.backlog,
                        rows: jobs.map { SystemDownloadRow(id: $0.id, path: paths[$0.id], isRunning: $0.isRunning) },
                        resolvedCount: paths.count
                    )
                    self.worker.async { [self] in
                        isResolvingInventory = false
                        inventory = result
                        logger.info(
                            "Inventory listed \(result.rows.count, privacy: .public) jobs and resolved \(result.resolvedCount, privacy: .public) paths."
                        )
                        replyWithPage(result, search: search, offset: 0, reply: reply)
                    }
                }
            } catch let error as StatusCommand.Failure {
                reply(nil, error.message)
            } catch {
                reply(nil, "The macOS download inventory could not be interpreted.")
            }
        }
    }

    private func loadProviderSource(fresh: Bool = false) throws -> ProviderSource {
        // Coalesce a dashboard refresh and a list refresh into the same provider read.
        if !fresh, let providerSource, Date().timeIntervalSince(providerSource.backlog.observedAt) < 5 {
            return providerSource
        }
        let output = try StatusCommand.readOutput(for: .fileProviderBacklog)
        let inventory = try? FileProviderBacklogParser.inventory(output: output)
        let backlog = try inventory?.backlog ?? FileProviderBacklogParser.parse(output: output)
        let source = ProviderSource(backlog: backlog, jobs: inventory?.jobs)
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
            defer {
                lock.lock()
                pendingObservations.remove(command)
                lock.unlock()
            }
            do {
                reply(try read(), nil)
            } catch let error as StatusCommand.Failure {
                reply(nil, error.message)
            } catch {
                reply(nil, "The system activity output could not be interpreted.")
            }
        }
    }
}

private struct ProviderSource: Sendable {
    let backlog: SystemBacklogSnapshot
    let jobs: [FileProviderDownloadJob]?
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
