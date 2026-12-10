import Foundation

/// System observations and exact stops addressed to a live progress publication.
@objc public protocol SystemTransfersReading: ICloudStatusReading {
    func readPublishedTransfers(reply: @escaping (Data?, String?) -> Void)
    func requestPublishedTransferStop(id: String, expectedKind: String, reply: @escaping (Bool) -> Void)
    // Explicit refreshes pass a shared uptime in nanoseconds. Zero accepts a recent cached report.
    func readBacklog(minimumObservationUptime: UInt64, reply: @escaping (Data?, String?) -> Void)
    func readDownloadMembership(includeQueued: Bool, reply: @escaping (Data?, String?) -> Void)
    func readDownloadPage(
        snapshotID: String?, search: String, offset: Int, minimumObservationUptime: UInt64,
        reply: @escaping (Data?, String?) -> Void
    )
}
