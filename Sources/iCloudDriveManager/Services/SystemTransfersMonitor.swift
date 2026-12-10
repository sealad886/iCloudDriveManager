import DriveCore
import Foundation

enum PublishedBatchStopResult {
    case requested, unavailable, unconfirmed
}

/// Keeps the connection for published operations alive across observation and stop requests.
@MainActor
final class SystemTransfersMonitor {
    private struct MembershipRequest {
        let id: UUID
        var waiter: CheckedContinuation<SystemDownloadMembership?, Never>?
    }

    var onProgress: (([PublishedTransferSnapshot], String?) -> Void)?
    var onBacklog: ((SystemBacklogSnapshot?, Bool, String?) -> Void)?

    private var connection: NSXPCConnection?
    private var connectionID = UUID()
    private var generation = UUID()
    private var progressRequestID: UUID?
    private var backlogRequestID: UUID?
    private var pendingBacklogUptime: UInt64 = 0
    private var membershipRequest: MembershipRequest?
    private var pollingTask: Task<Void, Never>?
    private var isRunning = false
    private var transfers: [PublishedTransferSnapshot] = []
    private var backlog: SystemBacklogSnapshot?

    func start(minimumObservationUptime: UInt64 = 0) {
        stop()
        isRunning = true
        refresh(minimumObservationUptime: minimumObservationUptime)
        pollingTask = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
                guard let self, self.isRunning else { return }
                self.readProgress()
                ticks += 1
                if ticks % 12 == 0 { self.readBacklog() }
            }
        }
    }

    func refresh(minimumObservationUptime: UInt64) {
        guard isRunning else { return }
        readProgress()
        readBacklog(minimumObservationUptime: minimumObservationUptime)
    }

    func readDownloadPage(
        snapshotID: UUID?, search: String, offset: Int, minimumObservationUptime: UInt64,
        completion: @escaping (SystemDownloadPage?, String?) -> Void
    ) {
        guard isRunning else {
            completion(nil, "System download observation is unavailable.")
            return
        }
        let generation = self.generation
        let proxy =
            activeConnection().remoteObjectProxyWithErrorHandler { [weak self] _ in
                Task { @MainActor in
                    guard self?.generation == generation else { return }
                    completion(nil, "The system download inventory service could not be reached.")
                }
            } as? SystemTransfersReading
        guard let proxy else {
            completion(nil, "The system download inventory service is unavailable.")
            return
        }
        proxy.readDownloadPage(
            snapshotID: snapshotID?.uuidString, search: search, offset: offset,
            minimumObservationUptime: minimumObservationUptime
        ) {
            [weak self] data, error in
            Task { @MainActor in
                guard self?.generation == generation else { return }
                if let data, let page = try? JSONDecoder().decode(SystemDownloadPage.self, from: data) {
                    completion(page, nil)
                } else {
                    completion(nil, error ?? "The system download inventory used an unsupported format.")
                }
            }
        }
    }

    func readDownloadMembership(includeQueued: Bool) async -> SystemDownloadMembership? {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard isRunning, !Task.isCancelled, membershipRequest == nil else {
                    continuation.resume(returning: nil)
                    return
                }
                membershipRequest = MembershipRequest(id: id, waiter: continuation)
                let proxy =
                    activeConnection().remoteObjectProxyWithErrorHandler { [weak self] _ in
                        Task { @MainActor in self?.finishMembership(id: id, snapshot: nil) }
                    } as? SystemTransfersReading
                guard let proxy else {
                    finishMembership(id: id, snapshot: nil)
                    return
                }
                proxy.readDownloadMembership(includeQueued: includeQueued) { [weak self] data, _ in
                    let snapshot = data.flatMap { try? JSONDecoder().decode(SystemDownloadMembership.self, from: $0) }
                    Task { @MainActor in self?.finishMembership(id: id, snapshot: snapshot) }
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                guard let self, self.membershipRequest?.id == id else { return }
                let waiter = self.membershipRequest?.waiter
                // End the group's wait while keeping the passive XPC read single-flight.
                self.membershipRequest?.waiter = nil
                waiter?.resume(returning: nil)
            }
        }
    }

    private func finishMembership(id: UUID?, snapshot: SystemDownloadMembership?) {
        guard let request = membershipRequest, request.id == id else { return }
        membershipRequest = nil
        request.waiter?.resume(returning: snapshot)
    }

    func stopPublishedBatch(
        _ transfer: PublishedTransferSnapshot, completion: @escaping (PublishedBatchStopResult) -> Void
    ) {
        guard isRunning, let connection else {
            completion(.unavailable)
            return
        }
        let connectionID = self.connectionID
        let proxy =
            connection.remoteObjectProxyWithErrorHandler { _ in
                Task { @MainActor in completion(.unconfirmed) }
            } as? SystemTransfersReading
        guard let proxy else {
            completion(.unavailable)
            return
        }
        proxy.requestPublishedTransferStop(id: transfer.id, expectedKind: transfer.operationKind.rawValue) {
            [weak self] sent in
            Task { @MainActor in
                guard let self, self.isRunning, self.connectionID == connectionID, self.connection != nil else {
                    completion(.unconfirmed)
                    return
                }
                completion(sent ? .requested : .unavailable)
                self.readProgress()
            }
        }
    }

    func stop() {
        isRunning = false
        generation = UUID()
        progressRequestID = nil
        backlogRequestID = nil
        pendingBacklogUptime = 0
        finishMembership(id: membershipRequest?.id, snapshot: nil)
        pollingTask?.cancel()
        pollingTask = nil
        connection?.invalidate()
        connection = nil
        transfers = []
        backlog = nil
    }

    private func activeConnection() -> NSXPCConnection {
        if let connection { return connection }
        let id = UUID()
        let generation = self.generation
        connectionID = id
        let connection = NSXPCConnection(serviceName: "com.local.iCloudDriveManager.ICloudStatusService")
        connection.remoteObjectInterface = NSXPCInterface(with: SystemTransfersReading.self)
        let interrupted: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == generation, self.connectionID == id else { return }
                self.connection?.invalidationHandler = nil
                self.connection?.interruptionHandler = nil
                self.connection?.invalidate()
                self.connection = nil
                self.progressRequestID = nil
                self.backlogRequestID = nil
                self.pendingBacklogUptime = 0
                self.finishMembership(id: self.membershipRequest?.id, snapshot: nil)
                self.onProgress?(self.transfers, "Published system progress is unavailable. The next check will retry.")
                self.onBacklog?(
                    self.backlog, false,
                    "The system backlog reader was interrupted. The last observation may be out of date.")
            }
        }
        connection.interruptionHandler = interrupted
        connection.invalidationHandler = interrupted
        self.connection = connection
        connection.resume()
        return connection
    }

    private func readProgress() {
        guard progressRequestID == nil else { return }
        let id = UUID()
        let generation = self.generation
        progressRequestID = id
        let proxy =
            activeConnection().remoteObjectProxyWithErrorHandler { [weak self] _ in
                Task { @MainActor in
                    self?.finishProgress(
                        id: id, generation: generation, data: nil, error: "Published system progress could not be read."
                    )
                }
            } as? SystemTransfersReading
        guard let proxy else {
            finishProgress(
                id: id, generation: generation, data: nil, error: "The system progress reader is unavailable.")
            return
        }
        proxy.readPublishedTransfers { [weak self] data, error in
            Task { @MainActor in
                self?.finishProgress(id: id, generation: generation, data: data, error: error)
            }
        }
    }

    private func readBacklog(minimumObservationUptime: UInt64 = 0) {
        guard backlogRequestID == nil else {
            pendingBacklogUptime = max(pendingBacklogUptime, minimumObservationUptime)
            return
        }
        let id = UUID()
        let generation = self.generation
        backlogRequestID = id
        onBacklog?(backlog, true, nil)
        let proxy =
            activeConnection().remoteObjectProxyWithErrorHandler { [weak self] _ in
                Task { @MainActor in
                    self?.finishBacklog(
                        id: id, generation: generation, data: nil,
                        error: "The system download backlog could not be read.")
                }
            } as? SystemTransfersReading
        guard let proxy else {
            finishBacklog(id: id, generation: generation, data: nil, error: "The system backlog reader is unavailable.")
            return
        }
        proxy.readBacklog(minimumObservationUptime: minimumObservationUptime) { [weak self] data, error in
            Task { @MainActor in
                self?.finishBacklog(id: id, generation: generation, data: data, error: error)
            }
        }
    }

    private func finishProgress(id: UUID, generation: UUID, data: Data?, error: String?) {
        guard self.generation == generation, progressRequestID == id else { return }
        progressRequestID = nil
        if let data, let decoded = try? JSONDecoder().decode([PublishedTransferSnapshot].self, from: data) {
            transfers = decoded
            onProgress?(decoded, nil)
        } else {
            onProgress?(transfers, error ?? "Published progress used an unsupported format.")
        }
    }

    private func finishBacklog(id: UUID, generation: UUID, data: Data?, error: String?) {
        guard self.generation == generation, backlogRequestID == id else { return }
        backlogRequestID = nil
        let pendingUptime = pendingBacklogUptime
        pendingBacklogUptime = 0
        if let data, let decoded = try? JSONDecoder().decode(SystemBacklogSnapshot.self, from: data) {
            backlog = decoded
            onBacklog?(decoded, false, nil)
        } else {
            onBacklog?(backlog, false, error ?? "The system backlog used an unsupported format.")
        }
        if pendingUptime > 0, self.generation == generation {
            readBacklog(minimumObservationUptime: pendingUptime)
        }
    }
}
