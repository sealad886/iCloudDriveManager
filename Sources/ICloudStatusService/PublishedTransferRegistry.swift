import Darwin
import DriveCore
import Foundation

/// NSProgress invokes publication and unpublication handlers on the main
/// thread. The service's NSRunLoop keeps those callbacks and cached proxies live.
@MainActor
final class PublishedTransferRegistry {
    private let cloudDocsRoot: URL
    private var subscriber: Any?
    private var progressByID: [String: Progress] = [:]
    private var requestedIDs: Set<String> = []

    init(
        root: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Mobile Documents", isDirectory: true)
    ) {
        cloudDocsRoot = root.appendingPathComponent("com~apple~CloudDocs", isDirectory: true)
        subscriber = Progress.addSubscriber(forFileURL: root) { [weak self] progress in
            let id = UUID().uuidString
            MainActor.assumeIsolated {
                self?.progressByID[id] = progress
            }
            return { [weak self] in
                MainActor.assumeIsolated {
                    _ = self?.progressByID.removeValue(forKey: id)
                    _ = self?.requestedIDs.remove(id)
                }
            }
        }
    }

    deinit {
        if let subscriber { Progress.removeSubscriber(subscriber) }
    }

    func requestBatchStop(id: String, expectedKind: PublishedTransferKind) -> Bool {
        guard let progress = progressByID[id],
            let kind = transferKind(of: progress), kind == expectedKind,
            stopState(for: progress, id: id, kind: kind) == .available
        else { return false }
        requestedIDs.insert(id)
        progress.cancel()
        return true
    }

    func snapshots() -> [PublishedTransferSnapshot] {
        let observedAt = Date()
        return progressByID.keys.sorted().compactMap { id in
            guard let progress = progressByID[id] else { return nil }
            let operation = transferKind(of: progress)
            let byteUnits = progress.kind == .file
            let total = progress.totalUnitCount
            let completed = progress.completedUnitCount
            return PublishedTransferSnapshot(
                id: id, observedAt: observedAt,
                description: progress.localizedDescription,
                additionalDescription: progress.localizedAdditionalDescription,
                operationKind: operation ?? .unknown,
                totalBytes: byteUnits && total > 0 ? total : nil,
                completedBytes: byteUnits && completed >= 0 ? completed : nil,
                isCancellable: progress.isCancellable,
                isPausable: progress.isPausable,
                batchStopState: stopState(for: progress, id: id, kind: operation)
            )
        }
    }

    private func transferKind(of progress: Progress) -> PublishedTransferKind? {
        switch progress.fileOperationKind {
        case .downloading: .downloading
        case .uploading: .uploading
        // Published proxies can preserve file progress while omitting its direction.
        case nil where progress.kind == .file: .unknown
        default: nil
        }
    }

    private func stopState(
        for progress: Progress, id: String, kind: PublishedTransferKind?
    ) -> PublishedTransferStopState {
        if requestedIDs.contains(id) { return .requested }
        guard kind != nil, progress.isCancellable, !progress.isFinished, !progress.isCancelled,
            Self.isInCloudDocs(progress.fileURL, root: cloudDocsRoot)
        else {
            return .unavailable
        }
        return .available
    }

    // The subscription sees other app containers under Mobile Documents too.
    // Resolve paths with metadata only, under the helper's dataless-file policy.
    static func isInCloudDocs(_ fileURL: URL?, root: URL) -> Bool {
        guard let fileURL, fileURL.isFileURL,
            fileURL.host == nil || fileURL.host == "" || fileURL.host == "localhost"
        else { return false }

        var rootInfo = stat()
        guard lstat(root.path, &rootInfo) == 0, rootInfo.st_mode & S_IFMT == S_IFDIR,
            let canonicalRoot = canonicalPath(root.path)
        else { return false }

        let path = fileURL.path
        guard isWithin(path, root: root.path) || isWithin(path, root: canonicalRoot),
            let canonicalFile = canonicalPath(path)
        else { return false }
        return isWithin(canonicalFile, root: canonicalRoot)
    }

    private static func isWithin(_ path: String, root: String) -> Bool {
        path == root || path.hasPrefix(root + "/")
    }

    private static func canonicalPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(validatingUTF8: resolved)
    }
}
