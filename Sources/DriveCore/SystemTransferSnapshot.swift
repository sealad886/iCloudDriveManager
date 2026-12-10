import Foundation

public enum PublishedTransferKind: String, Codable, Sendable {
    case downloading
    case uploading
    case unknown
}

public enum PublishedTransferStopState: String, Codable, Sendable {
    case unavailable
    case available
    /// Cancellation was requested through the published progress.
    case requested
}

/// Progress published by macOS. Direction is unknown unless its public operation
/// kind identifies it; localized descriptions are presented without classification.
public struct PublishedTransferSnapshot: Identifiable, Codable, Sendable {
    public let id: String
    public let observedAt: Date
    public let description: String
    public let additionalDescription: String?
    public let operationKind: PublishedTransferKind
    public let totalBytes: Int64?
    public let completedBytes: Int64?
    public let isCancellable: Bool
    public let isPausable: Bool
    public let batchStopState: PublishedTransferStopState

    public init(
        id: String, observedAt: Date = Date(), description: String, additionalDescription: String? = nil,
        operationKind: PublishedTransferKind, totalBytes: Int64? = nil, completedBytes: Int64? = nil,
        isCancellable: Bool, isPausable: Bool, batchStopState: PublishedTransferStopState = .unavailable
    ) {
        self.id = id
        self.observedAt = observedAt
        self.description = description
        self.additionalDescription = additionalDescription
        self.operationKind = operationKind
        self.totalBytes = totalBytes
        self.completedBytes = completedBytes
        self.isCancellable = isCancellable
        self.isPausable = isPausable
        self.batchStopState = batchStopState
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decode(String.self, forKey: .id),
            observedAt: try values.decode(Date.self, forKey: .observedAt),
            description: try values.decode(String.self, forKey: .description),
            additionalDescription: try values.decodeIfPresent(String.self, forKey: .additionalDescription),
            operationKind: try values.decode(PublishedTransferKind.self, forKey: .operationKind),
            totalBytes: try values.decodeIfPresent(Int64.self, forKey: .totalBytes),
            completedBytes: try values.decodeIfPresent(Int64.self, forKey: .completedBytes),
            isCancellable: try values.decode(Bool.self, forKey: .isCancellable),
            isPausable: try values.decode(Bool.self, forKey: .isPausable),
            batchStopState: try values.decodeIfPresent(PublishedTransferStopState.self, forKey: .batchStopState)
                ?? .unavailable
        )
    }
}

/// Provider diagnostic counters for outstanding materialization goals. Logical
/// sizes describe requested items, not remaining network traffic or transfer rate.
public struct SystemBacklogSnapshot: Codable, Sendable {
    public let observedAt: Date
    public let pendingItemCount: Int
    public let logicalBytes: Int64
    public let scopeDescription: String

    public init(
        observedAt: Date = Date(), pendingItemCount: Int, logicalBytes: Int64, scopeDescription: String
    ) {
        self.observedAt = observedAt
        self.pendingItemCount = pendingItemCount
        self.logicalBytes = logicalBytes
        self.scopeDescription = scopeDescription
    }
}

/// Scheduler counts and the distinct file identities resolved for each requested phase.
public struct SystemDownloadMembership: Codable, Sendable {
    public let observedAt: Date
    public let reportedRunningCount: Int
    public let running: Set<FileIdentity>
    public let reportedQueuedCount: Int?
    public let queued: Set<FileIdentity>

    public init(
        observedAt: Date, reportedRunningCount: Int, running: Set<FileIdentity>,
        reportedQueuedCount: Int?, queued: Set<FileIdentity>
    ) {
        self.observedAt = observedAt
        self.reportedRunningCount = reportedRunningCount
        self.running = running
        self.reportedQueuedCount = reportedQueuedCount
        self.queued = queued
    }
}

public struct SystemDownloadRow: Identifiable, Codable, Sendable {
    public let id: String
    public let path: String?
    public let isRunning: Bool

    public init(id: String, path: String?, isRunning: Bool) {
        self.id = id
        self.path = path
        self.isRunning = isRunning
    }
}

public struct SystemDownloadPage: Codable, Sendable {
    // Bound the number of rows the native table presents to accessibility clients.
    public static let pageSize = 50

    public let snapshotID: UUID
    public let backlog: SystemBacklogSnapshot
    public let listedCount: Int
    public let resolvedCount: Int
    public let matchingCount: Int
    public let offset: Int
    public let rows: [SystemDownloadRow]

    public init(
        snapshotID: UUID, backlog: SystemBacklogSnapshot,
        listedCount: Int, resolvedCount: Int, matchingCount: Int,
        offset: Int, rows: [SystemDownloadRow]
    ) {
        self.snapshotID = snapshotID
        self.backlog = backlog
        self.listedCount = listedCount
        self.resolvedCount = resolvedCount
        self.matchingCount = matchingCount
        self.offset = offset
        self.rows = rows
    }
}
