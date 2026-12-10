import Foundation

/// System observations and exact stops addressed to a live progress publication.
@objc public protocol SystemTransfersReading: ICloudStatusReading {
    func readPublishedTransfers(reply: @escaping (Data?, String?) -> Void)
    func requestPublishedTransferStop(id: String, expectedKind: String, reply: @escaping (Bool) -> Void)
    func readBacklog(reply: @escaping (Data?, String?) -> Void)
    func readDownloadMembership(includeQueued: Bool, reply: @escaping (Data?, String?) -> Void)
    func readDownloadPage(
        snapshotID: String?, search: String, offset: Int, reply: @escaping (Data?, String?) -> Void
    )
}
